---
name: cpp-acoustic-noise-processing
description: >-
  Guides clean-room, OS-agnostic C++20/23 single-channel classical acoustic
  noise estimation and suppression: continuous SPP-gated / IMCRA / minimum-
  envelope noise PSD tracking without silent-preamble assumptions, Berouti
  oversubtraction with spectral floors, Ephraim-Malah Decision-Directed a priori
  SNR estimation, parametric Wiener and MMSE-LSA (E1 exponential integral)
  real-valued phase-preserving spectral gains, sub-80 Hz rumble high-pass
  filtering, and ASR-safe gentle suppression floors (6-12 dB) paired with CMN.
  Use when building classical speech noise reduction or ASR front-ends in C++.
---

# C++20/23 Acoustic Noise Processing: Continuous Noise PSD, Wiener & MMSE-LSA

Clean-room, OS-agnostic ISO C++23 single-channel classical noise estimation and suppression synthesized from **WebRTC `modules/audio_processing/ns/` (`wiener_filter`, `quantile_noise_estimator`, `suppression_params`, BSD-3-Clause)**, **SpeexDSP (`preprocess.c`, BSD-3-Clause)**, **PocketSphinx (`fe_noise.c`, BSD-2-Clause)**, **Ephraim & Malah (1984/1985)**, **Berouti (1979)**, and **ITSP (*Speech Enhancement*)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `ASan` + `UBSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-acoustic-noise-processing`** for single-channel stationary/quasi-stationary noise PSD estimation, spectral subtraction, Decision-Directed Wiener/MMSE-LSA suppression, rumble filtering, and ASR front-end suppression limits. Run **`cpp-acoustic-echo-cancellation`** *before* single-channel noise suppression on full-duplex streams; delegate FFT/STFT/biquad primitives to **`cpp-digital-signal-processing`**, speech endpointing to **`cpp-voice-activity-detection`**, and MFCC/CMN extraction to **`cpp-speech-feature-extraction`**.

## Five Mandatory Acoustic Noise Processing Rules

1. **Track Noise PSD Continuously with Speech-Presence Probability (SPP) Gating:**
   - Never freeze a static noise profile from the first `200 ms` preamble alone; HVAC, fans, and ambient machinery drift constantly. Track the noise floor continuously via Minimum Statistics / Doblinger asymmetric lower-envelope tracking (`min_rise ≈ 0.996`, `min_fall ≈ 0.50`) coupled with Bayes SPP $p_k(l) \in [0, 1]$ so the recursive smoothing factor $\tilde{\alpha}_d = \alpha_d + (1 - \alpha_d)p_k$ adapts rapidly during pauses while freezing during sustained vowels.
2. **Eliminate Musical Noise via Decision-Directed Prior SNR or Berouti Floors:**
   - Naive spectral subtraction ($\max(|Y_k|^2 - \lambda_{d,k}, 0)$) leaves random isolated spectral islands ("musical noise"). Prefer **Ephraim-Malah Decision-Directed (DD) a priori SNR** ($\xi_k = \alpha_{\text{dd}}\frac{|G_{k-1}Y_{k-1}|^2}{\lambda_{d,k-1}} + (1 - \alpha_{\text{dd}})\max(\gamma_k - 1, 0)$, $\alpha_{\text{dd}} \approx 0.98$) driving parametric Wiener or **MMSE-LSA** ($\frac{\xi_k}{1+\xi_k}\exp(\frac{1}{2}E_1(v_k))$) gains—or apply Berouti SNR-adaptive oversubtraction $\alpha(\text{SNR})$ with spectral floor $\beta \ge 0.01\text{–}0.05$.
3. **Preserve Original Noisy Phase — Modulate Spectral Magnitude Only:**
   - Multiply each complex STFT bin $Y[k]$ strictly by a bounded real-valued scalar gain $G[k] \in [G_{\min}, 1.0]$; never corrupt phase during single-channel magnitude enhancement, and use periodic `sqrt(Hann)` WOLA synthesis (`< 1e-6` COLA) to eliminate frame-edge clicks.
4. **Separate Human-Listening Suppression from ASR Front-End Suppression:**
   - Aggressive `-18` to `-25 dB` floors sound cleaner to human ears but warp log-Mel spectra, clip quiet fricatives, and **degrade HMM/GMM ASR Word Error Rate**. For classical ASR front-ends, cap suppression gently to **`6–12 dB`** (`G_min in [0.25, 0.50]`, matching WebRTC `k6dB`/`k12dB` and PocketSphinx `fe_noise.c`), smooth gains across adjacent bins, and rely on Cepstral Mean Normalization (CMN) for stationary channel compensation.
5. **Strip Sub-80 Hz Rumble Before Noise Tracking & Guard Gain/PSD Monotonicity:**
   - Apply a double-state `80 Hz` Butterworth HPF *before* STFT noise estimation so DC bias, wind, and desk vibration never inflate low-bin noise floors. Sanitize `NaN`/negative PSDs to a strictly positive floor (`>= 1e-12f`) and enforce `G_min > 0` so downstream log-energy / MFCC stages never see `-inf` or `NaN`.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- noise_psd_spectral_sub_test.cpp wiener_mmse_lsa_asr_test.cpp
```

## References
- [Continuous Noise PSD Estimation (Minimum Statistics / IMCRA / SPP) & Berouti Spectral Subtraction](./references/noise-psd-estimation-and-spectral-subtraction.md) — Noise tracker comparison matrix, Bayes SPP & Doblinger asymmetric lower-envelope math, Berouti oversubtraction formula, and verified C++23 code.
- [Decision-Directed Wiener / Ephraim-Malah MMSE-LSA Gains & ASR Front-End Hygiene](./references/wiener-mmse-lsa-gain-and-asr-front-end-hygiene.md) — Human-listening vs. ASR suppression preset table, exact DD a priori SNR & `E_1(v)` MMSE-LSA math, and `[[clang::nonblocking]]`-verified C++23 `SpectralNoiseSuppressor`.
