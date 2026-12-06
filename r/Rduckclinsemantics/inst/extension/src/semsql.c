/* SemanticSQL semantic layer: runs sql/semsql.sql at LOAD. The macros are
 * SQL; this file only embeds and executes them. */
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include "duckdb_extension.h"
#include "semsql_sql.h"

DUCKDB_EXTENSION_EXTERN

#define SEMSQL_LINES (sizeof(dcs_semsql_sql) / sizeof(dcs_semsql_sql[0]))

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

bool dcs_register_semsql(duckdb_connection connection, duckdb_extension_info info,
                         struct duckdb_extension_access *access) {
    if (instance_is_read_only(connection)) return true;
    size_t length = 1;
    for (size_t i = 0; i < SEMSQL_LINES; i++) length += strlen(dcs_semsql_sql[i]);
    char *sql = malloc(length);
    if (!sql) {
        access->set_error(info, "out of memory registering SemanticSQL macros");
        return false;
    }
    char *end = sql;
    for (size_t i = 0; i < SEMSQL_LINES; i++) {
        size_t n = strlen(dcs_semsql_sql[i]);
        memcpy(end, dcs_semsql_sql[i], n);
        end += n;
    }
    *end = '\0';
    duckdb_result result;
    bool ok = duckdb_query(connection, sql, &result) == DuckDBSuccess;
    free(sql);
    if (!ok) {
        const char *detail = duckdb_result_error(&result);
        access->set_error(info, detail ? detail : "failed to register SemanticSQL macros");
    }
    duckdb_destroy_result(&result);
    return ok;
}
