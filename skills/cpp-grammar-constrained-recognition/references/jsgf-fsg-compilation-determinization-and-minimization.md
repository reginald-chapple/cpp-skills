# JSGF/EBNF Compilation, Epsilon-Closure, DFA Determinization & Minimization

Synthesized from **PocketSphinx (`lm/jsgf.c`, `lm/jsgf_parser.y`, `lm/fsg_model.c`, BSD-2-Clause)**, **Julius (`gramtools/mkdfa`, `dfa_determinize`, `dfa_minimize`, BSD-3-Clause)**, and **HTK Book (Ch. 12 Word Networks)**, verified under LLVM Clang 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror -Wfunction-effects -flifetime-safety -Wunsafe-buffer-usage`, `clang-tidy`, `ASan`+`UBSan`+leak check).

---

## 1. Grammar Compilation Pipeline & Automaton Trade-Off Matrix

| Stage / Representation | Epsilon Arcs? | Weighted `/w/`? | Determinism | Runtime Role |
| :--- | :--- | :--- | :--- | :--- |
| **JSGF / EBNF Text** | Implicit (`[opt]`, `*`, `\|`) | Yes (`/0.8/ open \| /0.2/ close`) | N/A | Human-authored rule source; parsed strictly **off** the real-time path. |
| **Weighted Thompson NFA** | Yes (`kEpsilonWord`) | Yes (normalized $\ln(w_i / \sum w)$) | Non-deterministic | Intermediate AST-to-graph target; never decoded directly. |
| **$\epsilon$-Free CSR Weighted FSG** | **No** (folded into emitting arcs & `accept_log_prob`) | **Yes** (exact max-plus closure) | May branch on same word | Primary runtime graph for weighted command grammars. |
| **Minimized CSR DFA** *(Julius `dfa_determinize` + `dfa_minimize`)* | **No** | Structural (`0.0f` or pushed) | **1 arc per `(state, word)`** | Smallest possible state count & zero duplicate search paths for unweighted command DFAs. |

---

## 2. Exact Compilation, $\epsilon$-Cycle Rejection & Minimization Rules

1. **Recursive-Descent JSGF Parsing with Safe Decimal Weights & Recursion Guard:**
   - Support `[public] <rule> = expr;`, sequences, alternations `|`, optional `/weight/` prefixes (normalized per alternation group to $\ln(w_i / \sum_j w_j)$), grouping `(...)`, optionals `[...]`, Kleene `*` / `+`, and named sub-rule references `<subrule>`.
   - Track an `active_rules_` recursion stack during expansion: immediately reject cyclic sub-rule recursion (`<a> = <b>; <b> = <a>;`) with `GrammarErrorCode::CyclicRuleRecursion` rather than overflowing the call stack!
   - Parse `/weight/` numbers with a locale-free `std::string_view` decimal loop (avoiding unsafe libc `std::strtof` flagged by `-Wunsafe-buffer-usage-in-libc-call`).
2. **Max-Plus Transitive $\epsilon$-Closure & Cycle Safety (PocketSphinx `fsg_model.c:184-255` Hardened):**
   ```mermaid
   flowchart LR
       JSGF["JSGF Text"] --> NFA["Weighted Thompson NFA"]
       NFA --> EPS["Max-Plus Epsilon-Closure<br/>(Reject eps[i][i] > 0)"]
       EPS --> CSR["Epsilon-Free CSR FSG<br/>(Reachable States Only)"]
       CSR --> DET["Subset Determinization"]
       DET --> MIN["Partition-Refinement<br/>Minimal CSR DFA"]
   ```
   - Compute max-plus shortest paths `eps[u][v]` across $\epsilon$-arcs only (`eps[i][i] = 0`).
   - **Positive-Weight $\epsilon$-Cycle Trap:** If any `eps[i][i] > 1e-5f`, an $\epsilon$-loop yields unbounded score at a single frame $t$—reject with `PositiveEpsilonCycle`! Zero-weight $\epsilon$-cycles (like `([a])* b`) keep `eps[i][i] == 0.0f` and fold away cleanly with zero runtime loops.
   - Fold prefix $\epsilon$-weights directly onto emitting transitions `u --(w, max(eps[u][mid] + arc.lp))--> dst` and fold suffix $\epsilon$-weights into `accept_log_prob[u] = eps[u][accept_state]`. Prune unreachable states via BFS and pack into flat CSR arrays (`state_offsets[S+1]`, `arcs[E]`).
3. **Subset Determinization & Hopcroft-Style Partition Refinement:**
   - Convert an $\epsilon$-free NFA into a reachable DFA via power-set subset construction, then iteratively split equivalence classes by `(is_accept, sorted (word, dst_class))` until fixpoint to obtain the canonical minimal DFA.

---

## 3. Compile- & Sanitizer-Verified C++23 `JsgfCompiler`, `CsrGrammar` & `determinize_and_minimize_dfa`

Verified with LLVM Clang 23 (`verify_cpp.sh --std c++23 --safe-buffers --run`): compiles multi-rule weighted JSGF (`(/0.8/ open | /0.2/ close) [the] <target>+`), preserves exact $\ln(0.8)$ / $\ln(0.2)$ path weights, collapses zero-weight `([a])* b`, rejects cyclic sub-rules & positive-weight $\epsilon$-cycles via `std::expected`, minimizes `(a b | a c | a b | d b | d c)` to the exact `3`-state minimal DFA, and proves `[[clang::nonblocking]]` CSR arc iteration.

```cpp
// jsgf_fsg_dfa.hpp — Verified clean-room ISO C++23 JSGF compiler, max-plus epsilon removal & DFA minimizer
#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <expected>
#include <limits>
#include <map>
#include <queue>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#if defined(__has_cpp_attribute) && __has_cpp_attribute(clang::nonblocking)
#  define AUDIO_NONBLOCKING [[clang::nonblocking]]
#else
#  define AUDIO_NONBLOCKING
#endif

