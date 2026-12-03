---
name: cpp-grammar-constrained-recognition
description: >-
  Guides clean-room, OS-agnostic C++20/23 grammar-constrained classical speech
  recognition and keyword spotting (KWS): recursive-descent JSGF/EBNF parsing
  (sequences, alternations, optionals, Kleene star/plus, /weight/ alternatives,
  sub-rules), weighted Thompson NFA to epsilon-free CSR FSG compilation with
  epsilon-cycle detection, subset DFA determinization and Hopcroft-style
  minimization, flat prefix-shared lexical trees (fsg_lextree) with weight
  pushing, O(1) atomic utterance-boundary grammar hot-swapping, and parallel
  phone-loop KWS with calibrated thresholds, overlap merging, and refractory
  de-duplication. Use when building command grammars or wake-word spotters in
  C++.
---

# C++20/23 Grammar-Constrained Recognition (JSGF / FSG / DFA) & Keyword Spotting

Clean-room, OS-agnostic ISO C++23 grammar compilation and keyword spotting synthesized from **PocketSphinx (`lm/jsgf.c`, `lm/fsg_model.c`, `fsg_lextree.h`, `kws_search.c`, `kws_detections.c`, BSD-2-Clause)**, **Julius (`gramtools/dfa_determinize`, `dfa_minimize`, `libjulius/src/multi-gram.c`, BSD-3-Clause)**, and **HTK Book (Ch. 12 finite-state word networks)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`, `ASan` + `UBSan` + leak check).

> **Scope Distinction:** Use **`cpp-grammar-constrained-recognition`** for finite-state grammar specification (JSGF/EBNF), $\epsilon$-removal, DFA determinization/minimization, prefix-shared lexical trees, $O(1)$ runtime grammar hot-swapping, and continuous filler-backed KWS. Pair upstream with **`cpp-phonetic-modeling`** (`WordId`/`PhoneId` lexicons) and **`cpp-classical-speech-recognition`** (HMM/GMM scoring), and downstream with **`cpp-speech-decoding`** (Viterbi token passing, beam pruning & OOG rejection).

## Five Mandatory Grammar & Keyword Spotting Rules

1. **Compile Human-Readable Grammars (JSGF / EBNF) into Compact CSR Finite-State Graphs:**
   - Parse sequences, alternations (`|`), optionals (`[...]`), Kleene star/plus (`*`, `+`), weighted alternatives (`/weight/`), and named sub-rules (`<rule>`) off the real-time path into flat CSR integer-indexed `(src_state, dst_state, word_id, log_prob)` tables—rejecting undefined or recursively cyclic sub-rules via `std::expected`.
2. **Eliminate Epsilon Cycles & Determinize/Minimize Graphs Before Decoding:**
   - Unresolved $\epsilon$-loops cause infinite transitions at a single frame $t$. Compute max-plus transitive $\epsilon$-closure at compile time (rejecting positive-weight $\epsilon$-cycles), fold $\epsilon$-weights directly onto emitting word arcs, and apply subset determinization + Hopcroft-style partition minimization so every decoder step advances strictly on emitting transitions.
3. **Build Flat Prefix-Shared Lexical Trees (`fsg_lextree`) for Large Word Alternations:**
   - Share common initial phoneme prefixes across all words exiting a grammar state into a contiguous flat trie while keeping leaf nodes unmerged per `(word_id, dst_state)` and pushing max leaf log-probabilities upward—cutting active HMM evaluations by `3–10x` on command/directory lists.
4. **Support Atomic $O(1)$ Context/Mode Grammar Hot-Swapping Between Utterances:**
   - Pre-compile named grammars into an immutable registry off the audio/decoder thread and publish active `GrammarId` via `std::atomic<std::uint32_t>` (`release`/`acquire`), switching cleanly at utterance boundaries without heap allocation or rebuilding the acoustic model.
5. **Run Continuous Keyword Spotting (KWS) Against a Parallel Phone-Loop Filler with Refractory De-Duplication:**
   - Score each target keyword phone sequence in parallel with an unconstrained phone-loop garbage model (`kws_plp`), firing only when `kw_out - best_pl_out >= kws_threshold`. Merge overlapping peak detections and commit only after `kws_delay` frames (`refractory` suppression) so one spoken wake-word emits exactly one trigger.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- jsgf_fsg_dfa_test.cpp lextree_hotswap_kws_test.cpp
```

## References
- [JSGF/EBNF Compilation, Epsilon-Closure, DFA Determinization & Minimization](./references/jsgf-fsg-compilation-determinization-and-minimization.md) — Formalism comparison matrix, recursive-descent JSGF compiler, max-plus $\epsilon$-closure & cycle rejection, subset determinization + Hopcroft partition refinement, compact CSR `CsrGrammar`, and verified C++23 implementations.
- [Prefix-Shared Lexical Trees, Atomic Grammar Hot-Swapping & Filler-Backed KWS](./references/command-grammars-dynamic-hot-swap-and-keyword-spotting.md) — Flat `PrefixLexTree` with weight pushing (`3–10x` node reduction), lock-free `AtomicGrammarRegistry` vs. dynamic `wchmm` rebuilds, parallel phone-loop `KeywordSpotter` with `kws_threshold` + overlap/refractory peak merging, and `[[clang::nonblocking]]`-verified C++23 implementations.
