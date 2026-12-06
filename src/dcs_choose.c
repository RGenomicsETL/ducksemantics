/* dcs_choose(model, prompt, choices): a typed decision by a local model.
 * SPDX-License-Identifier: MIT
 *
 * The reply is constrained to exactly one element of `choices`, so the result
 * is always a value the caller listed. dcs_choose_stats returns the same
 * decision with its token counts, timings and rates, and
 * dcs_choose_probabilities returns the probability of every choice.
 * dcs_decide(model, state, question, options) asks a decision model, a GGUF
 * with a trained decision head, for the probability of every option in one
 * pass. Runtime settings are read once per query: dcs_context_tokens,
 * dcs_threads, dcs_gpu_layers.
 */
#include "dcs_llm.h"
#include "duckdb_extension.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

DUCKDB_EXTENSION_EXTERN

enum stats_field {
    STATS_CHOICE, STATS_PROMPT_TOKENS, STATS_REUSED_TOKENS, STATS_PREFILL_TOKENS, STATS_GENERATED_TOKENS,
    STATS_DECODE_TOKENS, STATS_THREADS, STATS_LOGITS_DIGEST, STATS_MODEL_LOAD_SECONDS, STATS_PREFILL_SECONDS, STATS_DECODE_SECONDS,
    STATS_TOTAL_SECONDS, STATS_PREFILL_TPS, STATS_DECODE_TPS, STATS_FIELD_COUNT
};
static const char *stats_names[STATS_FIELD_COUNT] = {
    "choice", "prompt_tokens", "reused_tokens", "prefill_tokens", "generated_tokens",
    "decode_tokens", "threads", "logits_digest", "model_load_seconds", "prefill_seconds", "decode_seconds",
    "total_seconds", "prefill_tokens_per_second", "decode_tokens_per_second"};

static char stats_tag;
static char probability_tag;

static double monotonic_seconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static bool row_valid(duckdb_vector vector, idx_t row) {
    uint64_t *validity = duckdb_vector_get_validity(vector);
    return !validity || duckdb_validity_row_is_valid(validity, row);
}

static void set_null(duckdb_vector vector, idx_t row) {
    duckdb_vector_ensure_validity_writable(vector);
    duckdb_validity_set_row_invalid(duckdb_vector_get_validity(vector), row);
}

static void set_count(duckdb_vector vector, idx_t row, uint64_t value) {
    ((uint64_t *)duckdb_vector_get_data(vector))[row] = value;
}

static void set_seconds(duckdb_vector vector, idx_t row, double value) {
    ((double *)duckdb_vector_get_data(vector))[row] = value;
}

/* Work divided by time; NULL when there was no work or no measurable time. */
static void set_rate(duckdb_vector vector, idx_t row, uint64_t work, double seconds) {
    if (work && seconds > 0) set_seconds(vector, row, (double)work / seconds);
    else set_null(vector, row);
}

#define DCS_MAX_CHOICES 256
#define DCS_MAX_PATH 4096

/* DuckDB flattens the arguments of a scalar function but not the vectors
 * nested in them: the child of a list or map can be a constant or dictionary
 * vector, whose data and validity are not indexed by entry. row_entries holds
 * a flat copy of the entries of one row. */
typedef struct {
    duckdb_vector flat;
    duckdb_selection_vector selection;
} row_entries;

static bool entries_open(row_entries *entries, duckdb_vector child) {
    duckdb_logical_type type = duckdb_vector_get_column_type(child);
    entries->flat = type ? duckdb_create_vector(type, DCS_MAX_CHOICES) : NULL;
    entries->selection = duckdb_create_selection_vector(DCS_MAX_CHOICES);
    if (type) duckdb_destroy_logical_type(&type);
    return entries->flat && entries->selection;
}

static void entries_close(row_entries *entries) {
    if (entries->selection) duckdb_destroy_selection_vector(entries->selection);
    if (entries->flat) duckdb_destroy_vector(&entries->flat);
}

/* Copies the entries of `list`, at most DCS_MAX_CHOICES of them, to the start
 * of entries->flat. */
