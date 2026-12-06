#' Locate the bundled DuckDB extension
#'
#' The artifact uses DuckDB's stable C extension API, version 1.5.6. It is
#' built for the installation platform; no model weights are bundled.
#'
#' @return Absolute path to the installed extension.
#' @export
dcs_extension_path <- function() {
  system.file("duckdb", "duckclinsemantics.duckdb_extension",
              package = "Rduckclinsemantics", mustWork = TRUE)
}

#' Load native semantic kernels into DuckDB
#'
#' The connection must permit unsigned extensions. [dcs_connect()]
#' configures an isolated database handle and loads the bundled extension.
#'
#' @param conn A DuckDB DBI connection.
#' @param path Extension artifact path, defaulting to the installed artifact.
#' @return `conn`, invisibly.
#' @export
#' @examples
#' if (requireNamespace("duckdb", quietly = TRUE)) {
#'   conn <- dcs_connect()
#'   DBI::dbGetQuery(conn,
#'     "SELECT dcs_maxsim([[1.0, 0.0]], [[1.0, 0.0]]) AS score")
#'   DBI::dbDisconnect(conn, shutdown = TRUE)
#' }
dcs_load <- function(conn, path = dcs_extension_path()) {
  dcs_require_connection(conn)
  path <- normalizePath(dcs_require_text(path, "path"), mustWork = TRUE)
  DBI::dbExecute(conn, paste("LOAD", DBI::dbQuoteString(conn, path)))
  invisible(conn)
}

#' Install the SQL macros as connection-local TEMP macros
#'
#' Loading the extension creates its SQL macros in the in-memory `dcs` catalog,
#' where they are called as `dcs.<name>`. This function also creates them as
#' `TEMP` macros on `conn`, so they are called without a qualifier. A read-only
#' database has no `dcs` catalog; there the `TEMP` macros are the only way to
#' use them.
#'
#' `TEMP` macros belong to one connection and write nothing to a database
#' file. Call the function once for each connection; calling it again replaces
#' the same definitions.
#'
#' @param conn A DuckDB DBI connection with the extension loaded.
#' @return The names of the installed macros, invisibly.
#' @export
#' @examples
#' if (requireNamespace("duckdb", quietly = TRUE)) {
#'   conn <- dcs_connect()
#'   dcs_install_macros(conn)
#'   DBI::dbGetQuery(conn, "SELECT dcs_normalize('Tonic--Clonic') AS text")
#'   DBI::dbDisconnect(conn, shutdown = TRUE)
#' }
dcs_install_macros <- function(conn) {
  dcs_require_connection(conn)
  definitions <- DBI::dbGetQuery(
    conn,
    "SELECT name, sql FROM dcs_macro_definitions() ORDER BY install_order"
  )
  for (sql in definitions$sql) DBI::dbExecute(conn, sql)
  invisible(definitions$name)
}
