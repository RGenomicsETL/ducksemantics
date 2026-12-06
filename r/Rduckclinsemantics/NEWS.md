# Rduckclinsemantics development

- Rename the package from `ducksemantics` to `Rduckclinsemantics` and the
  extension to `duckclinsemantics`. Every SQL function and exported R name
  takes the `dcs_` prefix, and the S7 classes the `Dcs` prefix.
- Remove `dcs_dismech_import()` and the `"dismech"` target of
  `dcs_contribution()`. Reviewed hypotheses and source spans stay generic over
  any versioned source relation. The package no longer imports `yaml`.
- Add `dcs_choose(model, prompt, choices)`: a local chat model selects exactly
  one of the listed strings, with the settings `dcs_context_tokens`,
  `dcs_threads` and `dcs_gpu_layers`.
- Add `dcs_decide()`, which asks a decision model (a GGUF with a trained
  decision head, such as Clef-Flash) for the probability of every option in
  one forward pass. The joint form accepts choice, boolean and ordinal-score
  fields built with the SQL macros `dcs_choice()`, `dcs_boolean()` and
  `dcs_score()`, and returns a probability map per field.
- Add `dcs_choose_probabilities()`, which returns the model's probability for
  every listed choice.
- Add `dcs_choose_stats()`, which returns the decision with prompt, reused,
  prefill and decode token counts, phase timings and rates.
- Loading the extension creates SQL macros in the in-memory `dcs` catalog:
  `dcs_semsql_*` over an attached SemanticSQL ontology, `dcs_normalize()`,
  `dcs_text_tokens()` and `dcs_annotate()` for lexical annotation, and
  `dcs_as_of()` and `dcs_changed_between()` over append-only statements.
- Add `dcs_macro_definitions()` and `dcs_install_macros()`, which install the
  same macros as connection-local `TEMP` macros, including in a read-only
  database.
- Bundle a pinned llama.cpp as the model runtime for `dcs_choose()`. Installing
  from source needs a C++17 compiler and cmake.
- Build the extension for the stable C extension ABI 1.5.6; it loads in DuckDB
  1.5.6 and later.
- Support bounded causal LFM2-MoE prefill batches with scalar parity checks.
- Expose generation text, actual token-work counts, phase timings and rates
  together through `dcs_generate_stats()`.
- Literature retrieval skips nonmatching sections and preserves optional
  subsection labels and source entity ordinals in matching spans.
- Validate reviewed hypothesis observations against exact versioned source
  spans, and build pinned Mondo or Monarch contribution artifacts.

# ducksemantics 0.3.0

- Bundle the CPU-only DuckDB extension using the stable C extension ABI 1.2.0.
  Source-package installation builds from its own canonical source bundle.
- Load native kernels through isolated DuckDB connections; retain
  `extension = FALSE` for relation-only consumers.
- Import release-bound Mondo terms, raw mappings, synonyms, and obsolescence,
  retaining source tags and SHA-256 receipts.
- Import pinned DisMech records and source-field locators without emitting
  proposal rows or evaluating hypotheses.
- Select source catalogs using typed provider-availability epochs and the
  existing Monarch release-selection authority.
- Include offline source and synthetic GGUF fixtures for tests and examples.

# ducksemantics 0.2.1

- Kept Monarch array-provenance tests on DuckDB's native list values rather
  than autoloading the optional `json` extension, so offline checks remain
  portable.

# ducksemantics 0.2.0

- Added `ducksemantics_monarch_project_pack()` for narrow, read-only,
  connection-local projections of an already attached exact dated Monarch
  annotation pack. It validates the official pack shape—including Monarch's
  serialized text negation and node/phenotype/IC tables—and an exact typed
  provider/release binding, preserves edge/provenance fields and arrays, and
  exposes explicit normalized-role statuses without downloads, copies, merges,
  ranking, or causal defaults.
- Updated the public package origin to `RGenomicsETL/ducksemantics`.

# ducksemantics 0.1.0

- Sealed package ownership around ontology graphs, validated HPO observations,
  typed release-cataloged Monarch relations, snapshot-catalog-bound literature
  retrieval, and source-grounded semantic/provider protocols.
- Added the final relational HPO observation contract. It validates exact,
  non-empty zero-based half-open source spans and records context, method,
  provider identity/version, confidence, and explicit accepted status.
- Added caller-supplied Monarch gene-phenotype/gene-disease facts with a required
  typed provider/release catalog. Exact and Date/order as-of queries reject
  unknown releases; historical gene-disease holdouts are provenance-preserving
  anti-join audits.
- Literature retrieval now consumes RClinVarbitration's caller-owned
  append-only source-order projection: cataloged integer cutoffs select the
  latest article event, discard latest deletion events, and join exact
  same-version sections before returning source spans. ducksemantics neither
  imports nor stores literature relations.
- Removed ducksemantics benchmark APIs (owned by VariantStoryBench), generic
  cache APIs, and S7 wrappers for relations, connections, matrices, batches,
  queries, indexes, and clustering specifications. Embedding and reranking now
  use ordinary data frames, matrices, and scalar arguments.
