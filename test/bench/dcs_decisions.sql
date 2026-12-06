-- Accuracy and speed of dcs_choose across chat models on labelled decisions.
-- Needs DCS_DECISION_MODELS (GGUF paths separated by ':') and DCS_BENCH_OUT
-- (a Parquet path). Each row is one model answering one labelled case.
SET VARIABLE models = string_split(getenv('DCS_DECISION_MODELS'), ':');

-- Phenotype status of Seizure (HP:0001250) in one short case text.
CREATE TEMP TABLE cases(case_id INTEGER, note VARCHAR, expected VARCHAR);
INSERT INTO cases VALUES
 (1, '4-year-old boy with global developmental delay. First generalized tonic-clonic seizure at 18 months.', 'present'),
 (2, 'Girl with short stature and cleft palate. No history of seizures; EEG normal.', 'absent'),
 (3, 'Adult with progressive ataxia and peripheral neuropathy. Mother had epilepsy.', 'family'),
 (4, 'Infant with hypotonia and feeding difficulties, referred for exome sequencing.', 'not_mentioned'),
 (5, 'Teenager with recurrent focal seizures since age 9, controlled on levetiracetam.', 'present'),
 (6, 'Newborn with macrocephaly. Seizures were excluded by prolonged video EEG.', 'absent'),
 (7, 'Boy with autism and intellectual disability; his brother has infantile spasms.', 'family'),
 (8, 'Woman with retinitis pigmentosa and sensorineural hearing loss.', 'not_mentioned'),
 (9, 'Toddler admitted after a febrile convulsion lasting 20 minutes.', 'present'),
 (10, 'Child with developmental regression. Parents deny any convulsions or staring spells.', 'absent'),
 (11, 'Man with cardiomyopathy. Paternal uncle and grandfather had epilepsy; he has none.', 'family'),
 (12, 'Girl with congenital heart defect and short stature, referred for genome sequencing.', 'not_mentioned');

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