static void entries_load(row_entries *entries, duckdb_vector child, duckdb_list_entry list) {
    sel_t *selection = duckdb_selection_vector_get_data_ptr(entries->selection);
    for (idx_t i = 0; i < list.length; i++) selection[i] = (sel_t)(list.offset + i);
    duckdb_vector_copy_sel(child, entries->flat, entries->selection, list.length, 0, 0);
}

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

static void choose_rows(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output,
                        row_entries *entries) {
    const dcs_llm_options *options = duckdb_scalar_function_get_bind_data(info);
    void *tag = duckdb_scalar_function_get_extra_info(info);
    bool profiled = tag == &stats_tag;
    bool scored = tag == &probability_tag;
    duckdb_vector fields[STATS_FIELD_COUNT];
    double probabilities[DCS_MAX_CHOICES];
    idx_t scored_entries = 0;
    duckdb_vector model_vector = duckdb_data_chunk_get_vector(input, 0);
    duckdb_vector prompt_vector = duckdb_data_chunk_get_vector(input, 1);
    duckdb_vector choices_vector = duckdb_data_chunk_get_vector(input, 2);
    duckdb_vector child = duckdb_list_vector_get_child(choices_vector);
    duckdb_string_t *models = duckdb_vector_get_data(model_vector);
    duckdb_string_t *prompts = duckdb_vector_get_data(prompt_vector);
    duckdb_list_entry *lists = duckdb_vector_get_data(choices_vector);
    duckdb_string_t *elements;
    uint64_t *model_valid = duckdb_vector_get_validity(model_vector);
    uint64_t *prompt_valid = duckdb_vector_get_validity(prompt_vector);
    uint64_t *choices_valid = duckdb_vector_get_validity(choices_vector);
    uint64_t *child_valid;
    idx_t rows = duckdb_data_chunk_get_size(input);
    const char *choices[DCS_MAX_CHOICES];
    size_t lengths[DCS_MAX_CHOICES];
    char error[DCS_LLM_ERROR_SIZE] = "";
    char path[DCS_MAX_PATH + 1];

    if (!options) {
        duckdb_scalar_function_set_error(info, "dcs_choose has no bound settings");
        return;
    }
    if (profiled) {
        for (unsigned f = 0; f < STATS_FIELD_COUNT; f++) fields[f] = duckdb_struct_vector_get_child(output, f);
    }
    for (idx_t row = 0; row < rows; row++) {
        duckdb_list_entry list;
        size_t path_length;
        const char *path_data;
        dcs_llm *llm;
        dcs_llm_stats stats;
        double start, load_seconds;
        int chosen;
        /* A NULL argument gives a NULL decision; its row data is undefined. */
        if ((model_valid && !duckdb_validity_row_is_valid(model_valid, row)) ||
            (prompt_valid && !duckdb_validity_row_is_valid(prompt_valid, row)) ||
            (choices_valid && !duckdb_validity_row_is_valid(choices_valid, row))) {
            set_null(output, row);
            if (profiled) {
                for (unsigned f = 0; f < STATS_FIELD_COUNT; f++) set_null(fields[f], row);
            }
            if (scored) {
                ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] = (duckdb_list_entry) {scored_entries, 0};
            }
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
        entries_load(entries, child, list);
        elements = duckdb_vector_get_data(entries->flat);
        child_valid = duckdb_vector_get_validity(entries->flat);
        for (idx_t i = 0; i < list.length; i++) {
            if (child_valid && !duckdb_validity_row_is_valid(child_valid, i)) {
                duckdb_scalar_function_set_error(info, "choices must not contain NULL");
                return;
            }
            choices[i] = duckdb_string_t_data(&elements[i]);
            lengths[i] = duckdb_string_t_length(elements[i]);
        }
        start = monotonic_seconds();
        llm = model_get(path, options, error);
        load_seconds = monotonic_seconds() - start;
        if (!llm) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        if (scored) {
            /* One map entry per choice, in the order the caller listed them. */
            duckdb_vector entry, keys;
            double *values;
            if (dcs_llm_choice_probabilities(llm, duckdb_string_t_data(&prompts[row]),
                                             duckdb_string_t_length(prompts[row]), choices, lengths,
                                             (size_t)list.length, probabilities, NULL, error) != 0) {
                duckdb_scalar_function_set_error(info, error);
                return;
            }
            if (duckdb_list_vector_reserve(output, scored_entries + list.length) != DuckDBSuccess) {
                duckdb_scalar_function_set_error(info, "out of memory for choice probabilities");
                return;
            }
            entry = duckdb_list_vector_get_child(output);
            keys = duckdb_struct_vector_get_child(entry, 0);
            values = duckdb_vector_get_data(duckdb_struct_vector_get_child(entry, 1));
            for (idx_t i = 0; i < list.length; i++) {
                duckdb_vector_assign_string_element_len(keys, scored_entries + i, choices[i], lengths[i]);
                values[scored_entries + i] = probabilities[i];
            }
            ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] =
                (duckdb_list_entry) {scored_entries, list.length};
            scored_entries += list.length;
            duckdb_list_vector_set_size(output, scored_entries);
            continue;
        }
        chosen = dcs_llm_choose(llm, duckdb_string_t_data(&prompts[row]), duckdb_string_t_length(prompts[row]),
                                choices, lengths, (size_t)list.length, &stats, error);
        if (chosen < 0) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        if (!profiled) {
            duckdb_vector_assign_string_element_len(output, row, choices[chosen], lengths[chosen]);
            continue;
        }
        duckdb_vector_assign_string_element_len(fields[STATS_CHOICE], row, choices[chosen], lengths[chosen]);
        set_count(fields[STATS_PROMPT_TOKENS], row, stats.prompt_tokens);
        set_count(fields[STATS_REUSED_TOKENS], row, stats.reused_tokens);
        set_count(fields[STATS_PREFILL_TOKENS], row, stats.prompt_tokens - stats.reused_tokens);
        set_count(fields[STATS_GENERATED_TOKENS], row, stats.generated_tokens);
        set_count(fields[STATS_DECODE_TOKENS], row, stats.decode_tokens);
        set_count(fields[STATS_THREADS], row, stats.threads);
        set_count(fields[STATS_LOGITS_DIGEST], row, stats.logits_digest);
        set_seconds(fields[STATS_MODEL_LOAD_SECONDS], row, load_seconds);
        set_seconds(fields[STATS_PREFILL_SECONDS], row, stats.prefill_seconds);
        set_seconds(fields[STATS_DECODE_SECONDS], row, stats.decode_seconds);
        set_seconds(fields[STATS_TOTAL_SECONDS], row, monotonic_seconds() - start);
        set_rate(fields[STATS_PREFILL_TPS], row, stats.prompt_tokens - stats.reused_tokens, stats.prefill_seconds);
        set_rate(fields[STATS_DECODE_TPS], row, stats.decode_tokens, stats.decode_seconds);
    }
}

