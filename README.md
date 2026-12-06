
<!-- README.md is generated from README.Rmd by `make readme`. Edit README.Rmd. -->

# DuckClinSemantics

**Clinical meaning as SQL inside DuckDB.** One extension resolves free text to ontology concepts and their standard codes, asks local language models for typed decisions with probabilities, and joins both to FHIR and OMOP rows. Everything runs on local files; no service is called.

[Install](#install) · [Tour](#tour) · [Functions](docs/native-kernels.md) · [SemanticSQL](docs/semantic-sql.md) · [Clinical data](docs/clinical-data.md) · [R package](r/Rduckclinsemantics/README.md)

## Install

### DuckDB 2.0.0 (signed extension repository)

Signed builds of `main` are served from the [RGenomicsETL extension repository](https://rgenomicsetl.github.io/duckdb-extensions/), which follows `main` a few hours behind:

```sql
SET allow_extension_repositories = 'allowed';
CREATE EXTENSION REPOSITORY rgenomicsetl
  WITH PREFIX 'https://rgenomicsetl.github.io/duckdb-extensions/dev';
INSTALL AND LOAD duckclinsemantics FROM rgenomicsetl;
```

The repository carries Linux x86-64 and arm64 builds for DuckDB 2.0.0. Other DuckDB versions and platforms build from source.

### R (`Rduckclinsemantics`)

```r
install.packages("Rduckclinsemantics",
  repos = c("https://rgenomicsetl.r-universe.dev", "https://cloud.r-project.org"))
conn <- Rduckclinsemantics::dcs_connect()
```

R-universe serves the source package and Linux binaries. The package bundles the extension and builds it at install time.

### From source

```sh
make all
duckdb -unsigned -c "LOAD 'build/duckclinsemantics.duckdb_extension';"
```

The extension is C11 over DuckDB’s stable C API `v1.5.6` and loads in DuckDB 1.5.6 and later. Language-model functions run on a vendored, pinned llama.cpp; a source build needs a C++17 compiler and cmake.

## Tour

Every result below is produced when this page is rendered, in one DuckDB session with the extension loaded. The session runs in a directory that holds four files you supply:

| File                                 | Source                                                                 |
|--------------------------------------|------------------------------------------------------------------------|
| `mondo.db`                           | Mondo as SemanticSQL: `https://semanticsql.berkeleybop.io/mondo.db.gz` |
| `Qwen3-4B-Instruct-2507-Q4_K_M.gguf` | `unsloth/Qwen3-4B-Instruct-2507-GGUF` on Hugging Face, Apache-2.0      |
| `Clef-Flash-Q4_K_M.gguf`             | `ggml-org/Clef-Flash-GGUF` on Hugging Face, a decision model           |
| `embeddinggemma-300M-Q8_0.gguf`      | `ggml-org/embeddinggemma-300M-GGUF` on Hugging Face                    |

### One concept behind three spellings

A clinician reads “MI”, “heart attack” and “myocardial infarction” as one thing. `dcs_semsql_resolve` does the same against any [SemanticSQL](https://github.com/INCATools/semantic-sql) ontology attached to DuckDB:

```sql
INSTALL sqlite;
LOAD sqlite;
ATTACH 'mondo.db' AS mondo (TYPE sqlite, READ_ONLY);
SELECT q.text, r.id, r.label, r.match_kind
FROM (VALUES ('MI'), ('heart attack'), ('Myocardial Infarction')) AS q(text),
     LATERAL (SELECT * FROM dcs.dcs_semsql_resolve('mondo', q.text)) AS r
ORDER BY q.text, r.match_kind;
#>
#>
#>
#> ┌───────────────────────┬───────────────┬───────────────────────┬───────────────┐
#> │         text          │      id       │         label         │  match_kind   │
#> │        varchar        │    varchar    │        varchar        │    varchar    │
#> ├───────────────────────┼───────────────┼───────────────────────┼───────────────┤
#> │ MI                    │ MONDO:0005068 │ myocardial infarction │ exact_synonym │
#> │ Myocardial Infarction │ MONDO:0005068 │ myocardial infarction │ exact_synonym │
#> │ Myocardial Infarction │ MONDO:0005068 │ myocardial infarction │ label         │
#> │ heart attack          │ MONDO:0005068 │ myocardial infarction │ exact_synonym │
#> └───────────────────────┴───────────────┴───────────────────────┴───────────────┘
```

The concept carries the codes that clinical systems exchange:

```sql
SELECT prefix, list(local_id ORDER BY local_id) AS codes
FROM dcs.dcs_semsql_codes('mondo', 'MONDO:0005068')
WHERE prefix IN ('ICD10CM', 'SCTID', 'MESH', 'UMLS')
GROUP BY prefix
ORDER BY prefix;
#> ┌─────────┬────────────┐
#> │ prefix  │   codes    │
#> │ varchar │ varchar[]  │
#> ├─────────┼────────────┤
#> │ ICD10CM │ [I21]      │
#> │ MESH    │ [D009203]  │
#> │ SCTID   │ [22298006] │
#> │ UMLS    │ [C0027051] │
#> └─────────┴────────────┘
```

Subsumption reads the ontology’s precomputed closure:

```sql
SELECT dcs.dcs_semsql_subsumes('mondo', 'MONDO:0005068', 'MONDO:0004781') AS mi_subsumes_acute_mi,
       dcs.dcs_semsql_subsumes('mondo', 'MONDO:0004781', 'MONDO:0005068') AS acute_mi_subsumes_mi;
#> ┌──────────────────────┬──────────────────────┐
#> │ mi_subsumes_acute_mi │ acute_mi_subsumes_mi │
#> │       boolean        │       boolean        │
#> ├──────────────────────┼──────────────────────┤
#> │ true                 │ false                │
#> └──────────────────────┴──────────────────────┘
```

Matching is exact after case and punctuation are normalised. It does not correct spelling or rank near matches.

### Coded clinical data joins the same concepts

FHIR gives the data its shape; the codes give it meaning. `dcs_fhir_codings` unnests every coding of a FHIR R4 bulk export and maps its code system to the prefix the ontology uses, so a Condition coded in SNOMED CT or ICD-10-CM joins Mondo directly. The rows are synthetic fixtures from this repository.

```sql
.read sql/code_systems.sql
.read sql/fhir.sql
CREATE TABLE fhir AS FROM dcs_fhir_resources('test/data/fhir/*.ndjson');
SELECT c.resource_id, c.curie, x.subject AS concept, l.value AS label
FROM dcs_fhir_codings(fhir) AS c
JOIN mondo.statements AS x ON x.predicate = 'oio:hasDbXref' AND x.value = c.curie
JOIN mondo.rdfs_label_statement AS l ON l.subject = x.subject
WHERE c.resource_type = 'Condition'
ORDER BY c.resource_id, c.curie;
#>
#>
#>
#> ┌─────────────┬────────────────┬───────────────┬─────────────────────────────┐
#> │ resource_id │     curie      │    concept    │            label            │
#> │   varchar   │    varchar     │    varchar    │           varchar           │
#> ├─────────────┼────────────────┼───────────────┼─────────────────────────────┤
#> │ cond-1      │ ICD10CM:I21.9  │ MONDO:0004781 │ acute myocardial infarction │
#> │ cond-1      │ SCTID:22298006 │ MONDO:0005068 │ myocardial infarction       │
#> │ cond-2      │ SCTID:44054006 │ MONDO:0005148 │ type 2 diabetes mellitus    │
#> │ cond-3      │ SCTID:38341003 │ MONDO:0005044 │ hypertensive disorder       │
#> └─────────────┴────────────────┴───────────────┴─────────────────────────────┘
```

[Clinical data](docs/clinical-data.md) covers the OMOP macros and a FHIR REST server and client written in SQL over [ducknng](https://github.com/RGenomicsETL/ducknng).

### Chat choices with probabilities

`dcs_choose(model, prompt, choices)` sends the prompt through the chat template stored in the GGUF file and constrains the reply to one of the listed strings. `dcs_choose_probabilities` returns the model’s probability for every choice.

```sql
CREATE TABLE notes(case_id INTEGER, note VARCHAR);
INSERT INTO notes VALUES
  (1, '4-year-old boy with global developmental delay. First generalized tonic-clonic seizure at 18 months.'),
  (2, 'Girl with short stature and cleft palate. No history of seizures; EEG normal.'),
  (3, 'Adult with progressive ataxia and peripheral neuropathy. Mother had epilepsy.'),
  (4, 'Infant with hypotonia and feeding difficulties, referred for exome sequencing.'),
  (5, 'Boy with staring spells of unclear nature; EEG pending.');
CREATE MACRO seizure_prompt(note) AS
  'You label clinical case text for one phenotype. Phenotype: Seizure (HP:0001250). '
  || 'Answer present if the patient has it, absent if the text excludes it in the patient, '
  || 'family if only a relative has it, not_mentioned otherwise. Reply with the label only.'
  || chr(10) || chr(10) || 'Case text: ' || note;
CREATE TABLE decisions AS
SELECT case_id,
       dcs_choose('Qwen3-4B-Instruct-2507-Q4_K_M.gguf', seizure_prompt(note),
                  ['present', 'absent', 'family', 'not_mentioned']) AS seizure,
       dcs_choose_probabilities('Qwen3-4B-Instruct-2507-Q4_K_M.gguf', seizure_prompt(note),
                  ['present', 'absent', 'family', 'not_mentioned']) AS p
FROM notes;
SELECT case_id, seizure,
       round(p['present'], 6) AS present, round(p['absent'], 6) AS absent,
       round(p['family'], 6) AS family, round(p['not_mentioned'], 6) AS not_mentioned
FROM decisions
ORDER BY case_id;
#>
#>
#>
#>
#> ┌─────────┬───────────────┬──────────┬────────┬──────────┬───────────────┐
#> │ case_id │    seizure    │ present  │ absent │  family  │ not_mentioned │
#> │  int32  │    varchar    │  double  │ double │  double  │    double     │
#> ├─────────┼───────────────┼──────────┼────────┼──────────┼───────────────┤
#> │       1 │ present       │      1.0 │    0.0 │      0.0 │           0.0 │
#> │       2 │ absent        │      0.0 │    1.0 │      0.0 │           0.0 │
#> │       3 │ family        │    1e-06 │    0.0 │ 0.999996 │           0.0 │
#> │       4 │ not_mentioned │      0.0 │    0.0 │      0.0 │      0.999973 │
#> │       5 │ present       │ 0.999998 │    0.0 │    2e-06 │           0.0 │
#> └─────────┴───────────────┴──────────┴────────┴──────────┴───────────────┘
```

The probabilities are the model’s own distribution over the listed strings. They are not calibrated confidence: case 5 is ambiguous text and the model is still certain. Measure a prompt and a model against labelled rows before trusting either; `make decision-bench` does that for a list of models.

### Decision models

A decision model has a trained decision head: it reads the state, the question and the options, and scores every option in one forward pass without generating text. `dcs_decide` returns those scores as probabilities. Each option can carry a description of what it means.

```sql
SELECT case_id,
       round(p['present'], 3) AS present, round(p['absent'], 3) AS absent,
       round(p['family'], 3) AS family, round(p['not_mentioned'], 3) AS not_mentioned
FROM (SELECT case_id,
             dcs_decide('Clef-Flash-Q4_K_M.gguf', note,
                        'Status of the phenotype Seizure (HP:0001250) in the patient.',
                        MAP {'present': 'The patient has seizures.',
                             'absent': 'The text excludes seizures in the patient.',
                             'family': 'Only a relative of the patient has seizures.',
                             'not_mentioned': 'The text does not mention seizures.'}) AS p
      FROM notes)
ORDER BY case_id;
#> ┌─────────┬─────────┬────────┬────────┬───────────────┐
#> │ case_id │ present │ absent │ family │ not_mentioned │
#> │  int32  │ double  │ double │ double │    double     │
#> ├─────────┼─────────┼────────┼────────┼───────────────┤
#> │       1 │   0.959 │  0.013 │  0.017 │         0.011 │
#> │       2 │   0.019 │  0.933 │  0.017 │         0.031 │
#> │       3 │   0.016 │  0.191 │  0.532 │         0.261 │
#> │       4 │   0.007 │  0.052 │  0.006 │         0.936 │
#> │       5 │   0.421 │  0.105 │  0.013 │         0.461 │
#> └─────────┴─────────┴────────┴────────┴───────────────┘
```

On the ambiguous case 5 the decision model splits its probability where the chat model above was certain. Neither is a validated confidence: on twelve labelled cases the chat model was right on all twelve and this decision model on ten. [Decision models](docs/native-kernels.md#decision-models) has that comparison and `make calibration-bench` reproduces it.

The joint form reads several typed questions in one forward pass. Choice fields use named options. Boolean fields return `false` and `true`. Score fields use ordered, described levels numbered from zero.

```sql
SELECT round(p['patient_status']['patient'], 3) AS patient,
       round(p['patient_seizures']['true'], 3) AS seizures,
       round(p['seizure_frequency']['2'], 3) AS daily
FROM (SELECT dcs_decide('Clef-Flash-Q4_K_M.gguf',
        'A child has recurrent generalized tonic-clonic seizures every day. Father had seizures in childhood.', [
          dcs.dcs_choice('patient_status', 'Who has seizures?', MAP {
            'patient': 'The patient has seizures.', 'family': 'Only a relative has seizures.',
            'absent': 'Neither patient nor relatives have seizures.'}),
          dcs.dcs_boolean('patient_seizures', 'Does the patient have seizures?'),
          dcs.dcs_score('seizure_frequency', 'How often does the patient have seizures?',
                        ['Never', 'Occasionally', 'Every day'])
        ]) AS p);
#> ┌─────────┬──────────┬────────┐
#> │ patient │ seizures │ daily  │
#> │ double  │  double  │ double │
#> ├─────────┼──────────┼────────┤
#> │   0.968 │    0.975 │  0.981 │
#> └─────────┴──────────┴────────┘
```

Each question gets a separate probability distribution. These are model outputs over the supplied options, not clinical severity measurements. Questions share context. An extra question can change another question’s answer.

### Reuse and determinism

`dcs_choose_stats` returns the decision with the work behind it. Consecutive rows share the instruction, which the model reuses from its KV cache in 64-token blocks:

```sql
SELECT case_id, s.choice, s.prompt_tokens, s.reused_tokens, s.prefill_tokens
FROM (SELECT case_id,
             dcs_choose_stats('Qwen3-4B-Instruct-2507-Q4_K_M.gguf', seizure_prompt(note),
                              ['present', 'absent', 'family', 'not_mentioned']) AS s
      FROM notes ORDER BY case_id)
ORDER BY case_id;
#> ┌─────────┬───────────────┬───────────────┬───────────────┬────────────────┐
#> │ case_id │    choice     │ prompt_tokens │ reused_tokens │ prefill_tokens │
#> │  int32  │    varchar    │    uint64     │    uint64     │     uint64     │
#> ├─────────┼───────────────┼───────────────┼───────────────┼────────────────┤
#> │       1 │ present       │            96 │            64 │             32 │
#> │       2 │ absent        │            91 │            64 │             27 │
#> │       3 │ family        │            89 │            64 │             25 │
#> │       4 │ not_mentioned │            89 │            64 │             25 │
#> │       5 │ present       │            85 │            64 │             21 │
#> └─────────┴───────────────┴───────────────┴───────────────┴────────────────┘
```

Cached and fresh evaluations gave bitwise-identical logits in the tested CPU build, models and thread configurations. See [Determinism](docs/native-kernels.md#determinism) for the scope and the timing fields.

### Text spans and what was known when

`dcs_annotate` finds the longest spans of a text that match an alias relation, with character offsets:

```sql
CREATE TABLE aliases(node_id VARCHAR, alias VARCHAR);
INSERT INTO aliases VALUES
  ('HP:0001250', 'seizure'), ('HP:0002069', 'generalized tonic-clonic seizure'),
  ('HP:0001263', 'global developmental delay');
SELECT a.* FROM notes, LATERAL (SELECT * FROM dcs.dcs_annotate(note, 'aliases')) AS a
WHERE case_id = 1
ORDER BY a.start_offset;
#>
#>
#> ┌────────────┬──────────────────────────────────┬──────────────┬────────────┐
#> │  node_id   │               span               │ start_offset │ end_offset │
#> │  varchar   │             varchar              │    int32     │   int32    │
#> ├────────────┼──────────────────────────────────┼──────────────┼────────────┤
#> │ HP:0001263 │ global developmental delay       │           20 │         46 │
#> │ HP:0002069 │ generalized tonic-clonic seizure │           54 │         86 │
#> └────────────┴──────────────────────────────────┴──────────────┴────────────┘
```

`dcs_as_of` returns the statements in force at a moment from an append-only relation, so a past decision can be compared with what is known now:

```sql
CREATE TABLE assertion(subject VARCHAR, predicate VARCHAR, value VARCHAR, recorded_at TIMESTAMP);
INSERT INTO assertion VALUES
  ('var:1', 'classification', 'Uncertain significance', '2024-03-04'),
  ('var:1', 'classification', 'Likely pathogenic',      '2025-09-01'),
  ('var:1', 'classification', 'Pathogenic',             '2026-11-02');
SELECT earlier.value AS known_2024_06, later.value AS known_2026_12
FROM dcs.dcs_as_of('assertion', TIMESTAMP '2024-06-10') AS earlier,
     dcs.dcs_as_of('assertion', TIMESTAMP '2026-12-01') AS later;
#>
#>
#> ┌────────────────────────┬───────────────┐
#> │     known_2024_06      │ known_2026_12 │
#> │        varchar         │    varchar    │
#> ├────────────────────────┼───────────────┤
#> │ Uncertain significance │ Pathogenic    │
#> └────────────────────────┴───────────────┘
```

[Text and temporal macros](docs/sql-macros.md) documents both families.

### Embeddings

`dcs_embed` runs EmbeddingGemma from its GGUF file. Scores rank what to read first; they are similarities, not probabilities.

```sql
SELECT text, round(list_dot_product(document, query), 3) AS similarity
FROM (SELECT text,
             dcs_embed('embeddinggemma-300M-Q8_0.gguf', text, 'retrieval_document', 256, true) AS document,
             dcs_embed('embeddinggemma-300M-Q8_0.gguf', 'heart attack', 'retrieval_query', 256, true) AS query
      FROM (VALUES ('acute myocardial infarction'), ('migraine with aura'),
                   ('type 2 diabetes mellitus')) AS t(text))
ORDER BY similarity DESC;
#> ┌─────────────────────────────┬────────────┐
#> │            text             │ similarity │
#> │           varchar           │   float    │
#> ├─────────────────────────────┼────────────┤
#> │ acute myocardial infarction │      0.618 │
#> │ migraine with aura          │      0.324 │
#> │ type 2 diabetes mellitus    │      0.314 │
#> └─────────────────────────────┴────────────┘
```

## Scope

- Nothing here is clinically validated. Model answers and probabilities need evaluation against labelled data for each use.
- Language-model functions are verified on Linux x86-64 CPU. GPU offload, macOS and WebAssembly are untested.
- SNOMED CT content is licensed and is not distributed; Mondo carries SNOMED CT identifiers as cross-references only.

## Reference

- [Native kernels](docs/native-kernels.md): SQL signatures, typed decisions, probabilities, speed measurements, determinism, tokenizers and embedding kernels.
- [SemanticSQL ontologies](docs/semantic-sql.md): the `dcs_semsql_*` macros.
- [Text and temporal macros](docs/sql-macros.md): annotation, as-of queries, and installing the macros as `TEMP` macros.
- [Clinical data](docs/clinical-data.md): FHIR and OMOP bindings, FHIR REST server and client.
- [Semantic relations](docs/semantic-relations.md) and the [R package walkthrough](r/Rduckclinsemantics/README.md): HPO observations, Monarch releases and literature retrieval in R.

## Reproduce

```sh
make test
DCS_README_INPUTS=/path/to/inputs make readme
```

`make test` needs no model and no network. `make readme` renders this page with [duckknit](https://github.com/rundel/duckknit) and fails if any query fails.
