-- FHIR R4 bindings: bulk-export NDJSON as DuckDB rows.
--
-- Read sql/code_systems.sql first. Every macro below takes `resources`, the
-- name of a table or view with the columns (resource_type, id, resource JSON)
-- that dcs_fhir_resources() and dcs_fhir_bundle_resources() return. One
-- resources table can hold NDJSON files, server replies, or both:
--
--   CREATE TABLE fhir AS FROM dcs_fhir_resources('export/*.ndjson');
--   FROM dcs_fhir_conditions(fhir);
--   FROM dcs_fhir_codings(fhir);
--
-- FHIR date and dateTime values may be partial ('2019', '2019-06'). Each
-- such element appears twice: as the original VARCHAR and as a DATE or
-- TIMESTAMPTZ column that is NULL when the value has no full day or time.

-- One row per resource from NDJSON files. `path` is anything
-- read_json_objects accepts: a file, a glob, or a list of files.
CREATE OR REPLACE MACRO dcs_fhir_resources(path) AS TABLE
SELECT json ->> 'resourceType' AS resource_type,
       json ->> 'id'           AS id,
       json                    AS resource
FROM read_json_objects(path, format = 'newline_delimited');

-- One row per entry resource of a FHIR Bundle (searchset, collection, ...).
CREATE OR REPLACE MACRO dcs_fhir_bundle_resources(bundle) AS TABLE
SELECT resource ->> 'resourceType' AS resource_type,
       resource ->> 'id'           AS id,
       resource
FROM (SELECT unnest(json_extract(bundle::JSON, '$.entry[*].resource')) AS resource);

-- Local id of a reference such as 'Patient/pat-1' or an absolute URL ending
-- in 'Patient/pat-1/_history/2'; NULL when the reference targets another type.
CREATE OR REPLACE MACRO dcs_fhir_ref_id(reference, resource_type) AS
nullif(regexp_extract(reference,
                      '(?:^|/)' || resource_type || '/([^/]+)(?:/_history/[^/]+)?$', 1), '');

CREATE OR REPLACE MACRO dcs_fhir_date(value) AS
CASE WHEN length(value) >= 10 THEN try_cast(left(value, 10) AS DATE) END;

CREATE OR REPLACE MACRO dcs_fhir_instant(value) AS
CASE WHEN length(value) > 10 THEN try_cast(value AS TIMESTAMPTZ) END;

-- Every Coding inside every CodeableConcept of every resource, including
-- nested ones such as Observation.component.code. `element` is the JSON path
-- of the CodeableConcept without array indexes; `path` keeps the indexes.
-- `prefix` and `curie` are NULL for systems missing from dcs_code_systems.
CREATE OR REPLACE MACRO dcs_fhir_codings(resources) AS TABLE
WITH coding_arrays AS (
    SELECT r.resource_type,
           r.id AS resource_id,
           t.path,
           t.value AS codings
    FROM query_table(resources) AS r, json_tree(r.resource) AS t
    WHERE t.key = 'coding' AND t.type = 'ARRAY'
), codings AS (
    SELECT resource_type, resource_id, path,
           i.coding_index,
           json_extract(codings, '$[' || i.coding_index || ']') AS coding
    FROM coding_arrays,
         range(json_array_length(codings)::BIGINT) AS i(coding_index)
)
SELECT c.resource_type,
       c.resource_id,
       regexp_replace(regexp_replace(c.path, '\[[0-9]+\]', '', 'g'), '^\$\.?', '') AS element,
       substr(c.path, 3) AS path,
       c.coding_index::INTEGER AS coding_index,
       c.coding ->> 'system'  AS system,
       c.coding ->> 'code'    AS code,
       c.coding ->> 'display' AS display,
       s.prefix,
       dcs_curie(s.prefix, c.coding ->> 'code') AS curie
FROM codings AS c
LEFT JOIN dcs_code_systems AS s ON s.fhir_system = json_extract_string(c.coding, 'system');

-- CURIE prefix of a FHIR code-system URI; NULL when dcs_code_systems lacks it.
CREATE OR REPLACE MACRO dcs_fhir_prefix(system_uri) AS
(SELECT prefix FROM dcs_code_systems WHERE fhir_system = system_uri);