static void choose(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    row_entries entries;
    if (entries_open(&entries, duckdb_list_vector_get_child(duckdb_data_chunk_get_vector(input, 2)))) {
        choose_rows(info, input, output, &entries);
    } else {
        duckdb_scalar_function_set_error(info, "out of memory for choices");
    }
    entries_close(&entries);
}

static char described_tag;

/* dcs_decide(model, state, question, options): one pass of a decision model.
 * `options` is a list of keys, or a map from key to description. */
static void decide_rows(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output,
                        row_entries *entries) {
    const dcs_llm_options *options = duckdb_scalar_function_get_bind_data(info);
    bool described = duckdb_scalar_function_get_extra_info(info) == &described_tag;
    duckdb_vector vectors[4];
    duckdb_string_t *texts[3];
    uint64_t *valid[4];
    duckdb_vector child, key_vector;
    duckdb_list_entry *lists;
    duckdb_string_t *keys, *descriptions = NULL;
    uint64_t *key_valid, *description_valid = NULL;
    idx_t rows = duckdb_data_chunk_get_size(input);
    idx_t written = 0;
    const char *key_data[DCS_MAX_CHOICES], *description_data[DCS_MAX_CHOICES];
    size_t key_length[DCS_MAX_CHOICES], description_length[DCS_MAX_CHOICES];
    double probabilities[DCS_MAX_CHOICES];
    char error[DCS_LLM_ERROR_SIZE] = "";
    char path[DCS_MAX_PATH + 1];

    if (!options) {
        duckdb_scalar_function_set_error(info, "dcs_decide has no bound settings");
        return;
    }
    for (unsigned v = 0; v < 4; v++) {
        vectors[v] = duckdb_data_chunk_get_vector(input, v);
        valid[v] = duckdb_vector_get_validity(vectors[v]);
        if (v < 3) texts[v] = duckdb_vector_get_data(vectors[v]);
    }
    lists = duckdb_vector_get_data(vectors[3]);
    child = duckdb_list_vector_get_child(vectors[3]);
    for (idx_t row = 0; row < rows; row++) {
        duckdb_list_entry list;
        duckdb_vector entry, out_keys;
        double *out_values;
        size_t path_length;
        const char *path_data;
        dcs_llm *llm;
        bool null = false;
        /* A NULL argument gives a NULL decision; its row data is undefined. */
        for (unsigned v = 0; v < 4; v++) null = null || (valid[v] && !duckdb_validity_row_is_valid(valid[v], row));
        if (null) {
            set_null(output, row);
            ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] = (duckdb_list_entry) {written, 0};
            continue;
        }
        list = lists[row];
        path_length = duckdb_string_t_length(texts[0][row]);
        path_data = duckdb_string_t_data(&texts[0][row]);
        if (!path_length || path_length > DCS_MAX_PATH || memchr(path_data, 0, path_length)) {
            duckdb_scalar_function_set_error(info, "invalid GGUF model path");
            return;
        }
        memcpy(path, path_data, path_length);
        path[path_length] = 0;
        if (!list.length || list.length > DCS_MAX_CHOICES) {
            duckdb_scalar_function_set_error(info, "options must hold between 1 and 256 entries");
            return;
        }
        entries_load(entries, child, list);
        key_vector = described ? duckdb_struct_vector_get_child(entries->flat, 0) : entries->flat;
        keys = duckdb_vector_get_data(key_vector);
        key_valid = duckdb_vector_get_validity(key_vector);
        if (described) {
            duckdb_vector description_vector = duckdb_struct_vector_get_child(entries->flat, 1);
            descriptions = duckdb_vector_get_data(description_vector);
            description_valid = duckdb_vector_get_validity(description_vector);
        }
        for (idx_t i = 0; i < list.length; i++) {
            if (key_valid && !duckdb_validity_row_is_valid(key_valid, i)) {
                duckdb_scalar_function_set_error(info, "options must not contain NULL");
                return;
            }
            key_data[i] = duckdb_string_t_data(&keys[i]);
            key_length[i] = duckdb_string_t_length(keys[i]);
            /* An option without a description is named by its key alone. */
            description_data[i] = NULL;
            description_length[i] = 0;
            if (described && (!description_valid || duckdb_validity_row_is_valid(description_valid, i))) {
                description_data[i] = duckdb_string_t_data(&descriptions[i]);
                description_length[i] = duckdb_string_t_length(descriptions[i]);
            }
        }
        llm = model_get(path, options, error);
        if (!llm || dcs_llm_decide(llm, duckdb_string_t_data(&texts[1][row]), duckdb_string_t_length(texts[1][row]),
                                   duckdb_string_t_data(&texts[2][row]), duckdb_string_t_length(texts[2][row]),
                                   key_data, key_length, description_data, description_length,
                                   (size_t)list.length, probabilities, NULL, error) != 0) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        if (duckdb_list_vector_reserve(output, written + list.length) != DuckDBSuccess) {
            duckdb_scalar_function_set_error(info, "out of memory for option probabilities");
            return;
        }
        /* One map entry per option, in the order the caller listed them. */
        entry = duckdb_list_vector_get_child(output);
        out_keys = duckdb_struct_vector_get_child(entry, 0);
        out_values = duckdb_vector_get_data(duckdb_struct_vector_get_child(entry, 1));
        for (idx_t i = 0; i < list.length; i++) {
            duckdb_vector_assign_string_element_len(out_keys, written + i, key_data[i], key_length[i]);
            out_values[written + i] = probabilities[i];
        }
        ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] = (duckdb_list_entry) {written, list.length};
        written += list.length;
        duckdb_list_vector_set_size(output, written);
    }
}

