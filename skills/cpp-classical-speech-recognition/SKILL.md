---
name: cpp-classical-speech-recognition
description: >-
  Guides clean-room, OS-agnostic C++20/23 classical statistical acoustic
  modeling for non-AI ASR: left-to-right Bakis 3/5-state HMM topologies with
  upper-triangular/1-skip invariants, strict log-domain Forward-Backward and
  shifted log-sum-exp (log1p) scoring, precomputed Gaussian log-constants and
  1/(2*sigma^2) inverse variances in 64-byte-aligned SoA layout, Phonetically
  Tied Mixtures (PTM) with active-senone bitsets, Top-N Gaussian shortlisting
  and frame-level score caching, language_weight/WIP scaling, and closed-form
  diagonal MLLR speaker/microphone adaptation. Use when building HMM/GMM
  acoustic scorers in C++.
---

# C++20/23 Classical Statistical Acoustic Modeling (HMM / GMM / PTM / MLLR)

Clean-room, OS-agnostic ISO C++23 acoustic modeling synthesized from **Rabiner (1989, *Proc. IEEE* HMM Tutorial)**, **PocketSphinx (`hmm.h`, `tmat.c`, `ms_gauden.c`, `ptm_mgau.c`, `acmod.c`, `ps_mllr.c`, BSD-2-Clause)**, **HTK Book (Ch. 7–9 mathematical specification; note HTK source is academic-restricted)**, and **Julius (`libsent/src/hmminfo/`, BSD-3-Clause)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`, `ASan` + `UBSan` + leak check).

> **Scope Distinction:** Use **`cpp-classical-speech-recognition`** for statistical acoustic modeling (Bakis HMMs, log-domain Forward-Backward, diagonal GMMs, PTM tied mixtures, active-senone caching, and MLLR adaptation). Consume feature vectors from **`cpp-speech-feature-extraction`** and senone-sequence IDs (`Ssid`) from **`cpp-phonetic-modeling`**; feed scored senones into **`cpp-grammar-constrained-recognition`** and **`cpp-speech-decoding`** (Viterbi token passing), and pair with **`cpp-simd-and-linear-algebra`** / **`cpp-performance-and-low-level-memory`** for 64-byte-aligned SIMD SoA kernels.

## Five Mandatory Classical Acoustic Modeling Rules

1. **Compute All HMM & GMM Probabilities Strictly in Log-Domain:**
   - Multiplying probabilities over `10 ms` frames underflows IEEE-754 `double` in `< 1 s` (`~100` frames). Store transition probabilities and mixture weights in natural log space (`kLogZero = -1e30f` sentinel, avoiding `inf - inf` `NaN`s); combine components with shifted `log-sum-exp` ($\max_k v_k + \ln\sum_k e^{v_k - \max_k v_k}$) or Viterbi-GMM max with precomputed Gaussian log-constants $-\frac{1}{2}\left(D\ln 2\pi + \sum_d \ln \sigma_d^2\right)$.
2. **Precompute Inverse Variances & Pack Senones in 64-Byte-Aligned SoA Layout:**
   - Floor variances (`var >= var_floor`) and precompute $\text{inv\_var}_d = \frac{1}{2\sigma_d^2}$ at load time so per-frame Mahalanobis evaluation reduces to pure FMA multiply-adds (`dval -= (x_d - mu_d)^2 * inv_var_d`) with zero divisions, zero `sqrt`, and contiguous `alignas(64)` SoA memory layout.
3. **Use Phonetically Tied Mixtures (PTM), Active-Senone Bitsets & Frame-Level Caching:**
   - Do not evaluate all `4,000+` senones every `10 ms`. Map senones to per-base-phone codebooks (`sen2cb`), evaluate only codebooks referenced by the decoder's `senone_active` bitset, shortlist the **Top-$N$** Gaussians per active codebook (with early-exit Mahalanobis pruning), and cache senone scores per `frame_idx`.
4. **Enforce Left-to-Right Bakis HMM Topology & Acoustic/Language Scale Balance:**
   - Validate 3-state or 5-state phone HMM transition matrices at load time: strictly upper-triangular (no backward arcs), max 1-state skip (`dst - src <= 2`), and explicit non-emitting exit state `E`. Balance correlated frame-level acoustic log-likelihoods against word-level grammar/LM scores via `language_weight` (`LW ≈ 6.5–13.0`) and `word_insertion_penalty` (`WIP`).
5. **Support Zero-Retrain Speaker/Channel Adaptation via Regularized Diagonal MLLR:**
   - Adapt fixed pre-trained acoustic models to new microphones or speakers via linear mean transforms ($\hat{\mu}_d = a_d \mu_d + b_d$) estimated from per-dimension ridge-regularized $2 \times 2$ sufficient statistics—keeping immutable base means in memory so MLLR updates/resets require zero disk reload.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- hmm_gmm_log_scoring_test.cpp ptm_cache_mllr_test.cpp
```

## References
- [Bakis HMM Topology, Log-Domain Forward-Backward & SoA Diagonal GMM Scoring](./references/hmm-topology-log-domain-scoring-and-gmm-senones.md) — Log-domain vs. linear-underflow proof, 3/5-state Bakis transition invariants, acoustic/LM scaling (`LW`/`WIP`), precomputed `alignas(64)` SoA diagonal GMM scoring, shifted `log-sum-exp`, and `[[clang::nonblocking]]`-verified C++23 `DiagonalGmmScorer` & `BakisHmm`.
- [Acoustic Model Layouts, Phonetically Tied Mixtures (PTM), Caching & Diagonal MLLR](./references/acoustic-model-layouts-tied-mixtures-and-mllr.md) — Continuous vs. Semi-Continuous vs. PTM trade-off matrix, active-senone bitset -> active-codebook -> Top-$N$ shortlisting + early-exit pruning, frame-indexed senone cache, closed-form ridge-regularized diagonal MLLR derivation, and `[[clang::nonblocking]]`-verified C++23 `PtmAcousticScorer` & `DiagonalMllrAdapter`.