-- First Coding of the CodeableConcept at `path` (a JSON path) as a struct
-- with the CodeableConcept text, the code system prefix, and the CURIE.
CREATE OR REPLACE MACRO dcs_fhir_first_coding(resource, path) AS {
    'system':  json_extract_string(resource, path || '.coding[0].system'),
    'code':    json_extract_string(resource, path || '.coding[0].code'),
    'display': json_extract_string(resource, path || '.coding[0].display'),
    'text':    json_extract_string(resource, path || '.text'),
    'prefix':  dcs_fhir_prefix(json_extract_string(resource, path || '.coding[0].system')),
    'curie':   dcs_curie(dcs_fhir_prefix(json_extract_string(resource, path || '.coding[0].system')),
                         json_extract_string(resource, path || '.coding[0].code'))
};

CREATE OR REPLACE MACRO dcs_fhir_patients(resources) AS TABLE
SELECT id,
       resource ->> '$.identifier[0].system' AS identifier_system,
       resource ->> '$.identifier[0].value'  AS identifier_value,
       resource ->> '$.name[0].family'       AS family_name,
       json_extract_string(resource, '$.name[0].given[*]') AS given_names,
       resource ->> 'gender'                 AS gender,
       resource ->> 'birthDate'              AS birth,
       dcs_fhir_date(resource ->> 'birthDate') AS birth_date,
       try_cast(resource ->> 'deceasedBoolean' AS BOOLEAN) AS deceased,
       resource ->> 'deceasedDateTime'       AS deceased_at
FROM query_table(resources)
WHERE resource_type = 'Patient';

CREATE OR REPLACE MACRO dcs_fhir_conditions(resources) AS TABLE
SELECT id,
       dcs_fhir_ref_id(resource ->> '$.subject.reference', 'Patient')     AS patient_id,
       dcs_fhir_ref_id(resource ->> '$.encounter.reference', 'Encounter') AS encounter_id,
       resource ->> '$.clinicalStatus.coding[0].code'      AS clinical_status,
       resource ->> '$.verificationStatus.coding[0].code'  AS verification_status,
       resource ->> '$.category[0].coding[0].code'         AS category,
       c.system AS code_system, c.code, c.display AS code_display, c.text AS code_text,
       c.prefix, c.curie,
       resource ->> 'onsetDateTime'                AS onset,
       dcs_fhir_date(resource ->> 'onsetDateTime') AS onset_date,
       resource ->> 'abatementDateTime'                AS abatement,
       dcs_fhir_date(resource ->> 'abatementDateTime') AS abatement_date,
       resource ->> 'recordedDate'                AS recorded,
       dcs_fhir_date(resource ->> 'recordedDate') AS recorded_date
FROM (SELECT resource, id, dcs_fhir_first_coding(resource, '$.code') AS c
      FROM query_table(resources)
      WHERE resource_type = 'Condition');

-- Value columns follow Observation.value[x]: a Quantity keeps its value,
-- its human-readable unit, and its coded unit (UCUM when system is UCUM).
CREATE OR REPLACE MACRO dcs_fhir_observations(resources) AS TABLE
SELECT id,
       dcs_fhir_ref_id(resource ->> '$.subject.reference', 'Patient')     AS patient_id,
       dcs_fhir_ref_id(resource ->> '$.encounter.reference', 'Encounter') AS encounter_id,
       resource ->> 'status'                        AS status,
       resource ->> '$.category[0].coding[0].code'  AS category,
       c.system AS code_system, c.code, c.display AS code_display, c.text AS code_text,
       c.prefix, c.curie,
       resource ->> 'effectiveDateTime'                   AS effective,
       dcs_fhir_instant(resource ->> 'effectiveDateTime') AS effective_at,
       dcs_fhir_date(resource ->> 'effectiveDateTime')    AS effective_date,
       try_cast(resource ->> '$.valueQuantity.value' AS DOUBLE) AS value_quantity,
       resource ->> '$.valueQuantity.unit'   AS value_unit,
       resource ->> '$.valueQuantity.system' AS unit_system,
       resource ->> '$.valueQuantity.code'   AS unit_code,
       dcs_fhir_prefix(resource ->> '$.valueQuantity.system') AS unit_prefix,
       dcs_curie(dcs_fhir_prefix(resource ->> '$.valueQuantity.system'),
                 resource ->> '$.valueQuantity.code') AS unit_curie,
       v.curie AS value_curie,
       v.display AS value_display,
       resource ->> 'valueString' AS value_string,
       try_cast(resource ->> 'valueBoolean' AS BOOLEAN) AS value_boolean,
       resource ->> '$.interpretation[0].coding[0].code' AS interpretation,
       coalesce(json_array_length(resource -> 'component'), 0)::INTEGER AS component_count