static void decide(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    row_entries entries;
    if (entries_open(&entries, duckdb_list_vector_get_child(duckdb_data_chunk_get_vector(input, 3)))) {
        decide_rows(info, input, output, &entries);
    } else {
        duckdb_scalar_function_set_error(info, "out of memory for options");
    }
    entries_close(&entries);
}

/* Joint questions use STRUCT(id, type, question, options). The two maps in
 * the result retain caller order; inference canonicalizes the prompt. */
static void decide_joint_rows(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output,
                              row_entries *questions, row_entries *options) {
    const dcs_llm_options *settings = duckdb_scalar_function_get_bind_data(info);
    duckdb_vector model_vector = duckdb_data_chunk_get_vector(input, 0);
    duckdb_vector state_vector = duckdb_data_chunk_get_vector(input, 1);
    duckdb_vector question_vector = duckdb_data_chunk_get_vector(input, 2);
    duckdb_string_t *models = duckdb_vector_get_data(model_vector);
    duckdb_string_t *states = duckdb_vector_get_data(state_vector);
    duckdb_list_entry *lists = duckdb_vector_get_data(question_vector);
    duckdb_vector child = duckdb_list_vector_get_child(question_vector);
    idx_t written_questions = 0, written_options = 0;
    if (!settings) {
        duckdb_scalar_function_set_error(info, "dcs_decide has no bound settings");
        return;
    }
    for (idx_t row = 0; row < duckdb_data_chunk_get_size(input); row++) {
        char error[DCS_LLM_ERROR_SIZE] = "", path[DCS_MAX_PATH + 1];
        dcs_llm_question schema[DCS_MAX_CHOICES];
        const char *keys[DCS_MAX_CHOICES], *descriptions[DCS_MAX_CHOICES];
        size_t key_len[DCS_MAX_CHOICES], description_len[DCS_MAX_CHOICES];
        double probabilities[DCS_MAX_CHOICES];
        idx_t n_options = 0;
        if (!row_valid(model_vector, row) || !row_valid(state_vector, row) || !row_valid(question_vector, row)) {
            set_null(output, row);
            ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] = (duckdb_list_entry){written_questions, 0};
            continue;
        }
        const char *path_data = duckdb_string_t_data(&models[row]);
        size_t path_len = duckdb_string_t_length(models[row]);
        if (!path_len || path_len > DCS_MAX_PATH || memchr(path_data, 0, path_len)) {
            duckdb_scalar_function_set_error(info, "invalid GGUF model path");
            return;
        }
        memcpy(path, path_data, path_len);
        path[path_len] = 0;
        if (!lists[row].length || lists[row].length > DCS_MAX_CHOICES) {
            duckdb_scalar_function_set_error(info, "dcs_decide requires between 1 and 256 questions");
            return;
        }
        entries_load(questions, child, lists[row]);
        duckdb_vector fields[4];
        for (idx_t f = 0; f < 4; f++) fields[f] = duckdb_struct_vector_get_child(questions->flat, f);
        duckdb_string_t *ids = duckdb_vector_get_data(fields[0]);
        duckdb_string_t *types = duckdb_vector_get_data(fields[1]);
        duckdb_string_t *texts = duckdb_vector_get_data(fields[2]);
        for (idx_t q = 0; q < lists[row].length; q++) {
            dcs_llm_question *question = &schema[q];
            if (!row_valid(questions->flat, q) || !row_valid(fields[0], q) ||
                !row_valid(fields[1], q) || !row_valid(fields[2], q)) {
                duckdb_scalar_function_set_error(info, "questions and their id, type, and question fields must not be NULL");
                return;
            }
            question->id = duckdb_string_t_data(&ids[q]);
            question->id_len = duckdb_string_t_length(ids[q]);
            question->question = duckdb_string_t_data(&texts[q]);
            question->question_len = duckdb_string_t_length(texts[q]);
            question->option_offset = n_options;
            const char *type = duckdb_string_t_data(&types[q]);
            idx_t length = duckdb_string_t_length(types[q]);
            if (length == 7 && memcmp(type, "boolean", 7) == 0) {
                question->kind = DCS_DECISION_BOOLEAN;
            } else if (length == 5 && memcmp(type, "score", 5) == 0) {
                question->kind = DCS_DECISION_SCORE;
            } else if (length == 6 && memcmp(type, "choice", 6) == 0) {
                question->kind = DCS_DECISION_CHOICE;
            } else {
                duckdb_scalar_function_set_error(info, "question type must be choice, boolean, or score");
                return;
            }
            if (question->kind == DCS_DECISION_BOOLEAN) {
                if (row_valid(fields[3], q)) {
                    duckdb_scalar_function_set_error(info, "boolean questions require NULL options");
                    return;
                }
                question->n_options = 2;
                if (n_options + 2 <= DCS_MAX_CHOICES) {
                    keys[n_options] = "false";
                    key_len[n_options] = 5;
                    keys[n_options + 1] = "true";
                    key_len[n_options + 1] = 4;
                    descriptions[n_options] = descriptions[n_options + 1] = NULL;
                    description_len[n_options] = description_len[n_options + 1] = 0;
                }
            } else {
                duckdb_list_entry list = row_valid(fields[3], q) ?
                    ((duckdb_list_entry *)duckdb_vector_get_data(fields[3]))[q] : (duckdb_list_entry){0, 0};
                question->n_options = list.length;
                if (!list.length || list.length > DCS_MAX_CHOICES) {
                    duckdb_scalar_function_set_error(info, "options must hold between 1 and 256 entries");
                    return;
                }
                duckdb_vector option_child = duckdb_list_vector_get_child(fields[3]);
                if (!options[q].flat && !entries_open(&options[q], option_child)) {
                    duckdb_scalar_function_set_error(info, "out of memory for joint options");
                    return;
                }
                entries_load(&options[q], option_child, list);
                duckdb_vector kv = duckdb_struct_vector_get_child(options[q].flat, 0);
                duckdb_vector dv = duckdb_struct_vector_get_child(options[q].flat, 1);
                duckdb_string_t *ks = duckdb_vector_get_data(kv);
                duckdb_string_t *ds = duckdb_vector_get_data(dv);
                for (idx_t i = 0; i < list.length && n_options + i < DCS_MAX_CHOICES; i++) {
                    if (!row_valid(options[q].flat, i) || !row_valid(kv, i)) {
                        duckdb_scalar_function_set_error(info, "options must not contain NULL");
                        return;
                    }
                    keys[n_options + i] = duckdb_string_t_data(&ks[i]);
                    key_len[n_options + i] = duckdb_string_t_length(ks[i]);
                    descriptions[n_options + i] = row_valid(dv, i) ? duckdb_string_t_data(&ds[i]) : NULL;
                    description_len[n_options + i] = descriptions[n_options + i] ? duckdb_string_t_length(ds[i]) : 0;
                }
            }
            n_options += question->n_options;
            if (n_options > DCS_MAX_CHOICES) {
                duckdb_scalar_function_set_error(info, "dcs_decide requires at most 256 total options");
                return;
            }
        }
        dcs_llm *llm = model_get(path, settings, error);
        if (!llm || dcs_llm_decide_joint(llm, duckdb_string_t_data(&states[row]), duckdb_string_t_length(states[row]),
                                        schema, lists[row].length, keys, key_len, descriptions, description_len,
                                        n_options, probabilities, NULL, error) != 0) {
            duckdb_scalar_function_set_error(info, error);
            return;
        }
        if (duckdb_list_vector_reserve(output, written_questions + lists[row].length) != DuckDBSuccess) {
            duckdb_scalar_function_set_error(info, "out of memory for joint decisions");
            return;
        }
        duckdb_vector pairs = duckdb_list_vector_get_child(output);
        duckdb_vector out_ids = duckdb_struct_vector_get_child(pairs, 0);
        duckdb_vector maps = duckdb_struct_vector_get_child(pairs, 1);
        if (duckdb_list_vector_reserve(maps, written_options + n_options) != DuckDBSuccess) {
            duckdb_scalar_function_set_error(info, "out of memory for joint probabilities");
            return;
        }
        duckdb_list_entry *map_entries = duckdb_vector_get_data(maps);
        for (idx_t q = 0; q < lists[row].length; q++) {
            duckdb_vector_assign_string_element_len(out_ids, written_questions + q, schema[q].id, schema[q].id_len);
            map_entries[written_questions + q] = (duckdb_list_entry){written_options + schema[q].option_offset,
                                                                    schema[q].n_options};
        }
        pairs = duckdb_list_vector_get_child(maps);
        duckdb_vector out_keys = duckdb_struct_vector_get_child(pairs, 0);
        double *out = duckdb_vector_get_data(duckdb_struct_vector_get_child(pairs, 1));
        for (idx_t i = 0; i < n_options; i++) {
            duckdb_vector_assign_string_element_len(out_keys, written_options + i, keys[i], key_len[i]);
            out[written_options + i] = probabilities[i];
        }
        ((duckdb_list_entry *)duckdb_vector_get_data(output))[row] =
            (duckdb_list_entry){written_questions, lists[row].length};
        written_questions += lists[row].length;
        written_options += n_options;
        duckdb_list_vector_set_size(output, written_questions);
        duckdb_list_vector_set_size(maps, written_options);
    }
}

