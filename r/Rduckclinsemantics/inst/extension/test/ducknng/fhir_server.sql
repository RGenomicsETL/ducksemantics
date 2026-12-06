-- End to end: examples/fhir-server.sql serves the FHIR fixture on
-- 127.0.0.1 with an OS-assigned port; sql/fhir_client.sql reads it back.
-- test/run.sh installs ducknng and duckclinsemantics into a private
-- extension directory before this script.
.read examples/fhir-server.sql
.read sql/fhir_client.sql
.mode list
.headers off

SELECT CASE WHEN getvariable('fhir_base') LIKE 'http://127.0.0.1:%/fhir'
            AND getvariable('fhir_base') NOT LIKE 'http://127.0.0.1:0/%'
            THEN 'ok' ELSE error('server base ' || getvariable('fhir_base')) END;

-- GET /metadata
SELECT CASE WHEN (SELECT resource_type FROM dcs_fhir_fetch(getvariable('fhir_base') || '/metadata'))
                 = 'CapabilityStatement'
            THEN 'ok' ELSE error('metadata') END;

-- GET /{type}/{id}, then flattening of the reply.
CREATE TABLE remote_patient AS FROM dcs_fhir_fetch(getvariable('fhir_base') || '/Patient/pat-2');
SELECT CASE WHEN (SELECT (id, gender, birth_date) FROM dcs_fhir_patients(remote_patient))
                 = ('pat-2', 'male', DATE '1971-11-02')
            THEN 'ok' ELSE error('read patient') END;

-- Unknown ids give 404 with an OperationOutcome.
SELECT CASE WHEN (SELECT (status, json_extract_string(body_text, '$.resourceType'))
                  FROM ducknng_ncurl(getvariable('fhir_base') || '/Patient/nope', 'GET', NULL, NULL, 10000, 0::UBIGINT))
                 = (404, 'OperationOutcome')
            THEN 'ok' ELSE error('read unknown id') END;

-- GET /{type}?code=... returns a searchset Bundle; its entries become rows.
CREATE TABLE remote_conditions AS
FROM dcs_fhir_search(getvariable('fhir_base'), 'Condition',
                     'code=' || url_encode('http://snomed.info/sct|22298006,http://hl7.org/fhir/sid/icd-10-cm|I10'));
SELECT CASE WHEN (SELECT list((id, patient_id, curie) ORDER BY id) FROM dcs_fhir_conditions(remote_conditions))
                 = [('cond-1', 'pat-1', 'SCTID:22298006'), ('cond-4', 'pat-2', 'ICD10CM:I10')]
            THEN 'ok' ELSE error('search conditions') END;

CREATE TABLE remote_observations AS
FROM dcs_fhir_search(getvariable('fhir_base'), 'Observation', 'code=' || url_encode('http://loinc.org|2160-0'));
SELECT CASE WHEN (SELECT list((id, value_quantity, unit_curie) ORDER BY id) FROM dcs_fhir_observations(remote_observations))
                 = [('obs-1', 1.1, 'UCUM:mg/dL'), ('obs-4', 0.9, 'UCUM:mg/dL')]
            THEN 'ok' ELSE error('search observations') END;

-- Resources served over HTTP equal the NDJSON they came from.
SELECT CASE WHEN (SELECT count(*) FROM remote_conditions AS r JOIN fhir AS f USING (resource_type, id)
                  WHERE r.resource::VARCHAR = f.resource::VARCHAR) = 2
            THEN 'ok' ELSE error('round trip') END;

-- Bundle fullUrls carry the server address from the Host header.
SELECT CASE WHEN (SELECT json_extract_string(body_text, '$.entry[0].fullUrl')
                  FROM ducknng_ncurl(getvariable('fhir_base') || '/MedicationRequest', 'GET', NULL, NULL, 10000, 0::UBIGINT))
                 = getvariable('fhir_base') || '/MedicationRequest/medrx-1'
            THEN 'ok' ELSE error('bundle fullUrl') END;

SELECT CASE WHEN ducknng_stop_server('dcs_fhir') THEN 'ok' ELSE error('stop server') END;
SELECT CASE WHEN (SELECT count(*) FROM ducknng_list_servers() WHERE name = 'dcs_fhir') = 0
            THEN 'ok' ELSE error('server still listed') END;
