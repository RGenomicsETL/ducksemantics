-- FHIR R4 REST client in SQL over ducknng_ncurl.
--
-- Load ducknng before reading this file: the macros bind ducknng_ncurl when
-- they are created. Read sql/fhir.sql too; its flattening macros take the
-- rows these macros return.
--
-- Both macros return rows (resource_type, id, resource), the shape of
-- dcs_fhir_resources(), and raise an error for any reply other than
-- HTTP 200 with a JSON body. The search follows no `next` links: it returns
-- the entries of the first page.

-- One resource by URL, for example base || '/Patient/pat-1'.
CREATE OR REPLACE MACRO dcs_fhir_fetch(url, timeout_ms := 10000) AS TABLE
SELECT resource ->> 'resourceType' AS resource_type,
       resource ->> 'id'           AS id,
       resource
FROM (SELECT CASE WHEN ok AND status = 200 AND json_valid(body_text)
                  THEN body_text::JSON
                  ELSE error('dcs_fhir_fetch: GET ' || url || ' gave HTTP ' ||
                             coalesce(status::VARCHAR, 'no reply') || ': ' ||
                             coalesce(error, left(body_text, 300), ''))
             END AS resource
      FROM ducknng_ncurl(url, 'GET',
                         '[{"name":"Accept","value":"application/fhir+json"}]',
                         NULL, timeout_ms, 0::UBIGINT));

-- Search one resource type. `query` is the encoded query string without
-- '?', for example 'code=' || url_encode('http://loinc.org|2160-0'), or NULL
-- for every resource of the type.
CREATE OR REPLACE MACRO dcs_fhir_search(base_url, type_name, query, timeout_ms := 10000) AS TABLE
SELECT resource_type, id, resource
FROM dcs_fhir_bundle_resources((
    SELECT CASE WHEN resource ->> 'resourceType' = 'Bundle' THEN resource
                ELSE error('dcs_fhir_search: reply is a ' ||
                           coalesce(resource ->> 'resourceType', 'non-FHIR document') ||
                           ', not a Bundle')
           END
    FROM dcs_fhir_fetch(base_url || '/' || type_name ||
                        CASE WHEN query IS NULL THEN '' ELSE '?' || query END,
                        timeout_ms := timeout_ms)));
