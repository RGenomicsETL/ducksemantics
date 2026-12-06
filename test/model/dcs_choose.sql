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
-- Probabilities: one entry per choice in the listed order, each in [0, 1],
-- summing to at most one, with the largest on the choice dcs_choose returns.
CREATE TABLE scored AS
SELECT i, dcs_choose(getvariable('model'), 'Is ' || q || '? Answer yes or no.', ['yes', 'no']) AS choice,
       dcs_choose_probabilities(getvariable('model'), 'Is ' || q || '? Answer yes or no.', ['yes', 'no']) AS p
FROM (VALUES (1, 'water wet'), (2, 'fire cold'), (3, NULL)) t(i, q) ORDER BY i;
SELECT CASE WHEN bool_and(map_keys(p) = ['yes', 'no']
  AND list_min(map_values(p)) >= 0 AND list_max(map_values(p)) <= 1
  AND list_sum(map_values(p)) BETWEEN 0.99 AND 1.000001
  AND p[choice] = list_max(map_values(p))) AND count(*) = 2
  THEN true ELSE error('dcs_choose_probabilities is a distribution over the choices') END
FROM scored WHERE i < 3;
SELECT CASE WHEN (SELECT p IS NULL AND choice IS NULL FROM scored WHERE i = 3)
  AND (SELECT p['yes'] FROM scored WHERE i = 1) > 0.5 AND (SELECT p['no'] FROM scored WHERE i = 2) > 0.5
  THEN true ELSE error('dcs_choose_probabilities follows the evidence and keeps NULL') END;
-- A choice that is a prefix of another keeps its own mass.
SELECT CASE WHEN map_keys(p) = ['yes', 'yes_probably', 'no'] AND list_sum(map_values(p)) BETWEEN 0.99 AND 1.000001
  AND p['yes'] > p['yes_probably']
  THEN true ELSE error('dcs_choose_probabilities with a choice that prefixes another') END
FROM (SELECT dcs_choose_probabilities(getvariable('model'), 'Is water wet? Answer yes or no.', ['yes', 'yes_probably', 'no']) AS p);
-- Token paths below 1e-4 are dropped, so a single choice holds one minus that mass.
SELECT CASE WHEN map_keys(p) = ['only'] AND p['only'] BETWEEN 0.999 AND 1
  THEN true ELSE error('a single choice holds nearly all the probability') END
FROM (SELECT dcs_choose_probabilities(getvariable('model'), 'x', ['only']) AS p);
-- Scoring leaves the model reusable and deterministic.
SELECT CASE WHEN dcs_choose_probabilities(getvariable('model'), 'Is water wet? Answer yes or no.', ['yes', 'no'])
  = (SELECT p FROM scored WHERE i = 1)
  THEN true ELSE error('dcs_choose_probabilities is repeatable') END;
