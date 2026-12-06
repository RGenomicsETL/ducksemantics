/* Local language-model runtime behind a plain C interface.
 * SPDX-License-Identifier: MIT
 *
 * The implementation owns every llama.cpp type; callers see only this header.
 */
#ifndef DCS_LLM_H
#define DCS_LLM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DCS_LLM_ERROR_SIZE 256

typedef struct dcs_llm dcs_llm;

typedef struct {
    int32_t context_tokens; /* context window; the runtime rounds it up to a multiple of 256 */
    int32_t threads;        /* 0 selects half of the hardware threads */
    int32_t gpu_layers;     /* layers offloaded to a GPU backend, 0 for CPU */
} dcs_llm_options;

typedef struct {
    uint64_t prompt_tokens;    /* tokens in the rendered prompt */
    uint64_t reused_tokens;    /* leading prompt tokens served from the KV cache */
    uint64_t generated_tokens; /* reply tokens sampled */
    uint64_t decode_tokens;    /* single-token forward passes after the prompt */
    uint32_t threads;          /* CPU threads the model context uses */
    uint64_t logits_digest;    /* FNV-1a 64 of the full-vocabulary logits that start the reply */
    double prefill_seconds;    /* evaluating the prompt tokens not reused */
    double decode_seconds;     /* sampling and evaluating the reply */
} dcs_llm_stats;

/* Opens one GGUF model with one context. Returns NULL and fills `error`
 * (DCS_LLM_ERROR_SIZE bytes) on failure. */
dcs_llm *dcs_llm_open(const char *path, const dcs_llm_options *options, char *error);
void dcs_llm_close(dcs_llm *llm);

/* Sends `prompt` as one user turn through the model's own chat template and
 * constrains the reply to exactly one of `choices`. Returns the index of the
 * chosen string, or -1 with `error` filled.
 *
 * The context keeps the previous prompt's KV cache, so a call re-evaluates only
 * the tokens after the longest prefix it shares with the previous call. Calls
 * on one handle are serialized. */
int dcs_llm_choose(dcs_llm *llm, const char *prompt, size_t prompt_len, const char *const *choices,
                   const size_t *choice_len, size_t n_choices, dcs_llm_stats *stats, char *error);

/* Fills `probabilities[i]` with the probability that the reply is
 * `choices[i]`: the sum, over every token sequence that spells the choice, of
 * the model's token probabilities restricted at each step to tokens that keep
 * the reply inside `choices`. Returns 0, or -1 with `error` filled.
 *
 * A token path is dropped once its probability falls below 1e-4, and at most
 * 256 reply tokens are evaluated, so the values sum to 1 minus the dropped
 * mass. In `stats`, generated_tokens and decode_tokens both count the reply
 * tokens evaluated. Prompt evaluation and KV reuse are those of
 * dcs_llm_choose. */
int dcs_llm_choice_probabilities(dcs_llm *llm, const char *prompt, size_t prompt_len, const char *const *choices,
                                 const size_t *choice_len, size_t n_choices, double *probabilities,
                                 dcs_llm_stats *stats, char *error);

/* One pass of a decision model: a GGUF model with a trained decision head.
 * Fills `probabilities[i]` with the probability of option `i` for `question`
 * given `state`. An option is a key and an optional description;
 * `descriptions` may be NULL, and so may any of its entries. The values sum to
 * one. Returns 0, or -1 with `error` filled.
 *
 * The whole prompt is evaluated in one batch with no KV reuse. In `stats`,
 * prompt_tokens, threads and prefill_seconds describe that pass, and
 * logits_digest is the FNV-1a 64 of the option scores.
 *
 * dcs_llm_choose and dcs_llm_choice_probabilities reject a decision model;
 * decision calls reject models without a decision head. */
enum dcs_decision_kind { DCS_DECISION_CHOICE, DCS_DECISION_BOOLEAN, DCS_DECISION_SCORE };

typedef struct {
    const char *id;
    size_t id_len;
    const char *question;
    size_t question_len;
    enum dcs_decision_kind kind;
    size_t option_offset;
    size_t n_options;
} dcs_llm_question;

/* Questions and options share one forward pass. Question option slices must
   be consecutive and cover keys completely. Boolean slices are false/true;
   score slices have described levels numbered from zero. Probabilities use
   the same flattened layout, with one normalized distribution per question. */
int dcs_llm_decide_joint(dcs_llm *llm, const char *state, size_t state_len,
                        const dcs_llm_question *questions, size_t n_questions,
                        const char *const *keys, const size_t *key_len, const char *const *descriptions,
                        const size_t *description_len, size_t n_options, double *probabilities,
                        dcs_llm_stats *stats, char *error);

int dcs_llm_decide(dcs_llm *llm, const char *state, size_t state_len, const char *question, size_t question_len,
                   const char *const *keys, const size_t *key_len, const char *const *descriptions,
                   const size_t *description_len, size_t n_options, double *probabilities, dcs_llm_stats *stats,
                   char *error);

#ifdef __cplusplus
}
#endif

#endif
