/* dcs_choose(model, prompt, choices): a typed decision by a local model.
 * SPDX-License-Identifier: MIT
 *
 * The reply is constrained to exactly one element of `choices`, so the result
 * is always a value the caller listed. Runtime settings are read once per
 * query: dcs_context_tokens, dcs_threads, dcs_gpu_layers.
 */
#include "dcs_llm.h"
#include "duckdb_extension.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

DUCKDB_EXTENSION_EXTERN

#define DCS_MAX_CHOICES 256
#define DCS_MAX_PATH 4096

/* Loaded models live for the process: one handle per file identity and
 * runtime settings. */
struct model_entry {
    char *path;
    off_t size;
    struct timespec mtime;
    dcs_llm_options options;
    dcs_llm *llm;
    struct model_entry *next;
};
static struct model_entry *model_cache;
static pthread_mutex_t model_mutex = PTHREAD_MUTEX_INITIALIZER;

static dcs_llm *model_get(const char *path, const dcs_llm_options *options, char *error) {
    struct stat st;
    struct model_entry *e;
    if (stat(path, &st)) {
        snprintf(error, DCS_LLM_ERROR_SIZE, "cannot stat GGUF model: %.180s", path);
        return NULL;
    }
    pthread_mutex_lock(&model_mutex);
    for (e = model_cache; e; e = e->next) {
        if (e->size == st.st_size && e->mtime.tv_sec == st.st_mtim.tv_sec &&
            e->mtime.tv_nsec == st.st_mtim.tv_nsec && !memcmp(&e->options, options, sizeof(*options)) &&
            !strcmp(e->path, path)) {
            pthread_mutex_unlock(&model_mutex);
            return e->llm;
        }
    }
    e = calloc(1, sizeof(*e));
    if (e) e->path = strdup(path);
    if (!e || !e->path) {
        free(e);
        pthread_mutex_unlock(&model_mutex);
        snprintf(error, DCS_LLM_ERROR_SIZE, "out of memory for the model cache");
        return NULL;
    }
    e->llm = dcs_llm_open(path, options, error);
    if (!e->llm) {
        free(e->path);
        free(e);
        pthread_mutex_unlock(&model_mutex);
        return NULL;
    }
    e->size = st.st_size;
    e->mtime = st.st_mtim;
    e->options = *options;
    e->next = model_cache;
    model_cache = e;
    pthread_mutex_unlock(&model_mutex);
    return e->llm;
}

static void *options_copy(void *data) {
    dcs_llm_options *copy = malloc(sizeof(*copy));
    if (copy) *copy = *(const dcs_llm_options *)data;
    return copy;
}

static bool setting(duckdb_client_context context, const char *name, int32_t low, int32_t *out) {
    duckdb_value value = duckdb_client_context_get_config_option(context, name, NULL);
    int64_t n;
    if (!value) return false;
    n = duckdb_get_int64(value);
    duckdb_destroy_value(&value);
    if (n < low || n > INT32_MAX) return false;
    *out = (int32_t)n;
    return true;
}

static void choose_bind(duckdb_bind_info info) {
    dcs_llm_options *options = calloc(1, sizeof(*options));
    duckdb_client_context context = NULL;
    const char *error = NULL;
    if (!options) {
        duckdb_scalar_function_bind_set_error(info, "out of memory for dcs_choose settings");
        return;
    }
    duckdb_scalar_function_get_client_context(info, &context);
    if (!context) {
        error = "dcs_choose could not read its settings";
    } else if (!setting(context, "dcs_context_tokens", 256, &options->context_tokens)) {
        error = "dcs_context_tokens must be at least 256";
    } else if (!setting(context, "dcs_threads", 0, &options->threads)) {
        error = "dcs_threads must be 0 or greater";
    } else if (!setting(context, "dcs_gpu_layers", 0, &options->gpu_layers)) {
        error = "dcs_gpu_layers must be 0 or greater";
    }
    if (context) duckdb_destroy_client_context(&context);
    if (error) {
        free(options);
        duckdb_scalar_function_bind_set_error(info, error);
        return;
    }
    duckdb_scalar_function_set_bind_data(info, options, free);
    duckdb_scalar_function_set_bind_data_copy(info, options_copy);
}

