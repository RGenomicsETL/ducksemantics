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
#include "llama-ext.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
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
    bool decision = false; // the model has a decision head; chat_template is its decision template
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

// A decision model reads one prompt that holds the state and all questions,
// and its head returns one score per option in a single pass. The
// template stored in the model lays the prompt out; these markers delimit the
// pieces so each question and option becomes one pooled span.
const std::string decision_sep = "<<clef:sep>>";
const std::string decision_mark_question = "<<clef:question>>";
const std::string decision_mark_option = "<<clef:option>>";

struct decision_option {
    std::string key;
    std::string description;
    bool described;
    size_t output;
};

struct decision_question {
    std::string id;
    std::string text;
    dcs_decision_kind kind;
    std::vector<decision_option> options;
};

std::string metadata(const llama_model *model, const std::string &key) {
    const int32_t length = llama_model_meta_val_str(model, key.c_str(), nullptr, 0);
    if (length < 0) {
        return {};
    }
    std::vector<char> value((size_t)length + 1);
    llama_model_meta_val_str(model, key.c_str(), value.data(), value.size());
    return std::string(value.data(), (size_t)length);
}

const char *decision_type(dcs_decision_kind kind) {
    return kind == DCS_DECISION_BOOLEAN ? "noul" : kind == DCS_DECISION_SCORE ? "score" : "choice";
}

// Caller text must not contain a marker: every marker starts with this
// prefix, which is broken up.
std::string without_markers(std::string text) {
    const std::string prefix = "<<clef:";
    for (size_t at = text.find(prefix); at != std::string::npos; at = text.find(prefix, at)) {
        text.replace(at, prefix.size(), "<<clef ");
    }
    return text;
}

// The softmax temperature the model was calibrated with, which can depend on
// the number of options; one when the model file records none.
double decision_temperature(const dcs_llm &llm, dcs_decision_kind kind, size_t n_options) {
    const std::string prefix = metadata(llm.model, "general.architecture") + ".decision.temperature." + decision_type(kind);
    const std::string bucket = kind == DCS_DECISION_SCORE ? "." + std::to_string(n_options) :
        kind == DCS_DECISION_BOOLEAN ? "" : n_options <= 2 ? ".2" : n_options <= 5 ? ".3_5" :
        n_options <= 10 ? ".6_10" : ".11";
    for (const std::string &key : {prefix + bucket, prefix}) {
        const double temperature = std::strtod(metadata(llm.model, key).c_str(), nullptr);
        if (std::isfinite(temperature) && temperature > 0) {
            return temperature;
        }
    }
    return 1.0;
}

