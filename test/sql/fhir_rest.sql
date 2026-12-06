-- FHIR REST response macros, without a server.
.read sql/code_systems.sql
.read sql/fhir.sql
.read sql/fhir_rest.sql

CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
CREATE TABLE fhir_codings AS FROM dcs_fhir_codings(fhir);

CREATE MACRO search_ids(type_name, token) AS (
    SELECT (r.status, json_extract_string(r.body_text, '$.entry[*].resource.id'))
    FROM (SELECT dcs_fhir_http_search('fhir', 'fhir_codings', type_name, token, 'http://h/fhir') AS r));

SELECT CASE WHEN search_ids('Condition', 'http://snomed.info/sct|22298006') = (200, ['cond-1'])
            THEN 'ok' ELSE error('search system|code') END;
SELECT CASE WHEN search_ids('Condition', 'I10') = (200, ['cond-3', 'cond-4'])
            THEN 'ok' ELSE error('search code in any system') END;
SELECT CASE WHEN search_ids('Condition', 'http://hl7.org/fhir/sid/icd-10-cm|') = (200, ['cond-1', 'cond-2', 'cond-4'])
            THEN 'ok' ELSE error('search system|') END;
SELECT CASE WHEN search_ids('Condition', '|I10') = (200, [])
            THEN 'ok' ELSE error('search |code') END;
SELECT CASE WHEN search_ids('Condition', 'http://snomed.info/sct|44054006,http://hl7.org/fhir/sid/icd-10|I10')
                 = (200, ['cond-2', 'cond-3'])
            THEN 'ok' ELSE error('search alternatives') END;
SELECT CASE WHEN search_ids('Observation', NULL) = (200, ['obs-1', 'obs-2', 'obs-3', 'obs-4', 'obs-5'])
            THEN 'ok' ELSE error('search without token') END;
-- Component codes are not the Observation code.
SELECT CASE WHEN search_ids('Observation', '8480-6') = (200, [])
            THEN 'ok' ELSE error('search ignores component codes') END;
SELECT CASE WHEN search_ids('MedicationRequest', 'http://www.nlm.nih.gov/research/umls/rxnorm|860975')
                 = (200, ['medrx-1'])
            THEN 'ok' ELSE error('search medication code') END;
SELECT CASE WHEN (SELECT (r.status, r.body_text::JSON ->> '$.issue[0].code')
                  FROM (SELECT dcs_fhir_http_search('fhir', 'fhir_codings', 'Procedure', NULL, 'http://h/fhir') AS r))
                 = (404, 'not-supported')
            THEN 'ok' ELSE error('search unknown type') END;

-- Bundle shape.
SELECT CASE WHEN (SELECT json_extract_string(r.body_text, '$.entry[0].fullUrl') = 'http://h/fhir/Condition/cond-1'
                     AND json_extract_string(r.body_text, '$.type') = 'searchset'
                     AND json_extract(r.body_text, '$.total')::INTEGER = 1
                     AND json_extract_string(r.body_text, '$.entry[0].search.mode') = 'match'
                     AND r.content_type = 'application/fhir+json'
                  FROM (SELECT dcs_fhir_http_search('fhir', 'fhir_codings', 'Condition', '22298006', 'http://h/fhir') AS r))
            THEN 'ok' ELSE error('searchset bundle') END;
SELECT CASE WHEN dcs_fhir_searchset('fhir', 'fhir_codings', 'Encounter', 'nothing', 'http://h/fhir')
                 = '{"resourceType":"Bundle","type":"searchset","total":0}'
            THEN 'ok' ELSE error('empty searchset') END;

-- Read decodes percent-encoded path parameters.
SELECT CASE WHEN (SELECT (r.status, r.body_text::JSON ->> 'id')
                  FROM (SELECT dcs_fhir_http_read('fhir', 'Patient', 'pat%2D2') AS r)) = (200, 'pat-2')
            AND (SELECT (r.status, r.body_text::JSON ->> '$.issue[0].diagnostics')
                 FROM (SELECT dcs_fhir_http_read('fhir', 'Patient', 'nope') AS r))
                = (404, 'Patient/nope is not known')
            THEN 'ok' ELSE error('read') END;

-- CapabilityStatement lists each served type; `code` search where it applies.
SELECT CASE WHEN (SELECT list(t ->> 'type' ORDER BY t ->> 'type')
                  FROM (SELECT unnest(json_extract(r.body_text, '$.rest[0].resource[*]')) AS t
                        FROM (SELECT dcs_fhir_http_metadata('fhir', 'fhir_codings') AS r)))
                 = ['Condition', 'Encounter', 'MedicationRequest', 'Observation', 'Patient']
            AND (SELECT json_extract_string(r.body_text, '$.rest[0].resource[*].searchParam[0].name')
                 FROM (SELECT dcs_fhir_http_metadata('fhir', 'fhir_codings') AS r))
                = ['code', 'code', 'code']
            THEN 'ok' ELSE error('capability statement') END;
