-- Accuracy and speed of dcs_choose across chat models on labelled decisions.
-- Needs DCS_DECISION_MODELS (GGUF paths separated by ':') and DCS_BENCH_OUT
-- (a Parquet path). Each row is one model answering one labelled case.
SET VARIABLE models = string_split(getenv('DCS_DECISION_MODELS'), ':');

CREATE TEMP TABLE runs AS
SELECT model, case_id, expected, dcs_choose_stats(model,
  'You label clinical case text for one phenotype. Phenotype: Seizure (HP:0001250). '
  || 'Answer present if the patient has it, absent if the text excludes it in the patient, '
  || 'family if only a relative has it, not_mentioned otherwise. Reply with the label only.'
  || chr(10) || chr(10) || 'Case text: ' || note,
  ['present', 'absent', 'family', 'not_mentioned']) AS s
FROM cases, unnest(getvariable('models')) m(model)
ORDER BY model, case_id;

CREATE TEMP TABLE measured AS
SELECT now() AS measured_at, version() AS duckdb_version, model, case_id, expected,
       s.choice = expected AS correct, s.*
FROM runs;

.mode box
SELECT regexp_extract(model, '[^/]+$') AS model,
       sum(correct::INTEGER) || '/' || count(*) AS correct,
       round(sum(prefill_tokens) / sum(prefill_seconds), 1) AS prefill_tps,
       round(sum(decode_tokens) / nullif(sum(decode_seconds), 0), 1) AS decode_tps,
       round(max(model_load_seconds), 2) AS load_s,
       round(sum(total_seconds), 2) AS total_s
FROM measured GROUP BY model ORDER BY model;

SELECT regexp_extract(model, '[^/]+$') AS model, list(case_id || ':' || choice ORDER BY case_id) AS wrong
FROM measured WHERE NOT correct GROUP BY model ORDER BY model;

COPY measured TO (getenv('DCS_BENCH_OUT')) (FORMAT parquet);
