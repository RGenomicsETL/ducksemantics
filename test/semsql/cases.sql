-- SemanticSQL macros over the fixture in test/semsql/fixture.sql, attached as
-- `onto`.

-- The macros live in the in-memory `dcs` catalog.
SELECT CASE WHEN count(*) = 19 AND bool_and(database_name = 'dcs') THEN 'ok'
       ELSE error('semsql macro catalog') END
FROM duckdb_functions() WHERE function_name LIKE 'dcs\_semsql\_%' ESCAPE '\';

SELECT CASE WHEN dcs.dcs_semsql_normalize(E'  Heart\t ATTACK \n') = 'heart attack'
            AND dcs.dcs_semsql_normalize('Me' || chr(769) || 'nie' || chr(768) || 're') = 'ménière'
            AND dcs.dcs_semsql_normalize(NULL) IS NULL THEN 'ok'
       ELSE error('semsql normalize') END;

SELECT CASE WHEN dcs.dcs_semsql_curie_prefix('ICD10CM:I21') = 'ICD10CM'
            AND dcs.dcs_semsql_curie_local('ICD10CM:I21') = 'I21'
            AND dcs.dcs_semsql_curie_local('obo:mondo#ABBREVIATION') = 'mondo#ABBREVIATION'
            AND dcs.dcs_semsql_curie_prefix('http://example.org/x') IS NULL
            AND dcs.dcs_semsql_curie_prefix('free text') IS NULL THEN 'ok'
       ELSE error('semsql curie split') END;

SELECT CASE WHEN dcs.dcs_semsql_table('a"b', 'statements') = '"a""b"."statements"' THEN 'ok'
       ELSE error('semsql table quoting') END;

-- Raw table access.
SELECT CASE WHEN (SELECT count(*) FROM dcs.dcs_semsql_statements('onto')) = 31
            AND (SELECT count(*) FROM dcs.dcs_semsql_entailed_edges('onto')) = 7
            AND (SELECT base FROM dcs.dcs_semsql_prefixes('onto')) LIKE '%MONDO\_' ESCAPE '\'
       THEN 'ok' ELSE error('semsql raw tables') END;

-- Labels and definitions exclude blank nodes.
SELECT CASE WHEN list(id ORDER BY id) = ['X:1', 'X:2', 'X:3', 'X:8', 'X:9'] THEN 'ok'
       ELSE error('semsql labels') END FROM dcs.dcs_semsql_labels('onto');
SELECT CASE WHEN list(definition) = ['Necrosis of the myocardium.'] THEN 'ok'
       ELSE error('semsql definitions') END FROM dcs.dcs_semsql_definitions('onto');

-- Synonyms carry scope and axiom synonym types.
SELECT CASE WHEN list((id, synonym, scope, synonym_types) ORDER BY id, synonym) =
            [('X:2', 'MI', 'exact', ['obo:mondo#ABBREVIATION']),
             ('X:2', 'heart attack', 'exact', []),
             ('X:3', 'Heart  Attack', 'related', []),
             ('X:3', 'MI', 'broad', []),
             ('X:9', 'heart attack', 'exact', [])]
       THEN 'ok' ELSE error('semsql synonyms') END
FROM dcs.dcs_semsql_synonyms('onto');

-- Mappings: xrefs in `value`, SKOS matches in `object`.
SELECT CASE WHEN list((relation, code, prefix, local_id) ORDER BY relation, code) =
            [('exactMatch', 'ICD10CM:I21', 'ICD10CM', 'I21'),
             ('xref', 'ICD10CM:I21', 'ICD10CM', 'I21'),
             ('xref', 'SCTID:22298006', 'SCTID', '22298006')]
       THEN 'ok' ELSE error('semsql mappings') END
FROM dcs.dcs_semsql_mappings('onto') WHERE id = 'X:2';
SELECT CASE WHEN list((code, relations) ORDER BY code) =
            [('ICD10CM:I21', ['exactMatch', 'xref']), ('SCTID:22298006', ['xref'])]
       THEN 'ok' ELSE error('semsql codes') END
FROM dcs.dcs_semsql_codes('onto', 'X:2');

-- Deprecated terms, replacements and suggestions.
SELECT CASE WHEN list((id, replaced_by, list_sort(consider)) ORDER BY id) =
            [('X:8', NULL, ['X:1', 'X:2']), ('X:9', 'X:2', [])]
       THEN 'ok' ELSE error('semsql deprecated') END
FROM dcs.dcs_semsql_deprecated('onto');

