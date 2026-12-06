-- SemanticSQL macros over the real Mondo database, attached as `mondo`
-- through the DuckDB sqlite extension (see test/run.sh, DCS_SEMSQL_MONDO).
-- 'MI', 'heart attack' and 'myocardial infarction' resolve to MONDO:0005068,
-- and only to it.
SELECT CASE WHEN list((id, label, match_kind)) =
            [('MONDO:0005068', 'myocardial infarction', 'exact_synonym')]
       THEN 'ok' ELSE error('mondo resolve MI') END
FROM dcs.dcs_semsql_resolve('mondo', 'MI');
SELECT CASE WHEN list((id, label, match_kind)) =
            [('MONDO:0005068', 'myocardial infarction', 'exact_synonym')]
       THEN 'ok' ELSE error('mondo resolve heart attack') END
FROM dcs.dcs_semsql_resolve('mondo', '  Heart   Attack ');
SELECT CASE WHEN list_distinct(list(id)) = ['MONDO:0005068'] AND list(match_kind)[1] = 'label'
       THEN 'ok' ELSE error('mondo resolve myocardial infarction') END
FROM dcs.dcs_semsql_resolve('mondo', 'myocardial infarction');

SELECT CASE WHEN list((id, match_kind)) = [('MONDO:0005068', 'code')] THEN 'ok'
       ELSE error('mondo resolve ICD-10-CM code') END
FROM dcs.dcs_semsql_resolve('mondo', 'icd10cm:i21');

SELECT CASE WHEN list_contains(synonym_types, 'obo:mondo#ABBREVIATION') THEN 'ok'
       ELSE error('mondo abbreviation synonym type') END
FROM dcs.dcs_semsql_synonyms('mondo') WHERE id = 'MONDO:0005068' AND synonym = 'MI';

SELECT CASE WHEN list_contains(list(code), 'ICD10CM:I21') AND list_contains(list(code), 'SCTID:22298006')
       THEN 'ok' ELSE error('mondo codes') END
FROM dcs.dcs_semsql_codes('mondo', 'MONDO:0005068');

SELECT CASE WHEN list_contains(list(id), 'MONDO:0004995') AND list_contains(list(id), 'MONDO:0000001')
            AND NOT list_contains(list(id), 'MONDO:0005068')
       THEN 'ok' ELSE error('mondo ancestors') END
FROM dcs.dcs_semsql_ancestors('mondo', 'MONDO:0005068');

-- 'acute myocardial infarction' (MONDO:0004781) is subsumed by MONDO:0005068.
SELECT CASE WHEN (SELECT id FROM dcs.dcs_semsql_resolve('mondo', 'acute myocardial infarction')
                  WHERE match_kind = 'label') = 'MONDO:0004781'
            AND dcs.dcs_semsql_subsumes('mondo', 'MONDO:0005068', 'MONDO:0004781')
            AND NOT dcs.dcs_semsql_subsumes('mondo', 'MONDO:0004781', 'MONDO:0005068')
       THEN 'ok' ELSE error('mondo subsumes') END;

SELECT CASE WHEN replaced_by = 'MONDO:0100226' THEN 'ok' ELSE error('mondo deprecated') END
FROM dcs.dcs_semsql_deprecated('mondo') WHERE id = 'MONDO:0013494';
