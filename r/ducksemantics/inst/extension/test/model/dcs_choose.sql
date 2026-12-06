-- Needs a chat model: DCS_CHOOSE_MODEL names its GGUF file.
SET VARIABLE model = getenv('DCS_CHOOSE_MODEL');
SELECT CASE WHEN dcs_choose(getvariable('model'), 'Is water wet? Answer yes or no.', ['yes', 'no']) = 'yes'
  THEN true ELSE error('dcs_choose plain decision') END;
SELECT CASE WHEN bool_and(dcs_choose(getvariable('model'), 'Reply with one word about item ' || i, ['alpha', 'beta', 'gamma'])
                          IN ('alpha', 'beta', 'gamma')) AND count(*) = 5
  THEN true ELSE error('dcs_choose replies stay inside the choices') END
FROM range(5) t(i);
SELECT CASE WHEN dcs_choose(getvariable('model'), 'Answer yes.', ['yes', 'yes_probably', 'no']) IN ('yes', 'yes_probably', 'no')
  THEN true ELSE error('dcs_choose with a choice that prefixes another') END;
SELECT CASE WHEN dcs_choose(getvariable('model'), 'Is water wet? Answer yes or no.', ['yes', 'no']) = 'yes'
  AND dcs_choose(getvariable('model'), NULL, ['yes', 'no']) IS NULL
  THEN true ELSE error('dcs_choose is repeatable and keeps NULL') END;
