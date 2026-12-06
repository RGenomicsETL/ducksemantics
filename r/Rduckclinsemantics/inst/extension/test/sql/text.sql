-- Lexical text macros: normalisation, tokens with offsets, alias annotation.
SELECT CASE WHEN dcs.dcs_normalize('  Tonic--Clonic   SEIZURE! ') = 'tonic clonic seizure'
  AND dcs.dcs_normalize('Épilepsie  généralisée') = 'épilepsie généralisée'
  AND dcs.dcs_normalize('') = '' AND dcs.dcs_normalize(NULL) IS NULL
  THEN true ELSE error('dcs_normalize') END;

SELECT CASE WHEN list(token || '@' || start_offset || '-' || end_offset ORDER BY token_index) =
  ['é@0-1', 'naïve@3-8', 'café@9-13', '12@14-16']
  THEN true ELSE error('dcs_text_tokens counts characters, half-open') END
FROM dcs.dcs_text_tokens('é: naïve café 12');
SELECT CASE WHEN bool_and(substr(t, start_offset + 1, end_offset - start_offset) = token) AND count(*) = 5
  THEN true ELSE error('dcs_text_tokens offsets address the token') END
FROM (SELECT 'Boy, 4y: global  developmental delay.' AS t), dcs.dcs_text_tokens(t);
SELECT CASE WHEN (SELECT count(*) FROM dcs.dcs_text_tokens('')) = 0
  AND (SELECT count(*) FROM dcs.dcs_text_tokens(' .,; ')) = 0
  AND (SELECT count(*) FROM dcs.dcs_text_tokens(NULL)) = 0
  THEN true ELSE error('dcs_text_tokens of text without tokens') END;

CREATE TABLE aliases(node_id VARCHAR, alias VARCHAR);
INSERT INTO aliases VALUES
  ('HP:0001250', 'Seizure'), ('HP:0001250', 'seizures'),
  ('HP:0002069', 'Generalized tonic-clonic seizure'),
  ('HP:0001263', 'global developmental delay'),
  ('X:1', 'épilepsie généralisée'), ('X:2', 'delay'), ('X:3', 'developmental delay');

-- The longest match wins: neither 'delay', 'developmental delay' nor the
-- 'seizure' inside the tonic-clonic span is reported.
SELECT CASE WHEN list(node_id || '|' || span || '|' || start_offset || '|' || end_offset
                      ORDER BY start_offset, node_id) =
  ['HP:0001263|Global developmental delay|20|46',
   'HP:0002069|generalized tonic-clonic seizure|54|86',
   'HP:0001250|seizures|101|109']
  THEN true ELSE error('dcs_annotate longest matches') END
FROM dcs.dcs_annotate('4-year-old boy with Global developmental delay. First generalized tonic-clonic seizure at 18 months; seizures recur.', 'aliases');

SELECT CASE WHEN list(node_id || '|' || span) = ['X:1|Épilepsie  généralisée']
  THEN true ELSE error('dcs_annotate matches across case, accents and spacing') END
FROM dcs.dcs_annotate('Enfant avec Épilepsie  généralisée.', 'aliases');

-- max_tokens bounds the span length, so the three-token alias is out of reach.
SELECT CASE WHEN list(node_id ORDER BY node_id) = ['X:3']
  THEN true ELSE error('dcs_annotate max_tokens') END
FROM dcs.dcs_annotate('global developmental delay', 'aliases', max_tokens := 2);

SELECT CASE WHEN (SELECT count(*) FROM dcs.dcs_annotate('', 'aliases')) = 0
  AND (SELECT count(*) FROM dcs.dcs_annotate(NULL, 'aliases')) = 0
  AND (SELECT count(*) FROM dcs.dcs_annotate('no known term here', 'aliases')) = 0
  THEN true ELSE error('dcs_annotate without matches') END;
