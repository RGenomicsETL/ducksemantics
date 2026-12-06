#!/usr/bin/env Rscript
# Render README.Rmd in one DuckDB CLI session, then build the static site from
# README.md. Every chunk must execute, and a failing query stops the render.
cli <- Sys.getenv("DUCKDB_CLI", unset = Sys.which("duckdb"))
if (!nzchar(cli)) stop("A DuckDB CLI is required (set DUCKDB_CLI)")
Sys.setenv(DUCKDB_CLI = normalizePath(cli, mustWork = TRUE))
if (!dir.exists(Sys.getenv("DCS_README_INPUTS"))) {
  stop("DCS_README_INPUTS must name the directory that holds the files listed under Tour")
}
headers <- grep("^```\\{(r|sql)", readLines("README.Rmd", warn = FALSE), value = TRUE)
disabled <- grepl("eval\\s*=\\s*FALSE|error\\s*=\\s*TRUE", headers)
if (any(disabled)) {
  stop("README chunks must execute: ", paste(headers[disabled], collapse = "; "))
}
rmarkdown::render("README.Rmd", output_file = "README.md", quiet = TRUE,
                  envir = new.env(parent = globalenv()))
lines <- readLines("README.md", warn = FALSE)
lines <- sub("[[:blank:]]+$", "", lines)
lines <- sub("^``` (sql|sh|r)$", "```\\1", lines)
failed <- grep("^#> .*Error", lines, value = TRUE)
if (length(failed) > 0L) {
  stop("README queries failed: ", paste(utils::head(failed, 3L), collapse = " | "))
}
writeLines(lines, "README.md")
source(file.path("docs", "build-site.R"))