FROM (SELECT resource, id,
             dcs_fhir_first_coding(resource, '$.code') AS c,
             dcs_fhir_first_coding(resource, '$.valueCodeableConcept') AS v
      FROM query_table(resources)
      WHERE resource_type = 'Observation');

-- One row per Observation.component, such as the systolic and diastolic
-- parts of a blood-pressure panel.
CREATE OR REPLACE MACRO dcs_fhir_observation_components(resources) AS TABLE
WITH components AS (
    SELECT id AS observation_id,
           dcs_fhir_ref_id(resource ->> '$.subject.reference', 'Patient') AS patient_id,
           i.component_index::INTEGER AS component_index,
           json_extract(resource, '$.component[' || i.component_index || ']') AS component
    FROM query_table(resources),
         range(coalesce(json_array_length(resource -> 'component'), 0)::BIGINT) AS i(component_index)
    WHERE resource_type = 'Observation'
)
SELECT observation_id, patient_id, component_index,
       c.system AS code_system, c.code, c.display AS code_display,
       c.prefix, c.curie,
       try_cast(component ->> '$.valueQuantity.value' AS DOUBLE) AS value_quantity,
       component ->> '$.valueQuantity.unit'   AS value_unit,
       component ->> '$.valueQuantity.system' AS unit_system,
       component ->> '$.valueQuantity.code'   AS unit_code,
       dcs_fhir_prefix(component ->> '$.valueQuantity.system') AS unit_prefix,
       dcs_curie(dcs_fhir_prefix(component ->> '$.valueQuantity.system'),
                 component ->> '$.valueQuantity.code') AS unit_curie
FROM (SELECT *, dcs_fhir_first_coding(component, '$.code') AS c FROM components);

CREATE OR REPLACE MACRO dcs_fhir_medication_requests(resources) AS TABLE
SELECT id,
       dcs_fhir_ref_id(resource ->> '$.subject.reference', 'Patient')     AS patient_id,
       dcs_fhir_ref_id(resource ->> '$.encounter.reference', 'Encounter') AS encounter_id,
       resource ->> 'status' AS status,
       resource ->> 'intent' AS intent,
       c.system AS code_system, c.code, c.display AS code_display, c.text AS code_text,
       c.prefix, c.curie,
       dcs_fhir_ref_id(resource ->> '$.medicationReference.reference', 'Medication') AS medication_id,
       resource ->> 'authoredOn'                AS authored,
       dcs_fhir_date(resource ->> 'authoredOn') AS authored_date,
       resource ->> '$.dosageInstruction[0].text' AS dosage_text
FROM (SELECT resource, id,
             dcs_fhir_first_coding(resource, '$.medicationCodeableConcept') AS c
      FROM query_table(resources)
      WHERE resource_type = 'MedicationRequest');

CREATE OR REPLACE MACRO dcs_fhir_encounters(resources) AS TABLE
SELECT id,
       dcs_fhir_ref_id(resource ->> '$.subject.reference', 'Patient') AS patient_id,
       resource ->> 'status'          AS status,
       resource ->> '$.class.system'  AS class_system,
       resource ->> '$.class.code'    AS class_code,
       c.system AS type_system, c.code AS type_code, c.display AS type_display,
       c.prefix AS type_prefix, c.curie AS type_curie,
       resource ->> '$.period.start'                   AS period_start,
       dcs_fhir_instant(resource ->> '$.period.start') AS start_at,
       resource ->> '$.period.end'                     AS period_end,
       dcs_fhir_instant(resource ->> '$.period.end')   AS end_at
FROM (SELECT resource, id,
             dcs_fhir_first_coding(resource, '$.type[0]') AS c
      FROM query_table(resources)
      WHERE resource_type = 'Encounter');