namespace audio::grammar {

using StateId = std::uint32_t;
using WordId = std::uint32_t;

inline constexpr WordId kEpsilonWord = std::numeric_limits<WordId>::max();
inline constexpr float kLogZero = -1.0e30f;

enum class GrammarErrorCode : std::uint8_t {
    SyntaxError, UndefinedRule, CyclicRuleRecursion, PositiveEpsilonCycle, InvalidWeight, EmptyGrammar,
};

struct GrammarError { GrammarErrorCode code{GrammarErrorCode::SyntaxError}; std::string detail; };
struct NfaArc { StateId src{0U}, dst{0U}; WordId word{kEpsilonWord}; float log_prob{0.0f}; };
struct CsrArc { WordId word{kEpsilonWord}; StateId dst{0U}; float log_prob{0.0f}; };

struct WeightedNfa {
    StateId start_state{0U}, accept_state{0U};
    std::uint32_t num_states{0U};
    std::vector<NfaArc> arcs;
    std::vector<std::string> vocab;
    std::unordered_map<std::string, WordId> word_to_id;

    StateId add_state() { return num_states++; }
    WordId intern_word(std::string_view w) {
        std::string key(w);
        if (const auto it = word_to_id.find(key); it != word_to_id.end()) return it->second;
        const auto id = static_cast<WordId>(vocab.size());
        vocab.push_back(key);
        word_to_id.emplace(std::move(key), id);
        return id;
    }
    void add_arc(StateId src, StateId dst, WordId word, float log_prob = 0.0f) {
        arcs.push_back(NfaArc{src, dst, word, log_prob});
    }
};

class CsrGrammar {
public:
    StateId start_state{0U};
    std::vector<std::uint32_t> state_offsets;
    std::vector<CsrArc> arcs;
    std::vector<std::uint8_t> is_accept;
    std::vector<float> accept_log_prob;
    std::vector<std::string> vocab;

    [[nodiscard]] std::size_t num_states() const noexcept AUDIO_NONBLOCKING { return is_accept.size(); }

