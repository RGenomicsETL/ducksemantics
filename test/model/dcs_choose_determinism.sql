-- A decision sees bitwise-identical model output whether its prompt prefix
-- came from the KV cache or was evaluated fresh, and at any thread count.
SET VARIABLE model = getenv('DCS_CHOOSE_MODEL');
SET VARIABLE instruction =
  'You label clinical case text for one phenotype. Phenotype: Seizure (HP:0001250). '
  || 'Answer present if the patient has it, absent if the text excludes it in the patient, '
  || 'family if only a relative has it, not_mentioned otherwise. Reply with the label only.'
  || chr(10) || chr(10) || 'Case text: ';
SET VARIABLE target = 'Adult with progressive ataxia and peripheral neuropathy. Mother had epilepsy.';

-- Fresh: a 2-token context leaves nothing reusable for the target prompt.
SET dcs_threads = 1;
CREATE TABLE fresh AS SELECT dcs_choose_stats(getvariable('model'), 'x',
  ['present', 'absent']) AS warmup;
CREATE TABLE fresh_target AS SELECT dcs_choose_stats(getvariable('model'),
  getvariable('instruction') || getvariable('target'),
  ['present', 'absent', 'family', 'not_mentioned']) AS s;

-- Reused: the same model handle first sees another case behind the instruction.
CREATE TABLE warm_target AS
SELECT dcs_choose_stats(getvariable('model'), getvariable('instruction') || note,
  ['present', 'absent', 'family', 'not_mentioned']) AS s, ord
FROM (VALUES (1, 'Girl with short stature and cleft palate. No history of seizures; EEG normal.'),
             (2, getvariable('target'))) t(ord, note)
ORDER BY ord;

-- Another thread count is a separate model handle.
SET dcs_threads = 10;
CREATE TABLE threaded_target AS SELECT dcs_choose_stats(getvariable('model'),
  getvariable('instruction') || getvariable('target'),
  ['present', 'absent', 'family', 'not_mentioned']) AS s;

SELECT CASE WHEN (SELECT s.reused_tokens FROM warm_target WHERE ord = 2) > 0
  THEN true ELSE error('the second prompt reused the shared prefix') END;
SELECT CASE WHEN (SELECT s.logits_digest FROM warm_target WHERE ord = 2) = (SELECT s.logits_digest FROM fresh_target)
  AND (SELECT s.choice FROM warm_target WHERE ord = 2) = (SELECT s.choice FROM fresh_target)
  THEN true ELSE error('KV reuse changes the model output') END;
SELECT CASE WHEN (SELECT s.threads FROM threaded_target) = 10
  AND (SELECT s.logits_digest FROM threaded_target) = (SELECT s.logits_digest FROM fresh_target)
  THEN true ELSE error('the thread count changes the model output') END;
