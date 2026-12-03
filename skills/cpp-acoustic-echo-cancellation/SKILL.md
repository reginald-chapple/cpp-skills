---
name: cpp-acoustic-echo-cancellation
description: >-
  Guides clean-room, OS-agnostic C++20/23 linear and nonlinear acoustic echo
  cancellation (AEC): Partitioned-Block Frequency-Domain Adaptive Filtering
  (PBFDAF / MDF) with overlap-save linear convolution and cyclic time-domain
  gradient constraints, per-bin regularized step-size control, render-to-capture
  bulk delay estimation (downsampled matched cross-correlation / GCC-PHAT),
  two-path (main + shadow) double-talk protection and ADC saturation freezing,
  and coherence/ERLE-gated nonlinear Residual Echo Suppression (RES) preserving
  near-end barge-in speech. Use when building full-duplex echo cancellers in C++.
---

# C++20/23 Acoustic Echo Cancellation: PBFDAF/MDF, Delay Tracking, Double-Talk & RES

Clean-room, OS-agnostic ISO C++23 acoustic echo cancellation synthesized from **WebRTC AEC3 (`adaptive_fir_filter`, `subtractor`, `echo_path_delay_estimator`, `coarse_filter_update_gain`, BSD-3-Clause)**, **SpeexDSP (`mdf.c` / Soo-Pang MDF & Valin 2007 AUMDF, BSD-3-Clause)**, and **ITSP (*Introduction to Speech Processing*)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `ASan` + `UBSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-acoustic-echo-cancellation`** for linear and nonlinear acoustic echo removal between a known render/playback reference and a near-end microphone stream (adaptive PBFDAF/MDF filters, render-capture delay alignment, double-talk protection, and residual echo suppression). Pair with **`cpp-digital-signal-processing`** for FFT/STFT/DC-blocker primitives, **`cpp-acoustic-noise-processing`** for single-channel stationary noise suppression *after* AEC, **`cpp-voice-activity-detection`** for speech endpointing, and **`cpp-real-time-audio-streaming`** for zero-drop render/capture synchronization.

## Five Mandatory Acoustic Echo Cancellation Rules

1. **Use Partitioned-Block Frequency-Domain Adaptive Filtering (PBFDAF / MDF) Over Time-Domain NLMS for Real Echo Tails:**
   - Time-domain NLMS scales as $O(L)$ per sample and stalls on realistic `128–256 ms` room reverberation tails (`2048–4096` taps @ `16 kHz`). PBFDAF splits the tail into $M$ frequency-domain partitions of block size $B$ (`FFT = 2B`), cutting cost to $O(M \log B)$ at low `4–8 ms` latency.
   - Enforce **overlap-save linear convolution** (discard the first $B$ aliased IFFT samples, keep `[B .. 2B-1]`) and **cyclic time-domain gradient constraint** (IFFT partition $H_p$, zero taps `[B .. 2B-1]`, FFT back) so circular wrap-around never corrupts convergence.
2. **Normalize Step Size Per Frequency Bin with Regularization Floor & Excitation Gate:**
   - Speech energy varies by `> 40 dB` across frequency; unnormalized LMS diverges on low-frequency vowels while creeping on high-frequency consonants. Compute per-bin normalized gain $\mu_k = \frac{\mu_0}{P_{x,k} + \epsilon}$ across the summed $M$-partition render power $P_{x,k} = \sum_p |X_p[k]|^2$, gating $\mu_k = 0$ below `render_power_gate` so far-end silence never divides by zero or injects noise.
3. **Estimate & Align Render-to-Capture Bulk Delay Before Adaptive Filtering:**
   - Hardware ring buffers and acoustic propagation introduce `10–250 ms` of delay that can place the echo outside the adaptive filter's causal window `[0, M*B)`. Track bulk lag via downsampled normalized cross-correlation (or GCC-PHAT) with multi-block vote locking before aligning the render delay line; reset filter partitions cleanly on confirmed delay jumps.
4. **Protect the Foreground Filter Against Double-Talk Divergence & Capture Saturation:**
   - Simultaneous near-end speech acts as high-energy uncorrelated interference that blows up a single unconstrained filter. Run a **Two-Path (Main + Shadow)** architecture (WebRTC AEC3 / SpeexDSP `TWO_PATH`): let Shadow adapt freely on active unsaturated far-end frames, promote `Shadow -> Main` only when Shadow consistently beats Main *and* cancels `> 45%` of mic energy, backtrack `Main -> Shadow` on divergence, and freeze adaptation whenever ADC capture clips (`|d| >= 0.98f`).
5. **Pair Linear AEC with Phase-Preserving Nonlinear Residual Echo Suppression (RES):**
   - Loudspeaker harmonic distortion, clipped peaks, and truncated room tails leave nonlinear residual echo even after `20–30 dB` linear ERLE. Apply a bounded, real-valued spectral post-filter gain $G_{\text{res}}[k] \in [G_{\min}, 1.0]$ driven by estimated residual echo power (`over_suppression * erle_leak * |Y_hat[k]|^2`), raising the gain floor during near-end barge-in so user speech remains crisp.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- pbfdaf_aec_test.cpp aec_delay_dtd_res_test.cpp
```

## References
- [NLMS vs. PBFDAF/MDF Adaptive Filters, Overlap-Save Gradient Constraints & Step-Size Control](./references/nlms-pbfdaf-adaptive-filters-and-step-control.md) — Complexity/tail-length matrix, exact PBFDAF/AUMDF overlap-save math, two-path double-talk traps, and `[[clang::nonblocking]]`-verified C++23 `TwoPathPbfdaf`.
- [Render-Capture Delay Estimation, Double-Talk Protection & Nonlinear Residual Echo Suppression](./references/delay-estimation-double-talk-and-residual-echo.md) — Delay alignment pipeline diagram, downsampled cross-correlation vs. GCC-PHAT, two-path vs. Geigel DTD, saturation & clock-drift recovery, RES barge-in math, and verified C++23 code.
