// Local language-model runtime over the vendored llama.cpp.
// SPDX-License-Identifier: MIT
#include "dcs_llm.h"

#include "jinja/caps.h"
#include "jinja/lexer.h"
#include "jinja/parser.h"
#include "jinja/runtime.h"
#include "jinja/value.h"
#include "json.h"
#include "llama.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <exception>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

struct dcs_llm {
    llama_model *model = nullptr;
    llama_context *context = nullptr;
    llama_batch_ext *batch = nullptr;
    const llama_vocab *vocab = nullptr;
    std::string chat_template;
    std::string bos;
    std::vector<llama_token> cached; // prompt tokens held in sequence 0
    std::vector<std::string> pieces; // text of every vocabulary token, built on first use
    uint32_t threads = 0;
    std::mutex lock;
};

namespace {

// Prompt tokens are evaluated in blocks that start at multiples of this size,
// and KV reuse stops at a block boundary. Every token then sees the same
// micro-batch layout whether its prefix came from the cache or not, so a
// reused prompt gives bitwise the same logits as a fresh one.
constexpr size_t block_tokens = 64;

double seconds_since(std::chrono::steady_clock::time_point start) {
    return std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
}

void set_error(char *error, const std::string &message) {
    std::snprintf(error, DCS_LLM_ERROR_SIZE, "%s", message.c_str());
}

void discard_log(enum ggml_log_level, const char *, void *) {}

void backend_init() {
    static std::once_flag once;
    std::call_once(once, [] {
        llama_log_set(discard_log, nullptr);
        llama_backend_init();
    });
}

// One user turn, rendered by the template stored in the model file.
std::string render_user_turn(const dcs_llm &llm, const std::string &prompt) {
    jinja::lexer lexer;
    auto tokens = lexer.tokenize(llm.chat_template);
    jinja::program program = jinja::parse_from_tokens(tokens);
    jinja::caps_get(program);
    jinja::context context(llm.chat_template);
    const std::string text = "{\"add_generation_prompt\":true,\"enable_thinking\":false,\"bos_token\":" +
                             common_json::make(llm.bos).dump() +
                             ",\"messages\":[{\"role\":\"user\",\"content\":" + common_json::make(prompt).dump() +
                             "}]}";
    jinja::global_from_json(context, common_json::parse(text), true);
    jinja::runtime runtime(context);
    const jinja::value rendered = runtime.execute(program);
    std::string out;
    for (const auto &part : jinja::runtime::gather_string_parts(rendered)->as_string().parts) {
        out += part.val;
    }
    // The tokenizer adds the beginning-of-sequence token itself.
    if (!llm.bos.empty() && out.compare(0, llm.bos.size(), llm.bos) == 0) {
        out.erase(0, llm.bos.size());
    }
    return out;
}

std::vector<llama_token> tokenize(const dcs_llm &llm, const std::string &text) {
    std::vector<llama_token> tokens(text.size() + 8);
    int32_t n = llama_tokenize(llm.vocab, text.data(), (int32_t)text.size(), tokens.data(), (int32_t)tokens.size(),
                               true, true);
    if (n < 0) {
        throw std::runtime_error("could not tokenize the prompt");
    }
    tokens.resize((size_t)n);
    return tokens;
}

// Evaluates tokens[from, to) of sequence 0 at their own positions, in chunks
// that end at multiples of block_tokens; the last token produces logits.
void evaluate(dcs_llm &llm, const std::vector<llama_token> &tokens, size_t from, size_t to) {
    for (size_t start = from, end; start < to; start = end) {
        end = std::min(to, (start / block_tokens + 1) * block_tokens);
        llama_batch_ext_clear(llm.batch);
        for (size_t i = start; i < end; i++) {
            llama_pos position = (llama_pos)i;
            const int32_t index = llama_batch_ext_add_token(llm.batch, 0, tokens[i]);
            if (index < 0 || !llama_batch_ext_set_pos(llm.batch, index, &position) ||
                !llama_batch_ext_set_output_logits(llm.batch, index, i + 1 == to)) {
                throw std::runtime_error("could not queue prompt tokens");
            }
        }
        if (llama_process(llm.context, LLAMA_PROCESS_TYPE_DECODE, llm.batch) != 0) {
            throw std::runtime_error("model evaluation failed");
        }
    }
}

// FNV-1a 64 over the bytes of the logits that start the reply: equal digests
// mean the decision saw bitwise-identical model output.
uint64_t logits_digest(const dcs_llm &llm) {
    const float *logits = llama_get_logits_ith(llm.context, -1);
    const size_t bytes = sizeof(float) * (size_t)llama_vocab_n_tokens(llm.vocab);
    const unsigned char *p = reinterpret_cast<const unsigned char *>(logits);
    uint64_t hash = 14695981039346656037ULL;
    for (size_t i = 0; logits && i < bytes; i++) {
        hash = (hash ^ p[i]) * 1099511628211ULL;
    }
    return hash;
}

// GBNF grammar accepting exactly one of the choices.
std::string choice_grammar(const std::vector<std::string> &choices) {
    std::string grammar = "root ::= ";
    for (size_t i = 0; i < choices.size(); i++) {
        grammar += i ? " | \"" : "\"";
        for (unsigned char c : choices[i]) {
            char escaped[8];
            if (c == '"' || c == '\\') {
                grammar += '\\';
                grammar += (char)c;
            } else if (c < 0x20 || c == 0x7f) {
                std::snprintf(escaped, sizeof escaped, "\\x%02X", c);
                grammar += escaped;
            } else {
                grammar += (char)c;
            }
        }
        grammar += '"';
    }
    return grammar;
}

// Index of the choice equal to `text` when no other choice extends it, so
// generation can stop without evaluating another token; -1 otherwise.
int settled_choice(const std::vector<std::string> &choices, const std::string &text) {
    int found = -1;
    for (size_t i = 0; i < choices.size(); i++) {
        if (choices[i] == text) {
            found = (int)i;
        } else if (choices[i].compare(0, text.size(), text) == 0) {
            return -1;
        }
    }
    return found;
}

struct prefilled {
    std::vector<llama_token> tokens; // the rendered prompt
    size_t shared;                   // leading tokens served from the KV cache
    double seconds;
    uint64_t digest;
};

// Evaluates the prompt, reusing whole cached blocks, and leaves the logits
// that start the reply.
prefilled prefill(dcs_llm &llm, const std::string &prompt, const std::vector<std::string> &choices) {
    std::vector<llama_token> tokens = tokenize(llm, render_user_turn(llm, prompt));
    const size_t n = tokens.size();
    const size_t window = llama_n_ctx(llm.context);
    size_t longest = 0;
    for (const std::string &choice : choices) {
        longest = std::max(longest, choice.size());
    }
    // A token holds at least one byte of the reply.
    if (n == 0 || n + longest + 1 > window) {
        throw std::runtime_error("prompt of " + std::to_string(n) + " tokens does not fit the context of " +
                                 std::to_string(window) + " tokens; raise dcs_context_tokens");
    }

    llama_memory_t memory = llama_get_memory(llm.context);
    size_t shared = 0;
    while (shared < n && shared < llm.cached.size() && tokens[shared] == llm.cached[shared]) {
        shared++;
    }
    // The last prompt token is always evaluated: its logits start the reply.
    shared = std::min(shared, n - 1);
    shared -= shared % block_tokens;
    if (shared < llm.cached.size() && !llama_memory_seq_rm(memory, 0, (llama_pos)shared, -1)) {
        llama_memory_clear(memory, true);
        shared = 0;
    }
    llm.cached.clear(); // not trusted again until this prompt is fully evaluated
    auto clock = std::chrono::steady_clock::now();
    evaluate(llm, tokens, shared, n);
    const double prefill_seconds = seconds_since(clock);
    const uint64_t digest = logits_digest(llm);
    llm.cached = tokens;
    return {std::move(tokens), shared, prefill_seconds, digest};
}

int choose(dcs_llm &llm, const std::string &prompt, const std::vector<std::string> &choices, dcs_llm_stats *stats) {
    const prefilled start = prefill(llm, prompt, choices);
    const std::vector<llama_token> &tokens = start.tokens;
    const size_t n = tokens.size();
    const size_t shared = start.shared;
    const double prefill_seconds = start.seconds;
    const uint64_t digest = start.digest;
    llama_memory_t memory = llama_get_memory(llm.context);
    size_t longest = 0;
    for (const std::string &choice : choices) {
        longest = std::max(longest, choice.size());
    }

    llama_sampler *sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler *grammar = llama_sampler_init_grammar(llm.vocab, choice_grammar(choices).c_str(), "root");
    if (!sampler || !grammar) {
        if (sampler) {
            llama_sampler_free(sampler);
        }
        throw std::runtime_error("could not build the choice grammar");
    }
    llama_sampler_chain_add(sampler, grammar);
    llama_sampler_chain_add(sampler, llama_sampler_init_greedy());

    std::string reply;
    std::vector<llama_token> generated(tokens);
    uint64_t sampled = 0;
    int chosen = -1;
    const auto clock = std::chrono::steady_clock::now();
    try {
        while (reply.size() <= longest) {
            const llama_token token = llama_sampler_sample(sampler, llm.context, -1);
            char piece[256];
            sampled++;
            if (llama_vocab_is_eog(llm.vocab, token)) {
                break;
            }
            const int32_t length = llama_token_to_piece(llm.vocab, token, piece, (int32_t)sizeof piece, 0, false);
            if (length < 0) {
                throw std::runtime_error("could not decode a generated token");
            }
            reply.append(piece, (size_t)length);
            chosen = settled_choice(choices, reply);
            if (chosen >= 0) {
                break;
            }
            generated.push_back(token);
            evaluate(llm, generated, generated.size() - 1, generated.size());
        }
    } catch (...) {
        llama_sampler_free(sampler);
        llm.cached.clear();
        llama_memory_clear(memory, true);
        throw;
    }
    llama_sampler_free(sampler);
    if (stats) {
        stats->prompt_tokens = n;
        stats->reused_tokens = shared;
        stats->generated_tokens = sampled;
        stats->decode_tokens = generated.size() - n;
        stats->threads = llm.threads;
        stats->logits_digest = digest;
        stats->prefill_seconds = prefill_seconds;
        stats->decode_seconds = seconds_since(clock);
    }

    // Keep only the prompt in the cache; the reply belongs to this call.
    if (generated.size() > n && !llama_memory_seq_rm(memory, 0, (llama_pos)n, -1)) {
        llama_memory_clear(memory, true);
        llm.cached.clear();
    }
    if (chosen < 0) {
        for (size_t i = 0; i < choices.size(); i++) {
            if (choices[i] == reply) {
                chosen = (int)i;
            }
        }
    }
    if (chosen < 0) {
        throw std::runtime_error("the model reply matched no choice");
    }
    return chosen;
}

// A token path is not expanded below this probability, and at most this many
// reply tokens are evaluated; the mass left out is missing from the result.
constexpr double min_path_probability = 1e-4;
constexpr size_t max_path_evaluations = 256;

struct candidate {
    llama_token token;
    double probability;
};

struct exploration {
    dcs_llm &llm;
    const std::vector<std::string> &choices;
    std::vector<llama_token> path; // prompt tokens, then the reply so far
    size_t prompt_tokens;
    size_t evaluations = 0;
    double *probabilities;
};

const std::string &piece_of(dcs_llm &llm, llama_token token) {
    if (llm.pieces.empty()) {
        const int32_t n = llama_vocab_n_tokens(llm.vocab);
        llm.pieces.resize((size_t)n);
        for (int32_t t = 0; t < n; t++) {
            char piece[256];
            const int32_t length = llama_token_to_piece(llm.vocab, t, piece, (int32_t)sizeof piece, 0, false);
            if (length > 0) {
                llm.pieces[(size_t)t].assign(piece, (size_t)length);
            }
        }
    }
    return llm.pieces[(size_t)token];
}

// Tokens the choice grammar allows after reply `text`, with the probability
// of each under the model's distribution restricted to those tokens.
std::vector<candidate> allowed_tokens(exploration &walk, const std::string &text) {
    const float *logits = llama_get_logits_ith(walk.llm.context, -1);
    const int32_t n = llama_vocab_n_tokens(walk.llm.vocab);
    std::vector<const std::string *> open;
    bool complete = false;
    for (const std::string &choice : walk.choices) {
        if (choice == text) {
            complete = true;
        } else if (choice.compare(0, text.size(), text) == 0) {
            open.push_back(&choice);
        }
    }
    std::vector<candidate> allowed;
    double top = 0;
    for (int32_t t = 0; t < n; t++) {
        bool ok = false;
        if (llama_vocab_is_eog(walk.llm.vocab, t)) {
            ok = complete;
        } else {
            const std::string &piece = piece_of(walk.llm, t);
            for (size_t i = 0; !ok && !piece.empty() && i < open.size(); i++) {
                ok = open[i]->compare(text.size(), piece.size(), piece) == 0;
            }
        }
        if (ok) {
            if (allowed.empty() || logits[t] > top) {
                top = logits[t];
            }
            allowed.push_back({t, (double)logits[t]});
        }
    }
    double total = 0;
    for (candidate &c : allowed) {
        c.probability = std::exp(c.probability - top);
        total += c.probability;
    }
    for (candidate &c : allowed) {
        c.probability /= total;
    }
    return allowed;
}

// Adds to each choice the probability of every token path that spells it,
// starting from reply `text`, whose logits are current.
void explore(exploration &walk, const std::string &text, double mass) {
    const std::vector<candidate> allowed = allowed_tokens(walk, text);
    llama_memory_t memory = llama_get_memory(walk.llm.context);
    for (const candidate &c : allowed) {
        const double path_mass = mass * c.probability;
        const bool ends = llama_vocab_is_eog(walk.llm.vocab, c.token);
        const std::string next = ends ? text : text + piece_of(walk.llm, c.token);
        const int settled = ends ? -1 : settled_choice(walk.choices, next);
        if (ends || settled >= 0) {
            for (size_t i = 0; i < walk.choices.size(); i++) {
                if (walk.choices[i] == next) {
                    walk.probabilities[i] += path_mass;
                }
            }
            continue;
        }
        if (path_mass < min_path_probability || walk.evaluations >= max_path_evaluations) {
            continue;
        }
        const size_t position = walk.path.size();
        if (!llama_memory_seq_rm(memory, 0, (llama_pos)position, -1)) {
            throw std::runtime_error("the model cannot rewind its context to score choices");
        }
        walk.path.push_back(c.token);
        evaluate(walk.llm, walk.path, position, position + 1);
        walk.evaluations++;
        explore(walk, next, path_mass);
        walk.path.pop_back();
    }
}

void choice_probabilities(dcs_llm &llm, const std::string &prompt, const std::vector<std::string> &choices,
                          double *probabilities, dcs_llm_stats *stats) {
    const prefilled start = prefill(llm, prompt, choices);
    llama_memory_t memory = llama_get_memory(llm.context);
    exploration walk{llm, choices, start.tokens, start.tokens.size(), 0, probabilities};
    std::fill(probabilities, probabilities + choices.size(), 0.0);
    const auto clock = std::chrono::steady_clock::now();
    try {
        explore(walk, std::string(), 1.0);
    } catch (...) {
        llm.cached.clear();
        llama_memory_clear(memory, true);
        throw;
    }
    // Summing normalised path masses can overshoot one by a rounding error.
    for (size_t i = 0; i < choices.size(); i++) {
        probabilities[i] = std::min(probabilities[i], 1.0);
    }
    // Keep only the prompt in the cache.
    if (walk.evaluations && !llama_memory_seq_rm(memory, 0, (llama_pos)walk.prompt_tokens, -1)) {
        llama_memory_clear(memory, true);
        llm.cached.clear();
    }
    if (stats) {
        stats->prompt_tokens = walk.prompt_tokens;
        stats->reused_tokens = start.shared;
        stats->generated_tokens = walk.evaluations;
        stats->decode_tokens = walk.evaluations;
        stats->threads = llm.threads;
        stats->logits_digest = start.digest;
        stats->prefill_seconds = start.seconds;
        stats->decode_seconds = seconds_since(clock);
    }
}

std::vector<std::string> checked_choices(const char *const *choices, const size_t *choice_len, size_t n_choices) {
    std::vector<std::string> options;
    if (n_choices == 0) {
        throw std::runtime_error("choices must not be empty");
    }
    for (size_t i = 0; i < n_choices; i++) {
        if (choice_len[i] == 0) {
            throw std::runtime_error("a choice must not be an empty string");
        }
        options.emplace_back(choices[i], choice_len[i]);
        for (size_t j = 0; j < i; j++) {
            if (options[j] == options[i]) {
                throw std::runtime_error("choices must be distinct");
            }
        }
    }
    return options;
}

} // namespace

