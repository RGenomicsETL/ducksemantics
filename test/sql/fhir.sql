-- FHIR R4 NDJSON bindings over the synthetic fixture in test/data/fhir.
.read sql/code_systems.sql
.read sql/fhir.sql
SET TimeZone = 'UTC';

CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
SELECT CASE WHEN (SELECT list(resource_type || '=' || n ORDER BY resource_type)
                  FROM (SELECT resource_type, count(*) AS n FROM fhir GROUP BY ALL))
                 = ['Condition=4', 'Encounter=2', 'MedicationRequest=1', 'Observation=5', 'Patient=3']
            THEN 'ok' ELSE error('fhir resource counts') END;

-- Every Coding, including nested component codes and a value code.
CREATE TABLE codings AS FROM dcs_fhir_codings(fhir);
SELECT CASE WHEN (SELECT count(*) FROM codings) = 33 THEN 'ok'
       ELSE error('fhir coding count ' || (SELECT count(*) FROM codings)) END;
SELECT CASE WHEN (SELECT list(curie ORDER BY curie) FROM codings
                  WHERE resource_type = 'Condition' AND element = 'code')
                 = ['ICD10CM:E11.9', 'ICD10CM:I10', 'ICD10CM:I21.9',
                    'SCTID:22298006', 'SCTID:38341003', 'SCTID:44054006', 'icd10who:I10']
            THEN 'ok' ELSE error('fhir condition code curies') END;
SELECT CASE WHEN (SELECT list(code ORDER BY code) FROM codings
                  WHERE resource_id = 'obs-3' AND element = 'component.code') = ['8462-4', '8480-6']
            AND (SELECT any_value(path) FROM codings
                 WHERE resource_id = 'obs-3' AND code = '8462-4') = 'component[1].code'
            THEN 'ok' ELSE error('fhir nested component codings') END;
SELECT CASE WHEN (SELECT curie FROM codings
                  WHERE resource_id = 'obs-5' AND element = 'valueCodeableConcept') = 'SCTID:8517006'
            THEN 'ok' ELSE error('fhir value codeable concept') END;
-- Systems outside dcs_code_systems keep system and code with a NULL CURIE.
SELECT CASE WHEN (SELECT count(*) FROM codings WHERE prefix IS NULL AND system IS NOT NULL
                  AND system LIKE 'http://terminology.hl7.org/%') = 14
            AND (SELECT count(*) FROM codings WHERE prefix IS NULL AND curie IS NOT NULL) = 0
            THEN 'ok' ELSE error('fhir unmapped systems') END;

SELECT CASE WHEN (SELECT list((id, gender, birth_date, given_names) ORDER BY id) FROM dcs_fhir_patients(fhir))
                 = [('pat-1', 'female', DATE '1958-03-14', ['Awa']),
                    ('pat-2', 'male', DATE '1971-11-02', ['Moussa', 'Ibrahim']),
                    ('pat-3', 'female', DATE '1990-07-21', ['Fanta'])]
            AND (SELECT deceased FROM dcs_fhir_patients(fhir) WHERE id = 'pat-1') = false
            THEN 'ok' ELSE error('fhir patients') END;

CREATE TABLE conditions AS FROM dcs_fhir_conditions(fhir);
SELECT CASE WHEN (SELECT list((id, patient_id, encounter_id, clinical_status, curie, onset_date) ORDER BY id)
                  FROM conditions)
                 = [('cond-1', 'pat-1', 'enc-1', 'active', 'SCTID:22298006', DATE '2024-02-10'),
                    ('cond-2', 'pat-2', 'enc-2', 'active', 'SCTID:44054006', DATE '2019-06-01'),
                    ('cond-3', 'pat-3', NULL, 'active', 'SCTID:38341003', DATE '2023-09-15'),
                    ('cond-4', 'pat-2', NULL, 'resolved', 'ICD10CM:I10', DATE '2015-01-20')]
            AND (SELECT abatement_date FROM conditions WHERE id = 'cond-4') = DATE '2016-04-02'
            AND (SELECT code_text FROM conditions WHERE id = 'cond-1') = 'Heart attack'
            THEN 'ok' ELSE error('fhir conditions') END;