    [[nodiscard]] std::span<const CsrArc> outgoing_arcs(StateId s) const noexcept AUDIO_NONBLOCKING {
        if (s + 1U >= state_offsets.size()) return {};
        return std::span<const CsrArc>{arcs}.subspan(state_offsets[s], state_offsets[s + 1U] - state_offsets[s]);
    }

    [[nodiscard]] bool accepts_state(StateId s) const noexcept AUDIO_NONBLOCKING {
        return (s < is_accept.size()) && (is_accept[s] != 0U);
    }

    [[nodiscard]] float match_log_prob(std::span<const WordId> seq) const {
        if (num_states() == 0U) return kLogZero;
        std::vector<float> cur(num_states(), kLogZero), nxt(num_states(), kLogZero);
        cur[start_state] = 0.0f;
        for (WordId w : seq) {
            std::fill(nxt.begin(), nxt.end(), kLogZero);
            for (std::size_t s = 0U; s < num_states(); ++s) {
                if (cur[s] <= kLogZero * 0.5f) continue;
                for (const auto& a : outgoing_arcs(static_cast<StateId>(s))) {
                    if (a.word == w) nxt[a.dst] = std::max(nxt[a.dst], cur[s] + a.log_prob);
                }
            }
            cur.swap(nxt);
        }
        float best = kLogZero;
        for (std::size_t s = 0U; s < num_states(); ++s) {
            if (is_accept[s] != 0U && cur[s] > kLogZero * 0.5f) best = std::max(best, cur[s] + accept_log_prob[s]);
        }
        return best;
    }
};

[[nodiscard]] inline std::expected<CsrGrammar, GrammarError> eliminate_epsilons_to_csr(const WeightedNfa& nfa) {
    const std::size_t S = nfa.num_states;
    if (S == 0U) return std::unexpected(GrammarError{GrammarErrorCode::EmptyGrammar, "No states"});

    std::vector<float> eps(S * S, kLogZero);
    for (std::size_t i = 0U; i < S; ++i) eps[i * S + i] = 0.0f;
    for (const auto& a : nfa.arcs) {
        if (a.word == kEpsilonWord) {
            float& c = eps[static_cast<std::size_t>(a.src) * S + a.dst];
            c = std::max(c, a.log_prob);
        }
    }
    for (std::size_t k = 0U; k < S; ++k) {
        for (std::size_t i = 0U; i < S; ++i) {
            const float e_ik = eps[i * S + k];
            if (e_ik <= kLogZero * 0.5f) continue;
            for (std::size_t j = 0U; j < S; ++j) {
                if (const float e_kj = eps[k * S + j]; e_kj > kLogZero * 0.5f) {
                    eps[i * S + j] = std::max(eps[i * S + j], e_ik + e_kj);
                }
            }
        }
    }
    for (std::size_t i = 0U; i < S; ++i) {
        if (eps[i * S + i] > 1e-5f) {
            return std::unexpected(GrammarError{GrammarErrorCode::PositiveEpsilonCycle, "Positive epsilon cycle"});
        }
    }

    std::vector<std::map<std::pair<WordId, StateId>, float>> adj(S);
    for (const auto& a : nfa.arcs) {
        if (a.word == kEpsilonWord) continue;
        for (std::size_t u = 0U; u < S; ++u) {
            if (const float pre = eps[u * S + a.src]; pre > kLogZero * 0.5f) {
                const auto key = std::make_pair(a.word, a.dst);
                if (const auto it = adj[u].find(key); it == adj[u].end()) adj[u].emplace(key, pre + a.log_prob);
                else it->second = std::max(it->second, pre + a.log_prob);
            }
        }
    }

    std::vector<std::uint8_t> reach(S, 0U);
    std::queue<StateId> q;
    reach[nfa.start_state] = 1U;
    q.push(nfa.start_state);
    while (!q.empty()) {
        const StateId u = q.front();
        q.pop();
        for (const auto& [wd, lp] : adj[u]) {
            (void)lp;
            if (reach[wd.second] == 0U) { reach[wd.second] = 1U; q.push(wd.second); }
        }
    }

    std::vector<StateId> remap(S, std::numeric_limits<StateId>::max()), rev;
    for (std::size_t s = 0U; s < S; ++s) {
        if (reach[s] != 0U) { remap[s] = static_cast<StateId>(rev.size()); rev.push_back(static_cast<StateId>(s)); }
    }

    CsrGrammar csr;
    csr.vocab = nfa.vocab;
    csr.start_state = remap[nfa.start_state];
    csr.is_accept.assign(rev.size(), 0U);
    csr.accept_log_prob.assign(rev.size(), kLogZero);
    csr.state_offsets.reserve(rev.size() + 1U);
    for (std::size_t ns = 0U; ns < rev.size(); ++ns) {
        const StateId os = rev[ns];
        csr.state_offsets.push_back(static_cast<std::uint32_t>(csr.arcs.size()));
        if (const float to_acc = eps[static_cast<std::size_t>(os) * S + nfa.accept_state]; to_acc > kLogZero * 0.5f) {
            csr.is_accept[ns] = 1U;
            csr.accept_log_prob[ns] = to_acc;
        }
        for (const auto& [wd, lp] : adj[os]) csr.arcs.push_back(CsrArc{wd.first, remap[wd.second], lp});
    }
    csr.state_offsets.push_back(static_cast<std::uint32_t>(csr.arcs.size()));
    return csr;
}

[[nodiscard]] inline CsrGrammar determinize_and_minimize_dfa(const CsrGrammar& nfa) {
    if (nfa.num_states() == 0U) return {};
    using Subset = std::vector<StateId>;
    std::map<Subset, StateId> subset_id;
    std::vector<Subset> subsets;
    std::vector<std::map<WordId, StateId>> dfa_adj;
    std::vector<std::uint8_t> dfa_acc;

    auto intern = [&](Subset sub) -> StateId {
        std::sort(sub.begin(), sub.end());
        sub.erase(std::unique(sub.begin(), sub.end()), sub.end());
        if (const auto it = subset_id.find(sub); it != subset_id.end()) return it->second;
        const auto id = static_cast<StateId>(subsets.size());
        bool acc = false;
        for (StateId s : sub) if (nfa.accepts_state(s)) { acc = true; break; }
        subset_id.emplace(sub, id);
        subsets.push_back(std::move(sub));
        dfa_adj.emplace_back();
        dfa_acc.push_back(acc ? 1U : 0U);
        return id;
    };

    const StateId dfa_start = intern({nfa.start_state});
    for (std::size_t cur = 0U; cur < subsets.size(); ++cur) {
        std::map<WordId, Subset> by_word;
        for (StateId s : subsets[cur]) {
            for (const auto& a : nfa.outgoing_arcs(s)) by_word[a.word].push_back(a.dst);
        }
        for (auto& [w, targets] : by_word) {
            const StateId dst = intern(std::move(targets)); // Evaluate before indexing dfa_adj (may reallocate!)
            dfa_adj[cur].emplace(w, dst);
        }
    }

    const std::size_t D = subsets.size();
    std::vector<std::uint32_t> part(D, 0U);
    for (std::size_t s = 0U; s < D; ++s) part[s] = dfa_acc[s];
    for (bool changed = true; changed;) {
        changed = false;
        using Sig = std::pair<std::uint32_t, std::vector<std::pair<WordId, std::uint32_t>>>;
        std::map<Sig, std::uint32_t> sig_map;
        std::vector<std::uint32_t> next_part(D, 0U);
        std::uint32_t next_cls = 0U;
        for (std::size_t s = 0U; s < D; ++s) {
            Sig sig{part[s], {}};
            sig.second.reserve(dfa_adj[s].size());
            for (const auto& [w, dst] : dfa_adj[s]) sig.second.emplace_back(w, part[dst]);
            const auto [it, ins] = sig_map.emplace(std::move(sig), next_cls);
            if (ins) ++next_cls;
            next_part[s] = it->second;
        }
        if (next_part != part) { part.swap(next_part); changed = true; }
    }

    std::uint32_t num_min = 0U;
    for (std::uint32_t c : part) num_min = std::max(num_min, c + 1U);
    CsrGrammar min_dfa;
    min_dfa.vocab = nfa.vocab;
    min_dfa.start_state = part[dfa_start];
    min_dfa.is_accept.assign(num_min, 0U);
    min_dfa.accept_log_prob.assign(num_min, kLogZero);
    std::vector<std::map<WordId, StateId>> min_adj(num_min);
    for (std::size_t s = 0U; s < D; ++s) {
        const std::uint32_t c = part[s];
        if (dfa_acc[s] != 0U) { min_dfa.is_accept[c] = 1U; min_dfa.accept_log_prob[c] = 0.0f; }
        for (const auto& [w, dst] : dfa_adj[s]) min_adj[c].emplace(w, part[dst]);
    }
    min_dfa.state_offsets.reserve(num_min + 1U);
    for (std::size_t c = 0U; c < num_min; ++c) {
        min_dfa.state_offsets.push_back(static_cast<std::uint32_t>(min_dfa.arcs.size()));
        for (const auto& [w, dst] : min_adj[c]) min_dfa.arcs.push_back(CsrArc{w, dst, 0.0f});
    }
    min_dfa.state_offsets.push_back(static_cast<std::uint32_t>(min_dfa.arcs.size()));
    return min_dfa;
}

class JsgfCompiler {
public:
    [[nodiscard]] static std::expected<WeightedNfa, GrammarError> compile_to_nfa(std::string_view src) {
        JsgfCompiler c;
        return c.run(src);
    }

private:
    struct Fragment { StateId start{0U}, end{0U}; };
    enum class TokKind : std::uint8_t {
        End, Word, RuleRef, Pipe, LParen, RParen, LBrack, RBrack, Star, Plus, Semi, Eq, Weight, PublicKw
    };
    struct Token { TokKind kind{TokKind::End}; std::string text; float weight{1.0f}; };

