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
