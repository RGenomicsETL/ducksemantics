-- Every field constructor returns the same typed shape.
SELECT CASE WHEN dcs.dcs_choice('status', 'Present?', MAP {'yes': NULL, 'no': 'Absent'}) =
  {'id': 'status', 'type': 'choice', 'question': 'Present?', 'options': MAP {'yes': NULL::VARCHAR, 'no': 'Absent'}}
  AND dcs.dcs_boolean('seizures', 'Has seizures?').options IS NULL
  AND dcs.dcs_boolean('seizures', 'Has seizures?').type = 'boolean'
  AND dcs.dcs_score('frequency', 'How often?', ['Never', 'Rarely', 'Daily']).options =
    MAP {'0': 'Never', '1': 'Rarely', '2': 'Daily'}
  THEN true ELSE error('typed decision fields') END;

-- NULL top-level arguments propagate without loading a model.
SELECT CASE WHEN dcs_decide('missing.gguf', NULL, [dcs.dcs_boolean('a', 'Present?')]) IS NULL
  AND dcs_decide(NULL, 's', [dcs.dcs_boolean('a', 'Present?')]) IS NULL
  AND dcs_decide('missing.gguf', 's', NULL) IS NULL
  AND dcs_decide('missing.gguf', 's', 'q', NULL::VARCHAR[]) IS NULL
  AND dcs_decide('missing.gguf', 's', 'q', NULL::MAP(VARCHAR, VARCHAR)) IS NULL
  THEN true ELSE error('joint decision NULL propagation') END;

SELECT CASE WHEN count(*) = 3 THEN true ELSE error('decision field macros are installable') END
FROM dcs_macro_definitions() WHERE name IN ('dcs_choice', 'dcs_boolean', 'dcs_score');