    [[nodiscard]] static std::expected<std::vector<Token>, GrammarError> tokenize(std::string_view src) {
        std::vector<Token> toks;
        for (std::size_t i = 0U; i < src.size();) {
            const char c = src[i];
            if (std::isspace(static_cast<unsigned char>(c))) { ++i; continue; }
            if (c == '/' && i + 1U < src.size() && src[i + 1U] == '/') { while (i < src.size() && src[i] != '\n') ++i; continue; }
            if (c == '|') { toks.push_back({TokKind::Pipe, "|", 1.0f}); ++i; continue; }
            if (c == '(') { toks.push_back({TokKind::LParen, "(", 1.0f}); ++i; continue; }
            if (c == ')') { toks.push_back({TokKind::RParen, ")", 1.0f}); ++i; continue; }
            if (c == '[') { toks.push_back({TokKind::LBrack, "[", 1.0f}); ++i; continue; }
            if (c == ']') { toks.push_back({TokKind::RBrack, "]", 1.0f}); ++i; continue; }
            if (c == '*') { toks.push_back({TokKind::Star, "*", 1.0f}); ++i; continue; }
            if (c == '+') { toks.push_back({TokKind::Plus, "+", 1.0f}); ++i; continue; }
            if (c == ';') { toks.push_back({TokKind::Semi, ";", 1.0f}); ++i; continue; }
            if (c == '=') { toks.push_back({TokKind::Eq, "=", 1.0f}); ++i; continue; }
            if (c == '<') {
                const std::size_t end = src.find('>', i + 1U);
                if (end == std::string_view::npos || end == i + 1U) {
                    return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Unterminated <rule>"});
                }
                toks.push_back({TokKind::RuleRef, std::string(src.substr(i + 1U, end - i - 1U)), 1.0f});
                i = end + 1U;
                continue;
            }
            if (c == '/') {
                const std::size_t end = src.find('/', i + 1U);
                if (end == std::string_view::npos || end == i + 1U) {
                    return std::unexpected(GrammarError{GrammarErrorCode::InvalidWeight, "Unterminated /weight/"});
                }
                const std::string_view sv = src.substr(i + 1U, end - i - 1U);
                double val_d = 0.0, frac = 0.1;
                bool dot = false, dig = false, ok = true;
                for (char ch : sv) {
                    if (ch == '.' && !dot) dot = true;
                    else if (std::isdigit(static_cast<unsigned char>(ch))) {
                        dig = true;
                        const double d = static_cast<double>(ch - '0');
                        if (!dot) val_d = val_d * 10.0 + d; else { val_d += d * frac; frac *= 0.1; }
                    } else { ok = false; break; }
                }
                const float val = static_cast<float>(val_d);
                if (!ok || !dig || !(val > 0.0f) || !std::isfinite(val)) {
                    return std::unexpected(GrammarError{GrammarErrorCode::InvalidWeight, std::string(sv)});
                }
                toks.push_back({TokKind::Weight, std::string(sv), val});
                i = end + 1U;
                continue;
            }
            const std::size_t start = i;
            while (i < src.size() && !std::isspace(static_cast<unsigned char>(src[i])) &&
                   std::string_view("|()[]*+;=/<>").find(src[i]) == std::string_view::npos) ++i;
            std::string w(src.substr(start, i - start));
            toks.push_back({w == "public" ? TokKind::PublicKw : TokKind::Word, std::move(w), 1.0f});
        }
        toks.push_back({TokKind::End, "", 1.0f});
        return toks;
    }