-- Terms: every owl:Class once.
SELECT CASE WHEN list((id, label, deprecated) ORDER BY id) =
            [('X:1', 'cardiovascular disorder', false), ('X:2', 'myocardial infarction', false),
             ('X:3', 'acute myocardial infarction', false), ('X:8', 'Ménière disease', true),
             ('X:9', 'obsolete heart attack', true)]
            AND list(definition ORDER BY id)[2] = 'Necrosis of the myocardium.'
       THEN 'ok' ELSE error('semsql terms') END
FROM dcs.dcs_semsql_terms('onto');

-- Hierarchy: named asserted edges, entailed closure without the concept itself.
SELECT CASE WHEN list((id, parent) ORDER BY id) = [('X:2', 'X:1'), ('X:3', 'X:2')] THEN 'ok'
       ELSE error('semsql subclass edges') END FROM dcs.dcs_semsql_subclass_edges('onto');
SELECT CASE WHEN list((id, label)) = [('X:1', 'cardiovascular disorder'), ('X:2', 'myocardial infarction')]
       THEN 'ok' ELSE error('semsql ancestors') END FROM dcs.dcs_semsql_ancestors('onto', 'X:3');
SELECT CASE WHEN list(id) = ['UBERON:0002349'] AND list(label) = [NULL] THEN 'ok'
       ELSE error('semsql ancestors predicate') END
FROM dcs.dcs_semsql_ancestors('onto', 'X:3', predicate := 'RO:0004026');
SELECT CASE WHEN list(id) = ['X:2', 'X:3'] THEN 'ok'
       ELSE error('semsql descendants') END FROM dcs.dcs_semsql_descendants('onto', 'X:1');
SELECT CASE WHEN count(*) = 0 THEN 'ok'
       ELSE error('semsql descendants leaf') END FROM dcs.dcs_semsql_descendants('onto', 'X:3');
SELECT CASE WHEN dcs.dcs_semsql_subsumes('onto', 'X:1', 'X:3')
            AND dcs.dcs_semsql_subsumes('onto', 'X:2', 'X:2')
            AND NOT dcs.dcs_semsql_subsumes('onto', 'X:3', 'X:1')
            AND dcs.dcs_semsql_subsumes('onto', 'UBERON:0002349', 'X:3', predicate := 'RO:0004026')
       THEN 'ok' ELSE error('semsql subsumes') END;

-- Resolution: normalised text against labels, synonyms, ids and codes, best
-- match first and deprecated concepts last.
SELECT CASE WHEN list((id, match_kind, matched_text, deprecated)) =
            [('X:2', 'exact_synonym', 'heart attack', false),
             ('X:3', 'related_synonym', 'Heart  Attack', false),
             ('X:9', 'exact_synonym', 'heart attack', true)]
       THEN 'ok' ELSE error('semsql resolve synonym') END
FROM dcs.dcs_semsql_resolve('onto', '  HEART attack');
SELECT CASE WHEN list((id, match_kind)) = [('X:2', 'exact_synonym'), ('X:3', 'broad_synonym')]
       THEN 'ok' ELSE error('semsql resolve abbreviation') END
FROM dcs.dcs_semsql_resolve('onto', 'mi');
SELECT CASE WHEN list((id, label, match_kind, codes)) =
            [('X:2', 'myocardial infarction', 'code', ['ICD10CM:I21', 'SCTID:22298006'])]
       THEN 'ok' ELSE error('semsql resolve code') END
FROM dcs.dcs_semsql_resolve('onto', 'icd10cm:i21');
SELECT CASE WHEN list((id, match_kind)) = [('X:3', 'label')] THEN 'ok'
       ELSE error('semsql resolve label') END
FROM dcs.dcs_semsql_resolve('onto', 'Acute Myocardial Infarction');
SELECT CASE WHEN list((id, match_kind)) = [('X:1', 'id')] THEN 'ok'
       ELSE error('semsql resolve id') END
FROM dcs.dcs_semsql_resolve('onto', 'x:1');
SELECT CASE WHEN list((id, deprecated)) = [('X:8', true)] THEN 'ok'
       ELSE error('semsql resolve unicode') END
FROM dcs.dcs_semsql_resolve('onto', 'ME' || chr(769) || 'NIE' || chr(768) || 'RE disease');
SELECT CASE WHEN count(*) = 0 THEN 'ok' ELSE error('semsql resolve miss') END
FROM dcs.dcs_semsql_resolve('onto', 'no such concept');

-- With `dcs.main` on the search path the macros need no qualifier.
SET search_path = 'memory.main,dcs.main';
SELECT CASE WHEN (SELECT id FROM dcs_semsql_resolve('onto', 'acute myocardial infarction')) = 'X:3'
       THEN 'ok' ELSE error('semsql search path') END;