dcs_llm *dcs_llm_open(const char *path, const dcs_llm_options *options, char *error) {
    dcs_llm *llm = nullptr;
    try {
        backend_init();
        llm = new dcs_llm();
        llama_model_params model_params = llama_model_default_params();
        model_params.n_gpu_layers = options->gpu_layers;
        llm->model = llama_model_load_from_file(path, model_params);
        if (!llm->model) {
            throw std::runtime_error(std::string("could not load GGUF model '") + path + "'");
        }
        llm->vocab = llama_model_get_vocab(llm->model);
        const char *chat_template = llama_model_chat_template(llm->model, nullptr);
        if (!chat_template) {
            throw std::runtime_error("the model file has no chat template");
        }
        llm->chat_template = chat_template;
        const llama_token bos = llama_vocab_bos(llm->vocab);
        if (bos != LLAMA_TOKEN_NULL) {
            llm->bos = llama_vocab_get_text(llm->vocab, bos);
        }

        const unsigned hardware = std::thread::hardware_concurrency();
        const int32_t threads = options->threads > 0 ? options->threads : (int32_t)std::max(1u, hardware / 2);
        llama_context_params context_params = llama_context_default_params();
        context_params.n_ctx = (uint32_t)options->context_tokens;
        context_params.n_batch = (uint32_t)block_tokens;
        context_params.n_ubatch = (uint32_t)block_tokens;
        context_params.n_seq_max = 1;
        context_params.n_threads = threads;
        context_params.n_threads_batch = threads;
        llm->threads = (uint32_t)threads;
        llm->context = llama_init_from_model(llm->model, context_params);
        if (!llm->context) {
            throw std::runtime_error("could not create a model context");
        }
        llm->batch = llama_batch_ext_init(llm->context);
        if (!llm->batch) {
            throw std::runtime_error("could not create a token batch");
        }
        return llm;
    } catch (const std::exception &e) {
        set_error(error, e.what());
    } catch (...) {
        set_error(error, "unknown model runtime error");
    }
    dcs_llm_close(llm);
    return nullptr;
}

