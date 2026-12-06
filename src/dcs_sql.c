/* SQL macros of the extension: runs the files of sql/load.list at LOAD, and
 * exports each macro as a TEMP macro statement through
 * dcs_macro_definitions(). The macros are SQL; this file only embeds, executes
 * and exports them. */
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "duckdb_extension.h"
#include "dcs_sql.h"

DUCKDB_EXTENSION_EXTERN

#define SQL_LINES (sizeof(dcs_sql) / sizeof(dcs_sql[0]))

/* Every macro statement starts a line with MACRO_PREFIX and ends at the first
 * following line that ends in a semicolon. */
#define MACRO_PREFIX "CREATE OR REPLACE MACRO dcs.main."
#define TEMP_PREFIX "CREATE OR REPLACE TEMP MACRO "
#define CATALOG_CALL "dcs.dcs_"

typedef struct {
    size_t line;
    uint32_t order;
} definitions_scan;

static size_t trimmed_length(const char *line) {
    size_t n = strlen(line);
    while (n && (line[n - 1] == '\n' || line[n - 1] == ' ')) n--;
    return n;
}

static void definitions_bind(duckdb_bind_info info) {
    const char *names[] = {"install_order", "name", "sql"};
    duckdb_type types[] = {DUCKDB_TYPE_UINTEGER, DUCKDB_TYPE_VARCHAR, DUCKDB_TYPE_VARCHAR};
    for (size_t i = 0; i < 3; i++) {
        duckdb_logical_type type = duckdb_create_logical_type(types[i]);
        duckdb_bind_add_result_column(info, names[i], type);
        duckdb_destroy_logical_type(&type);
    }
}

static void definitions_init(duckdb_init_info info) {
    definitions_scan *scan = duckdb_malloc(sizeof(*scan));
    if (!scan) {
        duckdb_init_set_error(info, "out of memory scanning macro definitions");
        return;
    }
    scan->line = 0;
    scan->order = 0;
    duckdb_init_set_init_data(info, scan, duckdb_free);
}

/* One row per macro: the statement that creates it as a TEMP macro, with calls
 * to other macros unqualified so they resolve in the temp schema. */
static void definitions_function(duckdb_function_info info, duckdb_data_chunk output) {
    definitions_scan *scan = duckdb_function_get_init_data(info);
    uint32_t *orders = duckdb_vector_get_data(duckdb_data_chunk_get_vector(output, 0));
    duckdb_vector names = duckdb_data_chunk_get_vector(output, 1);
    duckdb_vector statements = duckdb_data_chunk_get_vector(output, 2);
    idx_t capacity = duckdb_vector_size();
    idx_t count = 0;
    while (count < capacity && scan->line < SQL_LINES) {
        const char *first = dcs_sql[scan->line];
        if (strncmp(first, MACRO_PREFIX, sizeof(MACRO_PREFIX) - 1)) {
            scan->line++;
            continue;
        }
        size_t last = scan->line;
        size_t length = sizeof(TEMP_PREFIX);
        for (;; last++) {
            if (last == SQL_LINES) {
                duckdb_function_set_error(info, "unterminated macro statement");
                return;
            }
            size_t n = trimmed_length(dcs_sql[last]);
            length += strlen(dcs_sql[last]);
            if (n && dcs_sql[last][n - 1] == ';') break;
        }
        char *sql = malloc(length);
        if (!sql) {
            duckdb_function_set_error(info, "out of memory exporting a macro definition");
            return;
        }
        char *end = sql + sizeof(TEMP_PREFIX) - 1;
        memcpy(sql, TEMP_PREFIX, sizeof(TEMP_PREFIX) - 1);
        const char *name = first + sizeof(MACRO_PREFIX) - 1;
        for (size_t i = scan->line; i <= last; i++) {
            const char *p = i == scan->line ? name : dcs_sql[i];
            while (*p) {
                if (!strncmp(p, CATALOG_CALL, sizeof(CATALOG_CALL) - 1)) p += sizeof("dcs.") - 1;
                *end++ = *p++;
            }
        }
        while (end > sql && (end[-1] == '\n' || end[-1] == ' ' || end[-1] == ';')) end--;
        orders[count] = ++scan->order;
        duckdb_vector_assign_string_element_len(names, count, name, strcspn(name, "("));
        duckdb_vector_assign_string_element_len(statements, count, sql, (idx_t)(end - sql));
        free(sql);
        scan->line = last + 1;
        count++;
    }
    duckdb_data_chunk_set_size(output, count);
}

static bool register_definitions(duckdb_connection connection) {
    duckdb_table_function function = duckdb_create_table_function();
    if (!function) return false;
    duckdb_table_function_set_name(function, "dcs_macro_definitions");
    duckdb_table_function_set_bind(function, definitions_bind);
    duckdb_table_function_set_init(function, definitions_init);
    duckdb_table_function_set_function(function, definitions_function);
    duckdb_state state = duckdb_register_table_function(connection, function);
    duckdb_destroy_table_function(&function);
    return state == DuckDBSuccess;
}

/* The macros live in an attached in-memory catalog, which a read-only
 * instance cannot create. */
static bool instance_is_read_only(duckdb_connection connection) {
    duckdb_result result;
    bool read_only = false;
    if (duckdb_query(connection, "SELECT current_setting('access_mode') = 'read_only'", &result) ==
        DuckDBSuccess) {
        read_only = duckdb_value_boolean(&result, 0, 0);
    }
    duckdb_destroy_result(&result);
    return read_only;
}

bool dcs_register_sql(duckdb_connection connection, duckdb_extension_info info,
                      struct duckdb_extension_access *access) {
    if (!register_definitions(connection)) {
        access->set_error(info, "failed to register dcs_macro_definitions()");
        return false;
    }
    if (instance_is_read_only(connection)) return true;
    size_t length = 1;
    for (size_t i = 0; i < SQL_LINES; i++) length += strlen(dcs_sql[i]);
    char *sql = malloc(length);
    if (!sql) {
        access->set_error(info, "out of memory registering SQL macros");
        return false;
    }
    char *end = sql;
    for (size_t i = 0; i < SQL_LINES; i++) {
        size_t n = strlen(dcs_sql[i]);
        memcpy(end, dcs_sql[i], n);
        end += n;
    }
    *end = '\0';
    duckdb_result result;
    bool ok = duckdb_query(connection, sql, &result) == DuckDBSuccess;
    free(sql);
    if (!ok) {
        const char *detail = duckdb_result_error(&result);
        access->set_error(info, detail ? detail : "failed to register SQL macros");
    }
    duckdb_destroy_result(&result);
    return ok;
}
