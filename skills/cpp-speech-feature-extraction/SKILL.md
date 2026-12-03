---
name: cpp-speech-feature-extraction
description: >-
  Guides clean-room, OS-agnostic C++20/23 deterministic speech feature
  extraction: bit-exact acoustic-model front-end contracts, sparse CSR Mel
  filterbanks (HTK vs. Slaney, unit-peak vs. unit-area, power vs. magnitude),
  DCT-II scaling (orthonormal vs. HTK sqrt(2/M)) and sinusoidal liftering,
  scale-aware log-energy floors and C0 vs. log-energy separation, streaming
  HTK regression delta/delta-delta lookahead ring buffers with edge
  replication, causal CMN_LIVE with prior and exponential decay windows,
  Schur-Cohn-stable biased-autocorrelation Levinson-Durbin LPC/LPCC, spectral
  centroid/spread/rolloff/flux, deadband ZCR, and float32 YIN F0 pitch
  estimation. Use when extracting acoustic features for classical ASR or speech
  analysis in C++.
---

# C++20/23 Deterministic Speech Feature Extraction

Clean-room, OS-agnostic ISO C++23 acoustic feature extraction synthesized from **PocketSphinx (`fe_sigproc.c`, `cmn_live.c`, `feat.c`, `yin.c`, BSD-2-Clause)**, **HTK Book (Ch. 5 mathematical specification; note HTK source is academic-restricted)**, **ITSP (*Representations*)**, and **aubio (`filterbank_mel.c`, `specdesc.c`, mathematical concepts only; GPLv3 — clean-room re-implementation)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`, `ASan` + `UBSan` + leak check).

> **Scope Distinction:** Use **`cpp-speech-feature-extraction`** for deterministic frame-to-feature extraction (MFCC, Mel filterbanks, liftering, $\Delta/\Delta\Delta$, CMN/CMVN, Levinson-Durbin LPC/LPCC, spectral descriptors, ZCR, YIN pitch). Pair upstream with **`cpp-digital-signal-processing`** (FFT, pre-emphasis, windows), **`cpp-acoustic-noise-processing`**, and **`cpp-voice-activity-detection`**; feed feature streams downstream into **`cpp-classical-speech-recognition`** and **`cpp-speech-decoding`**, and consult **`cpp-simd-and-linear-algebra`** / **`cpp-embedded-and-realtime`** for SIMD FMA dot products and zero-heap layout.

## Five Mandatory Speech Feature Extraction Rules

1. **Match Front-End Parameters Bit-for-Bit to the Acoustic Model Contract:**
   - Sample rate (`16 kHz` / `8 kHz`), frame length (`25 ms = 400` or `25.625 ms = 410` samples), hop (`10 ms = 160`), FFT size (`512`), pre-emphasis ($\alpha = 0.97$ carrying `prior_sample` across hops), Hamming window, Mel scale (**HTK** $2595 \log_{10}(1 + f/700)$ vs. **Slaney** linear-below-1 kHz), triangular normalization (unit-peak vs. Slaney unit-area), spectrum type (power $|X|^2$ vs. magnitude $|X|$), DCT-II scaling (orthonormal $\sqrt{1/M}$ on $C_0$ vs. HTK $\sqrt{2/M}$ on all $C_i$), and lifter $L$ (`22`) **must** match the acoustic model's `feat.params`—any silent mismatch destroys HMM/GMM accuracy.
2. **Guard Scale-Aware Log-Filterbank Floors & Separate $C_0$ vs. Frame Log-Energy:**
   - Clamp filterbank energies with $\max(E_m, \epsilon)$ before `std::log` so digital silence never produces `-inf`/`NaN`. Match $\epsilon$ to input amplitude scale: PocketSphinx's `1e-4` floor assumes unnormalized `int16` power ($\sim 10^9$), whereas normalized `[-1.0, +1.0]` `float32` pipelines require $\epsilon \approx 10^{-10}$ (otherwise quiet speech at power $10^{-6}$ gets crushed!). Follow the model contract for retaining $C_0$ vs. replacing it with raw/windowed frame log-energy.
3. **Compute $\Delta$ and $\Delta\Delta$ with Regression Windows, Streaming Lookahead & Edge Replication:**
   - Use the canonical HTK regression formula $d_t = \frac{\sum_{\theta=1}^{\Theta} \theta(c_{t+\theta} - c_{t-\theta})}{2\sum_{\theta=1}^{\Theta}\theta^2}$ ($\Theta = 2$, denominator `10`) applied sequentially for $\Delta$ and $\Delta\Delta$, or match PocketSphinx `1s_c_d_dd` (`w = 2`, `window_size = 3`) when targeting Sphinx models. Maintain a fixed circular lookahead buffer (`2\Theta = 4` frames = `40 ms` latency for HTK $\Delta\Delta$) and explicitly replicate the first and last frames at utterance boundaries.
4. **Apply Streaming Live Cepstral Mean Normalization (`CMN_LIVE`) Correctly:**
   - Subtract a causal running cepstral mean (initialized with the acoustic model prior, skipping silent/zero-energy frames, and exponentially decaying accumulation above `CMN_WIN_HWM = 800` back to `CMN_WIN = 500`) to strip microphone EQ and gain offsets without waiting for end-of-utterance. Guard zero-frame and zero-variance divisions in batch CMN/CVN.
5. **Enforce Biased Autocorrelation + Lag-0 White-Noise Floor for LPC & Zero-Energy Guards on Spectral/Pitch/ZCR:**
   - Compute **biased** autocorrelation (guarantees positive-semidefinite Toeplitz matrix) with a lag-0 white-noise floor $R[0] \leftarrow R[0](1 + 10^{-6})$ and silence gate so Levinson-Durbin never divides by zero and reflection coefficients strictly satisfy $|k_i| < 1$ (guaranteed all-pole stability). Guard spectral centroid/spread/rolloff/flux against zero-energy frames, DC-remove + deadband-gate ZCR, and use clean-room `float32` YIN CMNDF with parabolic interpolation for octave-safe $F_0$.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- mfcc_deltas_cmn_test.cpp lpc_spectral_pitch_zcr_test.cpp
```

## References
- [MFCC, Sparse Mel Filterbanks, Liftering, $\Delta/\Delta\Delta$ & Live CMN/CMVN](./references/mfcc-mel-filterbanks-deltas-and-cmvn.md) — Front-end parameter contract matrix (PocketSphinx vs. HTK vs. Slaney), sparse CSR triangular filterbanks, scale-aware log floors, DCT-II/liftering math, streaming $\Delta/\Delta\Delta$ lookahead ring, `CMN_LIVE` decay math, and `[[clang::nonblocking]]`-verified C++23 implementations.
- [Levinson-Durbin LPC/LPCC, Spectral Shape Descriptors, Deadband ZCR & Float32 YIN Pitch](./references/lpc-spectral-descriptors-pitch-and-zcr.md) — Classical speech descriptor matrix, Schur-Cohn-stable autocorrelation Levinson-Durbin LPC/LPCC, spectral centroid/spread/rolloff/flux, DC-removed deadband ZCR, clean-room float32 YIN $F_0$ with parabolic interpolation, and `[[clang::nonblocking]]`-verified C++23 implementations.