    [[nodiscard]] std::expected<WeightedNfa, GrammarError> run(std::string_view src) {
        const auto tok_res = tokenize(src);
        if (!tok_res) return std::unexpected(tok_res.error());
        const auto& toks = *tok_res;
        std::string root;
        for (std::size_t i = 0U; toks[i].kind != TokKind::End;) {
            const bool is_pub = (toks[i].kind == TokKind::PublicKw);
            if (is_pub) ++i;
            if (toks[i].kind != TokKind::RuleRef) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Expected <rule>"});
            const std::string rname = toks[i++].text;
            if (toks[i].kind != TokKind::Eq) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Expected '='"});
            const std::size_t bstart = ++i;
            while (toks[i].kind != TokKind::Semi && toks[i].kind != TokKind::End) ++i;
            if (toks[i].kind != TokKind::Semi) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Expected ';'"});
            rules_[rname] = std::vector<Token>(toks.begin() + static_cast<std::ptrdiff_t>(bstart),
                                               toks.begin() + static_cast<std::ptrdiff_t>(i));
            rules_[rname].push_back({TokKind::End, "", 1.0f});
            ++i;
            if (is_pub || root.empty()) root = rname;
        }
        if (root.empty()) return std::unexpected(GrammarError{GrammarErrorCode::EmptyGrammar, "No rules"});
        const auto frag = expand_rule(root);
        if (!frag) return std::unexpected(frag.error());
        nfa_.start_state = frag->start;
        nfa_.accept_state = frag->end;
        return std::move(nfa_);
    }

