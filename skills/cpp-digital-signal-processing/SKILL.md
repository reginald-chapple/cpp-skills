---
name: cpp-digital-signal-processing
description: >-
  Guides clean-room, OS-agnostic C++20/23 digital signal processing primitives:
  pre-allocated radix-2 real-to-complex (r2c/c2r) FFT exploiting Hermitian
  symmetry (N/2 + 1 bins), Parseval energy conservation, periodic (DFT-even) vs.
  symmetric windowing, Constant Overlap-Add (COLA) WOLA STFT->ISTFT
  reconstruction (< 1e-6 error), RBJ Audio EQ Cookbook Transposed Direct Form II
  (TDF-II) double-state biquads with Jury stability and subnormal (denormal)
  elimination, Kaiser-windowed polyphase FIR anti-aliasing decimation/resampling
  (> 60 dB stopband rejection), 3-band subband filter banks, and DC-blocker vs.
  speech pre-emphasis hygiene. Use when implementing FFT, STFT, IIR/FIR filters,
  or band-limited resampling in C++.
---

# C++20/23 Digital Signal Processing: FFT, STFT/COLA, Biquads & Polyphase Resampling

Clean-room, OS-agnostic ISO C++23 linear time-invariant (LTI) DSP synthesized from **Julius O. Smith (*Spectral Audio Signal Processing*)**, **Robert Bristow-Johnson (*W3C Audio EQ Cookbook*)**, **WebRTC `common_audio` & `three_band_filter_bank` (BSD-3-Clause)**, **SpeexDSP (`kiss_fftr`, BSD-3-Clause)**, **libsamplerate (BSD-2-Clause)**, and **FFTW3 (math/layout reference, GPL-2.0+)**, empirically verified with LLVM Clang 23 (`ASan` + `UBSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-digital-signal-processing`** for core LTI transforms and filters (`r2c`/`c2r` FFT, STFT/WOLA, windowing, COLA, RBJ TDF-II biquads, FIR/polyphase resampling, DC blockers, pre-emphasis). Delegate PCM framing and device streams to **`cpp-audio-engineering`**, lock-free audio thread rings to **`cpp-real-time-audio-streaming`**, adaptive echo/noise processing to **`cpp-acoustic-echo-cancellation`** / **`cpp-acoustic-noise-processing`**, and SIMD vectorization to **`cpp-simd-and-linear-algebra`**.

## Five Mandatory DSP Engineering Rules

1. **Exploit Real-Input Hermitian Symmetry (`r2c` FFT) & Pre-Allocate All Plans/Scratch:**
   - Real signals satisfy $X[N - k] = X[k]^*$; store only $N/2 + 1$ complex bins (DC `0` and Nyquist `N/2` strictly real) and compute the $N$-point real FFT via an $N/2$-point complex FFT + $O(N)$ twiddle unpack. Precompute bit-reversal tables, twiddles, and scratch buffers once at setup—never per frame.
   - **License & Threading Trap:** FFTW3 is **GPL-2.0+** and its planner (`fftw_plan_*`) mutates global wisdom and is **not thread-safe** (only `fftw_execute` is thread-safe); prefer clean-room C++23, KissFFT (BSD), Ooura, or PocketFFT (BSD) for permissive builds.
2. **Distinguish Periodic (DFT-Even) vs. Symmetric Windows & Prove COLA (`< 1e-6`):**
   - Use **periodic** windows (`2 * pi * n / N`, denominator `N`) for STFT analysis/synthesis so $\sum_m w_a[n - mH] w_s[n - mH] \equiv C$ holds to `< 1e-6` (e.g., periodic Hann or periodic `sqrt(Hann)` analysis+synthesis at 50%/75% overlap). Using a symmetric Hann window (`N - 1`, as in FIR design) breaks exact COLA and injects periodic amplitude ripple every hop!
   - Reserve **symmetric** windows (`denominator N - 1`, e.g., odd-length Type I Kaiser) for linear-phase FIR filters so group delay is exactly $(L - 1)/2$ samples.
3. **Use `double`-State Transposed Direct Form II (TDF-II) Biquads & Eliminate Subnormal CPU Spikes:**
   - Derive `LPF`/`HPF`/`BPF`/`Notch`/`Peaking`/`Shelf` coefficients from the RBJ Audio EQ Cookbook, verify Jury stability ($|a_2| < 1$, $|a_1| < 1 + a_2$), and keep normalized coefficients + `z1, z2` delay states in IEEE-754 `double` (at `48–96 kHz`, low-frequency `60–80 Hz` poles sit near $z = +1$ where `float32` coefficient rounding shifts cutoff and $Q$).
   - Flush tiny delay states (`|z| < 1e-25`) to `0.0` (or enable scoped hardware FTZ/DAZ) so decaying silence tails never enter IEEE-754 subnormal range and trigger `10–100x` CPU stalls.
4. **Enforce Anti-Aliasing Low-Pass Filtering Before Decimation & After Interpolation:**
   - Never naive-decimate (e.g., taking every 3rd sample for `48 kHz -> 16 kHz`); energy above `8 kHz` folds irreversibly into the speech band. Apply a Kaiser-windowed polyphase FIR low-pass filter (`cutoff < 0.5 / M`, achieving `> 60 dB` stopband attenuation) or a cosine-modulated 3-band subband filter bank (`three_band_filter_bank` pattern) with documented group delay.
5. **Scope DC Removal & Speech Pre-Emphasis Strictly to Their Correct Pipeline Stages:**
   - Place a `60–80 Hz` high-pass DC/rumble blocker *before* AEC, noise estimation, and VAD so microphone DC offset and wind vibration do not bias energy or spectral floors.
   - Apply first-order speech pre-emphasis ($y[n] = x[n] - \alpha x[n-1]$, $\alpha \in [0.95, 0.97]$) **only** inside speech feature extraction (MFCC/LPC)—never blindly before playback or human-listening enhancement.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema, -flifetime-safety, -Wunsafe-buffer-usage, clang-tidy & ASan/UBSan/leak gate
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- fft_stft_cola_test.cpp biquad_fir_resampler_test.cpp
```

## References
- [Real-to-Complex FFT, Windowing, COLA Invariants & Zero-Allocation WOLA STFT Reconstruction](./references/fft-stft-windowing-and-cola-reconstruction.md) — FFT ecosystem/license matrix, half-size `r2c`/`c2r` packing math, Parseval identity, periodic vs. symmetric COLA table, and verified C++23 `RealFftPlan` + `StftProcessor`.
- [RBJ TDF-II Biquads, Subnormal Protection, DC/Pre-Emphasis Hygiene & Polyphase FIR Resampling](./references/iir-biquads-fir-filters-and-polyphase-resampling.md) — Complete RBJ cookbook table, Jury stability & `double`-state precision rationale, subnormal mitigation strategies, 3-band subband filter banks, and verified C++23 `BiquadTdf2` + `PolyphaseFirDecimator`.