void dcs_llm_close(dcs_llm *llm) {
    if (!llm) {
        return;
    }
    if (llm->batch) {
        llama_batch_ext_free(llm->batch);
    }
    if (llm->context) {
        llama_free(llm->context);
    }
    if (llm->model) {
        llama_model_free(llm->model);
    }
    delete llm;
}

int dcs_llm_choose(dcs_llm *llm, const char *prompt, size_t prompt_len, const char *const *choices,
                   const size_t *choice_len, size_t n_choices, dcs_llm_stats *stats, char *error) {
    try {
        const std::vector<std::string> options = checked_choices(choices, choice_len, n_choices);
        std::lock_guard<std::mutex> guard(llm->lock);
        return choose(*llm, std::string(prompt, prompt_len), options, stats);
    } catch (const std::exception &e) {
        set_error(error, e.what());
    } catch (...) {
        set_error(error, "unknown model runtime error");
    }
    return -1;
}

int dcs_llm_choice_probabilities(dcs_llm *llm, const char *prompt, size_t prompt_len, const char *const *choices,
                                 const size_t *choice_len, size_t n_choices, double *probabilities,
                                 dcs_llm_stats *stats, char *error) {
    try {
        const std::vector<std::string> options = checked_choices(choices, choice_len, n_choices);
        std::lock_guard<std::mutex> guard(llm->lock);
        choice_probabilities(*llm, std::string(prompt, prompt_len), options, probabilities, stats);
        return 0;
    } catch (const std::exception &e) {
        set_error(error, e.what());
    } catch (...) {
        set_error(error, "unknown model runtime error");
    }
    return -1;
}
