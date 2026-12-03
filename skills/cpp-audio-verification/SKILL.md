---
name: cpp-audio-verification
description: >-
  Guides deterministic verification, numerical metrology, and regression
  benchmarking for C++20/23 audio, DSP, and classical non-AI ASR systems:
  mic-free seeded synthetic audio fixtures (sines, log chirps, pink/white
  noise, formant vowels, RIRs), active-frame calibrated SNR mixing, objective
  DSP gates (THD+N, COLA reconstruction error, ERLE, clipped Segmental SNR,
  Log-Spectral Distance), VAD FAR/FRR and onset/offset latency, Levenshtein
  WER/CER, OOG confusion matrices, steady_clock RTF timers, and multi-layer
  real-time allocation safety ([[clang::nonblocking]], Clang RealtimeSanitizer
  -fsanitize=realtime, CountingMemoryResource, and ASan/UBSan/TSan). Use when
  testing, benchmarking, or gating C++ audio/DSP/ASR pipelines.
---

# C++20/23 Audio, DSP & Classical ASR Verification and Metrology

Clean-room, OS-agnostic ISO C++23 audio verification and metrology synthesized from **ITSP (*Evaluation*)**, **libsamplerate (`tests/calc_snr.c`, `snr_bw_test.c`, BSD-2-Clause)**, **SpeexDSP (`testecho.c`, `testdenoise.c`, BSD-3-Clause)**, **WebRTC APM unit tests (BSD-3-Clause)**, **PocketSphinx (`test/unit/`, BSD-2-Clause)**, and **LLVM Clang 23 (`verify_cpp.sh`, `-fsanitize=realtime`)**.

> **Scope Distinction:** Use **`cpp-audio-verification`** for domain-specific audio/DSP/ASR synthetic fixtures, objective signal metrology (SNR, THD+N, COLA, ERLE, SegSNR, LSD), VAD/ASR/OOG accuracy & RTF benchmarking, and real-time allocation-safety proofs. Pair directly with **`cpp-verification-and-static-analysis`** for general C++23 compiler/static-analysis/sanitizer gates (`verify_cpp.sh`), and apply across all Tier 9 skills (`cpp-audio-engineering` through `cpp-speech-decoding`).

## Five Mandatory Audio Verification & Metrology Rules

1. **Build Deterministic, Mic-Free Synthetic Audio Fixtures:**
   - Generate seeded white/pink noise, coherent-bin sines, log-chirp sweeps, synthetic formant vowels, and exponential-decay room impulse responses (RIRs) directly in ISO C++23—never rely on flaky microphone hardware or unseeded RNGs in CI.
2. **Calibrate Signal-to-Noise Ratio (SNR) Over Active Speech Frames Explicitly:**
   - Compute RMS signal power strictly over active speech frames (ignoring leading/trailing silence padding that biases SNR by `3–10 dB`) and scale noise gain by $g = \sqrt{\frac{P_{\text{signal,active}}}{P_{\text{noise}} \cdot 10^{\text{SNR}_{\text{dB}}/10}}}$ to sweep exact operating points (`+20`, `+10`, `+5`, `0 dB`).
3. **Gate Every DSP Stage with Objective Numerical Metrology:**
   - Gate conversion/resampling/biquads with **THD+N** & stopband rejection (dB); STFT with **COLA identity error** (`< 1e-6`); AEC with **ERLE** ($\ge 20\text{ dB}$) + double-talk speech distortion; and noise suppression with clipped active-frame **$\Delta\text{SegSNR}$** (`[-10, +35 dB]`) + **Log-Spectral Distance (LSD)**.
4. **Gate VAD & Classical ASR with Separate Recall, Precision, OOG & Latency Metrics:**
   - Track VAD **FAR/FRR** and onset/offset latency (ms); track ASR **Levenshtein WER** (`(S+D+I)/N`), **CER**, **Command Exact-Match Accuracy**, **OOG False-Accept Rate (FAR)** via explicit confusion matrices, and **`steady_clock` Real-Time Factor** ($\text{RTF} = t_{\text{compute}} / t_{\text{audio}} \ll 1.0$).
5. **Enforce Real-Time Allocation Safety & Memory Hygiene in Every Audio Test:**
   - Combine `verify_cpp.sh --std c++23 --safe-buffers --run` (`ASan`/`UBSan`/byte-exact leak check), `--tsan` on audio threads, **`[[clang::nonblocking]]`** static proofs, Clang **RealtimeSanitizer (`-fsanitize=realtime`)**, and `std::pmr` / non-ASan scoped allocation-count guards.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- audio_metrology_fixtures_test.cpp asr_benchmarks_rtsan_test.cpp

# Dynamic real-time allocation/lock/syscall interception via Clang RealtimeSanitizer (RTSan)
clang++ -std=c++23 -Wall -Wextra -Werror -fsanitize=realtime asr_benchmarks_rtsan_test.cpp -o /tmp/rtsan_test && /tmp/rtsan_test
```

## References
- [Deterministic Synthetic Fixtures, Calibrated SNR Mixing & Objective DSP Metrology](./references/synthetic-fixtures-snr-erle-thd-and-cola-measurements.md) — Stage-to-metric pass-gate table, seeded white/pink/chirp/formant/RIR generators, active-frame SNR calibration, ERLE, clipped SegSNR, LSD, coherent THD+N, COLA error, and verified C++23 implementations.
- [VAD/ASR Accuracy Benchmarks, OOG Confusion Matrices, RTF & Real-Time Sanitizer Gating](./references/vad-asr-benchmarks-oog-testing-and-realtime-sanitizers.md) — VAD/ASR/sanitizer gate matrix, Levenshtein WER/CER DP, OOG confusion matrix, `steady_clock` RTF timer, 3-layer allocation safety (`[[clang::nonblocking]]`, `-fsanitize=realtime`, `CountingMemoryResource`), and verified C++23 implementations.
