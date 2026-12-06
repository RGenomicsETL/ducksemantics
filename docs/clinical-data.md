# Clinical data: FHIR and OMOP bindings

FHIR R4 resources and OMOP CDM v5.4 tables become DuckDB rows whose codes
carry a CURIE, `prefix:code`. A SNOMED CT code from a FHIR Condition and the
same code from an OMOP CONDITION_OCCURRENCE get the same CURIE, and that CURIE
joins ontology cross-references such as Mondo `oio:hasDbXref` values without
rewriting.

The bindings are DuckDB SQL macros in five files. They do not need the
`duckclinsemantics` extension. The FHIR server example loads it next to
ducknng.

| File | Contents | Needs |
|---|---|---|
| `sql/code_systems.sql` | `dcs_code_systems` table, `dcs_curie()` | — |
| `sql/fhir.sql` | NDJSON and Bundle readers, `dcs_fhir_codings`, per-type tables | `code_systems.sql` |
| `sql/omop.sql` | OMOP concept, condition, measurement and drug macros | `code_systems.sql` |
| `sql/fhir_rest.sql` | FHIR REST response values for HTTP route handlers | `fhir.sql` |
| `sql/fhir_client.sql` | FHIR REST client over `ducknng_ncurl` | `fhir.sql`, ducknng loaded |

Read them with the DuckDB CLI `.read` command from the repository root. The
examples below use the synthetic fixtures in `test/data/fhir` and
`test/data/omop`. All patients, codes and values in them are invented.

## Code systems

`dcs_code_systems` names each code system three ways: the CURIE prefix, the
FHIR system URI, and the OMOP `vocabulary_id`.

| prefix | FHIR system | OMOP vocabulary_id |
|---|---|---|
| `SCTID` | `http://snomed.info/sct` | `SNOMED` |
| `ICD10CM` | `http://hl7.org/fhir/sid/icd-10-cm` | `ICD10CM` |
| `icd10who` | `http://hl7.org/fhir/sid/icd-10` | `ICD10` |
| `ICD9CM` | `http://hl7.org/fhir/sid/icd-9-cm` | `ICD9CM` |
| `LOINC` | `http://loinc.org` | `LOINC` |
| `RXNORM` | `http://www.nlm.nih.gov/research/umls/rxnorm` | `RxNorm` |
| `UCUM` | `http://unitsofmeasure.org` | `UCUM` |
| `ATC` | `http://www.whocc.no/atc` | `ATC` |
| `CVX` | `http://hl7.org/fhir/sid/cvx` | `CVX` |
| `NDC` | `http://hl7.org/fhir/sid/ndc` | `NDC` |
| `CPT` | `http://www.ama-assn.org/go/cpt` | `CPT4` |

The SNOMED CT and ICD prefixes are the ones the SemanticSQL Mondo database
uses in its cross-references. A code system missing from the table keeps its
system and code, with a NULL prefix and CURIE. Add one with an ordinary
`INSERT INTO dcs_code_systems`; reading `sql/code_systems.sql` again keeps
local rows.

## FHIR

`dcs_fhir_resources(path)` reads bulk-export NDJSON into rows of
`(resource_type, id, resource JSON)`. `path` is anything `read_json_objects`
accepts: a file, a glob, or a list. `dcs_fhir_bundle_resources(bundle)` gives
the same rows for the entries of a Bundle. Every other FHIR macro takes the
name of a table with these columns.

```sql
.read sql/code_systems.sql
.read sql/fhir.sql
.read sql/omop.sql
CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
```

`dcs_fhir_codings(resources)` returns every Coding of every CodeableConcept,
nested ones included. `element` is the JSON path of the CodeableConcept
without array indexes; `path` keeps them.

```sql
SELECT resource_type, element, system, code, curie
FROM dcs_fhir_codings(fhir)
WHERE resource_id IN ('cond-1', 'obs-3')
ORDER BY resource_id, path, coding_index;
```

