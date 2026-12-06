# SemanticSQL ontologies

DuckClinSemantics reads any [SemanticSQL](https://github.com/INCATools/semantic-sql)
ontology database in place. A SemanticSQL database is a SQLite file with a
`statements` triple table, an `entailed_edge` closure table and a `prefix`
table. Attach it with the DuckDB `sqlite` extension and pass its catalog name to
the `dcs_semsql_*` macros. Nothing is copied: every macro reads the attached
tables through `query_table()`.

## Load and attach

`LOAD duckclinsemantics` attaches an in-memory catalog named `dcs` and creates
the macros in it from `sql/semsql.sql`. Put `dcs.main` on the search path to call
them without the `dcs.` qualifier.

```sql
LOAD 'build/duckclinsemantics.duckdb_extension';
INSTALL sqlite;  -- once
LOAD sqlite;
ATTACH '/root/.cache/dcs/semsql/mondo.db' AS mondo (TYPE sqlite, READ_ONLY);
SET search_path = 'memory.main,dcs.main';
```

Ready-made databases are at `https://semanticsql.berkeleybop.io/<ontology>.db.gz`
(for example `mondo.db.gz`, `hp.db.gz`).

Why a separate `dcs` catalog:

- The `system` catalog rejects `CREATE MACRO` ("Cannot create entry in system
  catalog").
- `TEMP` macros belong to the connection that creates them. The extension
  creates its macros on the LOAD connection, so `TEMP` macros are not visible
  to the user's connection.
- Macros in the user's default database would be written into a database file
  when one is open.

An in-memory catalog holds no data, is visible to every connection of the
instance, and goes away with the instance. LOAD stops with an error if a
database attached as `dcs` is not in memory, so the macros never persist into a
user file. A read-only instance (`duckdb -readonly`, `access_mode =
'read_only'`) cannot attach an in-memory database; there LOAD succeeds without
the SQL macros.

The SQL files run without the extension as well. Read `sql/catalog.sql`, which
attaches the catalog, and then `sql/semsql.sql`:
`duckdb -cmd ".read sql/catalog.sql" -cmd ".read sql/semsql.sql"`.

## Concept resolution

`dcs_semsql_resolve(db, text)` returns one row per concept and match.

Normalisation, applied to the query and to every candidate string:
Unicode NFC, lower case, runs of white space collapsed to one space, and leading
and trailing white space removed. Accents and punctuation are kept, so
`'heart-attack'` does not match `'heart attack'`. Matching is exact equality
after normalisation; there is no stemming, fuzzy or partial matching.

Candidates and `match_kind`, in result order:

| match_kind | Source predicate |
|---|---|
| `label` | `rdfs:label` |
| `exact_synonym` | `oio:hasExactSynonym` |
| `id` | the concept CURIE itself |
| `code` | `oio:hasDbXref`, `skos:exactMatch`, `closeMatch`, `broadMatch`, `narrowMatch`, `relatedMatch` |
| `related_synonym` | `oio:hasRelatedSynonym` |
| `narrow_synonym` | `oio:hasNarrowSynonym` |
| `broad_synonym` | `oio:hasBroadSynonym` |

Deprecated concepts sort after all others. Columns: `id`, `label`,
`match_kind`, `matched_text`, `deprecated`, `codes` (all mapped codes of the
concept).

```sql
SELECT id, label, match_kind, matched_text, deprecated
FROM dcs_semsql_resolve('mondo', 'Heart attack');
```

```
┌───────────────┬───────────────────────┬───────────────┬──────────────┬────────────┐
│      id       │         label         │  match_kind   │ matched_text │ deprecated │
│    varchar    │        varchar        │    varchar    │   varchar    │  boolean   │
├───────────────┼───────────────────────┼───────────────┼──────────────┼────────────┤
│ MONDO:0005068 │ myocardial infarction │ exact_synonym │ heart attack │ false      │
└───────────────┴───────────────────────┴───────────────┴──────────────┴────────────┘
```

```sql
SELECT id, label, match_kind FROM dcs_semsql_resolve('mondo', 'myocardial infarction');
```

```
┌───────────────┬───────────────────────┬───────────────┐
│      id       │         label         │  match_kind   │
│    varchar    │        varchar        │    varchar    │
├───────────────┼───────────────────────┼───────────────┤
│ MONDO:0005068 │ myocardial infarction │ label         │
│ MONDO:0005068 │ myocardial infarction │ exact_synonym │
└───────────────┴───────────────────────┴───────────────┘
```

A code resolves too: `dcs_semsql_resolve('mondo', 'icd10cm:i21')` returns
MONDO:0005068 with `match_kind = 'code'`.

## Codes

`dcs_semsql_codes(db, concept)` lists the cross-references and SKOS matches of
one concept, split into prefix and local id, with every relation that states
the code.

```sql
SELECT * FROM dcs_semsql_codes('mondo', 'MONDO:0005068')
WHERE prefix IN ('ICD10CM', 'SCTID', 'UMLS');
```

```
┌────────────────┬─────────┬──────────┬────────────────────┐
│      code      │ prefix  │ local_id │     relations      │
│    varchar     │ varchar │ varchar  │     varchar[]      │
├────────────────┼─────────┼──────────┼────────────────────┤
│ ICD10CM:I21    │ ICD10CM │ I21      │ [exactMatch, xref] │
│ SCTID:22298006 │ SCTID   │ 22298006 │ [exactMatch, xref] │
│ UMLS:C0027051  │ UMLS    │ C0027051 │ [exactMatch, xref] │
└────────────────┴─────────┴──────────┴────────────────────┘
```

The macros return only what the attached database states. SNOMED CT
identifiers appear as Mondo cross-references; SNOMED CT labels are not part of
Mondo and are not provided.

## Hierarchy

`dcs_semsql_ancestors(db, concept)` and `dcs_semsql_descendants(db, concept)`
read `entailed_edge`, exclude the concept itself, and take an optional
`predicate := ...` (default `rdfs:subClassOf`).

```sql
SELECT * FROM dcs_semsql_ancestors('mondo', 'MONDO:0005068') WHERE id LIKE 'MONDO:%';
```

```
┌───────────────┬─────────────────────────────────────┐
│      id       │                label                │
│    varchar    │               varchar               │
├───────────────┼─────────────────────────────────────┤
│ MONDO:0000001 │ disease                             │
│ MONDO:0004995 │ cardiovascular disorder             │
│ MONDO:0005267 │ heart disorder                      │
│ MONDO:0024643 │ myocardial disorder                 │
│ MONDO:0700096 │ human disease                       │
│ MONDO:7770006 │ disease by body system or component │
└───────────────┴─────────────────────────────────────┘
```

`dcs_semsql_subsumes(db, ancestor, descendant)` is a scalar check; every
concept subsumes itself.

```sql
SELECT dcs_semsql_subsumes('mondo', 'MONDO:0005068', 'MONDO:0004781') AS mi_subsumes_ami;
```

```
┌─────────────────┐
│ mi_subsumes_ami │
│     boolean     │
├─────────────────┤
│ true            │
└─────────────────┘
```

## Synonyms and deprecation

`dcs_semsql_synonyms(db)` gives the scope of each synonym and the synonym types
from its OWL axiom annotations.

```sql
SELECT synonym, scope, synonym_types FROM dcs_semsql_synonyms('mondo')
WHERE id = 'MONDO:0005068' AND synonym IN ('MI', 'heart attack');
```

```
┌──────────────┬─────────┬────────────────────────────┐
│   synonym    │  scope  │       synonym_types        │
│   varchar    │ varchar │         varchar[]          │
├──────────────┼─────────┼────────────────────────────┤
│ MI           │ exact   │ ['obo:mondo#ABBREVIATION'] │
│ heart attack │ exact   │ []                         │
└──────────────┴─────────┴────────────────────────────┘
```

```sql
SELECT * FROM dcs_semsql_deprecated('mondo') WHERE id = 'MONDO:0013494';
```

```
┌───────────────┬───────────────┬───────────┐
│      id       │  replaced_by  │ consider  │
│    varchar    │    varchar    │ varchar[] │
├───────────────┼───────────────┼───────────┤
│ MONDO:0013494 │ MONDO:0100226 │ []        │
└───────────────┴───────────────┴───────────┘
```

## Reference

All table macros take the attached catalog name `db` first. Blank-node subjects
(`_:...`) are excluded from every per-concept relation.

| Macro | Columns |
|---|---|
| `dcs_semsql_statements(db)`, `dcs_semsql_entailed_edges(db)`, `dcs_semsql_prefixes(db)` | the raw SemanticSQL tables |
| `dcs_semsql_labels(db)` | `id`, `label` |
| `dcs_semsql_definitions(db)` | `id`, `definition` (`IAO:0000115`) |
| `dcs_semsql_synonyms(db)` | `id`, `synonym`, `scope`, `predicate`, `synonym_types` |
| `dcs_semsql_mappings(db)` | `id`, `relation` (`xref` or SKOS local name), `code`, `prefix`, `local_id` |
| `dcs_semsql_codes(db, concept)` | `code`, `prefix`, `local_id`, `relations` |
| `dcs_semsql_deprecated(db)` | `id`, `replaced_by` (`IAO:0100001`), `consider` |
| `dcs_semsql_subclass_edges(db)` | `id`, `parent` (asserted, named classes only) |
| `dcs_semsql_ancestors(db, concept, predicate := 'rdfs:subClassOf')` | `id`, `label` |
| `dcs_semsql_descendants(db, concept, predicate := 'rdfs:subClassOf')` | `id`, `label` |
| `dcs_semsql_terms(db)` | `id`, `prefix`, `label`, `definition`, `deprecated` (every `owl:Class`) |
| `dcs_semsql_resolve(db, text)` | `id`, `label`, `match_kind`, `matched_text`, `deprecated`, `codes` |

| Scalar macro | Result |
|---|---|
| `dcs_semsql_subsumes(db, ancestor, descendant, predicate := 'rdfs:subClassOf')` | `BOOLEAN` |
| `dcs_semsql_normalize(text)` | the normalised match key |
| `dcs_semsql_curie_prefix(curie)`, `dcs_semsql_curie_local(curie)` | CURIE parts, `NULL` for IRIs and free text |
| `dcs_semsql_table(db, name)` | quoted `"db"."name"` for `query_table()` |

## Performance

Each macro call scans `statements` through the sqlite extension; the
extension does not push the predicate filter into SQLite. On the 1.3 GB Mondo
database one `dcs_semsql_resolve` call takes about 0.3 to 1.1 s on the test
host. For many lookups, copy the relation you need into a DuckDB table once,
for example `CREATE TABLE mondo_synonyms AS FROM dcs_semsql_synonyms('mondo')`.

## Tests

`make test` runs `test/semsql/cases.sql` against `test/semsql/fixture.sql`,
once as an in-memory DuckDB database and once as a SQLite file when the DuckDB
sqlite extension is installed. Set `DCS_SEMSQL_MONDO` to a Mondo SemanticSQL
database to also run `test/semsql/mondo.sql`.
