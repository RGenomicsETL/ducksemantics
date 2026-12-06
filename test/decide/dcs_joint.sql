SET dcs_threads = 10;
SET dcs_context_tokens = 2048;
SET VARIABLE model = getenv('DCS_DECIDE_MODEL');
SET VARIABLE state = 'A child has recurrent generalized tonic-clonic seizures every day. Father had seizures in childhood.';

CREATE TABLE joint AS
SELECT dcs_decide(getvariable('model'), getvariable('state'), [
  dcs.dcs_choice('patient_status', 'Who has seizures?', MAP {
    'patient': 'The patient has seizures.', 'family': 'Only a relative has seizures.',
    'absent': 'Neither patient nor relatives have seizures.'}),
  dcs.dcs_boolean('patient_seizures', 'Does the patient have seizures?'),
  dcs.dcs_score('seizure_frequency', 'How often does the patient have seizures?', ['Never', 'Occasionally', 'Every day'])
]) AS p;

SELECT CASE WHEN map_keys(p) = ['patient_status', 'patient_seizures', 'seizure_frequency']
  AND map_keys(p['patient_status']) = ['patient', 'family', 'absent']
  AND map_keys(p['patient_seizures']) = ['false', 'true']
  AND map_keys(p['seizure_frequency']) = ['0', '1', '2']
  AND p['patient_status']['patient'] > p['patient_status']['family']
  AND p['patient_seizures']['true'] > p['patient_seizures']['false']
  AND p['seizure_frequency']['2'] > p['seizure_frequency']['0']
  THEN true ELSE error('joint typed decision') END FROM joint;

SELECT CASE WHEN count(*) = 3 AND bool_and(abs(list_sum(map_values(field.value)) - 1) < 1e-9)
  AND bool_and(list_min(map_values(field.value)) >= 0 AND list_max(map_values(field.value)) <= 1)
  THEN true ELSE error('one normalized distribution per field') END
FROM joint, UNNEST(map_entries(p)) AS t(field);

-- Question order and choice-option order affect output order, not scores.
CREATE TABLE reversed AS
SELECT dcs_decide(getvariable('model'), getvariable('state'), [
  dcs.dcs_score('seizure_frequency', 'How often does the patient have seizures?', ['Never', 'Occasionally', 'Every day']),
  dcs.dcs_boolean('patient_seizures', 'Does the patient have seizures?'),
  dcs.dcs_choice('patient_status', 'Who has seizures?', MAP {
    'absent': 'Neither patient nor relatives have seizures.', 'family': 'Only a relative has seizures.',
    'patient': 'The patient has seizures.'})
]) AS p;
SELECT CASE WHEN map_keys(b.p) = ['seizure_frequency', 'patient_seizures', 'patient_status']
  AND map_keys(b.p['patient_status']) = ['absent', 'family', 'patient']
  AND a.p['patient_seizures'] = b.p['patient_seizures']
  AND a.p['seizure_frequency'] = b.p['seizure_frequency']
  AND a.p['patient_status']['patient'] = b.p['patient_status']['patient']
  AND a.p['patient_status']['family'] = b.p['patient_status']['family']
  AND a.p['patient_status']['absent'] = b.p['patient_status']['absent']
  THEN true ELSE error('joint canonical order') END FROM joint a, reversed b;

-- A single choice with the same ID follows the four-argument interface.
SELECT CASE WHEN old = p['decision'] THEN true ELSE error('joint single-choice parity') END
FROM (SELECT dcs_decide(getvariable('model'), 'Boy with seizures.', 'Does the patient have seizures?',
                       MAP {'yes': NULL, 'no': NULL}) AS old,
             dcs_decide(getvariable('model'), 'Boy with seizures.', [
                       dcs.dcs_choice('decision', 'Does the patient have seizures?', MAP {'yes': NULL, 'no': NULL})]) AS p);

-- Filtered input, varying schema sizes, NULL rows, and nested constant maps.
CREATE TABLE cases(id INTEGER, note VARCHAR, fields STRUCT(id VARCHAR, type VARCHAR, question VARCHAR, options MAP(VARCHAR, VARCHAR))[]);
INSERT INTO cases VALUES
 (1, 'Boy with seizures.', [dcs.dcs_choice('b', 'Does the patient have seizures?', MAP {'no': NULL, 'yes': NULL}),
                           dcs.dcs_boolean('a', 'Does the patient have seizures?')]),
 (2, NULL, [dcs.dcs_boolean('a', 'Does the patient have seizures?')]),
 (3, 'Girl without seizures.', [dcs.dcs_choice('b', 'Does the patient have seizures?', MAP {
                               'no': 'The text excludes seizures.', 'yes': 'The patient has seizures.',
                               'unclear': 'The text does not say.'}),
                               dcs.dcs_boolean('a', 'Does the patient have seizures?')]),
 (4, 'unused', []);
CREATE TABLE rows AS SELECT id, dcs_decide(getvariable('model'), note, fields) AS p
FROM cases WHERE id < 4 ORDER BY id;
SELECT CASE WHEN count(*) = 3 AND bool_and(CASE id
  WHEN 1 THEN map_keys(p) = ['b', 'a'] AND map_keys(p['b']) = ['no', 'yes']
    AND p['a']['true'] > p['a']['false']
  WHEN 2 THEN p IS NULL
  WHEN 3 THEN map_keys(p) = ['b', 'a'] AND map_keys(p['b']) = ['no', 'yes', 'unclear']
    AND p['a']['false'] > p['a']['true']
END) THEN true ELSE error('joint row vector handling') END FROM rows;

-- A constant nested schema is shared by rows with different states.
SELECT CASE WHEN count(*) = 2 AND bool_and(map_keys(p) = ['b'] AND map_keys(p['b']) = ['no', 'yes'])
  THEN true ELSE error('joint constant nested schema') END
FROM (SELECT dcs_decide(getvariable('model'), note, [
  dcs.dcs_choice('b', 'Does the patient have seizures?', MAP {'no': NULL, 'yes': NULL})]) AS p
  FROM cases WHERE id IN (1, 3));