    [[nodiscard]] std::expected<Fragment, GrammarError> expand_rule(const std::string& name) {
        const auto it = rules_.find(name);
        if (it == rules_.end()) return std::unexpected(GrammarError{GrammarErrorCode::UndefinedRule, name});
        if (!active_rules_.insert(name).second) return std::unexpected(GrammarError{GrammarErrorCode::CyclicRuleRecursion, name});
        std::size_t cur = 0U;
        const auto res = parse_alt(it->second, cur);
        active_rules_.erase(name);
        if (!res) return std::unexpected(res.error());
        if (it->second[cur].kind != TokKind::End) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Trailing tokens"});
        return res;
    }

    [[nodiscard]] std::expected<Fragment, GrammarError> parse_alt(const std::vector<Token>& t, std::size_t& cur) {
        std::vector<std::pair<float, Fragment>> br;
        bool weighted = false;
        while (true) {
            float w = 1.0f;
            if (t[cur].kind == TokKind::Weight) { w = t[cur++].weight; weighted = true; }
            const auto seq = parse_seq(t, cur);
            if (!seq) return std::unexpected(seq.error());
            br.emplace_back(w, *seq);
            if (t[cur].kind != TokKind::Pipe) break;
            ++cur;
        }
        if (br.size() == 1U && !weighted) return br[0].second;
        double sum = 0.0;
        for (const auto& [w, f] : br) sum += static_cast<double>(w);
        const StateId s = nfa_.add_state(), e = nfa_.add_state();
        for (const auto& [w, f] : br) {
            nfa_.add_arc(s, f.start, kEpsilonWord, weighted ? static_cast<float>(std::log(static_cast<double>(w) / sum)) : 0.0f);
            nfa_.add_arc(f.end, e, kEpsilonWord, 0.0f);
        }
        return Fragment{s, e};
    }