```
┌───────────────┬────────────────────┬────────────────────────────────────────────────────────────┬─────────────────────┬────────────────┐
│ resource_type │      element       │                           system                           │        code         │     curie      │
│    varchar    │      varchar       │                          varchar                           │       varchar       │    varchar     │
├───────────────┼────────────────────┼────────────────────────────────────────────────────────────┼─────────────────────┼────────────────┤
│ Condition     │ category           │ http://terminology.hl7.org/CodeSystem/condition-category   │ encounter-diagnosis │ NULL           │
│ Condition     │ clinicalStatus     │ http://terminology.hl7.org/CodeSystem/condition-clinical   │ active              │ NULL           │
│ Condition     │ code               │ http://snomed.info/sct                                     │ 22298006            │ SCTID:22298006 │
│ Condition     │ code               │ http://hl7.org/fhir/sid/icd-10-cm                          │ I21.9               │ ICD10CM:I21.9  │
│ Condition     │ verificationStatus │ http://terminology.hl7.org/CodeSystem/condition-ver-status │ confirmed           │ NULL           │
│ Observation   │ category           │ http://terminology.hl7.org/CodeSystem/observation-category │ vital-signs         │ NULL           │
│ Observation   │ code               │ http://loinc.org                                           │ 85354-9             │ LOINC:85354-9  │
│ Observation   │ component.code     │ http://loinc.org                                           │ 8480-6              │ LOINC:8480-6   │
│ Observation   │ component.code     │ http://loinc.org                                           │ 8462-4              │ LOINC:8462-4   │
└───────────────┴────────────────────┴────────────────────────────────────────────────────────────┴─────────────────────┴────────────────┘
```

A bare Coding that is not inside a CodeableConcept, such as `Encounter.class`,
is not in `dcs_fhir_codings`; `dcs_fhir_encounters` returns it as
`class_system` and `class_code`.

### Per-type tables

| Macro | One row per |
|---|---|
| `dcs_fhir_patients(resources)` | Patient |
| `dcs_fhir_conditions(resources)` | Condition |
| `dcs_fhir_observations(resources)` | Observation |
| `dcs_fhir_observation_components(resources)` | Observation.component |
| `dcs_fhir_medication_requests(resources)` | MedicationRequest |
| `dcs_fhir_encounters(resources)` | Encounter |

The coded column of each table comes from the first Coding of the main
CodeableConcept (`code`, `medicationCodeableConcept`, `type[0]`). Use
`dcs_fhir_codings` to see every Coding. References become local ids
(`patient_id`, `encounter_id`). FHIR dates can be partial (`2019`,
`2019-06`): each date keeps its text and gets a DATE or TIMESTAMPTZ column that
is NULL when the text has no full day or time.

```sql
SELECT id, patient_id, clinical_status, curie, code_text, onset, onset_date
FROM dcs_fhir_conditions(fhir) ORDER BY id;
```

```
┌─────────┬────────────┬─────────────────┬────────────────┬─────────────────────┬──────────────────────┬────────────┐
│   id    │ patient_id │ clinical_status │     curie      │      code_text      │        onset         │ onset_date │
│ varchar │  varchar   │     varchar     │    varchar     │       varchar       │       varchar        │    date    │
├─────────┼────────────┼─────────────────┼────────────────┼─────────────────────┼──────────────────────┼────────────┤
│ cond-1  │ pat-1      │ active          │ SCTID:22298006 │ Heart attack        │ 2024-02-10T08:30:00Z │ 2024-02-10 │
│ cond-2  │ pat-2      │ active          │ SCTID:44054006 │ NULL                │ 2019-06-01           │ 2019-06-01 │
│ cond-3  │ pat-3      │ active          │ SCTID:38341003 │ High blood pressure │ 2023-09-15           │ 2023-09-15 │
│ cond-4  │ pat-2      │ resolved        │ ICD10CM:I10    │ NULL                │ 2015-01-20           │ 2015-01-20 │
└─────────┴────────────┴─────────────────┴────────────────┴─────────────────────┴──────────────────────┴────────────┘
```

Observation quantities keep the human-readable unit (`value_unit`) and the
coded unit (`unit_system`, `unit_code`, `unit_curie`). Coded values have
`value_curie`.