void decide(dcs_llm &llm, const std::string &state, std::vector<decision_question> questions,
            double *probabilities, dcs_llm_stats *stats) {
    // Clef reads questions sorted by ID and choice options sorted by key.
    // Output offsets retain the caller's question and option order.
    std::sort(questions.begin(), questions.end(),
              [](const decision_question &a, const decision_question &b) { return a.id < b.id; });
    size_t n_options = 0;
    common_json fields = common_json::array();
    for (decision_question &question : questions) {
        if (question.kind == DCS_DECISION_CHOICE) {
            std::sort(question.options.begin(), question.options.end(),
                      [](const decision_option &a, const decision_option &b) { return a.key < b.key; });
        }
        common_json options = common_json::array();
        for (const decision_option &option : question.options) {
            options.push_back({{"description", option.described ? common_json_value(without_markers(option.description)) :
                                                               common_json_value(nullptr)},
                               {"key", option.key}});
        }
        fields.push_back({{"id", question.id}, {"instructions", without_markers(question.text)},
                          {"options", std::move(options)}, {"type", decision_type(question.kind)}});
        n_options += question.options.size();
    }
    common_json input = {{"images", common_json::array()}, {"mark_option", decision_mark_option},
                         {"mark_question", decision_mark_question}, {"questions", std::move(fields)},
                         {"sep", decision_sep}, {"state", without_markers(state)}};

    jinja::lexer lexer;
    auto lexed = lexer.tokenize(llm.chat_template);
    jinja::program program = jinja::parse_from_tokens(lexed);
    jinja::caps_get(program);
    jinja::context context(llm.chat_template);
    jinja::global_from_json(context, input, false);
    jinja::runtime runtime(context);
    const jinja::value rendered = runtime.execute(program);
    std::string prompt;
    for (const auto &part : jinja::runtime::gather_string_parts(rendered)->as_string().parts) {
        prompt += part.val;
    }

    // Each piece between separators is tokenized on its own; a marked piece is
    // one span, numbered from one.
    std::vector<llama_token> tokens;
    std::vector<int32_t> span_of;
    std::vector<llama_pool_span_type> span_types;
    size_t question_index = 0;
    for (size_t at = 0;;) {
        const size_t found = prompt.find(decision_sep, at);
        const size_t end = found == std::string::npos ? prompt.size() : found;
        std::string piece = prompt.substr(at, end - at);
        llama_pool_span_type type = LLAMA_POOL_SPAN_TYPE_DEFAULT;
        if (piece.compare(0, decision_mark_question.size(), decision_mark_question) == 0) {
            piece.erase(0, decision_mark_question.size());
            if (question_index == questions.size()) {
                throw std::runtime_error("the decision template rendered too many questions");
            }
            const dcs_decision_kind kind = questions[question_index++].kind;
            type = kind == DCS_DECISION_BOOLEAN ? LLAMA_POOL_SPAN_TYPE_DECISION_QUESTION_NOUL :
                   kind == DCS_DECISION_SCORE ? LLAMA_POOL_SPAN_TYPE_DECISION_QUESTION_SCORE :
                   LLAMA_POOL_SPAN_TYPE_DECISION_QUESTION_CHOICE;
        } else if (piece.compare(0, decision_mark_option.size(), decision_mark_option) == 0) {
            piece.erase(0, decision_mark_option.size());
            type = LLAMA_POOL_SPAN_TYPE_DECISION_OPTION;
        }
        std::vector<llama_token> buffer(piece.size() + 8);
        const int32_t n = llama_tokenize(llm.vocab, piece.data(), (int32_t)piece.size(), buffer.data(),
                                         (int32_t)buffer.size(), false, true);
        if (n < 0) {
            throw std::runtime_error("could not tokenize the decision prompt");
        }
        int32_t span = 0;
        if (type != LLAMA_POOL_SPAN_TYPE_DEFAULT) {
            if (n == 0) {
                throw std::runtime_error("a question or option has no tokens");
            }
            span_types.push_back(type);
            span = (int32_t)span_types.size();
        }
        tokens.insert(tokens.end(), buffer.begin(), buffer.begin() + n);
        span_of.insert(span_of.end(), (size_t)n, span);
        if (found == std::string::npos) {
            break;
        }
        at = found + decision_sep.size();
    }
    if (question_index != questions.size() || span_types.size() != n_options + questions.size()) {
        throw std::runtime_error("the decision template did not render every question and option");
    }
    // The head reads the whole prompt in one batch.
    const size_t window = llama_n_batch(llm.context);
    if (tokens.size() > window) {
        throw std::runtime_error("decision prompt of " + std::to_string(tokens.size()) +
                                 " tokens does not fit the context of " + std::to_string(window) +
                                 " tokens; raise dcs_context_tokens");
    }

    const auto clock = std::chrono::steady_clock::now();
    llama_memory_t memory = llama_get_memory(llm.context);
    if (memory) {
        llama_memory_clear(memory, true);
    }
    llama_batch_ext_clear(llm.batch);
    bool queued = true;
    for (size_t i = 0; queued && i < tokens.size(); i++) {
        llama_pos position = (llama_pos)i;
        const int32_t index = llama_batch_ext_add_token(llm.batch, 0, tokens[i]);
        queued = index >= 0 && llama_batch_ext_set_pos(llm.batch, index, &position) &&
                 llama_batch_ext_set_output_embd(llm.batch, index, i + 1 == tokens.size()) &&
                 (span_of[i] == 0 || llama_batch_ext_set_pool_span(llm.batch, index, span_of[i]));
    }
    for (size_t s = 0; queued && s < span_types.size(); s++) {
        queued = llama_batch_ext_set_pool_span_type(llm.batch, (int32_t)s + 1, span_types[s]);
    }
    if (!queued) {
        throw std::runtime_error("could not queue the decision prompt");
    }
    if (llama_process(llm.context, LLAMA_PROCESS_TYPE_DECODE, llm.batch) != 0) {
        throw std::runtime_error("decision model evaluation failed");
    }

    // One scalar per option span, in prompt order; softmax per question.
    std::vector<float> scores;
    for (size_t s = 0; s < span_types.size(); s++) {
        if (span_types[s] != LLAMA_POOL_SPAN_TYPE_DECISION_OPTION) {
            continue;
        }
        const float *score = llama_get_embeddings_pool_span(llm.context, (int32_t)s + 1);
        if (!score || !std::isfinite(score[0])) {
            throw std::runtime_error("the decision head returned no score for an option");
        }
        scores.push_back(score[0]);
    }
    size_t offset = 0;
    for (const decision_question &question : questions) {
        const size_t count = question.options.size();
        const double temperature = decision_temperature(llm, question.kind, count);
        std::vector<double> adjusted(scores.begin() + offset, scores.begin() + offset + count);
        if (question.kind == DCS_DECISION_SCORE) {
            const std::string bias = metadata(llm.model, metadata(llm.model, "general.architecture") +
                                             ".decision.score_bias." + std::to_string(count));
            if (!bias.empty()) {
                const char *at = bias.c_str();
                for (size_t i = 0; i < count; i++) {
                    char *end;
                    const double value = std::strtod(at, &end);
                    if (end == at || !std::isfinite(value) || (i + 1 < count ? *end != ',' : *end != '\0')) {
                        throw std::runtime_error("invalid score bias metadata");
                    }
                    adjusted[i] += value;
                    at = end + (i + 1 < count);
                }
            }
        }
        const double top = *std::max_element(adjusted.begin(), adjusted.end());
        double total = 0;
        for (size_t i = 0; i < count; i++) {
            total += probabilities[question.options[i].output] = std::exp((adjusted[i] - top) / temperature);
        }
        for (const decision_option &option : question.options) {
            probabilities[option.output] /= total;
        }
        offset += count;
    }
    if (stats) {
        uint64_t digest = 14695981039346656037ULL;
        const unsigned char *bytes = reinterpret_cast<const unsigned char *>(scores.data());
        for (size_t i = 0; i < scores.size() * sizeof(float); i++) {
            digest = (digest ^ bytes[i]) * 1099511628211ULL;
        }
        *stats = dcs_llm_stats();
        stats->prompt_tokens = tokens.size();
        stats->threads = llm.threads;
        stats->logits_digest = digest;
        stats->prefill_seconds = seconds_since(clock);
    }
}