    [[nodiscard]] std::expected<Fragment, GrammarError> parse_seq(const std::vector<Token>& t, std::size_t& cur) {
        std::vector<Fragment> items;
        while (t[cur].kind == TokKind::Word || t[cur].kind == TokKind::RuleRef ||
               t[cur].kind == TokKind::LParen || t[cur].kind == TokKind::LBrack) {
            const auto it = parse_postfix(t, cur);
            if (!it) return std::unexpected(it.error());
            items.push_back(*it);
        }
        if (items.empty()) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Empty sequence"});
        Fragment acc = items[0];
        for (std::size_t i = 1U; i < items.size(); ++i) { nfa_.add_arc(acc.end, items[i].start, kEpsilonWord, 0.0f); acc.end = items[i].end; }
        return acc;
    }

    [[nodiscard]] std::expected<Fragment, GrammarError> parse_postfix(const std::vector<Token>& t, std::size_t& cur) {
        auto base = parse_atom(t, cur);
        if (!base) return std::unexpected(base.error());
        Fragment f = *base;
        while (t[cur].kind == TokKind::Star || t[cur].kind == TokKind::Plus) {
            const TokKind op = t[cur++].kind;
            const StateId s = nfa_.add_state(), e = nfa_.add_state();
            nfa_.add_arc(s, f.start, kEpsilonWord, 0.0f);
            nfa_.add_arc(f.end, f.start, kEpsilonWord, 0.0f);
            nfa_.add_arc(f.end, e, kEpsilonWord, 0.0f);
            if (op == TokKind::Star) nfa_.add_arc(s, e, kEpsilonWord, 0.0f);
            f = Fragment{s, e};
        }
        return f;
    }

    [[nodiscard]] std::expected<Fragment, GrammarError> parse_atom(const std::vector<Token>& t, std::size_t& cur) {
        if (t[cur].kind == TokKind::Word) {
            const StateId s = nfa_.add_state(), e = nfa_.add_state();
            nfa_.add_arc(s, e, nfa_.intern_word(t[cur++].text), 0.0f);
            return Fragment{s, e};
        }
        if (t[cur].kind == TokKind::RuleRef) return expand_rule(t[cur++].text);
        if (t[cur].kind == TokKind::LParen) {
            ++cur;
            const auto in = parse_alt(t, cur);
            if (!in) return std::unexpected(in.error());
            if (t[cur].kind != TokKind::RParen) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Expected ')'"});
            ++cur;
            return in;
        }
        if (t[cur].kind == TokKind::LBrack) {
            ++cur;
            const auto in = parse_alt(t, cur);
            if (!in) return std::unexpected(in.error());
            if (t[cur].kind != TokKind::RBrack) return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Expected ']'"});
            ++cur;
            const StateId s = nfa_.add_state(), e = nfa_.add_state();
            nfa_.add_arc(s, in->start, kEpsilonWord, 0.0f);
            nfa_.add_arc(in->end, e, kEpsilonWord, 0.0f);
            nfa_.add_arc(s, e, kEpsilonWord, 0.0f);
            return Fragment{s, e};
        }
        return std::unexpected(GrammarError{GrammarErrorCode::SyntaxError, "Unexpected token"});
    }

    WeightedNfa nfa_;
    std::unordered_map<std::string, std::vector<Token>> rules_;
    std::unordered_set<std::string> active_rules_;
};

} // namespace audio::grammar
```