```sql
SELECT id, curie, value_quantity, value_unit, unit_curie, value_curie
FROM dcs_fhir_observations(fhir) ORDER BY id;
```

```
┌─────────┬───────────────┬────────────────┬────────────┬────────────┬───────────────┐
│   id    │     curie     │ value_quantity │ value_unit │ unit_curie │  value_curie  │
│ varchar │    varchar    │     double     │  varchar   │  varchar   │    varchar    │
├─────────┼───────────────┼────────────────┼────────────┼────────────┼───────────────┤
│ obs-1   │ LOINC:2160-0  │            1.1 │ mg/dL      │ UCUM:mg/dL │ NULL          │
│ obs-2   │ LOINC:4548-4  │            7.2 │ %          │ UCUM:%     │ NULL          │
│ obs-3   │ LOINC:85354-9 │           NULL │ NULL       │ NULL       │ NULL          │
│ obs-4   │ LOINC:2160-0  │            0.9 │ mg/dL      │ UCUM:mg/dL │ NULL          │
│ obs-5   │ LOINC:72166-2 │           NULL │ NULL       │ NULL       │ SCTID:8517006 │
└─────────┴───────────────┴────────────────┴────────────┴────────────┴───────────────┘
```

The blood-pressure panel `obs-3` has its values in components:

```sql
SELECT observation_id, curie, value_quantity, unit_curie
FROM dcs_fhir_observation_components(fhir);
```

```
┌────────────────┬──────────────┬────────────────┬─────────────┐
│ observation_id │    curie     │ value_quantity │ unit_curie  │
│    varchar     │   varchar    │     double     │   varchar   │
├────────────────┼──────────────┼────────────────┼─────────────┤
│ obs-3          │ LOINC:8462-4 │           91.0 │ UCUM:mm[Hg] │
│ obs-3          │ LOINC:8480-6 │          142.0 │ UCUM:mm[Hg] │
└────────────────┴──────────────┴────────────────┴─────────────┘
```

## OMOP

The OMOP macros take table names, so the CDM can live in any schema or
attached database. `dcs_omop_concepts(concept)` adds the prefix, FHIR system
and CURIE to each concept. `dcs_omop_conditions`, `dcs_omop_measurements` and
`dcs_omop_drug_exposures` take the event table and the concept table. They
return the CURIE of the standard concept (`curie`) and of the source concept
(`source_curie`). Measurements also return `unit_curie` and `value_curie`.
Concept id 0 gives NULL CURIEs.

```sql
CREATE SCHEMA cdm;
CREATE TABLE cdm.concept AS FROM read_csv('test/data/omop/concept.csv');
CREATE TABLE cdm.condition_occurrence AS FROM read_csv('test/data/omop/condition_occurrence.csv');
CREATE TABLE cdm.measurement AS FROM read_csv('test/data/omop/measurement.csv');
SELECT condition_occurrence_id, person_id, vocabulary_id, concept_code, curie, source_value, source_curie
FROM dcs_omop_conditions(cdm.condition_occurrence, cdm.concept)
ORDER BY condition_occurrence_id;
```

```
┌─────────────────────────┬───────────┬───────────────┬──────────────┬────────────────┬───────────────┬───────────────┐
│ condition_occurrence_id │ person_id │ vocabulary_id │ concept_code │     curie      │ source_value  │ source_curie  │
│          int64          │   int64   │    varchar    │   varchar    │    varchar     │    varchar    │    varchar    │
├─────────────────────────┼───────────┼───────────────┼──────────────┼────────────────┼───────────────┼───────────────┤
│                     101 │         1 │ SNOMED        │ 22298006     │ SCTID:22298006 │ I21.9         │ ICD10CM:I21.9 │
│                     102 │         2 │ SNOMED        │ 44054006     │ SCTID:44054006 │ E11.9         │ ICD10CM:E11.9 │
│                     103 │         3 │ SNOMED        │ 38341003     │ SCTID:38341003 │ I10           │ ICD10CM:I10   │
│                     104 │         2 │ NULL          │ NULL         │ NULL           │ essential htn │ NULL          │
└─────────────────────────┴───────────┴───────────────┴──────────────┴────────────────┴───────────────┴───────────────┘
```

