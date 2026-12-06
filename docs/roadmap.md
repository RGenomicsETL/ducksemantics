# DuckClinSemantics roadmap

This roadmap describes candidate work. The native-kernel reference documents
only implemented and verified behavior.

## Typed decisions

`dcs_choose` returns one of a closed list of strings, and `dcs_choose_stats`
reports a digest of the logits behind it. Bounded-score and span-extraction
decisions can use the same grammar constraint. A decision receipt must include
the model digest, chat-template digest, grammar, runtime backend and build. Image input needs the vendored multimodal library linked
into the artifact. This work stays on DuckDB's stable C ABI and keeps the model
runtime behind `src/dcs_llm.h`.

## Explicit shared-prefix generation

This section concerns the native LFM2-MoE generator behind `dcs_generate`;
`dcs_choose` already reuses a cached prefix through llama.cpp. The native C
state API can prefill a prefix and fork an independent continuation. A SQL API must make that reuse explicit rather than infer it from elapsed
time. The API decision remains between:

1. a table function that prefills one shared prefix, forks one state per
   continuation, and reports branch telemetry.
2. Independent SQL rows whose telemetry explicitly states that no cross-row KV
   reuse occurred.

The shared-prefix design has these implementation constraints:

- Tokenize the shared prefix once and prefill it once.
- Store KV and convolution state in contiguous arenas.
- Use flat branch descriptors and integer indices instead of pointer graphs or
  hash tables.
- Copy only the active state required by each branch.
- Keep invocation-local ownership and avoid a global prompt cache.
- Use structure-of-arrays layouts when branch phases consume separate fields.
- Keep small branch metadata inline when a bounded stack capacity is practical.
- Use bitsets for dense branch flags instead of byte-per-flag arrays.
- Report physical prompt work separately from avoided logical token work.

Telemetry must report shared-prefix tokens, physical prefill tokens, logical
reused tokens, forked branches, and copied state bytes. It must also report
fork/copy time, branch decode tokens, total phase times, and derived token and
row rates. Parity, no-mutation-on-failure behavior and bounded memory use are
release conditions.

## Encoder-backed decisions

An encoder with a decision head can place EmbeddingGemma and ColBERT-backed
results behind the same typed receipts. Retrieval scores remain ranking signals,
not evidence authority. VariantStoryBench owns evaluation.