-- Quantities keep their UCUM unit; coded values keep their CURIE.
CREATE TABLE observations AS FROM dcs_fhir_observations(fhir);
SELECT CASE WHEN (SELECT list((id, curie, value_quantity, unit_curie) ORDER BY id) FROM observations
                  WHERE value_quantity IS NOT NULL)
                 = [('obs-1', 'LOINC:2160-0', 1.1, 'UCUM:mg/dL'),
                    ('obs-2', 'LOINC:4548-4', 7.2, 'UCUM:%'),
                    ('obs-4', 'LOINC:2160-0', 0.9, 'UCUM:mg/dL')]
            AND (SELECT effective_at FROM observations WHERE id = 'obs-1') = TIMESTAMPTZ '2024-02-10 09:15:00+00'
            AND (SELECT (effective_at, effective_date) FROM observations WHERE id = 'obs-5')
                = (NULL::TIMESTAMPTZ, DATE '2024-02-10')
            AND (SELECT (value_curie, component_count) FROM observations WHERE id = 'obs-5') = ('SCTID:8517006', 0)
            AND (SELECT interpretation FROM observations WHERE id = 'obs-4') = 'N'
            THEN 'ok' ELSE error('fhir observations') END;
SELECT CASE WHEN (SELECT list((observation_id, curie, value_quantity, unit_curie) ORDER BY component_index)
                  FROM dcs_fhir_observation_components(fhir))
                 = [('obs-3', 'LOINC:8480-6', 142.0, 'UCUM:mm[Hg]'),
                    ('obs-3', 'LOINC:8462-4', 91.0, 'UCUM:mm[Hg]')]
            THEN 'ok' ELSE error('fhir observation components') END;

SELECT CASE WHEN (SELECT (id, patient_id, curie, authored_date, code_text) FROM dcs_fhir_medication_requests(fhir))
                 = ('medrx-1', 'pat-2', 'RXNORM:860975', DATE '2024-03-05', 'Metformin ER 500 mg')
            THEN 'ok' ELSE error('fhir medication requests') END;

SELECT CASE WHEN (SELECT list((id, class_code, type_curie, end_at - start_at) ORDER BY id) FROM dcs_fhir_encounters(fhir))
                 = [('enc-1', 'EMER', 'SCTID:50849002', INTERVAL '4 days 3 hours'),
                    ('enc-2', 'AMB', 'SCTID:185349003', INTERVAL '45 minutes')]
            THEN 'ok' ELSE error('fhir encounters') END;

-- References: relative, absolute with history, and to another type.
SELECT CASE WHEN dcs_fhir_ref_id('Patient/pat-1', 'Patient') = 'pat-1'
            AND dcs_fhir_ref_id('https://example.org/fhir/Patient/p9/_history/2', 'Patient') = 'p9'
            AND dcs_fhir_ref_id('Group/g1', 'Patient') IS NULL
            THEN 'ok' ELSE error('fhir reference ids') END;
-- Partial dates keep their text and give no DATE.
SELECT CASE WHEN dcs_fhir_date('2019-06') IS NULL AND dcs_fhir_date('2019-06-03T10:00:00Z') = DATE '2019-06-03'
            AND dcs_fhir_instant('2019-06-03') IS NULL
            THEN 'ok' ELSE error('fhir partial dates') END;

-- Bundle entries become the same rows as NDJSON lines.
SELECT CASE WHEN (SELECT list(resource_type || '/' || id ORDER BY id) FROM dcs_fhir_bundle_resources(
                    '{"resourceType":"Bundle","type":"collection","entry":[
                       {"resource":{"resourceType":"Patient","id":"b1"}},
                       {"resource":{"resourceType":"Condition","id":"b2"}}]}'))
                 = ['Patient/b1', 'Condition/b2']
            THEN 'ok' ELSE error('fhir bundle resources') END;

-- Reading the code systems again keeps local rows.
INSERT INTO dcs_code_systems VALUES ('LOCAL', 'urn:dcs:test:local', NULL, 'Local test codes');
.read sql/code_systems.sql
SELECT CASE WHEN (SELECT count(*) FROM dcs_code_systems) = 12 THEN 'ok'
       ELSE error('code systems reread') END;
