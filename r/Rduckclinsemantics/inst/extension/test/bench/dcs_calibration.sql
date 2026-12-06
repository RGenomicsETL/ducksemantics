-- Accuracy and calibration of option probabilities on the labelled cases of
-- test/bench/seizure_cases.sql, which must be read first.
-- DCS_CHOOSE_MODELS names chat models scored with dcs_choose_probabilities and
-- DCS_DECIDE_MODELS names decision models scored with dcs_decide; both are GGUF
-- paths separated by ':'. DCS_BENCH_OUT is a Parquet path. Each row is one
-- model's probabilities for one case.
SET VARIABLE chat_models =
  list_filter(string_split(coalesce(getenv('DCS_CHOOSE_MODELS'), ''), ':'), lambda m: m <> '');
SET VARIABLE decision_models =
  list_filter(string_split(coalesce(getenv('DCS_DECIDE_MODELS'), ''), ':'), lambda m: m <> '');

CREATE TEMP TABLE scored AS
SELECT 'chat' AS kind, model, case_id, expected,
       dcs_choose_probabilities(model,
         'You label clinical case text for one phenotype. Phenotype: Seizure (HP:0001250). '
         || 'Answer present if the patient has it, absent if the text excludes it in the patient, '
         || 'family if only a relative has it, not_mentioned otherwise. Reply with the label only.'
         || chr(10) || chr(10) || 'Case text: ' || note,
         ['present', 'absent', 'family', 'not_mentioned']) AS p
FROM cases, unnest(getvariable('chat_models')) m(model)
UNION ALL
SELECT 'decision' AS kind, model, case_id, expected,
       dcs_decide(model, note, 'Status of the phenotype Seizure (HP:0001250) in the patient.',
         MAP {'present': 'The patient has seizures.',
              'absent': 'The text excludes seizures in the patient.',
              'family': 'Only a relative of the patient has seizures.',
              'not_mentioned': 'The text does not mention seizures.'}) AS p
FROM cases, unnest(getvariable('decision_models')) m(model);

-- confidence is the largest probability; brier is the squared error of the
-- whole distribution against the label; log_loss is -ln of the label's share.
CREATE TEMP TABLE measured AS
SELECT now() AS measured_at, version() AS duckdb_version, kind, model, case_id, expected, p,
       map_keys(p)[list_position(map_values(p), list_max(map_values(p)))] AS choice,
       list_max(map_values(p)) AS confidence,
       p[expected] AS p_expected,
       list_sum(list_transform(map_entries(p),
                               lambda e: pow(e.value - (e.key = expected)::INTEGER, 2))) AS brier,
       -ln(greatest(p[expected], 1e-12)) AS log_loss
FROM scored;

.mode box
SELECT kind, regexp_extract(model, '[^/]+$') AS model,
       sum((choice = expected)::INTEGER) || '/' || count(*) AS correct,
       round(avg(confidence), 3) AS mean_confidence,
       round(avg((choice = expected)::INTEGER), 3) AS accuracy,
       round(avg(p_expected), 3) AS mean_p_expected,
       round(avg(brier), 3) AS brier,
       round(avg(log_loss), 3) AS log_loss
FROM measured GROUP BY kind, model ORDER BY kind, model;

-- Wrong answers, with the confidence the model put on them.
SELECT regexp_extract(model, '[^/]+$') AS model, case_id, expected, choice,
       round(confidence, 3) AS confidence, round(p_expected, 4) AS p_expected
FROM measured WHERE choice <> expected ORDER BY model, case_id;

COPY measured TO (getenv('DCS_BENCH_OUT')) (FORMAT parquet);