FHIR and OMOP rows join on CURIEs. Here, lab results from the two sources
match on code, value and UCUM unit:

```sql
SELECT f.id AS fhir_id, m.measurement_id, f.curie, f.value_quantity, f.unit_curie
FROM dcs_fhir_observations(fhir) AS f
JOIN dcs_omop_measurements(cdm.measurement, cdm.concept) AS m
  ON m.curie = f.curie AND m.unit_curie = f.unit_curie AND m.value_as_number = f.value_quantity
ORDER BY f.id;
```

```
┌─────────┬────────────────┬──────────────┬────────────────┬────────────┐
│ fhir_id │ measurement_id │    curie     │ value_quantity │ unit_curie │
│ varchar │     int64      │   varchar    │     double     │  varchar   │
├─────────┼────────────────┼──────────────┼────────────────┼────────────┤
│ obs-1   │            201 │ LOINC:2160-0 │            1.1 │ UCUM:mg/dL │
│ obs-2   │            202 │ LOINC:4548-4 │            7.2 │ UCUM:%     │
│ obs-4   │            203 │ LOINC:2160-0 │            0.9 │ UCUM:mg/dL │
└─────────┴────────────────┴──────────────┴────────────────┴────────────┘
```

The real OMOP vocabulary tables from Athena are untested; the fixture uses
invented concept ids in the local range (2 000 000 000 and up).

## Joining an ontology

The CURIEs join SemanticSQL cross-references directly. With the Mondo
database attached through the DuckDB `sqlite` extension:

```sql
LOAD sqlite;
ATTACH '/root/.cache/dcs/semsql/mondo.db' AS mondo (TYPE sqlite, READ_ONLY);
SELECT c.resource_id, c.curie, x.subject AS mondo_id, l.value AS mondo_label
FROM dcs_fhir_codings(fhir) AS c
JOIN mondo.statements AS x ON x.predicate = 'oio:hasDbXref' AND x.value = c.curie
JOIN mondo.statements AS l ON l.subject = x.subject AND l.predicate = 'rdfs:label'
WHERE c.resource_type = 'Condition'
ORDER BY c.resource_id, c.curie;
```

```
┌─────────────┬────────────────┬───────────────┬─────────────────────────────┐
│ resource_id │     curie      │   mondo_id    │         mondo_label         │
│   varchar   │    varchar     │    varchar    │           varchar           │
├─────────────┼────────────────┼───────────────┼─────────────────────────────┤
│ cond-1      │ ICD10CM:I21.9  │ MONDO:0004781 │ acute myocardial infarction │
│ cond-1      │ SCTID:22298006 │ MONDO:0005068 │ myocardial infarction       │
│ cond-2      │ SCTID:44054006 │ MONDO:0005148 │ type 2 diabetes mellitus    │
│ cond-3      │ SCTID:38341003 │ MONDO:0005044 │ hypertensive disorder       │
└─────────────┴────────────────┴───────────────┴─────────────────────────────┘
```

Mondo has no cross-reference for `ICD10CM:I10` or `icd10who:I10`, so the
hypertension coded only in ICD-10 (`cond-4`) has no match.

## FHIR REST server