void require_chat_model(const dcs_llm &llm) {
    if (llm.decision) {
        throw std::runtime_error("the model is a decision model; use dcs_decide");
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
        const std::string head = metadata(llm->model, metadata(llm->model, "general.architecture") + ".decision.type");
        llm->decision = !head.empty();
        if (llm->decision && head != "clef") {
            throw std::runtime_error("unsupported decision head '" + head + "'");
        }
        const char *chat_template = llama_model_chat_template(llm->model, llm->decision ? "systemone" : nullptr);
        if (!chat_template) {
            throw std::runtime_error(llm->decision ? "the decision model has no decision template"
                                                   : "the model file has no chat template");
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
        if (llm->decision) {
            // The decision head pools spans over the whole prompt in one batch
            // and returns its scores as embeddings.
            context_params.n_batch = (uint32_t)options->context_tokens;
            context_params.n_ubatch = (uint32_t)options->context_tokens;
            context_params.embeddings = true;
            context_params.pooling_type = LLAMA_POOLING_TYPE_NONE;
            context_params.n_outputs_max = context_params.n_batch;
            context_params.n_outputs_max_per_seq = 1;
        }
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
        require_chat_model(*llm);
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
        require_chat_model(*llm);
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

int dcs_llm_decide_joint(dcs_llm *llm, const char *state, size_t state_len,
                        const dcs_llm_question *input, size_t n_questions,
                        const char *const *keys, const size_t *key_len, const char *const *descriptions,
                        const size_t *description_len, size_t n_options, double *probabilities,
                        dcs_llm_stats *stats, char *error) {
    try {
        if (!llm->decision) {
            throw std::runtime_error("the model has no decision head; use dcs_choose_probabilities");
        }
        if (!n_questions || n_questions > 256 || !n_options || n_options > 256) {
            throw std::runtime_error("dcs_decide requires 1 to 256 questions and 1 to 256 total options");
        }
        std::vector<decision_question> questions;
        size_t offset = 0;
        for (size_t q = 0; q < n_questions; q++) {
            const dcs_llm_question &in = input[q];
            const std::string id = in.id ? std::string(in.id, in.id_len) : std::string();
            if (id.empty() || id.find("<<clef:") != std::string::npos) {
                throw std::runtime_error("question IDs must be nonempty and contain no Clef markers");
            }
            for (const decision_question &other : questions) {
                if (other.id == id) {
                    throw std::runtime_error("question IDs must be distinct");
                }
            }
            if (in.option_offset != offset || in.n_options > n_options - offset) {
                throw std::runtime_error("invalid decision option offsets");
            }
            const std::vector<std::string> names = checked_choices(keys + offset, key_len + offset, in.n_options);
            if (in.kind != DCS_DECISION_CHOICE && in.kind != DCS_DECISION_BOOLEAN && in.kind != DCS_DECISION_SCORE) {
                throw std::runtime_error("unknown decision question type");
            }
            if (in.kind == DCS_DECISION_BOOLEAN && names != std::vector<std::string>{"false", "true"}) {
                throw std::runtime_error("boolean questions require false and true options, in that order");
            }
            if (in.kind == DCS_DECISION_SCORE && in.n_options < 2) {
                throw std::runtime_error("score questions require at least two levels");
            }
            decision_question question{id, std::string(in.question, in.question_len), in.kind, {}};
            for (size_t i = 0; i < names.size(); i++) {
                if (names[i].find("<<clef:") != std::string::npos) {
                    throw std::runtime_error("option keys must contain no Clef markers");
                }
                const bool described = descriptions && descriptions[offset + i];
                if (in.kind == DCS_DECISION_SCORE && (names[i] != std::to_string(i) || !described)) {
                    throw std::runtime_error("score options require descriptions and consecutive keys from 0");
                }
                question.options.push_back({names[i], described ? std::string(descriptions[offset + i],
                                               description_len[offset + i]) : std::string(), described, offset + i});
            }
            questions.push_back(std::move(question));
            offset += in.n_options;
        }
        if (offset != n_options) {
            throw std::runtime_error("invalid decision option count");
        }
        std::lock_guard<std::mutex> guard(llm->lock);
        decide(*llm, std::string(state, state_len), std::move(questions), probabilities, stats);
        return 0;
    } catch (const std::exception &e) {
        set_error(error, e.what());
    } catch (...) {
        set_error(error, "unknown model runtime error");
    }
    return -1;
}

int dcs_llm_decide(dcs_llm *llm, const char *state, size_t state_len, const char *question, size_t question_len,
                   const char *const *keys, const size_t *key_len, const char *const *descriptions,
                   const size_t *description_len, size_t n_options, double *probabilities, dcs_llm_stats *stats,
                   char *error) {
    const dcs_llm_question input = {"decision", 8, question, question_len, DCS_DECISION_CHOICE, 0, n_options};
    return dcs_llm_decide_joint(llm, state, state_len, &input, 1, keys, key_len, descriptions,
                               description_len, n_options, probabilities, stats, error);
}
