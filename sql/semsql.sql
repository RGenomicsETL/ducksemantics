-- SemanticSQL semantic layer: DuckDB macros over an attached SemanticSQL
-- database (INCATools semantic-sql: `statements`, `entailed_edge`, `prefix`).
-- Every table macro takes the catalog name of that database as its first
-- argument, so one set of macros serves any number of attached ontologies and
-- reads them in place.
--
-- The macros live in an in-memory catalog named `dcs`. The extension attaches
-- it and runs this file at LOAD; to use the file without the extension, run it
-- with the DuckDB CLI `.read sql/semsql.sql`. A database attached as `dcs`
-- that is not in memory is an error, so the macros never persist into a user
-- file. Macros call each other through the `dcs.` qualifier because DuckDB
-- resolves names inside a macro body against the search path of the caller,
-- not the catalog of the macro.
SELECT error('a database attached as dcs is not in memory; detach it before loading duckclinsemantics')
FROM duckdb_databases() WHERE database_name = 'dcs' AND path IS NOT NULL;
ATTACH IF NOT EXISTS ':memory:' AS dcs;

-- Quoted `catalog.table` reference for query_table().
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_table(db, name) AS
    '"' || replace(db, '"', '""') || '"."' || replace(name, '"', '""') || '"';

-- Text normalisation used for concept resolution: Unicode NFC, lower case,
-- runs of white space collapsed to one space, leading and trailing space
-- removed. Accents and punctuation are kept.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_normalize(text) AS
    trim(regexp_replace(lower(nfc_normalize(text)), '\s+', ' ', 'g'));

-- Split a CURIE into prefix and local id; NULL parts for values that are not
-- CURIEs (IRIs, free text).
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_curie_prefix(curie) AS
    nullif(regexp_extract(curie, '^([A-Za-z_][A-Za-z0-9_.-]*):([^/].*)$', 1), '');
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_curie_local(curie) AS
    nullif(regexp_extract(curie, '^([A-Za-z_][A-Za-z0-9_.-]*):([^/].*)$', 2), '');

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_statements(db) AS TABLE
    SELECT * FROM query_table(dcs.dcs_semsql_table(db, 'statements'));

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_entailed_edges(db) AS TABLE
    SELECT * FROM query_table(dcs.dcs_semsql_table(db, 'entailed_edge'));

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_prefixes(db) AS TABLE
    SELECT * FROM query_table(dcs.dcs_semsql_table(db, 'prefix'));

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_labels(db) AS TABLE
    SELECT subject AS id, value AS label
    FROM dcs.dcs_semsql_statements(db)
    WHERE predicate = 'rdfs:label' AND value IS NOT NULL AND subject NOT LIKE '\_:%' ESCAPE '\';

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_definitions(db) AS TABLE
    SELECT subject AS id, value AS definition
    FROM dcs.dcs_semsql_statements(db)
    WHERE predicate = 'IAO:0000115' AND value IS NOT NULL AND subject NOT LIKE '\_:%' ESCAPE '\';

