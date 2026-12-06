# Text and temporal macros

DuckClinSemantics ships SQL macros for typed decision fields, lexical
annotation, and as-of queries over append-only statements. `LOAD` creates them in the in-memory
`dcs` catalog, next to the [SemanticSQL macros](semantic-sql.md). Call them as
`dcs.<name>`, or add `dcs.main` to the search path.

`sql/load.list` names the SQL files the extension runs at `LOAD`, in order.
The same files run without the extension: read them with the DuckDB CLI in
that order, starting with `sql/catalog.sql`.

## Installing the macros on a connection

`dcs_macro_definitions()` returns every macro as a statement that creates it
as a `TEMP` macro: `install_order`, `name` and `sql`. `TEMP` macros belong to
one connection, are called without the `dcs.` qualifier, and write nothing to
a database file. A read-only instance has no `dcs` catalog, so there the
`TEMP` macros are the way to use them.

With the DuckDB CLI, write the statements once and read them on the connection
that needs the macros:

```sql
LOAD 'build/duckclinsemantics.duckdb_extension';
COPY (SELECT sql || ';' FROM dcs_macro_definitions() ORDER BY install_order)
  TO 'dcs_macros.sql' (HEADER false, QUOTE '', ESCAPE '');
.read dcs_macros.sql
SELECT dcs_normalize('Tonic--Clonic') AS text;
```

|     text     |
|--------------|
| tonic clonic |

In R, `dcs_install_macros(conn)` runs the same statements on a DBI connection.
Run either once for each connection.

## Decision fields

| Macro | Result |
|---|---|
| `dcs_choice(id, question, options)` | A choice field with a map from keys to descriptions |
| `dcs_boolean(id, question)` | A yes/no field |
| `dcs_score(id, question, levels)` | An ordinal field with a list of described levels, numbered from zero |