static void decide_joint(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    row_entries questions = {0}, options[DCS_MAX_CHOICES] = {{0}};
    if (entries_open(&questions, duckdb_list_vector_get_child(duckdb_data_chunk_get_vector(input, 2)))) {
        decide_joint_rows(info, input, output, &questions, options);
    } else {
        duckdb_scalar_function_set_error(info, "out of memory for questions");
    }
    entries_close(&questions);
    for (idx_t q = 0; q < DCS_MAX_CHOICES; q++) entries_close(&options[q]);
}

static char joint_tag;

static duckdb_state add_decide(duckdb_scalar_function_set set, duckdb_logical_type text,
                               duckdb_logical_type options, duckdb_logical_type result, void *tag) {
    duckdb_scalar_function function = duckdb_create_scalar_function();
    duckdb_state status;
    if (!function) return DuckDBError;
    duckdb_scalar_function_set_name(function, "dcs_decide");
    for (unsigned i = 0; i < (tag == &joint_tag ? 2 : 3); i++) duckdb_scalar_function_add_parameter(function, text);
    duckdb_scalar_function_add_parameter(function, options);
    duckdb_scalar_function_set_return_type(function, result);
    duckdb_scalar_function_set_bind(function, choose_bind);
    duckdb_scalar_function_set_function(function, tag == &joint_tag ? decide_joint : decide);
    duckdb_scalar_function_set_extra_info(function, tag, NULL);
    status = duckdb_add_scalar_function_to_set(set, function);
    duckdb_destroy_scalar_function(&function);
    return status;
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

static duckdb_logical_type stats_type(duckdb_logical_type text) {
    duckdb_logical_type count = duckdb_create_logical_type(DUCKDB_TYPE_UBIGINT);
    duckdb_logical_type seconds = duckdb_create_logical_type(DUCKDB_TYPE_DOUBLE);
    duckdb_logical_type types[STATS_FIELD_COUNT];
    duckdb_logical_type result = NULL;
    if (count && seconds) {
        for (unsigned f = 0; f < STATS_FIELD_COUNT; f++) {
            types[f] = f == STATS_CHOICE ? text : f < STATS_MODEL_LOAD_SECONDS ? count : seconds;
        }
        result = duckdb_create_struct_type(types, stats_names, STATS_FIELD_COUNT);
    }
    if (seconds) duckdb_destroy_logical_type(&seconds);
    if (count) duckdb_destroy_logical_type(&count);
    return result;
}

static duckdb_state register_variant(duckdb_connection connection, const char *name, duckdb_logical_type text,
                                     duckdb_logical_type list, duckdb_logical_type result, void *tag) {
    duckdb_scalar_function function = duckdb_create_scalar_function();
    duckdb_state status;
    if (!function) return DuckDBError;
    duckdb_scalar_function_set_name(function, name);
    duckdb_scalar_function_add_parameter(function, text);
    duckdb_scalar_function_add_parameter(function, text);
    duckdb_scalar_function_add_parameter(function, list);
    duckdb_scalar_function_set_return_type(function, result);
    duckdb_scalar_function_set_bind(function, choose_bind);
    duckdb_scalar_function_set_function(function, choose);
    duckdb_scalar_function_set_extra_info(function, tag, NULL);
    /* Timings differ between calls, so DuckDB must not fold or reuse them. */
    if (tag == &stats_tag) duckdb_scalar_function_set_volatile(function);
    status = duckdb_register_scalar_function(connection, function);
    duckdb_destroy_scalar_function(&function);
    return status;
}

duckdb_state dcs_register_choose(duckdb_connection connection) {
    duckdb_logical_type text = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type list = text ? duckdb_create_list_type(text) : NULL;
    duckdb_logical_type integer = duckdb_create_logical_type(DUCKDB_TYPE_INTEGER);
    duckdb_logical_type stats = text ? stats_type(text) : NULL;
    duckdb_logical_type real = duckdb_create_logical_type(DUCKDB_TYPE_DOUBLE);
    duckdb_logical_type scores = text && real ? duckdb_create_map_type(text, real) : NULL;
    duckdb_logical_type described = text ? duckdb_create_map_type(text, text) : NULL;
    duckdb_logical_type question_types[] = {text, text, text, described};
    const char *question_fields[] = {"id", "type", "question", "options"};
    duckdb_logical_type question = text && described ? duckdb_create_struct_type(question_types, question_fields, 4) : NULL;
    duckdb_logical_type questions = question ? duckdb_create_list_type(question) : NULL;
    duckdb_logical_type joint_scores = text && scores ? duckdb_create_map_type(text, scores) : NULL;
    duckdb_scalar_function_set decide_set = duckdb_create_scalar_function_set("dcs_decide");
    duckdb_state status = DuckDBError;
    if (list && integer && stats && scores && described && questions && joint_scores && decide_set &&
        register_setting(connection, integer, "dcs_context_tokens", 4096,
                         "Context window, in tokens, of models opened by dcs_ functions; rounded up to a multiple of 256") &&
        register_setting(connection, integer, "dcs_threads", 0,
                         "CPU threads per model; 0 uses half of the hardware threads") &&
        register_setting(connection, integer, "dcs_gpu_layers", 0,
                         "Model layers offloaded to a GPU backend; 0 runs on CPU") &&
        register_variant(connection, "dcs_choose", text, list, text, NULL) == DuckDBSuccess &&
        register_variant(connection, "dcs_choose_stats", text, list, stats, &stats_tag) == DuckDBSuccess &&
        register_variant(connection, "dcs_choose_probabilities", text, list, scores, &probability_tag) ==
            DuckDBSuccess &&
        add_decide(decide_set, text, list, scores, NULL) == DuckDBSuccess &&
        add_decide(decide_set, text, described, scores, &described_tag) == DuckDBSuccess &&
        add_decide(decide_set, text, questions, joint_scores, &joint_tag) == DuckDBSuccess) {
        status = duckdb_register_scalar_function_set(connection, decide_set);
    }
    if (decide_set) duckdb_destroy_scalar_function_set(&decide_set);
    if (joint_scores) duckdb_destroy_logical_type(&joint_scores);
    if (questions) duckdb_destroy_logical_type(&questions);
    if (question) duckdb_destroy_logical_type(&question);
    if (described) duckdb_destroy_logical_type(&described);
    if (scores) duckdb_destroy_logical_type(&scores);
    if (real) duckdb_destroy_logical_type(&real);
    if (stats) duckdb_destroy_logical_type(&stats);
    if (integer) duckdb_destroy_logical_type(&integer);
    if (list) duckdb_destroy_logical_type(&list);
    if (text) duckdb_destroy_logical_type(&text);
    return status;
}
