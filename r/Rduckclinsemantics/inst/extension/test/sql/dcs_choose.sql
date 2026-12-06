SELECT CASE WHEN dcs_choose(NULL, 'x', ['a', 'b']) IS NULL
  AND dcs_choose('/no/model.gguf', NULL, ['a', 'b']) IS NULL
  AND dcs_choose('/no/model.gguf', 'x', NULL) IS NULL
  THEN true ELSE error('dcs_choose NULL propagation') END;
SELECT CASE WHEN typeof(dcs_choose(NULL, NULL, NULL)) = 'VARCHAR'
  THEN true ELSE error('dcs_choose return type') END;
SELECT CASE WHEN count(*) FILTER (WHERE dcs_choose(NULL, text, ['a']) IS NULL) = 3
  THEN true ELSE error('dcs_choose NULL lanes') END
FROM (VALUES ('a'), ('b'), (NULL)) t(text);
SELECT CASE WHEN list(name || '=' || value ORDER BY name) =
  ['dcs_context_tokens=4096', 'dcs_gpu_layers=0', 'dcs_threads=0']
  THEN true ELSE error('dcs settings and defaults') END
FROM duckdb_settings() WHERE name LIKE 'dcs_%';
SELECT CASE WHEN dcs_choose_stats(NULL, 'x', ['a', 'b']) IS NULL
  AND dcs_choose_stats('/no/model.gguf', NULL, ['a']) IS NULL
  AND (dcs_choose_stats(NULL, 'x', ['a'])).prefill_seconds IS NULL
  THEN true ELSE error('dcs_choose_stats NULL propagation') END;
SELECT CASE WHEN typeof(dcs_choose_stats(NULL, NULL, NULL)) =
  'STRUCT(choice VARCHAR, prompt_tokens UBIGINT, reused_tokens UBIGINT, prefill_tokens UBIGINT, '
  || 'generated_tokens UBIGINT, decode_tokens UBIGINT, threads UBIGINT, logits_digest UBIGINT, model_load_seconds DOUBLE, '
  || 'prefill_seconds DOUBLE, decode_seconds DOUBLE, total_seconds DOUBLE, '
  || 'prefill_tokens_per_second DOUBLE, decode_tokens_per_second DOUBLE)'
  THEN true ELSE error('dcs_choose_stats return type') END;
SELECT CASE WHEN bool_and(has_side_effects) FILTER (WHERE function_name = 'dcs_choose_stats')
  AND NOT bool_or(has_side_effects) FILTER (WHERE function_name = 'dcs_choose')
  THEN true ELSE error('only dcs_choose_stats is volatile') END
FROM duckdb_functions() WHERE function_name IN ('dcs_choose', 'dcs_choose_stats');
SELECT CASE WHEN dcs_choose_probabilities(NULL, 'x', ['a', 'b']) IS NULL
  AND dcs_choose_probabilities('/no/model.gguf', NULL, ['a']) IS NULL
  AND dcs_choose_probabilities('/no/model.gguf', 'x', NULL) IS NULL
  AND typeof(dcs_choose_probabilities(NULL, NULL, NULL)) = 'MAP(VARCHAR, DOUBLE)'
  THEN true ELSE error('dcs_choose_probabilities NULL propagation and type') END;
SELECT CASE WHEN count(*) FILTER (WHERE dcs_choose_probabilities(NULL, text, ['a']) IS NULL) = 3
  THEN true ELSE error('dcs_choose_probabilities NULL lanes') END
FROM (VALUES ('a'), ('b'), (NULL)) t(text);
SELECT CASE WHEN dcs_decide(NULL, 's', 'q', ['a', 'b']) IS NULL
  AND dcs_decide('/no/model.gguf', NULL, 'q', ['a']) IS NULL
  AND dcs_decide('/no/model.gguf', 's', NULL, ['a']) IS NULL
  AND dcs_decide('/no/model.gguf', 's', 'q', NULL::VARCHAR[]) IS NULL
  AND dcs_decide('/no/model.gguf', 's', 'q', NULL::MAP(VARCHAR, VARCHAR)) IS NULL
  AND typeof(dcs_decide(NULL, 's', 'q', ['a'])) = 'MAP(VARCHAR, DOUBLE)'
  AND typeof(dcs_decide(NULL, 's', 'q', MAP {'a': 'first'})) = 'MAP(VARCHAR, DOUBLE)'
  THEN true ELSE error('dcs_decide NULL propagation and type') END;
