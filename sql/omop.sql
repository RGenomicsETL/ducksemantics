-- OMOP CDM v5.4 bindings: clinical events with CURIEs for their concepts.
--
-- Read sql/code_systems.sql first. The macros take table names, so they work
-- on tables in any schema or attached database:
--
--   FROM dcs_omop_conditions(cdm.condition_occurrence, cdm.concept);
--
-- A concept's CURIE is the prefix of its vocabulary_id in dcs_code_systems
-- and its concept_code, for example SNOMED 22298006 -> SCTID:22298006. The
-- same coding from a FHIR resource gets the same CURIE. Concept id 0 (no
-- matching concept) and vocabularies missing from dcs_code_systems give a
-- NULL CURIE.

-- CURIE prefix of an OMOP vocabulary_id; NULL when dcs_code_systems lacks it.
CREATE OR REPLACE MACRO dcs_omop_prefix(vocabulary) AS
(SELECT prefix FROM dcs_code_systems WHERE omop_vocabulary_id = vocabulary);

CREATE OR REPLACE MACRO dcs_omop_vocabularies(vocabulary) AS TABLE
SELECT v.vocabulary_id, v.vocabulary_name, s.prefix, s.fhir_system
FROM query_table(vocabulary) AS v
LEFT JOIN dcs_code_systems AS s ON s.omop_vocabulary_id = v.vocabulary_id;

CREATE OR REPLACE MACRO dcs_omop_concepts(concept) AS TABLE
SELECT c.concept_id, c.concept_name, c.domain_id, c.vocabulary_id,
       c.concept_class_id, c.standard_concept, c.concept_code,
       s.prefix, s.fhir_system,
       dcs_curie(s.prefix, c.concept_code) AS curie
FROM query_table(concept) AS c
LEFT JOIN dcs_code_systems AS s ON s.omop_vocabulary_id = c.vocabulary_id;

-- `concept_*` columns describe condition_concept_id (the standard concept);
-- `source_*` columns describe condition_source_concept_id.
CREATE OR REPLACE MACRO dcs_omop_conditions(condition_occurrence, concept) AS TABLE
SELECT o.condition_occurrence_id, o.person_id, o.visit_occurrence_id,
       o.condition_start_date, o.condition_end_date,
       o.condition_concept_id AS concept_id,
       c.concept_name, c.vocabulary_id, c.concept_code, c.prefix, c.curie,
       o.condition_source_value AS source_value,
       o.condition_source_concept_id AS source_concept_id,
       sc.curie AS source_curie
FROM query_table(condition_occurrence) AS o
LEFT JOIN dcs_omop_concepts(concept) AS c  ON c.concept_id  = o.condition_concept_id
LEFT JOIN dcs_omop_concepts(concept) AS sc ON sc.concept_id = o.condition_source_concept_id;

-- The unit keeps its UCUM CURIE (UCUM:mg/dL) from unit_concept_id and the
-- unit text as recorded in unit_source_value.
CREATE OR REPLACE MACRO dcs_omop_measurements(measurement, concept) AS TABLE
SELECT m.measurement_id, m.person_id, m.visit_occurrence_id,
       m.measurement_date, m.measurement_datetime,
       m.measurement_concept_id AS concept_id,
       c.concept_name, c.vocabulary_id, c.concept_code, c.prefix, c.curie,
       m.value_as_number,
       m.value_as_concept_id, v.curie AS value_curie,
       m.unit_concept_id, u.concept_code AS unit_code, u.curie AS unit_curie,
       m.unit_source_value,
       m.range_low, m.range_high,
       m.measurement_source_value AS source_value,
       m.measurement_source_concept_id AS source_concept_id,
       sc.curie AS source_curie
FROM query_table(measurement) AS m
LEFT JOIN dcs_omop_concepts(concept) AS c  ON c.concept_id  = m.measurement_concept_id
LEFT JOIN dcs_omop_concepts(concept) AS v  ON v.concept_id  = m.value_as_concept_id
LEFT JOIN dcs_omop_concepts(concept) AS u  ON u.concept_id  = m.unit_concept_id
LEFT JOIN dcs_omop_concepts(concept) AS sc ON sc.concept_id = m.measurement_source_concept_id;

CREATE OR REPLACE MACRO dcs_omop_drug_exposures(drug_exposure, concept) AS TABLE
SELECT d.drug_exposure_id, d.person_id, d.visit_occurrence_id,
       d.drug_exposure_start_date, d.drug_exposure_end_date,
       d.drug_concept_id AS concept_id,
       c.concept_name, c.vocabulary_id, c.concept_code, c.prefix, c.curie,
       d.quantity, d.days_supply, d.sig,
       d.drug_source_value AS source_value,
       d.drug_source_concept_id AS source_concept_id,
       sc.curie AS source_curie
FROM query_table(drug_exposure) AS d
LEFT JOIN dcs_omop_concepts(concept) AS c  ON c.concept_id  = d.drug_concept_id
LEFT JOIN dcs_omop_concepts(concept) AS sc ON sc.concept_id = d.drug_source_concept_id;
