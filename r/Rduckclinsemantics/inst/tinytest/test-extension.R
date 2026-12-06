if (requireNamespace("duckdb", quietly = TRUE)) {
  local({
    conn <- Rduckclinsemantics::dcs_connect()
    on.exit(DBI::dbDisconnect(conn, shutdown = TRUE))
    fixture <- system.file("extdata", "valid.gguf", package = "Rduckclinsemantics",
                           mustWork = TRUE)
    quoted <- as.character(DBI::dbQuoteString(conn, fixture))
    header <- DBI::dbGetQuery(conn, paste0("SELECT * FROM dcs_gguf_header(", quoted, ")"))
    expect_equal(header$version, 3)
    expect_equal(header$tensor_count, 3)
    expect_equal(DBI::dbGetQuery(conn, paste0(
      "SELECT value FROM dcs_gguf_metadata(", quoted,
      ") WHERE key = 'general.architecture'"))$value, "fixture")
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT dcs_maxsim([[1.0, 0.0], [0.0, 1.0]], [[1.0, 0.0]]) AS score")$score, 1)
    expect_error(DBI::dbGetQuery(conn,
      "SELECT dcs_maxsim([[1.0]], [[1.0, 0.0]])"), "different widths")
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT typeof(dcs_embed(NULL, NULL, NULL, NULL, NULL)) AS type")$type,
      "FLOAT[]")
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT typeof(dcs_colbert_encode(NULL, NULL, NULL)) AS type")$type,
      "FLOAT[][]")
    expect_true(DBI::dbGetQuery(conn,
      "SELECT dcs_generate(NULL, 'Hello', 8) IS NULL AS missing")$missing)
    expect_true(DBI::dbGetQuery(conn,
      "SELECT dcs_generate_stats(NULL, 'Hello', 8) IS NULL AS missing")$missing)
    expect_true(DBI::dbGetQuery(conn,
      "SELECT dcs_generate_stats('unused', 'Hello', 8, NULL::INTEGER) IS NULL AS missing")$missing)
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT typeof((dcs_generate_stats(NULL, 'Hello', 8)).prefill_seconds) AS type")$type,
      "DOUBLE")
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT typeof((dcs_generate_stats(NULL, 'Hello', 8)).decode_tokens) AS type")$type,
      "UBIGINT")
    expect_error(DBI::dbGetQuery(conn,
      "SELECT dcs_generate_stats('unused', 'Hello', 8, 65)"),
      "prefill batch size out of bounds")
    tokenizer <- system.file("extdata", "tokenizer_gemma.gguf", package = "Rduckclinsemantics",
                             mustWork = TRUE)
    tokens <- DBI::dbGetQuery(conn, paste0(
      "SELECT dcs_detokenize(", DBI::dbQuoteString(conn, tokenizer),
      ", dcs_tokenize(", DBI::dbQuoteString(conn, tokenizer),
      ", 'abc', false)) AS text"))
    expect_equal(tokens$text, "abc")
    bad <- system.file("extdata", "bad_magic.gguf", package = "Rduckclinsemantics",
                       mustWork = TRUE)
    expect_error(DBI::dbGetQuery(conn, paste0("SELECT * FROM dcs_gguf_header(",
      DBI::dbQuoteString(conn, bad), ")")), "magic")
    expect_true(file.exists(Rduckclinsemantics::dcs_extension_path()))
  })
  local({
    conn <- Rduckclinsemantics::dcs_connect(extension = FALSE)
    on.exit(DBI::dbDisconnect(conn, shutdown = TRUE))
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT count(*) AS n FROM duckdb_functions() WHERE function_name = 'dcs_maxsim'")$n,
      0)
    Rduckclinsemantics::dcs_init(conn)
    expect_true(DBI::dbExistsTable(conn, "semantic_nodes"))
  })
  local({
    conn <- Rduckclinsemantics::dcs_connect()
    on.exit(DBI::dbDisconnect(conn, shutdown = TRUE))
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT dcs.dcs_normalize('Tonic--Clonic') AS text")$text, "tonic clonic")
    expect_error(DBI::dbGetQuery(conn, "SELECT dcs_normalize('a')"))
    installed <- Rduckclinsemantics::dcs_install_macros(conn)
    expect_true(all(c("dcs_normalize", "dcs_annotate", "dcs_as_of",
                      "dcs_semsql_resolve", "dcs_choice", "dcs_boolean", "dcs_score") %in% installed))
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT (dcs_boolean('seizures', 'Has seizures?')).type AS kind")$kind, "boolean")
    expect_true(DBI::dbGetQuery(conn, paste(
      "SELECT (dcs_score('frequency', 'How often?', ['Never', 'Daily'])).options =",
      "MAP {'0': 'Never', '1': 'Daily'} AS matches"))$matches)
    expect_true(DBI::dbGetQuery(conn, paste(
      "SELECT dcs_decide('missing.gguf', NULL,",
      "[dcs_boolean('seizures', 'Has seizures?')]) IS NULL AS missing"))$missing)
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT dcs_normalize('Tonic--Clonic') AS text")$text, "tonic clonic")
    expect_equal(DBI::dbGetQuery(conn, paste(
      "SELECT count(*) AS n FROM duckdb_functions()",
      "WHERE database_name = 'temp' AND function_name LIKE 'dcs_%'"))$n,
      length(installed))
    expect_identical(Rduckclinsemantics::dcs_install_macros(conn), installed)
  })
  local({
    # A read-only database has no dcs catalog; TEMP macros still install.
    path <- tempfile(fileext = ".duckdb")
    on.exit(unlink(path))
    conn <- Rduckclinsemantics::dcs_connect(dbdir = path, extension = FALSE)
    DBI::dbExecute(conn, "CREATE TABLE aliases AS SELECT 'N:1' AS node_id, 'b c' AS alias")
    DBI::dbDisconnect(conn, shutdown = TRUE)
    conn <- Rduckclinsemantics::dcs_connect(dbdir = path, read_only = TRUE)
    on.exit(DBI::dbDisconnect(conn, shutdown = TRUE), add = TRUE, after = FALSE)
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT count(*) AS n FROM duckdb_functions() WHERE database_name = 'dcs'")$n, 0)
    Rduckclinsemantics::dcs_install_macros(conn)
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT node_id FROM dcs_annotate('a B  c', 'aliases')")$node_id, "N:1")
    expect_equal(DBI::dbGetQuery(conn,
      "SELECT (dcs_boolean('seizures', 'Has seizures?')).type AS kind")$kind, "boolean")
  })
}
