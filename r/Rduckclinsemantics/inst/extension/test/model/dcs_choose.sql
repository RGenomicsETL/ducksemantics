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
CREATE TABLE runs AS
SELECT i, dcs_choose_stats(getvariable('model'),
  -- KV reuse covers whole 64-token blocks, so the shared instruction is longer.
  'You sort numbered items into three groups named alpha, beta and gamma. Alpha holds items whose '
  || 'number is a multiple of three. Beta holds items whose number leaves one when divided by three. '
  || 'Gamma holds every other item. Read the item number, decide its group, and reply with the group '
  || 'name only, in lower case, with no other words. Item ' || i, ['alpha', 'beta', 'gamma']) AS s
FROM range(3) t(i) ORDER BY i;
SELECT CASE WHEN bool_and(s.choice IN ('alpha', 'beta', 'gamma')
  AND s.prompt_tokens = s.reused_tokens + s.prefill_tokens AND s.prefill_tokens >= 1
  AND s.generated_tokens >= 1 AND s.decode_tokens < s.generated_tokens AND s.threads >= 1
  AND s.prefill_seconds > 0 AND s.decode_seconds >= 0 AND s.model_load_seconds >= 0
  AND s.total_seconds >= s.prefill_seconds + s.decode_seconds
  AND s.prefill_tokens_per_second > 0
  AND (s.decode_tokens = 0) = (s.decode_tokens_per_second IS NULL))
  THEN true ELSE error('dcs_choose_stats fields are consistent') END
FROM runs;
SELECT CASE WHEN bool_and(s.reused_tokens > 0) FILTER (WHERE i > 0)
  THEN true ELSE error('dcs_choose_stats reuses the shared instruction prefix') END
FROM runs;
