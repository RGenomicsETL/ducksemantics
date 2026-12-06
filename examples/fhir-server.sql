-- A FHIR R4 REST server in DuckDB SQL over ducknng.
--
-- Run from the repository root after installing both extensions once:
--
--   INSTALL '/path/to/ducknng.duckdb_extension';
--   INSTALL 'build/duckclinsemantics.duckdb_extension';
--
--   duckdb -unsigned -cmd ".read examples/fhir-server.sql"
--
-- Two variables, set before .read, change the defaults:
--   fhir_ndjson  NDJSON files to serve  (default 'test/data/fhir/*.ndjson')
--   fhir_listen  ducknng listen URL     (default port 0: the OS picks a port)
--
-- The server answers
--   GET {base}/metadata             CapabilityStatement
--   GET {base}/{type}/{id}          one resource, or 404 OperationOutcome
--   GET {base}/{type}?code={token}  searchset Bundle
-- where {base} is the value of getvariable('fhir_base'). The server runs
-- while this DuckDB process lives; SELECT ducknng_stop_server('dcs_fhir')
-- stops it.

LOAD ducknng;
LOAD duckclinsemantics;

.read sql/code_systems.sql
.read sql/fhir.sql
.read sql/fhir_rest.sql

CREATE OR REPLACE TABLE fhir AS
FROM dcs_fhir_resources(coalesce(getvariable('fhir_ndjson'), 'test/data/fhir/*.ndjson'));
CREATE OR REPLACE TABLE fhir_codings AS FROM dcs_fhir_codings(fhir);

SELECT ducknng_start_server('dcs_fhir',
                            coalesce(getvariable('fhir_listen'), 'http://127.0.0.1:0/_ducknng'),
                            1, 16777216, 300000, 0::UBIGINT) AS started;

-- Route handlers run on ducknng's own connection, so they read the
-- persistent tables above by name. The Host header of the request gives the
-- base of every Bundle entry fullUrl.
SELECT ducknng_register_http_route_pattern('dcs_fhir', 'GET', 'exact', '/fhir/metadata',
    'SELECT r.* FROM (SELECT dcs_fhir_http_metadata(''fhir'', ''fhir_codings'') AS r)') AS metadata_route;

SELECT ducknng_register_http_route_pattern('dcs_fhir', 'GET', 'template', '/fhir/{type}/{id}',
    'SELECT r.* FROM (SELECT dcs_fhir_http_read(''fhir'', ducknng_http_path_param(''type''),
                                                ducknng_http_path_param(''id'')) AS r)') AS read_route;

SELECT ducknng_register_http_route_pattern('dcs_fhir', 'GET', 'template', '/fhir/{type}',
    'SELECT r.* FROM (SELECT dcs_fhir_http_search(''fhir'', ''fhir_codings'', ducknng_http_path_param(''type''),
                                                  ducknng_http_query_param(''code''),
                                                  ''http://'' || ducknng_http_header(''Host'') || ''/fhir'') AS r)') AS search_route;

SET VARIABLE fhir_base = (
    SELECT regexp_replace(listen, '/_ducknng$', '') || '/fhir'
    FROM ducknng_list_servers() WHERE name = 'dcs_fhir');

SELECT getvariable('fhir_base') AS fhir_base;
