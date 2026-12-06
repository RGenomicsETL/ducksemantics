-- A FHIR R4 REST client in DuckDB SQL over ducknng.
--
-- Run from the repository root with a FHIR base URL in the variable
-- fhir_base, for example in the same session as examples/fhir-server.sql:
--
--   duckdb -unsigned -cmd ".read examples/fhir-server.sql" \
--                    -cmd ".read examples/fhir-client.sql"
--
-- The searches read Bundles over HTTP into rows of (resource_type, id,
-- resource) and flatten them with the same macros as local NDJSON.

LOAD ducknng;

.read sql/code_systems.sql
.read sql/fhir.sql
.read sql/fhir_client.sql

-- Conditions coded as myocardial infarction in SNOMED CT, or as
-- hypertension in ICD-10-CM.
CREATE OR REPLACE TABLE remote_conditions AS
FROM dcs_fhir_search(getvariable('fhir_base'), 'Condition',
                     'code=' || url_encode('http://snomed.info/sct|22298006,http://hl7.org/fhir/sid/icd-10-cm|I10'));

SELECT id, patient_id, curie, code_display, onset_date
FROM dcs_fhir_conditions(remote_conditions)
ORDER BY id;

-- Creatinine results with their UCUM units.
CREATE OR REPLACE TABLE remote_observations AS
FROM dcs_fhir_search(getvariable('fhir_base'), 'Observation',
                     'code=' || url_encode('http://loinc.org|2160-0'));

SELECT id, patient_id, curie, value_quantity, unit_curie
FROM dcs_fhir_observations(remote_observations)
ORDER BY id;

-- One resource by id.
CREATE OR REPLACE TABLE remote_patient AS
FROM dcs_fhir_fetch(getvariable('fhir_base') || '/Patient/pat-1');

SELECT id, gender, birth_date
FROM dcs_fhir_patients(remote_patient);
