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
