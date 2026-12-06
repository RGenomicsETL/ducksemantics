-- Lexical text primitives: normalisation, word tokens with character offsets,
-- and dictionary annotation of free text against an alias relation.

-- Lower case, every run of characters that are not Unicode letters or digits
-- as one space, trimmed.
CREATE OR REPLACE MACRO dcs.main.dcs_normalize(t) AS
  trim(regexp_replace(lower(t), '[^\p{L}\p{N}]+', ' ', 'g'));

-- Word tokens of `t`: runs of Unicode letters and digits. Offsets count
-- characters and are half-open:
-- substr(t, start_offset + 1, end_offset - start_offset) is the token.
CREATE OR REPLACE MACRO dcs.main.dcs_text_tokens(t) AS TABLE
  WITH parts AS (
    SELECT regexp_extract_all(t, '[\p{L}\p{N}]+') AS tokens,
           regexp_split_to_array(t, '[\p{L}\p{N}]+') AS gaps
  ),
  placed AS (
    SELECT i, tokens[i] AS token,
           sum(length(gaps[i]) + length(tokens[i])) OVER (ORDER BY i) AS end_offset
    FROM parts, range(1, len(tokens) + 1) r(i)
  )
  SELECT i::INTEGER AS token_index, token,
         (end_offset - length(token))::INTEGER AS start_offset,
         end_offset::INTEGER AS end_offset
  FROM placed
  ORDER BY i;

-- Spans of `t` whose normalised text equals a normalised alias. `aliases` names
-- a relation with columns node_id and alias. A span is at most `max_tokens`
-- tokens long. A match inside a longer match is dropped, so the result holds
-- the longest matches only.
CREATE OR REPLACE MACRO dcs.main.dcs_annotate(t, aliases, max_tokens := 8) AS TABLE
  WITH token AS (SELECT * FROM dcs.dcs_text_tokens(t)),
  span AS (
    SELECT a.start_offset, b.end_offset,
           substr(t, a.start_offset + 1, b.end_offset - a.start_offset) AS span
    FROM token a
    JOIN token b ON b.token_index BETWEEN a.token_index AND a.token_index + max_tokens - 1
  ),
  hit AS (
    SELECT DISTINCT s.start_offset, s.end_offset, s.span, d.node_id
    FROM span s
    JOIN query_table(aliases) d ON dcs.dcs_normalize(d.alias) = dcs.dcs_normalize(s.span)
  ),
  -- With spans ordered by start, then longest first, a span lies inside
  -- another exactly when an earlier span already reaches its end.
  placed AS (
    SELECT start_offset, end_offset,
           max(end_offset) OVER (ORDER BY start_offset, end_offset DESC
                                 ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS reach_before
    FROM (SELECT DISTINCT start_offset, end_offset FROM hit)
  )
  SELECT h.node_id, h.span, h.start_offset, h.end_offset
  FROM hit h
  JOIN placed p ON p.start_offset = h.start_offset AND p.end_offset = h.end_offset
  WHERE p.reach_before IS NULL OR p.end_offset > p.reach_before
  ORDER BY h.start_offset, h.end_offset, h.node_id;
