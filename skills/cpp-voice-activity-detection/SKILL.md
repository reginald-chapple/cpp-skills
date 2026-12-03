---
name: cpp-voice-activity-detection
description: >-
  Guides clean-room, OS-agnostic C++20/23 classical Voice Activity Detection
  (VAD) and utterance endpointing: scale-invariant multi-band Gaussian
  Log-Likelihood Ratio (6-subband WebRTC-style GMM) + Wiener spectral flatness
  discriminators, asymmetric noise-floor adaptation preventing sustained-speech
  self-deafening, 4-state hysteresis utterance endpointing (Silence ->
  Triggering -> Speech -> TrailingHangover) bridging 50-120 ms stop-consonant
  closures, circular pre-speech lookback ring buffers (150-300 ms pre-roll)
  recovering initial plosives/fricatives, impulsive click rejection, and
  bounded max-utterance forced splitting. Use when segmenting speech in C++.
---

# C++20/23 Voice Activity Detection & Utterance Endpointing

Clean-room, OS-agnostic ISO C++23 classical VAD and speech endpointing synthesized from **WebRTC VAD (`vad_core.c`, `voice_activity_detector.cc`, BSD-3-Clause)**, **PocketSphinx (`ps_vad.c`, `ps_endpointer.c`, BSD-2-Clause)**, **SpeexDSP (`preprocess.c`, BSD-3-Clause)**, and **ITSP (*Preprocessing*)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `ASan` + `UBSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-voice-activity-detection`** for frame-level speech vs. non-speech classification (multi-band GMM/LLR, spectral flatness, asymmetric noise floor) and utterance-level segmentation (4-state hysteresis, pre-speech lookback buffer, hangover, max-length splits). Run **`cpp-digital-signal-processing`** (`80 Hz` rumble HPF), **`cpp-acoustic-echo-cancellation`**, and **`cpp-acoustic-noise-processing`** *before* VAD; feed segmented utterances downstream to **`cpp-speech-feature-extraction`** and **`cpp-speech-decoding`**.

## Five Mandatory VAD & Endpointing Rules

1. **Never Rely on a Fixed Static RMS Threshold Alone:**
   - Static amplitude thresholds fail across microphone gain differences (`16+ dB` swings) and changing rooms. Combine **adaptive per-band noise-floor tracking** (log-energy margin above floor) with **6-subband Gaussian Log-Likelihood Ratios** (`80–4000 Hz`, WebRTC VAD pattern, implemented in UB-free ISO C++23 floating-point without legacy signed-overflow hacks) and **Wiener Spectral Flatness** ($\text{SFM} = \text{geom}/\text{arith}$) to reject broadband fans and impulsive clicks.
2. **Separate Frame-Level `is_speech` Classification from Utterance-Level Endpointing:**
   - Raw `10 ms` VAD decisions flicker during `50–120 ms` stop-consonant closures inside words (e.g., *"stop"*, *"backup"*). Drive utterance boundaries with a **4-state hysteresis state machine** (`Silence -> Triggering -> Speech -> TrailingHangover -> EndOfUtterance`) with independent onset confirmation (`min_speech_ms ≈ 100–200 ms`) and trailing silence hangover (`min_silence_ms ≈ 400–800 ms`).
3. **Maintain a Circular Pre-Speech Lookback Ring Buffer (`pre_speech_ms`):**
   - Onset confirmation inherently lags true speech start by `min_speech_ms`. Continuously buffer the latest `150–300 ms` (`>= min_speech_ms`) of raw audio in a pre-allocated ring and flush it seamlessly upon `Triggering -> Speech` transition so initial unvoiced plosives (`/p/`, `/t/`, `/k/`) and fricatives (`/s/`, `/f/`) are never clipped before ASR.
4. **Enforce Minimum Burst Rejection & Maximum Utterance Bounds:**
   - Reject micro-bursts shorter than `min_speech_ms` (`Triggering -> Silence` with zero utterance emitted) to eliminate keyboard clicks and desk knocks.
   - Enforce a hard `max_utterance_ms` forced split (`UtteranceForcedSplit`) so a stuck noise floor or continuous background chatter can never cause unbounded audio/memory growth.
5. **Update the Noise Floor Asymmetrically (Never Self-Deafen on Sustained Speech):**
   - Track noise floors **downward rapidly** (`alpha_down ≈ 0.15`) whenever ambient energy drops, and **upward slowly** (`alpha_up ≈ 0.01–0.015`) **strictly on non-speech frames**; updating upward during active speech pulls the threshold onto the speaker's voice and causes mid-sentence dropouts.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- multiband_gmm_vad_test.cpp hysteresis_endpointer_preroll_test.cpp
```

## References
- [Energy, Spectral Flatness & Multi-Band GMM Voice Activity Detection Algorithms](./references/energy-spectral-and-gmm-vad-algorithms.md) — Classical VAD feature comparison matrix, 6-subband WebRTC-inspired LLR & SFM math, asymmetric noise-floor adaptation, aggressiveness presets, and `[[clang::nonblocking]]`-verified C++23 `MultiBandGmmVad`.
- [Adaptive Thresholds, 4-State Hysteresis Endpointing & Pre-Speech Lookback Ring Buffers](./references/adaptive-thresholds-hangover-and-endpointing.md) — 4-state hysteresis diagram, PocketSphinx `ps_endpointer` vs. zero-heap circular pre-roll ring architecture, timing parameter tuning table, and `[[clang::nonblocking]]`-verified C++23 `HysteresisEndpointer`.