-- One row per synonym with its scope. `synonym_types` holds the synonym type
-- CURIEs from the OWL axiom annotations (for example obo:mondo#ABBREVIATION).
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_synonyms(db) AS TABLE
    WITH synonym AS (
        SELECT subject AS id, predicate, value AS synonym,
               CASE predicate WHEN 'oio:hasExactSynonym' THEN 'exact'
                              WHEN 'oio:hasBroadSynonym' THEN 'broad'
                              WHEN 'oio:hasNarrowSynonym' THEN 'narrow'
                              WHEN 'oio:hasRelatedSynonym' THEN 'related' END AS scope
        FROM dcs.dcs_semsql_statements(db)
        WHERE predicate IN ('oio:hasExactSynonym', 'oio:hasBroadSynonym',
                            'oio:hasNarrowSynonym', 'oio:hasRelatedSynonym')
          AND value IS NOT NULL AND subject NOT LIKE '\_:%' ESCAPE '\'
    ), axiom AS (
        SELECT subject AS axiom,
               any_value(object) FILTER (predicate = 'owl:annotatedSource') AS id,
               any_value(object) FILTER (predicate = 'owl:annotatedProperty') AS predicate,
               any_value(value) FILTER (predicate = 'owl:annotatedTarget') AS synonym,
               list(DISTINCT object) FILTER (predicate = 'oio:hasSynonymType') AS types
        FROM dcs.dcs_semsql_statements(db)
        WHERE subject LIKE '\_:%' ESCAPE '\'
          AND predicate IN ('owl:annotatedSource', 'owl:annotatedProperty',
                            'owl:annotatedTarget', 'oio:hasSynonymType')
        GROUP BY subject
        HAVING count(*) FILTER (predicate = 'oio:hasSynonymType') > 0
    ), typed AS (
        SELECT id, predicate, synonym, list_sort(list_distinct(flatten(list(types)))) AS synonym_types
        FROM axiom GROUP BY ALL
    )
    SELECT s.id, s.synonym, s.scope, s.predicate, coalesce(t.synonym_types, []) AS synonym_types
    FROM synonym s LEFT JOIN typed t USING (id, predicate, synonym);

-- Database cross-references (oio:hasDbXref) and SKOS mappings, one row per
-- concept, code, and relation. `relation` is `xref` or the SKOS local name
-- (exactMatch, closeMatch, broadMatch, narrowMatch, relatedMatch).
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_mappings(db) AS TABLE
    SELECT subject AS id,
           CASE predicate WHEN 'oio:hasDbXref' THEN 'xref' ELSE substr(predicate, 6) END AS relation,
           coalesce(object, value) AS code,
           dcs.dcs_semsql_curie_prefix(coalesce(object, value)) AS prefix,
           dcs.dcs_semsql_curie_local(coalesce(object, value)) AS local_id
    FROM dcs.dcs_semsql_statements(db)
    WHERE predicate IN ('oio:hasDbXref', 'skos:exactMatch', 'skos:closeMatch', 'skos:broadMatch',
                        'skos:narrowMatch', 'skos:relatedMatch')
      AND coalesce(object, value) IS NOT NULL AND subject NOT LIKE '\_:%' ESCAPE '\';

-- Codes of one concept, one row per code with every relation that states it.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_codes(db, concept) AS TABLE
    SELECT code, any_value(prefix) AS prefix, any_value(local_id) AS local_id,
           list(DISTINCT relation ORDER BY relation) AS relations
    FROM dcs.dcs_semsql_mappings(db)
    WHERE id = concept
    GROUP BY code
    ORDER BY prefix, code;

-- Deprecated (obsolete) terms with their replacement (IAO:0100001) and
-- `consider` suggestions.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_deprecated(db) AS TABLE
    SELECT subject AS id,
           any_value(coalesce(object, value)) FILTER (predicate = 'IAO:0100001') AS replaced_by,
           coalesce(list(DISTINCT coalesce(object, value)) FILTER (predicate = 'oio:consider'), [])
               AS consider
    FROM dcs.dcs_semsql_statements(db)
    WHERE predicate IN ('owl:deprecated', 'IAO:0100001', 'oio:consider')
      AND subject NOT LIKE '\_:%' ESCAPE '\'
    GROUP BY subject
    HAVING bool_or(predicate = 'owl:deprecated' AND lower(value) = 'true');

-- Asserted named superclasses (anonymous class expressions are excluded).
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_subclass_edges(db) AS TABLE
    SELECT subject AS id, object AS parent
    FROM dcs.dcs_semsql_statements(db)
    WHERE predicate = 'rdfs:subClassOf' AND object IS NOT NULL
      AND subject NOT LIKE '\_:%' ESCAPE '\' AND object NOT LIKE '\_:%' ESCAPE '\';

-- Entailed closure over `predicate` (default rdfs:subClassOf), excluding the
-- concept itself.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_ancestors(db, concept, predicate := 'rdfs:subClassOf') AS TABLE
    SELECT e.object AS id, l.label
    FROM dcs.dcs_semsql_entailed_edges(db) e
    LEFT JOIN dcs.dcs_semsql_labels(db) l ON l.id = e.object
    WHERE e.subject = concept AND e.predicate = predicate AND e.object <> concept
    ORDER BY e.object;

CREATE OR REPLACE MACRO dcs.main.dcs_semsql_descendants(db, concept, predicate := 'rdfs:subClassOf') AS TABLE
    SELECT e.subject AS id, l.label
    FROM dcs.dcs_semsql_entailed_edges(db) e
    LEFT JOIN dcs.dcs_semsql_labels(db) l ON l.id = e.subject
    WHERE e.object = concept AND e.predicate = predicate AND e.subject <> concept
    ORDER BY e.subject;

-- TRUE when `ancestor` subsumes `descendant` in the entailed closure. Every
-- concept subsumes itself.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_subsumes(db, ancestor, descendant, predicate := 'rdfs:subClassOf') AS
    ancestor = descendant OR EXISTS (
        SELECT 1 FROM dcs.dcs_semsql_entailed_edges(db) e
        WHERE e.subject = descendant AND e.object = ancestor AND e.predicate = predicate);

-- One row per declared class: label, definition, and deprecation.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_terms(db) AS TABLE
    WITH class AS (
        SELECT DISTINCT subject AS id FROM dcs.dcs_semsql_statements(db)
        WHERE predicate = 'rdf:type' AND object = 'owl:Class' AND subject NOT LIKE '\_:%' ESCAPE '\'
    )
    SELECT c.id, dcs.dcs_semsql_curie_prefix(c.id) AS prefix, l.label, d.definition,
           x.id IS NOT NULL AS deprecated
    FROM class c
    LEFT JOIN (SELECT id, any_value(label) AS label FROM dcs.dcs_semsql_labels(db) GROUP BY id) l USING (id)
    LEFT JOIN (SELECT id, any_value(definition) AS definition FROM dcs.dcs_semsql_definitions(db) GROUP BY id) d USING (id)
    LEFT JOIN dcs.dcs_semsql_deprecated(db) x USING (id);

-- Concept resolution. `text` matches, after dcs_semsql_normalize on both
-- sides, a label, a synonym of any scope, a concept id, or a mapped code.
-- One row per concept and match; best matches first (label, exact synonym,
-- id, code, related, narrow, broad synonym), deprecated concepts last.
CREATE OR REPLACE MACRO dcs.main.dcs_semsql_resolve(db, text) AS TABLE
    WITH query AS (SELECT dcs.dcs_semsql_normalize(text) AS q),
    hit AS (
        SELECT s.subject AS id,
               CASE s.predicate WHEN 'rdfs:label' THEN 'label'
                                WHEN 'oio:hasExactSynonym' THEN 'exact_synonym'
                                WHEN 'oio:hasBroadSynonym' THEN 'broad_synonym'
                                WHEN 'oio:hasNarrowSynonym' THEN 'narrow_synonym'
                                WHEN 'oio:hasRelatedSynonym' THEN 'related_synonym'
                                ELSE 'code' END AS match_kind,
               coalesce(s.object, s.value) AS matched_text
        FROM dcs.dcs_semsql_statements(db) s, query
        WHERE s.predicate IN ('rdfs:label', 'oio:hasExactSynonym', 'oio:hasBroadSynonym',
                              'oio:hasNarrowSynonym', 'oio:hasRelatedSynonym', 'oio:hasDbXref',
                              'skos:exactMatch', 'skos:closeMatch', 'skos:broadMatch',
                              'skos:narrowMatch', 'skos:relatedMatch')
          AND s.subject NOT LIKE '\_:%' ESCAPE '\'
          AND dcs.dcs_semsql_normalize(coalesce(s.object, s.value)) = query.q
        UNION
        SELECT s.subject, 'id', s.subject
        FROM dcs.dcs_semsql_statements(db) s, query
        WHERE s.predicate = 'rdfs:label' AND dcs.dcs_semsql_normalize(s.subject) = query.q
    ),
    label AS (
        SELECT id, any_value(label) AS label FROM dcs.dcs_semsql_labels(db)
        WHERE id IN (SELECT id FROM hit) GROUP BY id
    ),
    code AS (
        SELECT id, list(DISTINCT code ORDER BY code) AS codes FROM dcs.dcs_semsql_mappings(db)
        WHERE id IN (SELECT id FROM hit) GROUP BY id
    ),
    deprecated AS (
        SELECT DISTINCT subject AS id FROM dcs.dcs_semsql_statements(db)
        WHERE predicate = 'owl:deprecated' AND lower(value) = 'true' AND subject IN (SELECT id FROM hit)
    )
    SELECT h.id, l.label, h.match_kind, h.matched_text, d.id IS NOT NULL AS deprecated,
           coalesce(c.codes, []) AS codes
    FROM hit h
    LEFT JOIN label l USING (id)
    LEFT JOIN code c USING (id)
    LEFT JOIN deprecated d USING (id)
    ORDER BY d.id IS NOT NULL,
             list_position(['label', 'exact_synonym', 'id', 'code', 'related_synonym',
                            'narrow_synonym', 'broad_synonym'], h.match_kind),
             h.id, h.matched_text;