static void choose(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    const dcs_llm_options *options = duckdb_scalar_function_get_bind_data(info);
    duckdb_vector model_vector = duckdb_data_chunk_get_vector(input, 0);
    duckdb_vector prompt_vector = duckdb_data_chunk_get_vector(input, 1);
    duckdb_vector choices_vector = duckdb_data_chunk_get_vector(input, 2);
    duckdb_vector child = duckdb_list_vector_get_child(choices_vector);
    duckdb_string_t *models = duckdb_vector_get_data(model_vector);
    duckdb_string_t *prompts = duckdb_vector_get_data(prompt_vector);
    duckdb_list_entry *lists = duckdb_vector_get_data(choices_vector);
    duckdb_string_t *elements = duckdb_vector_get_data(child);
    uint64_t *model_valid = duckdb_vector_get_validity(model_vector);
    uint64_t *prompt_valid = duckdb_vector_get_validity(prompt_vector);
    uint64_t *choices_valid = duckdb_vector_get_validity(choices_vector);
    uint64_t *child_valid = duckdb_vector_get_validity(child);
    idx_t rows = duckdb_data_chunk_get_size(input);
    const char *choices[DCS_MAX_CHOICES];
    size_t lengths[DCS_MAX_CHOICES];
    char error[DCS_LLM_ERROR_SIZE] = "";
    char path[DCS_MAX_PATH + 1];

    if (!options) {
        duckdb_scalar_function_set_error(info, "dcs_choose has no bound settings");
        return;
    }
    for (idx_t row = 0; row < rows; row++) {
        duckdb_list_entry list;
        size_t path_length;
        const char *path_data;
        dcs_llm *llm;
        int chosen;
        /* A NULL argument gives a NULL decision; its row data is undefined. */
        if ((model_valid && !duckdb_validity_row_is_valid(model_valid, row)) ||
            (prompt_valid && !duckdb_validity_row_is_valid(prompt_valid, row)) ||
            (choices_valid && !duckdb_validity_row_is_valid(choices_valid, row))) {
            duckdb_vector_ensure_validity_writable(output);
            duckdb_validity_set_row_invalid(duckdb_vector_get_validity(output), row);
            continue;
        }
        list = lists[row];
        path_length = duckdb_string_t_length(models[row]);
        path_data = duckdb_string_t_data(&models[row]);
        if (!path_length || path_length > DCS_MAX_PATH || memchr(path_data, 0, path_length)) {
            duckdb_scalar_function_set_error(info, "invalid GGUF model path");
            return;
        }
        memcpy(path, path_data, path_length);
        path[path_length] = 0;
        if (!list.length || list.length > DCS_MAX_CHOICES) {
            duckdb_scalar_function_set_error(info, "choices must hold between 1 and 256 strings");
            return;
        }
        for (idx_t i = 0; i < list.length; i++) {
            if (child_valid && !duckdb_validity_row_is_valid(child_valid, list.offset + i)) {
                duckdb_scalar_function_set_error(info, "choices must not contain NULL");
                return;
            }
            choices[i] = duckdb_string_t_data(&elements[list.offset + i]);
            lengths[i] = duckdb_string_t_length(elements[list.offset + i]);
        }
        llm = model_get(path, options, error);
        if (!llm) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        chosen = dcs_llm_choose(llm, duckdb_string_t_data(&prompts[row]), duckdb_string_t_length(prompts[row]),
                                choices, lengths, (size_t)list.length, NULL, error);
        if (chosen < 0) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        duckdb_vector_assign_string_element_len(output, row, choices[chosen], lengths[chosen]);
    }
}

static bool register_setting(duckdb_connection connection, duckdb_logical_type type, const char *name,
                             int32_t initial, const char *description) {
    duckdb_config_option option = duckdb_create_config_option();
    duckdb_value value = duckdb_create_int32(initial);
    duckdb_state status = DuckDBError;
    if (option && value) {
        duckdb_config_option_set_name(option, name);
        duckdb_config_option_set_type(option, type);
        duckdb_config_option_set_default_value(option, value);
        duckdb_config_option_set_description(option, description);
        status = duckdb_register_config_option(connection, option);
    }
    if (value) duckdb_destroy_value(&value);
    if (option) duckdb_destroy_config_option(&option);
    return status == DuckDBSuccess;
}

duckdb_state dcs_register_choose(duckdb_connection connection) {
    duckdb_scalar_function function = duckdb_create_scalar_function();
    duckdb_logical_type text = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type list = text ? duckdb_create_list_type(text) : NULL;
    duckdb_logical_type integer = duckdb_create_logical_type(DUCKDB_TYPE_INTEGER);
    duckdb_state status = DuckDBError;
    if (function && list && integer &&
        register_setting(connection, integer, "dcs_context_tokens", 4096,
                         "Context window, in tokens, of models opened by dcs_ functions; rounded up to a multiple of 256") &&
        register_setting(connection, integer, "dcs_threads", 0,
                         "CPU threads per model; 0 uses half of the hardware threads") &&
        register_setting(connection, integer, "dcs_gpu_layers", 0,
                         "Model layers offloaded to a GPU backend; 0 runs on CPU")) {
        duckdb_scalar_function_set_name(function, "dcs_choose");
        duckdb_scalar_function_add_parameter(function, text);
        duckdb_scalar_function_add_parameter(function, text);
        duckdb_scalar_function_add_parameter(function, list);
        duckdb_scalar_function_set_return_type(function, text);
        duckdb_scalar_function_set_bind(function, choose_bind);
        duckdb_scalar_function_set_function(function, choose);
        status = duckdb_register_scalar_function(connection, function);
    }
    if (integer) duckdb_destroy_logical_type(&integer);
    if (list) duckdb_destroy_logical_type(&list);
    if (text) duckdb_destroy_logical_type(&text);
    if (function) duckdb_destroy_scalar_function(&function);
    return status;
}
