-- OMOP CDM v5.4 bindings over the invented fixture in test/data/omop, and
-- their agreement with the FHIR fixture in one (prefix, code) space.
.read sql/code_systems.sql
.read sql/omop.sql
.read sql/fhir.sql

CREATE SCHEMA cdm;
CREATE TABLE cdm.vocabulary AS FROM read_csv('test/data/omop/vocabulary.csv');
CREATE TABLE cdm.concept AS FROM read_csv('test/data/omop/concept.csv');
CREATE TABLE cdm.condition_occurrence AS FROM read_csv('test/data/omop/condition_occurrence.csv');
CREATE TABLE cdm.measurement AS FROM read_csv('test/data/omop/measurement.csv');
CREATE TABLE cdm.drug_exposure AS FROM read_csv('test/data/omop/drug_exposure.csv');

-- Vocabularies outside dcs_code_systems keep a NULL prefix.
SELECT CASE WHEN (SELECT list((vocabulary_id, prefix) ORDER BY vocabulary_id) FROM dcs_omop_vocabularies(cdm.vocabulary))
                 = [('ICD10CM', 'ICD10CM'), ('LOINC', 'LOINC'), ('Local', NULL),
                    ('RxNorm', 'RXNORM'), ('SNOMED', 'SCTID'), ('UCUM', 'UCUM')]
            THEN 'ok' ELSE error('omop vocabularies') END;

SELECT CASE WHEN (SELECT curie FROM dcs_omop_concepts(cdm.concept) WHERE concept_id = 2000000011) = 'ICD10CM:I21.9'
            AND (SELECT curie FROM dcs_omop_concepts(cdm.concept) WHERE concept_id = 2000000051) IS NULL
            THEN 'ok' ELSE error('omop concepts') END;

-- Standard concept and source concept each get a CURIE; concept 0 gets none.
SELECT CASE WHEN (SELECT list((condition_occurrence_id, curie, source_curie) ORDER BY condition_occurrence_id)
                  FROM dcs_omop_conditions(cdm.condition_occurrence, cdm.concept))
                 = [(101, 'SCTID:22298006', 'ICD10CM:I21.9'),
                    (102, 'SCTID:44054006', 'ICD10CM:E11.9'),
                    (103, 'SCTID:38341003', 'ICD10CM:I10'),
                    (104, NULL, NULL)]
            THEN 'ok' ELSE error('omop conditions') END;

SELECT CASE WHEN (SELECT list((measurement_id, curie, value_as_number, unit_curie, source_curie) ORDER BY measurement_id)
                  FROM dcs_omop_measurements(cdm.measurement, cdm.concept))
                 = [(201, 'LOINC:2160-0', 1.1, 'UCUM:mg/dL', NULL),
                    (202, 'LOINC:4548-4', 7.2, 'UCUM:%', NULL),
                    (203, 'LOINC:2160-0', 0.9, 'UCUM:mg/dL', NULL),
                    (204, NULL, 98.0, NULL, NULL)]
            AND (SELECT unit_source_value FROM dcs_omop_measurements(cdm.measurement, cdm.concept)
                 WHERE measurement_id = 204) = 'mg/dL'
            THEN 'ok' ELSE error('omop measurements') END;

SELECT CASE WHEN (SELECT (curie, days_supply) FROM dcs_omop_drug_exposures(cdm.drug_exposure, cdm.concept))
                 = ('RXNORM:860975', 30)
            THEN 'ok' ELSE error('omop drug exposures') END;

-- Every OMOP condition CURIE, standard or source, is also a FHIR Condition
-- coding, and FHIR and OMOP measurements agree on code, value and unit.
CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
SELECT CASE WHEN (SELECT count(*) FROM (
                    SELECT unnest([curie, source_curie]) AS c
                    FROM dcs_omop_conditions(cdm.condition_occurrence, cdm.concept)
                    WHERE curie IS NOT NULL) AS o
                  WHERE c NOT IN (SELECT curie FROM dcs_fhir_codings(fhir)
                                  WHERE resource_type = 'Condition' AND curie IS NOT NULL)) = 0
            THEN 'ok' ELSE error('omop and fhir condition curies') END;
SELECT CASE WHEN (SELECT list((f.id, m.measurement_id) ORDER BY f.id)
                  FROM dcs_fhir_observations(fhir) AS f
                  JOIN dcs_omop_measurements(cdm.measurement, cdm.concept) AS m
                    ON m.curie = f.curie AND m.unit_curie = f.unit_curie
                   AND m.value_as_number = f.value_quantity)
                 = [('obs-1', 201), ('obs-2', 202), ('obs-4', 203)]
            THEN 'ok' ELSE error('omop and fhir measurements') END;
