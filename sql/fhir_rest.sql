-- FHIR R4 REST responses as SQL values.
--
-- Read sql/code_systems.sql and sql/fhir.sql first. Each dcs_fhir_http_*
-- macro returns a STRUCT(status, content_type, body_text). Expanded with
-- `.*`, it is the one-row response shape of a ducknng HTTP route handler:
--
--   SELECT ducknng_register_http_route_pattern('fhir', 'GET', 'template',
--       '/fhir/{type}/{id}',
--       'SELECT r.* FROM (SELECT dcs_fhir_http_read(''fhir'',
--            ducknng_http_path_param(''type''), ducknng_http_path_param(''id'')) AS r)');
--
-- The macros are scalar so that their arguments can be subqueries such as
-- ducknng_http_path_param(); table macros reject subquery arguments.
--
-- The macros themselves do not need ducknng. They take table names:
-- `resources` has (resource_type, id, resource) as from dcs_fhir_resources(),
-- and `codings` holds the rows of dcs_fhir_codings() over the same resources.
-- Materialize the codings once; every search reads them.
--
-- Search supports one parameter, `code`, as a FHIR token: `code`,
-- `system|code`, `|code` (a coding without a system) or `system|` (any code
-- in the system). Commas separate alternatives. It matches the Coding of the
-- resource's `code` element, or `medicationCodeableConcept` for
-- MedicationRequest. A searchset Bundle holds every match in one page.

CREATE OR REPLACE MACRO dcs_fhir_operation_outcome(severity, issue_code, diagnostics) AS
json_object('resourceType', 'OperationOutcome',
            'issue', json_array(json_object('severity', severity,
                                            'code', issue_code,
                                            'diagnostics', diagnostics)));

-- Resource JSON for (type, id); NULL when no such resource exists.
CREATE OR REPLACE MACRO dcs_fhir_read(resources, type_name, resource_id) AS
(SELECT any_value(resource) FROM query_table(resources)
 WHERE resource_type = type_name AND id = resource_id);

-- Searchset Bundle JSON for the resources of one type whose search code
-- matches a FHIR token; a NULL token matches every resource of the type.
-- `base_url` is the service base, for example 'http://127.0.0.1:8080/fhir';
-- entries get fullUrl base_url/type/id.
CREATE OR REPLACE MACRO dcs_fhir_searchset(resources, codings, type_name, token, base_url) AS
(SELECT CASE WHEN count(*) = 0
             THEN json_object('resourceType', 'Bundle', 'type', 'searchset', 'total', 0)
             ELSE json_object('resourceType', 'Bundle', 'type', 'searchset',
                              'total', count(*),
                              'entry', list(json_object('fullUrl', base_url || '/' || type_name || '/' || r.id,
                                                        'resource', r.resource,
                                                        'search', json_object('mode', 'match'))
                                            ORDER BY r.id))
        END
 FROM query_table(resources) AS r
 WHERE r.resource_type = type_name
   AND (token IS NULL OR r.id IN (
        SELECT c.resource_id
        FROM query_table(codings) AS c,
             (SELECT unnest(string_split(token, ',')) AS t) AS a
        WHERE c.resource_type = type_name
          AND c.element IN ('code', 'medicationCodeableConcept')
          AND (nullif(CASE WHEN contains(a.t, '|') THEN substr(a.t, strpos(a.t, '|') + 1) ELSE a.t END, '') IS NULL
               OR c.code = CASE WHEN contains(a.t, '|') THEN substr(a.t, strpos(a.t, '|') + 1) ELSE a.t END)
          AND (NOT contains(a.t, '|')
               OR (split_part(a.t, '|', 1) = '' AND c.system IS NULL)
               OR c.system = split_part(a.t, '|', 1)))));

-- Minimal CapabilityStatement: read and search-type for every resource type
-- in `resources`, with the `code` search parameter where it applies.
CREATE OR REPLACE MACRO dcs_fhir_capability_statement(resources, codings) AS
(SELECT json_object(
     'resourceType', 'CapabilityStatement',
     'status', 'active',
     'date', strftime(current_date, '%Y-%m-%d'),
     'kind', 'instance',
     'fhirVersion', '4.0.1',
     'format', json_array('application/fhir+json'),
     'rest', json_array(json_object(
         'mode', 'server',
         'resource', list(
             CASE WHEN searchable
                  THEN json_object('type', resource_type,
                                   'interaction', json_array(json_object('code', 'read'),
                                                             json_object('code', 'search-type')),
                                   'searchParam', json_array(json_object('name', 'code', 'type', 'token')))
                  ELSE json_object('type', resource_type,
                                   'interaction', json_array(json_object('code', 'read'),
                                                             json_object('code', 'search-type')))
             END ORDER BY resource_type))))
 FROM (SELECT DISTINCT r.resource_type,
              r.resource_type IN (SELECT c.resource_type FROM query_table(codings) AS c
                                  WHERE c.element IN ('code', 'medicationCodeableConcept')) AS searchable
       FROM query_table(resources) AS r));

CREATE OR REPLACE MACRO dcs_fhir_http_metadata(resources, codings) AS
{'status': 200,
 'content_type': 'application/fhir+json',
 'body_text': dcs_fhir_capability_statement(resources, codings)::VARCHAR};

-- 200 with the resource, or 404 with an OperationOutcome. Path parameters
-- arrive percent-encoded and are decoded here.
CREATE OR REPLACE MACRO dcs_fhir_http_read(resources, type_name, resource_id) AS
{'status': CASE WHEN dcs_fhir_read(resources, url_decode(type_name), url_decode(resource_id)) IS NULL
                THEN 404 ELSE 200 END,
 'content_type': 'application/fhir+json',
 'body_text': coalesce(dcs_fhir_read(resources, url_decode(type_name), url_decode(resource_id)),
                       dcs_fhir_operation_outcome('error', 'not-found',
                           url_decode(type_name) || '/' || url_decode(resource_id) || ' is not known'))::VARCHAR};

-- True when `resources` holds at least one resource of the type.
CREATE OR REPLACE MACRO dcs_fhir_serves(resources, type_name) AS
EXISTS (SELECT 1 FROM query_table(resources) WHERE resource_type = type_name);

-- 200 with a searchset Bundle, or 404 when `resources` holds no resource of
-- the type.
CREATE OR REPLACE MACRO dcs_fhir_http_search(resources, codings, type_name, token, base_url) AS
{'status': CASE WHEN dcs_fhir_serves(resources, url_decode(type_name)) THEN 200 ELSE 404 END,
 'content_type': 'application/fhir+json',
 'body_text': CASE WHEN dcs_fhir_serves(resources, url_decode(type_name))
                   THEN dcs_fhir_searchset(resources, codings, url_decode(type_name), token, base_url)
                   ELSE dcs_fhir_operation_outcome('error', 'not-supported',
                            'resource type ' || url_decode(type_name) || ' is not served')
              END::VARCHAR};
