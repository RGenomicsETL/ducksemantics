-- FHIR and OMOP CURIEs join Mondo database cross-references unchanged.
-- test/run.sh attaches the SemanticSQL Mondo database as `mondo`.
.read sql/code_systems.sql
.read sql/fhir.sql
.read sql/omop.sql

CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
CREATE TABLE concept AS FROM read_csv('test/data/omop/concept.csv');
CREATE TABLE condition_occurrence AS FROM read_csv('test/data/omop/condition_occurrence.csv');

CREATE TABLE xrefs AS
SELECT subject, value AS curie FROM mondo.statements WHERE predicate = 'oio:hasDbXref';

SELECT CASE WHEN (SELECT list((c.resource_id, c.curie, x.subject) ORDER BY c.resource_id, c.curie)
                  FROM dcs_fhir_codings(fhir) AS c JOIN xrefs AS x USING (curie)
                  WHERE c.resource_type = 'Condition')
                 = [('cond-1', 'ICD10CM:I21.9', 'MONDO:0004781'),
                    ('cond-1', 'SCTID:22298006', 'MONDO:0005068'),
                    ('cond-2', 'SCTID:44054006', 'MONDO:0005148'),
                    ('cond-3', 'SCTID:38341003', 'MONDO:0005044')]
            THEN 'ok' ELSE error('fhir conditions to mondo') END;

SELECT CASE WHEN (SELECT list((o.condition_occurrence_id, x.subject) ORDER BY o.condition_occurrence_id)
                  FROM dcs_omop_conditions(condition_occurrence, concept) AS o
                  JOIN xrefs AS x ON x.curie = o.curie)
                 = [(101, 'MONDO:0005068'), (102, 'MONDO:0005148'), (103, 'MONDO:0005044')]
            THEN 'ok' ELSE error('omop conditions to mondo') END;