These macros create a common struct type for the joint form of
[`dcs_decide`](native-kernels.md#joint-typed-questions). They do not load a
model or run inference. Like the other macros, they are available in the
`dcs` catalog or as connection-local `TEMP` macros.

## Text

| Macro | Result |
|---|---|
| `dcs_normalize(text)` | Lower case; every run of characters that are not Unicode letters or digits becomes one space; trimmed |
| `dcs_text_tokens(text)` | One row per word token: `token_index`, `token`, `start_offset`, `end_offset` |
| `dcs_annotate(text, aliases, max_tokens := 8)` | Longest spans of `text` that match an alias: `node_id`, `span`, `start_offset`, `end_offset` |

A token is a run of Unicode letters and digits. Offsets count characters and
are half-open: `substr(text, start_offset + 1, end_offset - start_offset)` is
the token.

```sql
SELECT * FROM dcs.dcs_text_tokens('naïve café 12');
```

| token_index | token | start_offset | end_offset |
|------------:|-------|-------------:|-----------:|
| 1           | naïve | 0            | 5          |
| 2           | café  | 6            | 10         |
| 3           | 12    | 11           | 13         |

`dcs_annotate` takes the name of a relation with columns `node_id` and
`alias`. A span matches when its normalised text equals a normalised alias, so
case, punctuation and spacing do not matter. A span holds at most `max_tokens`
tokens. A match inside a longer match is dropped.

```sql
CREATE TABLE aliases(node_id VARCHAR, alias VARCHAR);
INSERT INTO aliases VALUES
  ('HP:0001250', 'Seizure'), ('HP:0001250', 'seizures'),
  ('HP:0002069', 'Generalized tonic-clonic seizure'),
  ('HP:0001263', 'global developmental delay');

SELECT * FROM dcs.dcs_annotate(
  '4-year-old boy with Global developmental delay. First generalized tonic-clonic seizure at 18 months; seizures recur.',
  'aliases');
```

|  node_id   |               span               | start_offset | end_offset |
|------------|----------------------------------|-------------:|-----------:|
| HP:0001263 | Global developmental delay       | 20           | 46         |
| HP:0002069 | generalized tonic-clonic seizure | 54           | 86         |
| HP:0001250 | seizures                         | 101          | 109        |

The match is lexical. It does not detect negation, family history or
uncertainty: "no seizures" still yields a seizure span. Use `dcs_choose` to
decide the status of a span.

## As-of queries

A statement relation has the columns `subject`, `predicate` and `recorded_at`,
plus any value and source columns. Rows are appended and never updated: a
newer row for the same subject and predicate supersedes the older one.

| Macro | Result |
|---|---|
| `dcs_as_of(statements, moment)` | For each subject and predicate, the latest row recorded at or before `moment`, with every column of the relation |
| `dcs_changed_between(statements, earlier, later)` | Subjects and predicates whose row in force differs between the two moments: `subject`, `predicate`, `earlier_recorded_at`, `later_recorded_at` |

Both take the name of the relation.

```sql
CREATE TABLE assertion(subject VARCHAR, predicate VARCHAR, value VARCHAR,
                       source VARCHAR, recorded_at TIMESTAMP);
INSERT INTO assertion VALUES
  ('var:1', 'classification', 'Uncertain significance', 'release 2024-03', '2024-03-04'),
  ('var:1', 'classification', 'Likely pathogenic',      'release 2025-09', '2025-09-01'),
  ('var:1', 'classification', 'Pathogenic',             'release 2026-11', '2026-11-02'),
  ('var:2', 'classification', 'Benign',                 'release 2024-03', '2024-03-04'),
  ('var:3', 'classification', 'Benign',                 'release 2025-09', '2025-09-01');

SELECT subject, value, source
FROM dcs.dcs_as_of('assertion', TIMESTAMP '2024-06-10') ORDER BY subject;
```

| subject |         value          |     source      |
|---------|------------------------|-----------------|
| var:1   | Uncertain significance | release 2024-03 |
| var:2   | Benign                 | release 2024-03 |

`var:3` has no row yet at that moment. The boundary is inclusive.

```sql
SELECT * FROM dcs.dcs_changed_between('assertion', TIMESTAMP '2024-06-10',
                                      TIMESTAMP '2026-12-01') ORDER BY subject;
```

| subject |   predicate    | earlier_recorded_at |  later_recorded_at  |
|---------|----------------|---------------------|---------------------|
| var:1   | classification | 2024-03-04 00:00:00 | 2026-11-02 00:00:00 |
| var:3   | classification | NULL                | 2025-09-01 00:00:00 |

A side is NULL when no row was in force at that moment.

### What a past decision could know

DuckDB's `ASOF JOIN` attaches to each row the statement in force at that row's
own time. Joined with `dcs_as_of` at the present, it lists the decisions whose
evidence has changed since they were made.

```sql
CREATE TABLE decision(case_id VARCHAR, subject VARCHAR, decided_at TIMESTAMP);
INSERT INTO decision VALUES ('case-7', 'var:1', '2024-06-10'),
                            ('case-9', 'var:2', '2025-01-20');

SELECT d.case_id, d.subject, known.value AS known_then, known.source AS source_then,
       current.value AS known_now,
       current.value IS DISTINCT FROM known.value AS reanalyse
FROM decision d
ASOF JOIN assertion known
  ON known.subject = d.subject AND known.recorded_at <= d.decided_at
JOIN dcs.dcs_as_of('assertion', TIMESTAMP '2026-12-01') current
  ON current.subject = d.subject AND current.predicate = known.predicate
ORDER BY d.case_id;
```

| case_id | subject |       known_then       |   source_then   | known_now  | reanalyse |
|---------|---------|------------------------|-----------------|------------|-----------|
| case-7  | var:1   | Uncertain significance | release 2024-03 | Pathogenic | true      |
| case-9  | var:2   | Benign                 | release 2024-03 | Benign     | false     |

An `ASOF JOIN` matches on equality columns and one inequality. When the
statement relation holds several predicates, filter it to one predicate
before the join.

## Tests

`test/sql/text.sql` and `test/sql/temporal.sql` run in `make test` without
network access or model files. The examples on this page use invented rows.
