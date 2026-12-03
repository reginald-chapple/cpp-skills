---
name: cpp-speech-decoding
description: >-
  Guides clean-room, OS-agnostic C++20/23 classical speech decoding:
  time-synchronous Viterbi token passing with flat pre-allocated double-buffered
  token pools (zero heap allocations per 10 ms frame), 3-tier beam pruning
  (beam, pbeam, wbeam) plus deterministic histogram top-K active-token caps,
  deduplicated word-history backpointer arenas (fsg_history pattern), parallel
  all-phone-loop out-of-grammar (OOG) likelihood-ratio rejection, word-lattice
  Forward-Backward posterior confidence scoring with acoustic scaling, and
  structured DecodeResult outputs with word timestamps and rejection reasons.
  Use when building classical ASR decoders or OOG/confidence gates in C++.
---

# C++20/23 Classical Speech Decoding, Beam Pruning, Lattices & OOG Rejection

Clean-room, OS-agnostic ISO C++23 Viterbi decoding and confidence scoring synthesized from **Rabiner (1989, Viterbi Algorithm)**, **HTK Book (Ch. 13 Token Passing Model)**, **PocketSphinx (`fsg_search.c`, `fsg_history.c`, `phone_loop_search.c`, `ps_lattice.c`, BSD-2-Clause)**, and **Julius (`libjulius/src/pass1.c`, `beam.c`, `backtrellis.c`, `confnet.c`, BSD-3-Clause)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`, `ASan` + `UBSan` + leak check).

> **Scope Distinction:** Use **`cpp-speech-decoding`** for time-synchronous Viterbi token passing, multi-tier beam & histogram pruning, zero-allocation token/history arenas, word-lattice Forward-Backward posterior confidence, and parallel phone-loop OOG rejection. Consume scored senones from **`cpp-classical-speech-recognition`** and compiled grammars/lexical trees from **`cpp-grammar-constrained-recognition`**; verify WER, OOG FAR/FRR, and RTF with **`cpp-audio-verification`**.

## Five Mandatory Speech Decoding Rules

1. **Use Time-Synchronous Token Passing with Flat Pre-Allocated Token Pools:**
   - Represent search hypotheses as compact value tokens (`{log_score, history_idx, arc_id, phone_pos, hmm_state}`) stored in pre-allocated current/next double buffers with dense recombination slots—eliminating legacy linked-list `glist_add_ptr` / `ckd_calloc` allocations inside `step_frame()` (`[[clang::nonblocking]]`).
2. **Apply 3-Tier Beam Pruning (`beam`, `pbeam`, `wbeam`) + Hard Max-Active-Token Cap:**
   - Prune internal HMM state survival against `best_score - beam`, phone-exit transitions against `best_score - pbeam`, and word-exit transitions against `best_score - wbeam` (`fsg_search.c` pattern), combined with a deterministic **histogram top-$K$ cap** (`max_active_tokens`) so worst-case per-frame latency stays bounded (`RTF << 1.0`).
3. **Compact & Deduplicate Backpointer History Tables on Long Streams:**
   - Deduplicate word-exit entries per `(frame, word_id, dst_state)` keeping only the highest-scoring predecessor (`fsg_history.c` pattern) inside a fixed-capacity arena, with utterance-boundary resets and optional reachability compaction so long streams never grow memory unboundedly.
4. **Never Trust a Raw Viterbi Winner Without Confidence & Out-of-Grammar (OOG) Gating:**
   - A forced-alignment FSG decoder *always* picks a grammar path—even for coughs or unrelated speech. Run a parallel **all-phone loop** (`PhoneLoopOog`) and reject utterances whose normalized log-likelihood ratio $\frac{\log P(O \mid W_{\text{fsg}}) - \log P(O \mid \text{PhoneLoop})}{T}$ falls below `oog_threshold`, paired with word-lattice Forward-Backward posteriors $P(e \mid O)$ scaled by `ascale = 1 / LW`.
5. **Emit Structured `DecodeResult` Outputs with Word Spans, Confidence & Rejection Reason:**
   - Return `DecodeResult{word_spans[{word_id, start_frame, end_frame, confidence}], acoustic_score, phone_loop_score, oog_llr_per_frame, utterance_confidence, reject_reason}` instead of a bare transcript string so downstream callers can disambiguate or reject safely.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- viterbi_beam_pool_test.cpp lattice_confidence_oog_test.cpp
```

## References
- [Time-Synchronous Viterbi Token Passing, 3-Tier Beam Pruning & Zero-Alloc Token Pools](./references/viterbi-token-passing-beam-pruning-and-token-pools.md) — Token-passing architecture matrix, double-buffered recombination & histogram top-$K$ pruning, deduplicated `WordHistoryArena`, and `[[clang::nonblocking]]`-verified C++23 end-to-end mini-ASR `ViterbiFsgDecoder`.
- [Word Lattices, Forward-Backward Posterior Confidence & Parallel Phone-Loop OOG Rejection](./references/word-lattices-confidence-scoring-and-oog-rejection.md) — Confidence & OOG rejection trade-off matrix, parallel all-phone-loop normalized LLR derivation, lattice Forward-Backward posterior scaling (`ascale`), structured `DecodeResult` contract, and `[[clang::nonblocking]]`-verified C++23 implementations.