`examples/fhir-server.sql` serves a table of FHIR resources over HTTP with the
[ducknng](https://github.com/sounkou-bioinfo/ducknng) extension. It loads
ducknng and duckclinsemantics, reads NDJSON into the table `fhir`, stores
its codings in `fhir_codings`, starts a ducknng server, and registers three
routes:

| Request | Reply |
|---|---|
| `GET {base}/metadata` | CapabilityStatement |
| `GET {base}/{type}/{id}` | the resource, or 404 with an OperationOutcome |
| `GET {base}/{type}?code={token}` | searchset Bundle |

Each route handler is one SQL statement over the macros of
`sql/fhir_rest.sql`. These macros return a `STRUCT(status, content_type,
body_text)`; the handler expands it into the one-row response ducknng expects.
They are scalar macros because DuckDB table macros do not accept subquery
arguments such as `ducknng_http_path_param('id')`.

```sql
SELECT ducknng_register_http_route_pattern('dcs_fhir', 'GET', 'template', '/fhir/{type}/{id}',
    'SELECT r.* FROM (SELECT dcs_fhir_http_read(''fhir'', ducknng_http_path_param(''type''),
                                                ducknng_http_path_param(''id'')) AS r)');
```

Run it from the repository root after installing both extensions once:

```sql
INSTALL '/root/ducknng/build/release/ducknng.duckdb_extension';
INSTALL 'build/duckclinsemantics.duckdb_extension';
.read examples/fhir-server.sql
```

```
┌─────────────────────────────┐
│          fhir_base          │
│           varchar           │
├─────────────────────────────┤
│ http://127.0.0.1:33243/fhir │
└─────────────────────────────┘
```

By default the server listens on 127.0.0.1 at a port the OS assigns, and
serves `test/data/fhir/*.ndjson`. Set the variables `fhir_listen` and
`fhir_ndjson` before `.read` to change them. The server lives as long as the
DuckDB process; `SELECT ducknng_stop_server('dcs_fhir')` stops it.

```sql
.mode line
SELECT status, body_text
FROM ducknng_ncurl(getvariable('fhir_base') || '/metadata', 'GET', NULL, NULL, 10000, 0::UBIGINT);
```

```
   status = 200
body_text = {"resourceType":"CapabilityStatement","status":"active","date":"2026-12-06","kind":"instance","fhirVersion":"4.0.1","format":["application/fhir+json"],"rest":[{"mode":"server","resource":[{"type":"Condition","interaction":[{"code":"read"},{"code":"search-type"}],"searchParam":[{"name":"code","type":"token"}]},{"type":"Encounter","interaction":[{"code":"read"},{"code":"search-type"}]},{"type":"MedicationRequest","interaction":[{"code":"read"},{"code":"search-type"}],"searchParam":[{"name":"code","type":"token"}]},{"type":"Observation","interaction":[{"code":"read"},{"code":"search-type"}],"searchParam":[{"name":"code","type":"token"}]},{"type":"Patient","interaction":[{"code":"read"},{"code":"search-type"}]}]}]}
```

```sql
SELECT status, body_text
FROM ducknng_ncurl(getvariable('fhir_base') || '/Patient/nope', 'GET', NULL, NULL, 10000, 0::UBIGINT);
```

```
   status = 404
body_text = {"resourceType":"OperationOutcome","issue":[{"severity":"error","code":"not-found","diagnostics":"Patient/nope is not known"}]}
```

### Search

Search supports one parameter, `code`, a FHIR token:

| Token | Matches |
|---|---|
| `22298006` | the code in any system |
| `http://snomed.info/sct\|22298006` | the code in that system |
| `\|I10` | the code in a Coding without a system |
| `http://hl7.org/fhir/sid/icd-10-cm\|` | any code in that system |
| `a,b` | either token |

It matches the Codings of `code`, or of `medicationCodeableConcept` for
MedicationRequest. Component codes do not match. Without `code`, the Bundle
holds every resource of the type. The server ignores other parameters. All
matches come in one Bundle page, and entry `fullUrl`s use the request's
`Host` header.

```sql
SELECT body_text
FROM ducknng_ncurl(getvariable('fhir_base') || '/MedicationRequest?code='
                   || url_encode('http://www.nlm.nih.gov/research/umls/rxnorm|860975'),
                   'GET', NULL, NULL, 10000, 0::UBIGINT);
```

```
body_text = {"resourceType":"Bundle","type":"searchset","total":1,"entry":[{"fullUrl":"http://127.0.0.1:33679/fhir/MedicationRequest/medrx-1","resource":{"resourceType":"MedicationRequest","id":"medrx-1","status":"active","intent":"order","medicationCodeableConcept":{"coding":[{"system":"http://www.nlm.nih.gov/research/umls/rxnorm","code":"860975","display":"24 HR metformin hydrochloride 500 MG Extended Release Oral Tablet"}],"text":"Metformin ER 500 mg"},"subject":{"reference":"Patient/pat-2"},"encounter":{"reference":"Encounter/enc-2"},"authoredOn":"2024-03-05","reasonReference":[{"reference":"Condition/cond-2"}],"dosageInstruction":[{"text":"1 tablet by mouth once daily with evening meal","doseAndRate":[{"doseQuantity":{"value":500,"unit":"mg","system":"http://unitsofmeasure.org","code":"mg"}}]}]},"search":{"mode":"match"}}]}
```

## FHIR REST client

`sql/fhir_client.sql` reads FHIR replies into the same
`(resource_type, id, resource)` rows as NDJSON, so the flattening macros apply
unchanged. Load ducknng before reading it.

- `dcs_fhir_fetch(url)` returns one resource.
- `dcs_fhir_search(base_url, type, query)` returns the entries of a searchset
  Bundle. `query` is the encoded query string without `?`, or NULL.

Both raise an error for any reply other than HTTP 200 with JSON. The search
reads the first page and does not follow `next` links. Store the rows in a
table before you flatten them, because the flattening macros take table names:

```sql
.read sql/fhir_client.sql
CREATE TABLE icd10cm_conditions AS
FROM dcs_fhir_search(getvariable('fhir_base'), 'Condition',
                     'code=' || url_encode('http://hl7.org/fhir/sid/icd-10-cm|'));
SELECT id, patient_id, curie, code_display
FROM dcs_fhir_conditions(icd10cm_conditions)
ORDER BY id;
```

```
┌─────────┬────────────┬────────────────┬──────────────────────────────────┐
│   id    │ patient_id │     curie      │           code_display           │
│ varchar │  varchar   │    varchar     │             varchar              │
├─────────┼────────────┼────────────────┼──────────────────────────────────┤
│ cond-1  │ pat-1      │ SCTID:22298006 │ Myocardial infarction            │
│ cond-2  │ pat-2      │ SCTID:44054006 │ Diabetes mellitus type 2         │
│ cond-4  │ pat-2      │ ICD10CM:I10    │ Essential (primary) hypertension │
└─────────┴────────────┴────────────────┴──────────────────────────────────┘
```

`examples/fhir-client.sql` runs a longer client session against
`getvariable('fhir_base')`.

## Tests

`make test` runs `test/sql/fhir.sql`, `test/sql/omop.sql` and
`test/sql/fhir_rest.sql` offline. Two more tests run when their inputs are
named:

| Variable | Test |
|---|---|
| `DCS_MONDO_DB` | `test/mondo/fhir_mondo.sql`: FHIR and OMOP CURIEs join Mondo cross-references; needs the DuckDB `sqlite` extension installed |
| `DCS_DUCKNNG_EXTENSION` | `test/ducknng/fhir_server.sql`: starts `examples/fhir-server.sql` on 127.0.0.1, queries it with the client macros, checks the rows, and stops it |

```sh
DCS_MONDO_DB=/root/.cache/dcs/semsql/mondo.db \
DCS_DUCKNNG_EXTENSION=/root/ducknng/build/release/ducknng.duckdb_extension \
make test DUCKDB=/tmp/capi-probe/cli/x/duckdb
```

## Limits

- Only FHIR R4 JSON. The server has no XML, `_format`, paging, `_include`,
  `_count`, or search parameters other than `code`. It does not write
  resources.
- The server has no authentication or TLS. It is for a trusted local
  network. ducknng can serve HTTPS with a TLS configuration; that setup is
  untested here.
- FHIR R5, US Core profiles, extensions and `contained` resources have no
  special columns. Their JSON stays in `resource`, and their codings appear in
  `dcs_fhir_codings`.
- The OMOP macros cover CONDITION_OCCURRENCE, MEASUREMENT, DRUG_EXPOSURE,
  CONCEPT and VOCABULARY. Tests use a small invented fixture, not an Athena
  vocabulary release.
