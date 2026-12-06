-- Prefill and decode speed of dcs_choose on a fixed workload.
-- Needs DCS_CHOOSE_MODEL (a chat model GGUF) and DCS_BENCH_OUT (a Parquet
-- path). Each run appends one file of per-row measurements with its context.
SET VARIABLE model = getenv('DCS_CHOOSE_MODEL');

CREATE TEMP TABLE cases AS
SELECT i AS case_id,
       'Patient ' || i || ': ' || CASE i % 4
         WHEN 0 THEN 'global developmental delay; first generalized seizure at 18 months.'
         WHEN 1 THEN 'short stature and cleft palate; no history of seizures, EEG normal.'
         WHEN 2 THEN 'progressive ataxia and neuropathy; the mother had epilepsy.'
         ELSE 'hypotonia and feeding difficulties, referred for exome sequencing.' END AS note
FROM range(32) t(i);

-- The cold row opens the model; later rows reuse the instruction prefix.
CREATE TEMP TABLE runs AS
SELECT case_id, dcs_choose_stats(getvariable('model'),
  'You label clinical case text for one phenotype. Phenotype: Seizure (HP:0001250). '
  || 'Answer present if the patient has it, absent if the text excludes it in the patient, '
  || 'family if only a relative has it, not_mentioned otherwise. Reply with the label only.'
  || chr(10) || chr(10) || 'Case text: ' || note,
  ['present', 'absent', 'family', 'not_mentioned']) AS s
FROM cases ORDER BY case_id;

CREATE TEMP TABLE measured AS
SELECT now() AS measured_at, version() AS duckdb_version,
       current_setting('dcs_context_tokens') AS context_tokens,
       getvariable('model') AS model, case_id, s.*
FROM runs;

.mode box
SELECT count(*) AS rows,
       sum(prefill_tokens) AS prefill_tokens,
       sum(reused_tokens) AS reused_tokens,
       round(sum(prefill_tokens) / sum(prefill_seconds), 1) AS prefill_tps,
       round(sum(decode_tokens) / nullif(sum(decode_seconds), 0), 1) AS decode_tps,
       round(max(model_load_seconds), 2) AS model_load_s,
       round(sum(total_seconds), 2) AS total_s,
       any_value(threads) AS threads
FROM measured;

COPY measured TO (getenv('DCS_BENCH_OUT')) (FORMAT parquet);
