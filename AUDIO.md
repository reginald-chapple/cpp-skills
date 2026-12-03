# Native C++20/23 Audio, DSP & Classical Non-AI Speech Recognition — Skill Implementation Specification

## 1. Mission & Non-Negotiable Architectural Principles

This document specifies the implementation of **12 uncondensed, progressive-disclosure C++20/23 engineering skills** forming **Tier 9 — Native Audio Engineering, Digital Signal Processing & Classical Non-AI Speech Recognition** inside `cpp-skills`, paired directly with the repository's existing memory, RAII, SIMD, real-time, and verification skills (Table Row 12).

### Core Guardrails

1. **100% Application-, OS-, and Deployment-Agnostic:**
   - Every skill is a general-purpose, reusable C++20/23 engineering skill. No application-specific domains, product names, UI frameworks, cloud stacks, or runtime hosts appear anywhere in `SKILL.md` or `references/*.md`.
   - Core DSP, enhancement, VAD, feature extraction, phonetic modeling, acoustic modeling, grammar, and decoding algorithms operate purely on **headless standard-C++ spans and flat buffers** (`std::span<const float>`, `std::span<float>`, `std::span<const int16_t>`, `std::span<const std::byte>`, `std::mdspan`). Hardware device I/O is isolated as an optional, portable boundary layer so the same core runs identically on desktops, servers, mobile devices, embedded targets, and headless CI.
2. **Maximum Portability — Zero Platform or License Lock-In:**
   - All reference implementations are **clean-room ISO C++20/23** compiled with strict warnings across LLVM Clang (`libc++`), GCC (`libstdc++`), and MSVC (`STL`), with zero required OS-only headers (`<windows.h>`, CoreAudio, ALSA) in core DSP/ASR logic.
   - Where external ecosystems are discussed, prefer **permissive, cross-platform options** (PortAudio MIT, KissFFT/Ooura/PocketFFT BSD, SpeexDSP BSD, WebRTC Audio Processing BSD-3-Clause, libsamplerate BSD-2-Clause, PocketSphinx BSD-2-Clause, Julius BSD-3-Clause). Explicitly flag **GPL** (`FFTW3`) and **academic-restricted** (`HTK`) licenses so adopters use their math/concepts cleanly without accidental license lock-in.
3. **100% Deterministic, Non-AI Signal Processing & Classical ASR:**
   - Zero neural networks, zero transformer/LLM dependencies, zero black-box opaque weights. Every algorithm is grounded in classical digital signal processing, statistical estimation, Hidden Markov Models (HMM), Gaussian Mixture Models (GMM), finite-state automata (FSG/DFA), and dynamic programming (Viterbi/beam/lattice search).
4. **Uncondensed 12-Skill Granularity + Zero Duplication of Row 12:**
   - Each domain skill from the target table is authored as its **own dedicated skill package** (`skills/cpp-<slug>/SKILL.md` + 2 focused `references/*.md` guides) so agents load only the exact domain slice they need.
   - Table Row 12 (**C++ Memory and Performance**) is **not duplicated**; instead, every Tier 9 skill explicitly cross-references and composes with the existing memory, ownership, SIMD, real-time, and static-analysis skills in Tiers 1–6.
5. **Empirically Compiled & Sanitizer-Verified Code Standard:**
   - Every reference code block in every skill must be backed by a self-contained C++23 verification harness that passes `./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run` (LLVM Clang 23, `-Wall -Wextra -Wpedantic -Werror`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang++ --analyze`, `clang-tidy`, `ASan + UBSan + leak check`, plus `--tsan` for concurrent ring/streaming code and `[[clang::nonblocking]]` / `[[clang::nonallocating]]` for real-time audio callbacks).
   - Reference PDFs in `refs/*.pdf` must always be inspected incrementally via `./apps/pdfcraft/pdfcraft-cli` (never loaded raw via `read_file`).

---

## 2. System Pipeline & Skill Dependency Architecture

```mermaid
flowchart LR
    subgraph IO["Audio I/O & Streaming"]
        AE["1. cpp-audio-engineering<br/>PCM, Devices, Resampling"]
        RT["11. cpp-real-time-audio-streaming<br/>Lock-Free Rings, RT Callbacks"]
    end

    subgraph DSP["Signal Processing & Speech Front-End"]
        SP["2. cpp-digital-signal-processing<br/>FFT, STFT, Biquads, Windows"]
        AEC["6. cpp-acoustic-echo-cancellation<br/>NLMS/PBFDAF, Delay Est, DTD"]
        ANP["5. cpp-acoustic-noise-processing<br/>Noise PSD, Spectral Sub, Wiener"]
        VAD["4. cpp-voice-activity-detection<br/>Adaptive Energy/GMM, Endpointer"]
    end

    subgraph ASR["Classical Non-AI Speech Recognition"]
        FE["3. cpp-speech-feature-extraction<br/>MFCC, CMN, LPC, Spectral, ZCR"]
        PM["8. cpp-phonetic-modeling<br/>ARPAbet, Lexicons, Triphones, G2P"]
        CSR["7. cpp-classical-speech-recognition<br/>HMM/GMM, Senones, MLLR"]
        GCR["9. cpp-grammar-constrained-recognition<br/>JSGF, FSG/DFA, KWS"]
        DEC["10. cpp-speech-decoding<br/>Viterbi, Beam Search, Confidence"]
    end

    subgraph XCut["Cross-Cutting Foundations (Reused + New Verification)"]
        MEM["Row 12 (Reused): RAII, PMR/Arenas,<br/>SIMD/mdspan, Embedded/RT"]
        VER["12. cpp-audio-verification<br/>SNR/ERLE/COLA/WER/OOG/RTSan"]
    end

    AE --> RT --> SP
    SP --> AEC --> ANP --> VAD --> FE
    FE --> CSR
    PM --> CSR
    PM --> GCR
    CSR --> DEC
    GCR --> DEC
    MEM -.-> IO
    MEM -.-> DSP
    MEM -.-> ASR
    VER -.-> IO
    VER -.-> DSP
    VER -.-> ASR
```

---

## 3. Master Skill Package Table & Reference Corpus Mapping

| # | Table Skill | Package Directory (`skills/...`) | Wave | Reference Guides (`references/*.md`) | Primary Local Sources (`refs/`) |
| :- | :--- | :--- | :- | :--- | :--- |
| 1 | **C++ Audio Engineering** | `cpp-audio-engineering` | 1 | `pcm-formats-wav-and-sample-conversion.md`<br>`portable-audio-devices-callbacks-and-resampling.md` | `refs/portaudio/`, `refs/libsamplerate/`, `refs/webrtc/src/modules/audio_device/`, `refs/webrtc/src/common_audio/` (`wav_file*`, `channel_buffer*`, `audio_converter*`), `refs/aubio/src/io/` |
| 2 | **Digital Signal Processing** | `cpp-digital-signal-processing` | 1 | `fft-stft-windowing-and-cola-reconstruction.md`<br>`iir-biquads-fir-filters-and-polyphase-resampling.md` | `refs/sasp/`, `refs/Audio EQ Cookbook.pdf`, `refs/fftw3.pdf` & `refs/fftw3/`, `refs/libsamplerate/`, `refs/speexdsp/libspeexdsp/` (`kiss_fft*`, `resample*`), `refs/webrtc/src/common_audio/` (`real_fourier_ooura*`, `window_generator*`, `fir_filter*`, `resampler/`), `refs/webrtc/src/modules/audio_processing/three_band_filter_bank*` |
| 3 | **Speech Feature Extraction** | `cpp-speech-feature-extraction` | 2 | `mfcc-mel-filterbanks-deltas-and-cmvn.md`<br>`lpc-spectral-descriptors-pitch-and-zcr.md` | `refs/pocketsphinx/src/fe/`, `refs/pocketsphinx/src/feat/` (`cmn*`, `agc*`, `lda*`), `refs/htkbook.pdf` (Ch. 5), `refs/aubio/src/spectral/` (`mfcc.c`, `filterbank_mel.c`, `specdesc.c`), `refs/itsp/` (`Representations/`, `Speech_analysis.md`) |
| 4 | **Voice Activity Detection** | `cpp-voice-activity-detection` | 1 | `energy-spectral-and-gmm-vad-algorithms.md`<br>`adaptive-thresholds-hangover-and-endpointing.md` | `refs/pocketsphinx/src/common_audio/vad/`, `refs/pocketsphinx/src/ps_vad.c`, `ps_endpointer.c`, `refs/webrtc/src/modules/audio_processing/vad/`, `refs/speexdsp/libspeexdsp/preprocess.c`, `refs/itsp/Preprocessing/` |
| 5 | **Acoustic Noise Processing** | `cpp-acoustic-noise-processing` | 1 | `noise-psd-estimation-and-spectral-subtraction.md`<br>`wiener-mmse-lsa-gain-and-asr-front-end-hygiene.md` | `refs/webrtc/src/modules/audio_processing/ns/`, `refs/speexdsp/libspeexdsp/preprocess.c`, `refs/speex-manual.pdf`, `refs/pocketsphinx/src/fe/fe_noise.c`, `refs/itsp/Enhancement/` & `Speech_enhancement.md` |
| 6 | **Acoustic Echo Cancellation** | `cpp-acoustic-echo-cancellation` | 1 | `nlms-pbfdaf-adaptive-filters-and-step-control.md`<br>`delay-estimation-double-talk-and-residual-echo.md` | `refs/webrtc/src/modules/audio_processing/aec3/`, `refs/speexdsp/libspeexdsp/mdf.c`, `refs/speex-manual.pdf`, `refs/itsp/Enhancement/` |
| 7 | **Classical Speech Recognition** | `cpp-classical-speech-recognition` | 2 | `hmm-topology-log-domain-scoring-and-gmm-senones.md`<br>`acoustic-model-layouts-tied-mixtures-and-mllr.md` | `refs/Rabiner89.pdf`, `refs/htkbook.pdf` & `refs/htk/`, `refs/pocketsphinx/src/` (`hmm*`, `acmod*`, `ptm_mgau*`, `ms_gauden*`, `s2_semi_mgau*`, `tmat*`, `ps_mllr*`) & `model/en-us/`, `refs/julius/libsent/src/hmminfo/`, `refs/itsp/` (`Modelling/`, `Recognition/`) |
| 8 | **Phonetic Modeling** | `cpp-phonetic-modeling` | 2 | `phoneme-inventories-lexicons-and-g2p-rules.md`<br>`context-dependent-triphones-and-dict-to-pid-mapping.md` | `refs/pocketsphinx/model/en-us/cmudict-en-us.dict`, `refs/pocketsphinx/src/` (`dict*`, `dict2pid*`, `mdef*`, `bin_mdef*`), `refs/htkbook.pdf` (Ch. 10, 12), `refs/julius/gramtools/yomi2voca/` |
| 9 | **Grammar-Constrained Recognition** | `cpp-grammar-constrained-recognition` | 2 | `jsgf-fsg-compilation-determinization-and-minimization.md`<br>`command-grammars-dynamic-hot-swap-and-keyword-spotting.md` | `refs/pocketsphinx/src/` (`fsg_model*`, `fsg_lextree*`, `fsg_search*`, `lm/jsgf*`, `kws_search*`, `kws_detections*`), `refs/julius/gramtools/` (`mkdfa`, `dfa_determinize`, `dfa_minimize`, `accept_check`), `refs/julius/libjulius/src/` (`dfa_decode.c`, `multi-gram.c`, `wchmm.c`), `refs/htkbook.pdf` |
| 10 | **Speech Decoding** | `cpp-speech-decoding` | 2 | `viterbi-token-passing-beam-pruning-and-token-pools.md`<br>`word-lattices-confidence-scoring-and-oog-rejection.md` | `refs/Rabiner89.pdf`, `refs/htkbook.pdf`, `refs/pocketsphinx/src/` (`hmm.c`, `fsg_search.c`, `fsg_history.c`, `ngram_search_*`, `ps_lattice.c`, `phone_loop_search.c`), `refs/julius/libjulius/src/` (`pass1.c`, `beam.c`, `backtrellis.c`, `confnet.c`, `search_bestfirst_*`) |
| 11 | **Real-Time Audio Streaming** | `cpp-real-time-audio-streaming` | 1 | `lock-free-ring-buffers-wait-free-callbacks-and-nonblocking.md`<br>`frame-bridging-jitter-buffers-latency-and-thread-topology.md` | `refs/portaudio/src/common/` (`pa_ringbuffer*`, `pa_memorybarrier.h`, `pa_cpuload*`), `refs/webrtc/src/modules/audio_device/fine_audio_buffer*`, `refs/webrtc/src/common_audio/ring_buffer*`, `refs/speexdsp/libspeexdsp/` (`buffer.c`, `jitter.c`), `refs/julius/libsent/src/adin/` |
| — | **C++ Memory and Performance** *(Row 12 — Reused)* | Existing skills in Tiers 1, 4, 5, 6 | — | *(No new files; cross-referenced by all 12 skills)* | `cpp-raii-move-semantics-and-smart-pointers`, `cpp-performance-and-low-level-memory`, `cpp-simd-and-linear-algebra`, `cpp-embedded-and-realtime`, `cpp-concurrency-atomics-and-coroutines`, `cpp-verification-and-static-analysis` |
| 12 | **C++ Audio Verification** | `cpp-audio-verification` | 2 | `synthetic-fixtures-snr-erle-thd-and-cola-measurements.md`<br>`vad-asr-benchmarks-oog-testing-and-realtime-sanitizers.md` | `refs/itsp/Evaluation/` & `Evaluation_of_speech_processing_methods.md`, `refs/pocketsphinx/test/`, `refs/libsamplerate/tests/`, `refs/speexdsp/libspeexdsp/` (`testdenoise.c`, `testecho.c`, `echo_diagnostic.m`), `refs/webrtc/src/modules/audio_processing/test/` & `*_unittest.cc`, `refs/aubio/tests/`, `refs/fftw3/libbench2/` |

---

## 4. Detailed Per-Skill Specifications

Each skill follows the exact repository contract:
- **`SKILL.md`**: ~50–65 lines. YAML frontmatter (`name`, dense trigger-rich `description`), concise synthesis provenance, **Scope Distinction** callout (naming adjacent Tier 9 & Row 12 skills), **5–6 Mandatory Engineering Rules** (focused on high-impact bugs, mathematical invariants, and portability traps), **Build & Verification Commands**, and links to its 2 `references/*.md` guides.
- **`references/*.md`**: ~200–350 lines each. Decision/comparison tables, exact math, trap diagnostics, and clean-room ISO C++23 code snippets verified by compiling and executing standalone test harnesses.

---

### Slice 1 — `cpp-audio-engineering`
- **Directory:** `skills/cpp-audio-engineering/`
- **Scope Distinction:** PCM sample representation, channel layouts, lossless WAV/PCM framing, portable device/stream callback abstractions, and sample-rate conversion boundaries. Delegates lock-free queue mechanics to `cpp-real-time-audio-streaming` and filter/FFT math to `cpp-digital-signal-processing`.
- **Mandatory Rules & Core Coverage:**
  1. **Normalized `float32` (`[-1.0, +1.0]`) Internal Representation & Asymmetric `int16_t` Scaling Trap:** Dividing `int16_t` by `32768.0f` vs. `32767.0f` (never overflow `-32768` on round-trip; clamp to `[-1.0f, 1.0f]` and apply TPDF dithering when quantizing back to 16-bit PCM).
  2. **Planar vs. Interleaved Buffer Modeling via `std::mdspan`:** Separate channel-major planar buffers (preferred for SIMD DSP) from interleaved device buffers; zero raw pointer arithmetic.
  3. **Canonical Stream Format Descriptor (`AudioStreamFormat`):** Explicitly carry `sample_rate_hz`, `channels`, `sample_format`, `frame_count`, and monotonic sample-index timestamps (`int64_t` sample counter, never accumulated `float` seconds).
  4. **Bounds-Safe RIFF/WAV Header & Streaming Parser/Writer:** Handle arbitrary unknown chunks (`JUNK`, `LIST`, `bext`, `fact`), validate `data` chunk length against buffer size, enforce little-endian `std::bit_cast`/`std::byteswap`, and never cast raw byte buffers to packed structs.
  5. **Portable Callback & Device Lifecycle Abstraction:** RAII stream wrapper pattern modeled on PortAudio / WebRTC `AudioDeviceModule` (open -> start -> stop -> close, explicit XRUN/underflow/overflow status flags, device-change recovery, and headless mock/file backend parity).
- **Reference Guides:**
  - `references/pcm-formats-wav-and-sample-conversion.md`
  - `references/portable-audio-devices-callbacks-and-resampling.md`
- **Verification Harness:** Round-trip `int16`/`int24`/`float32` + TPDF dither conversion accuracy test, malformed/chunk-padded WAV parser fuzz-safety test, planar↔interleaved `std::mdspan` deinterleaver test, and mock pull/push device stream lifecycle test under `verify_cpp.sh --safe-buffers --run`.

---

### Slice 2 — `cpp-real-time-audio-streaming`
- **Directory:** `skills/cpp-real-time-audio-streaming/`
- **Scope Distinction:** Real-time audio thread constraints, lock-free SPSC queues, callback-to-DSP frame-size bridging, adaptive jitter buffers, latency budgeting, and multi-stream session isolation. Pairs with `cpp-concurrency-atomics-and-coroutines` and `cpp-embedded-and-realtime`.
- **Mandatory Rules & Core Coverage:**
  1. **Strict Real-Time Audio Callback Contract (`[[clang::nonblocking]]` / `[[clang::nonallocating]]`):** Zero `new`/`delete`, zero `std::mutex`/locks, zero syscalls/file/network I/O, zero exceptions, zero unbounded loops inside audio callbacks.
  2. **Cache-Line-Isolated Lock-Free SPSC Ring Buffer (`alignas(64)`):** Power-of-two capacity with `std::memory_order_acquire`/`release` head/tail atomics, separating producer and consumer cache lines to eliminate false sharing, returning exact transferred frame counts (never blocking on full/empty).
  3. **Arbitrary Callback-Size to Fixed DSP-Frame Bridging (`FineAudioBuffer` Pattern):** Hardware callbacks deliver 64, 128, 256, 480, or variable sample counts, while speech pipelines require exact 10 ms (160 samples @ 16 kHz) or 20 ms chunks; pre-allocated circular staging buffer with zero dynamic growth.
  4. **Explicit End-to-End Latency Budgeting & XRUN Telemetry:** Track algorithmic lookahead + hop size + ring buffering + device period latency in samples; surface atomic drop/underrun/overrun counters and smoothed CPU-load ratio (PortAudio `pa_cpuload` pattern).
  5. **Adaptive Packet/Network Jitter Buffering & Drift Compensation:** Handle bursty packet arrivals (e.g., network/IPC PCM streams) with bounded sequence-ordered jitter buffer, late-packet drop policy, and graceful PLC/silence concealment + `std::stop_token` clean teardown.
- **Reference Guides:**
  - `references/lock-free-ring-buffers-wait-free-callbacks-and-nonblocking.md`
  - `references/frame-bridging-jitter-buffers-latency-and-thread-topology.md`
- **Verification Harness:** Multi-threaded producer/consumer SPSC stress test under **`--tsan`** + `--run`, `[[clang::nonblocking]]` compile-time proof on the audio callback function, variable-chunk (128 / 441 / 512) -> exact 160-sample frame-bridge bit-exact test, and out-of-order jitter-buffer recovery test.

---

### Slice 3 — `cpp-digital-signal-processing`
- **Directory:** `skills/cpp-digital-signal-processing/`
- **Scope Distinction:** Core linear time-invariant (LTI) DSP primitives: real-to-complex FFT, STFT analysis/synthesis, windowing, COLA invariants, IIR biquads, FIR filters, and band-limited resampling. Pairs with `cpp-simd-and-linear-algebra` for vectorization.
- **Mandatory Rules & Core Coverage:**
  1. **Exploit Real-Input Conjugate Symmetry (`r2c` FFT) & Pre-Allocated Plans/Scratch:** Store only $N/2 + 1$ complex bins; never allocate FFT plans or scratch buffers per frame. Document FFTW3's non-thread-safe planner trap and GPL license vs. permissive KissFFT/Ooura/clean-room radix-2/split-radix C++23 FFT.
  2. **Enforce Windowing & Constant Overlap-Add (COLA) Invariants:** Explicitly distinguish **periodic (DFT-even)** windows for STFT analysis/synthesis vs. **symmetric** windows for FIR design; verify $\sum_m w[n - mH] \equiv C$ (e.g., Hann 50%/75%, sqrt-Hann analysis+synthesis) so unmodified STFT->ISTFT achieves `< 1e-6` reconstruction error.
  3. **Use Transposed Direct Form II (TDF-II) Biquads & Eliminate Subnormal (Denormal) CPU Spikes:** Never use Direct Form I/II in floating-point narrow-band IIR filters without numerical care; derive coefficients from RBJ Audio EQ Cookbook (`LPF`, `HPF`, `BPF`, `Notch`, `Peaking`, `Shelf`) and enforce subnormal protection (scoped FTZ/DAZ or deterministic tiny-noise/DC-bias mitigation on silence) + `std::isfinite` stability checks.
  4. **Mandatory Anti-Aliasing Filter Before Decimation & After Interpolation:** Never naive-decimate (e.g., pick every 3rd sample from 48 kHz -> 16 kHz) without a low-pass cutoff below target Nyquist ($< 8\text{ kHz}$); use polyphase windowed-sinc FIR resampling or 3-band subband filter banks (`three_band_filter_bank` pattern) with documented group delay.
  5. **Pre-Emphasis & DC Removal Hygiene:** High-pass DC blocker (~60–80 Hz) before VAD/AEC/noise estimation; first-order speech pre-emphasis ($y[n] = x[n] - \alpha x[n-1]$, $\alpha \in [0.95, 0.97]$) strictly scoped to speech feature extraction (not blindly applied before playback/enhancement).
- **Reference Guides:**
  - `references/fft-stft-windowing-and-cola-reconstruction.md`
  - `references/iir-biquads-fir-filters-and-polyphase-resampling.md`
- **Verification Harness:** Clean-room radix-2 `r2c`/`c2r` FFT Parseval energy conservation test (`< 1e-5`), STFT->ISTFT Hann COLA identity reconstruction test (`< 1e-6`), RBJ biquad DC/Nyquist/cutoff magnitude verification + silence denormal-safety test, and 48 kHz -> 16 kHz polyphase FIR aliasing-rejection test (`> 60 dB` stopband attenuation).

---

### Slice 4 — `cpp-acoustic-echo-cancellation`
- **Directory:** `skills/cpp-acoustic-echo-cancellation/`
- **Scope Distinction:** Linear and nonlinear acoustic echo cancellation between a known far-end/render playback signal and a near-end microphone signal: adaptive filtering, delay alignment, double-talk detection, and residual echo suppression.
- **Mandatory Rules & Core Coverage:**
  1. **Use Partitioned-Block Frequency-Domain Adaptive Filtering (PBFDAF / MDF) Over Time-Domain NLMS for Real Echo Tails:** Time-domain NLMS is $O(L)$ per sample and stalls on 128–256 ms room tails ($L = 2048\text{–}4096$ taps @ 16 kHz). PBFDAF splits the impulse response into $M$ frequency-domain blocks (`refs/speexdsp/libspeexdsp/mdf.c`, `refs/webrtc/.../aec3/`), cutting cost to $O(M \log B)$ while preserving low block latency and enforcing gradient constraint (zero-padding linear vs. circular convolution!).
  2. **Normalize Step Size Per Frequency Bin with Regularization Floor:** $\mu_k = \frac{\mu_0}{P_{x,k} + \epsilon}$; unnormalized LMS diverges on speech spectra with huge low-frequency energy, and missing $\epsilon$ divides by zero on far-end silence.
  3. **Estimate & Track Render-to-Capture Delay Before Filtering:** Acoustic + hardware buffer delay can exceed filter span or drift across clocks. Use cross-correlation / GCC-PHAT or downsampled matched-filter lag aggregation (`echo_path_delay_estimator`) to align the render ring buffer before adaptive filtering.
  4. **Protect the Adaptive Filter Against Double-Talk Divergence:** Freeze or attenuate adaptation during simultaneous near-end speech using two-path (main + shadow) filter comparison (WebRTC AEC3 / SpeexDSP) or Geigel/normalized cross-correlation double-talk detectors—never adapt blindly on high near-end energy.
  5. **Pair Linear AEC with Nonlinear Residual Echo Suppression (RES) & Saturation Handling:** Speaker distortion and tail truncation leave nonlinear residual echo; compute coherence/ERLE-gated post-filter suppression (with optional comfort noise) without crushing near-end barge-in speech.
- **Reference Guides:**
  - `references/nlms-pbfdaf-adaptive-filters-and-step-control.md`
  - `references/delay-estimation-double-talk-and-residual-echo.md`
- **Verification Harness:** Synthetic room impulse response (RIR) + delayed far-end playback simulation verifying: (a) delay estimator locks within $\pm 1$ block, (b) PBFDAF achieves `ERLE > 20 dB` on single-talk echo, (c) double-talk preserves near-end speech without filter divergence, and (d) zero heap allocations during `process_block()`.

---

### Slice 5 — `cpp-acoustic-noise-processing`
- **Directory:** `skills/cpp-acoustic-noise-processing/`
- **Scope Distinction:** Single-channel classical stationary/quasi-stationary acoustic noise estimation and suppression (spectral subtraction, Wiener filtering, Ephraim-Malah MMSE-STSA/LSA, high-pass rumble removal, and ASR front-end compatibility).
- **Mandatory Rules & Core Coverage:**
  1. **Track Noise PSD Continuously Without Assuming Silent Preamble Only:** Use quantile / Minimum Statistics or IMCRA (Improved Minima Controlled Recursive Averaging) with speech-presence probability (SPP) gating so changing HVAC/fan/machinery floors adapt without eating sustained vowels.
  2. **Eliminate Musical Noise via Oversubtraction, Spectral Floors & Decision-Directed Prior SNR:** Naive spectral subtraction creates random isolated spectral peaks ("musical noise"). Apply Berouti oversubtraction ($\alpha(\text{SNR})$) + spectral floor ($\beta \ge 0.01\text{–}0.05$) or Ephraim-Malah Decision-Directed a priori SNR estimation ($\xi_k = \alpha_{\text{dd}} \frac{|G_{k-1} Y_{k-1}|^2}{\lambda_{d,k-1}} + (1 - \alpha_{\text{dd}})\max(\gamma_k - 1, 0)$) with smooth Wiener / MMSE-LSA gain curves.
  3. **Preserve Original Noisy Phase — Modulate Magnitude Only:** Apply real-valued gain $G[k] \in [G_{\min}, 1.0]$ to complex STFT bins; never corrupt phase during magnitude suppression.
  4. **Distinguish Human-Listening Enhancement from ASR Front-End Enhancement:** Aggressive gain floors (`-25 dB`) sound clean to humans but distort log-Mel cepstra and *degrade* HMM/GMM ASR accuracy! For ASR pipelines, clamp maximum attenuation (typically `6–12 dB`, e.g., PocketSphinx `fe_noise.c` gentle spectral floor) and pair with Cepstral Mean Normalization (CMN).
  5. **Always Remove Sub-80 Hz Rumble & Guard Gain Monotonicity:** High-pass filter DC/wind/vibration before noise estimation; clamp `NaN`/negative PSDs and maintain `G_min > 0` to avoid `-inf` log energies downstream.
- **Reference Guides:**
  - `references/noise-psd-estimation-and-spectral-subtraction.md`
  - `references/wiener-mmse-lsa-gain-and-asr-front-end-hygiene.md`
- **Verification Harness:** Clean speech-like harmonic signal mixed with stationary broadband/colored noise at `5 dB` and `10 dB` SNR verifying: (a) noise PSD tracker converges within `< 2 dB` of true floor, (b) Decision-Directed Wiener/MMSE-LSA improves segmental SNR by `> 6 dB` with zero `NaN`/`inf` outputs and bounded gain floor, and (c) zero allocations in frame loop.

---

### Slice 6 — `cpp-voice-activity-detection`
- **Directory:** `skills/cpp-voice-activity-detection/`
- **Scope Distinction:** Frame-level speech vs. non-speech classification and utterance-level speech segmentation/endpointing (energy, spectral, multi-band GMM VAD, adaptive noise floors, hysteresis state machines, and pre-speech lookback buffering).
- **Mandatory Rules & Core Coverage:**
  1. **Never Rely on a Fixed Static RMS Threshold Alone:** Fixed amplitude thresholds break across microphone gain differences and ambient noise shifts. Combine **adaptive noise-floor tracking** (log-energy margin above floor) with **spectral/sub-band discriminators** (6-band GMM log-likelihood ratio like WebRTC VAD, spectral flatness / flux, or pitch/harmonicity) to reject steady fans and impulsive clicks.
  2. **Separate Frame-Level `is_speech` Decisions from Utterance-Level Endpointing:** Raw frame VAD flickers during stop-consonant closures (50–120 ms silent gaps inside words like *"stop"* or *"task"*). Drive segmentation with a **4-state hysteresis state machine** (`Silence -> Triggering -> Speech -> TrailingHangover -> EndOfUtterance`) with separate onset duration (`min_speech_ms`, e.g., 100–200 ms) and trailing silence hangover (`min_silence_ms`, e.g., 400–800 ms).
  3. **Maintain a Pre-Speech Lookback Ring Buffer (`pre_speech_ms`):** Onset confirmation inherently lags true speech start by 100–250 ms; without a circular pre-roll buffer (150–300 ms), initial unvoiced plosives and fricatives (`/p/`, `/t/`, `/k/`, `/s/`) get clipped—crippling downstream ASR.
  4. **Enforce Minimum & Maximum Utterance Bounds:** Reject micro-bursts (`< min_speech_ms`) as non-speech impulses, and enforce a bounded `max_utterance_ms` forced split so stuck noise floors can never cause unbounded audio/memory growth.
  5. **Update Noise Floor Asymmetrically:** Track downward rapidly (noise stops) and upward slowly only on non-speech frames (preventing speech from pulling the threshold up and self-deafening the detector).
- **Reference Guides:**
  - `references/energy-spectral-and-gmm-vad-algorithms.md`
  - `references/adaptive-thresholds-hangover-and-endpointing.md`
- **Verification Harness:** Multi-band adaptive VAD + 4-state endpointer + pre-roll buffer tested on synthetic speech bursts embedded in stationary noise, impulsive clicks (rejected), mid-word 80 ms plosive gaps (bridged without premature split), and verified exact pre-roll recovery of the first 200 ms of speech.

---

### Slice 7 — `cpp-speech-feature-extraction`
- **Directory:** `skills/cpp-speech-feature-extraction/`
- **Scope Distinction:** Deterministic extraction of acoustic feature vectors from framed PCM speech: MFCC + $\Delta/\Delta\Delta$, Mel filterbanks, cepstral liftering, CMN/CMVN, Levinson-Durbin LPC, spectral shape descriptors, and zero-crossing rate.
- **Mandatory Rules & Core Coverage:**
  1. **Match Front-End Parameters Bit-for-Bit to the Acoustic Model Contract:** Sample rate (16 kHz / 8 kHz), frame length (25 ms = 400 samples), frame shift (10 ms = 160 samples), FFT size (512), pre-emphasis ($\alpha = 0.97$), Hamming window, Mel scale formula (**HTK** $2595 \log_{10}(1 + f/700)$ vs. **Slaney** linear-below-1kHz), triangular bin normalization (unit peak vs. area-normalized), and DCT-II scaling (`ortho` vs. HTK $\sqrt{2/M}$) *must* match the acoustic model's `feat.params`—any silent mismatch destroys recognition accuracy.
  2. **Guard Log-Filterbank Floors & Separate $C_0$ vs. Log-Energy:** Clamp filterbank energies with $\max(E_m, \epsilon)$ (typically `1e-10f` or `FLT_MIN`-safe floor) before `std::log` to prevent `-inf`/`NaN` on digital silence; follow model convention for keeping $C_0$ vs. replacing it with frame log-energy.
  3. **Compute $\Delta$ and $\Delta\Delta$ Using Standard Regression Windows & Edge Replication:** Use the canonical HTK/Sphinx regression formula $d_t = \frac{\sum_{\theta=1}^{\Theta} \theta (c_{t+\theta} - c_{t-\theta})}{2 \sum_{\theta=1}^{\Theta} \theta^2}$ ($\Theta = 2$) with explicit streaming lookahead ring buffer (adds $2\Theta = 4$ frames = 40 ms latency for $\Delta\Delta$) and boundary frame replication.
  4. **Apply Streaming Live Cepstral Mean Normalization (`CMN_LIVE`) Correctly:** Subtract a causal running cepstral mean (initialized with acoustic model prior, e.g., $C_0 \approx 41.0$ in Sphinx, updated per utterance/decay window) to strip microphone EQ and channel bias without waiting for end-of-utterance.
  5. **Use Numerically Stable Levinson-Durbin Recursion for LPC & Avoid Zero-Variance Division:** Compute unbiased/biased autocorrelation with a tiny white-noise lag-0 floor ($R[0] \leftarrow R[0](1 + 10^{-6})$) so Levinson-Durbin never divides by zero on silence and reflection coefficients satisfy $|k_i| < 1$ (guaranteed all-pole stability); pair with ZCR, spectral centroid, rolloff, and flux for lightweight voicing/classification tasks.
- **Reference Guides:**
  - `references/mfcc-mel-filterbanks-deltas-and-cmvn.md`
  - `references/lpc-spectral-descriptors-pitch-and-zcr.md`
- **Verification Harness:** Pre-computed `std::array`/flat-buffer Mel filterbank + MFCC + $\Delta/\Delta\Delta$ (39-dim) extractor verified against analytical reference values (including HTK vs. Slaney check, digital-silence finite-output test, streaming `cmn_live` DC-offset invariance test, and Levinson-Durbin stability check on synthetic formant resonators).

---

### Slice 8 — `cpp-phonetic-modeling`
- **Directory:** `skills/cpp-phonetic-modeling/`
- **Scope Distinction:** Phoneme symbol sets (ARPAbet/IPA), pronunciation dictionaries, multi-pronunciation variants, context-dependent triphone construction (`dict2pid`), filler/silence phones, and deterministic rule/LTS grapheme-to-phoneme (G2P) fallbacks for out-of-vocabulary words.
- **Mandatory Rules & Core Coverage:**
  1. **Normalize Orthography & Strip Stress Digits Consistently:** Match the acoustic model's phone set (e.g., 39-phone stress-stripped ARPAbet `AA..ZH` + `SIL` + filler phones `+NOISE+`, `+BREATH+`), mapping case-folded tokens and preserving numbered pronunciation variants (`WORD`, `WORD(2)`, `WORD(3)`).
  2. **Model Word-Boundary & Cross-Word Triphones Explicitly (`dict2pid` Pattern):** Acoustic models use context-dependent triphones `L-C+R` (left context, center phone, right context) with word-position tags (`b` begin, `i` internal, `e` end, `s` single-phone word). Resolve single-phone words, word-initial left contexts, and word-final right contexts into tied senone-sequence IDs (`ssid`) with automatic backoff to monophone/biphone when an unseen triphone isn't in `mdef`.
  3. **Use Flat Integer IDs & Arena-Packed Lexicon Tables:** Intern every phone (`uint16_t PhoneId`), word (`uint32_t WordId`), and pronunciation (`uint32_t PronId`) into contiguous flat arrays/CSR slices—never allocate `std::string` or `std::vector<std::string>` inside decoder search loops.
  4. **Provide Deterministic OOV Grapheme-to-Phoneme (G2P) & Number/Acronym Expansion:** Handle unseen proper nouns, acronyms (`SKU`, `HVAC`), and alphanumeric codes via deterministic text normalization + letter-to-sound rule tables (e.g., NRL/Elovitz rule table or decision-tree LTS rules) so dynamic vocabularies never fail silently on OOV tokens.
  5. **Validate Lexicon-to-Acoustic-Model Integrity at Load Time:** Reject any dictionary entry referencing an unknown phoneme, empty pronunciation, or missing `SIL` phone before decoding starts (fail-fast `std::expected`).
- **Reference Guides:**
  - `references/phoneme-inventories-lexicons-and-g2p-rules.md`
  - `references/context-dependent-triphones-and-dict-to-pid-mapping.md`
- **Verification Harness:** ARPAbet CMU-style dictionary parser with pronunciation variants, CSR-packed lexicon lookup, triphone `L-C+R` expansion + `mdef` backoff resolution test (covering single-phone, 2-phone, and multi-phone words), and deterministic rule-based G2P + acronym/digit verbalizer test.

---

### Slice 9 — `cpp-classical-speech-recognition`
- **Directory:** `skills/cpp-classical-speech-recognition/`
- **Scope Distinction:** Classical statistical acoustic modeling: left-to-right Bakis HMM topologies, continuous/semi-continuous/PTM diagonal-covariance GMM acoustic likelihood scoring, tied senone sharing, log-domain arithmetic, model file loading, and MLLR speaker/channel adaptation.
- **Mandatory Rules & Core Coverage:**
  1. **Compute All HMM & GMM Probabilities Strictly in Log-Domain:** Multiplying probabilities across hundreds of 10 ms frames underflows IEEE-754 `double` in < 1 second. Store transition probabilities and GMM weights in log space; combine mixture components with shifted `log-sum-exp` (`max + log1p(...)`) or max-approximation (Viterbi-GMM) with precomputed Gaussian log-constants $-\frac{1}{2}\left(D\ln 2\pi + \sum_d \ln \sigma_d^2\right)$.
  2. **Precompute Inverse Variances & Pack Senones in SoA Layout for SIMD:** Precompute $\text{inv\_var}_d = \frac{1}{2\sigma_d^2}$ at model load so per-frame Mahalanobis distance reduces to pure FMA multiply-adds (`(x_d - mu_d)^2 * inv_var_d`) with zero divisions, zero `sqrt`, and contiguous 64-byte-aligned SoA memory layout.
  3. **Use Phonetically Tied Mixtures (PTM) / Top-N Gaussian Shortlisting & Frame-Level Senone Caching:** Evaluating all 4,000+ senones every 10 ms is unnecessary when only active beam states need scores; compute only active senones per frame (`senone_active` bitset) and cache scores per frame index (PocketSphinx `acmod`/`ptm_mgau` architecture).
  4. **Enforce Left-to-Right Bakis HMM Topology & Acoustic Scale Factor:** Typical 3-state (or 5-state) left-to-right phone HMMs allow self-loop, next-state, and optional skip transitions; balance acoustic log-likelihood dynamic range against language/grammar transition weights via explicit `language_weight` (LW) and `word_insertion_penalty` (WIP).
  5. **Support Zero-Retrain Domain/Speaker Adaptation via Diagonal MLLR:** Allow online or offline linear mean adaptation ($\hat{\mu} = A \mu + b$, diagonal or block-diagonal regression classes) to adapt a fixed pre-trained acoustic model to a specific microphone or speaker without retraining.
- **Reference Guides:**
  - `references/hmm-topology-log-domain-scoring-and-gmm-senones.md`
  - `references/acoustic-model-layouts-tied-mixtures-and-mllr.md`
- **Verification Harness:** Log-domain diagonal GMM & PTM senone scorer verified against naive `double`-precision exact Gaussian density (`< 1e-5` relative error), active-senone bitset cache test, 3-state Bakis HMM Forward-Backward log-likelihood conservation test (Rabiner scaling/log-space proof), and diagonal MLLR mean-shift likelihood improvement test.

---

### Slice 10 — `cpp-grammar-constrained-recognition`
- **Directory:** `skills/cpp-grammar-constrained-recognition/`
- **Scope Distinction:** Finite-state grammar (FSG/JSGF) specification, compilation to deterministic/minimized weighted finite-state automata, epsilon-closure handling, dynamic runtime grammar hot-swapping, and filler-backed keyword spotting (KWS).
- **Mandatory Rules & Core Coverage:**
  1. **Compile Human-Readable Grammars (JSGF / EBNF) into Compact CSR Finite-State Graphs:** Parse sequences, alternations (`|`), optionals (`[...]`), Kleene star/plus (`*`, `+`), weighted alternatives (`/weight/`), and named sub-rules into flat integer-indexed `(src_state, dst_state, word_id, log_prob)` transition tables.
  2. **Eliminate Epsilon Cycles & Determinize/Minimize Graphs Before Decoding:** Unresolved $\epsilon$-loops cause infinite transitions at frame $t$; compute transitive $\epsilon$-closure (`null_trans_closure`, PocketSphinx `fsg_model.c` / Julius `dfa_determinize` & `dfa_minimize`) at compile time so every decoder step advances strictly on emitting word/phone transitions.
  3. **Build Prefix-Shared Lexical Trees (`fsg_lextree`) for Large Word Alternations:** When a grammar state fans out to hundreds of dynamic vocabulary entries (e.g., numbers, directory names, command lists), share common initial phoneme prefixes into a lexical tree to cut active HMM evaluations by $3\text{–}10\times$.
  4. **Support Atomic Context/Mode Grammar Hot-Swapping Between Utterances:** Pre-compile named grammar tables off the real-time path and switch active `GrammarId` in $O(1)$ at utterance boundaries without heap churn or rebuilding the acoustic model.
  5. **Implement Continuous Keyword Spotting (KWS) with Calibrated Thresholds & Filler Loop:** Run each target keyword HMM sequence in parallel with an unconstrained phone-loop garbage/filler model; fire a detection only when keyword log-likelihood exceeds the filler path by a tunable per-keyword threshold (`kws_threshold`) with refractory de-duplication.
- **Reference Guides:**
  - `references/jsgf-fsg-compilation-determinization-and-minimization.md`
  - `references/command-grammars-dynamic-hot-swap-and-keyword-spotting.md`
- **Verification Harness:** Recursive-descent JSGF-subset parser -> NFA -> $\epsilon$-closure -> Hopcroft-style DFA minimizer verified on alternation/optional/Kleene/cycle-rejection cases, prefix-sharing lexical tree node-reduction benchmark, $O(1)$ grammar switch test, and KWS synthetic trigger + refractory suppression test.

---

### Slice 11 — `cpp-speech-decoding`
- **Directory:** `skills/cpp-speech-decoding/`
- **Scope Distinction:** Time-synchronous Viterbi token passing, multi-tier beam pruning, zero-allocation token/history arenas, backtrace word lattices, posterior confidence estimation, and out-of-grammar (OOG) rejection.
- **Mandatory Rules & Core Coverage:**
  1. **Use Time-Synchronous Token Passing with Flat Pre-Allocated Token Pools:** Represent hypotheses as lightweight value tokens (`{log_score, history_idx, hmm_state}`) stored in fixed/arena-backed active lists (current-frame vs. next-frame double buffer); zero `malloc`/`new` per 10 ms frame.
  2. **Apply 3-Tier Beam Pruning (`beam`, `pbeam`, `wbeam`) + Hard Max-Active-Token Cap:** Prune HMM internal states against `best_score - beam`, phone-exit transitions against `best_score - pbeam`, and word-exit transitions against `best_score - wbeam`, plus a deterministic top-$K$ histogram cap to guarantee bounded worst-case CPU latency (`RTF << 1.0`).
  3. **Compact Backpointer History Tables & Prevent Unbounded Growth on Long Streams:** Deduplicate word-history entries per `(frame, word_id, grammar_state)` (PocketSphinx `fsg_history.c` pattern) and support periodic garbage collection / utterance-boundary reset.
  4. **Never Trust Raw Viterbi Winner Without Confidence & Out-of-Grammar (OOG) Scoring:** A forced-alignment FSG decoder *always* picks the highest-scoring grammar path—even for coughing or unrelated speech! Run a parallel **all-phone loop** (or compute word-lattice forward-backward posteriors $P(w | O)$) and reject any utterance whose normalized acoustic likelihood ratio $\frac{\log P(O | W_{\text{fsg}}) - \log P(O | \text{PhoneLoop})}{T}$ falls below threshold.
  5. **Preserve N-Best / Word Lattice Outputs for Downstream Disambiguation:** Emit structured `DecodeResult{transcript, word_spans_with_timestamps, acoustic_score, confidence, is_rejected}` instead of a bare string so callers can inspect timing, per-word confidence, and rejection reason.
- **Reference Guides:**
  - `references/viterbi-token-passing-beam-pruning-and-token-pools.md`
  - `references/word-lattices-confidence-scoring-and-oog-rejection.md`
- **Verification Harness:** Complete end-to-end mini-ASR Viterbi token-passing decoder on synthetic phone-sequence feature streams verifying: (a) exact 1-best path recovery + word start/end frame timestamps, (b) beam pruning preserves exact winner while shrinking active tokens, (c) phone-loop OOG ratio cleanly rejects an out-of-grammar synthetic sequence, and (d) zero heap allocations during frame stepping.

---

### Slice 12 — `cpp-audio-verification`
- **Directory:** `skills/cpp-audio-verification/`
- **Scope Distinction:** Deterministic verification, metrology, and regression benchmarking for audio/DSP/ASR C++23 systems: synthetic signal & noise fixtures, objective signal measurements, VAD/ASR accuracy & latency benchmarks, and real-time/memory sanitizer gating. Pairs directly with `cpp-verification-and-static-analysis`.
- **Mandatory Rules & Core Coverage:**
  1. **Build Deterministic, Mic-Free Synthetic Audio Fixtures:** Generate exact seeded sine waves, log-chirp sweeps, unit impulses, white/pink/babble noise, synthetic formant vowels, and room impulse responses (RIRs) in C++23—zero flaky microphone hardware required in CI.
  2. **Calibrate Signal-to-Noise Ratio (SNR) Explicitly Before Mixing:** Compute exact RMS power over active speech frames and scale noise gain by $g = \sqrt{\frac{P_{\text{signal}}}{P_{\text{noise}} \cdot 10^{\text{SNR}_{\text{dB}}/10}}}$ so tests sweep deterministic operating points (`+20 dB`, `+10 dB`, `+5 dB`, `0 dB`).
  3. **Gate Every DSP Stage with Objective Numerical Metrology:**
     - **Resampling / Conversion / Biquads:** THD+N, passband ripple, stopband rejection (dB), group delay.
     - **STFT / Windowing:** COLA identity reconstruction error (`< 1e-6`).
     - **AEC:** Echo Return Loss Enhancement ($\text{ERLE} = 10 \log_{10}(\mathbb{E}[d^2]/\mathbb{E}[e^2])$) + double-talk near-end distortion check.
     - **Noise Suppression:** Segmental SNR improvement ($\Delta\text{SegSNR}$) + log-spectral distance (LSD).
  4. **Gate VAD & Classical ASR with Separate Recall, Precision & False-Trigger Metrics:** Measure VAD **FAR/FRR** and onset/offset latency (ms); measure ASR **WER** (Levenshtein DP on words), **CER**, **Command Exact-Match Accuracy**, **Out-of-Grammar False-Accept Rate (FAR)**, and **Real-Time Factor** ($\text{RTF} = \frac{t_{\text{compute}}}{t_{\text{audio}}}$).
  5. **Enforce Real-Time Allocation Safety & Memory Hygiene in Every Audio Test:** Combine `verify_cpp.sh --std c++23 --safe-buffers --run` (`ASan`/`UBSan`/byte-exact leak check), `--tsan` on audio threads, custom scoped `operator new` allocation-count traps (plus Clang RealtimeSanitizer `-fsanitize=realtime` where available), and `[[clang::nonblocking]]` static proofs.
- **Reference Guides:**
  - `references/synthetic-fixtures-snr-erle-thd-and-cola-measurements.md`
  - `references/vad-asr-benchmarks-oog-testing-and-realtime-sanitizers.md`
- **Verification Harness:** Deterministic SNR mixer, ERLE & Segmental-SNR & LSD calculators, Levenshtein WER/CER + OOG confusion matrix scorer, RTF timer, and scoped allocation-counter / `[[clang::nonblocking]]` verification test passing `verify_cpp.sh --safe-buffers --run`.

---

### Slice 13 — Repository Integration, Cross-References & Catalog Update
- Update [`README.md`](file:///Users/reginaldchapple/Developer/cpp-skills/README.md) with:
  - Updated total skill count (**46 skills across 9 tiers**) and reference guide count.
  - **Tier 9 — Native Audio Engineering, DSP & Classical Non-AI Speech Recognition** catalog table covering all 12 new skills.
  - An app-agnostic **Non-AI Speech & Audio Pipeline — Stage-to-Skill Activation Map** showing how the 12 Tier 9 skills combine with the reused Row 12 skills (`cpp-raii-move-semantics-and-smart-pointers`, `cpp-performance-and-low-level-memory`, `cpp-simd-and-linear-algebra`, `cpp-embedded-and-realtime`, `cpp-concurrency-atomics-and-coroutines`, `cpp-verification-and-static-analysis`, `cpp-code-review`).
- Run a final repository-wide audit confirming:
  - Zero application-specific or OS-locked references in any Tier 9 skill.
  - All 12 `SKILL.md` files stay within ~50–70 lines with valid YAML frontmatter and intact relative reference links.
  - All 12 verification harnesses pass `./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run` (and `--tsan` for `cpp-real-time-audio-streaming`), with scratch harnesses cleaned up afterward so the repo stays spotless.

---

## 5. Reused Row 12 Skills (Memory, Ownership, SIMD & Verification)

Row 12 (*"C++ Memory and Performance: RAII, SIMD, cache efficiency, allocation control"*) is intentionally fulfilled by existing skills in this repository so foundational C++ rules stay single-sourced:

| Concern in Audio/ASR Systems | Existing Skill to Activate |
| :--- | :--- |
| Deterministic resource lifetimes (device handles, FFT plans, acoustic models) | [`cpp-raii-move-semantics-and-smart-pointers`](./skills/cpp-raii-move-semantics-and-smart-pointers/SKILL.md) |
| Arena/pool allocators (`std::pmr`), SoA hot/cold layout, `std::bit_cast` PCM/WAV decoding | [`cpp-performance-and-low-level-memory`](./skills/cpp-performance-and-low-level-memory/SKILL.md) |
| `std::mdspan` channel planes, NEON/AVX2 FMA dot products (FIR, Mel, GMM Mahalanobis) | [`cpp-simd-and-linear-algebra`](./skills/cpp-simd-and-linear-algebra/SKILL.md) |
| Zero-heap deterministic containers (`StaticVector`, `SpscRing`), `consteval` `.rodata` LUTs, `operator new` poisoning | [`cpp-embedded-and-realtime`](./skills/cpp-embedded-and-realtime/SKILL.md) |
| Acquire/release atomics, `alignas(64)` false-sharing prevention, `std::jthread`/`stop_token` | [`cpp-concurrency-atomics-and-coroutines`](./skills/cpp-concurrency-atomics-and-coroutines/SKILL.md) |
| Multi-layer Clang 23 Sema (`-flifetime-safety`, `-Wunsafe-buffer-usage`, `[[clang::nonblocking]]`), `--analyze`, `clang-tidy`, `ASan`/`UBSan`/`TSan`/leaks | [`cpp-verification-and-static-analysis`](./skills/cpp-verification-and-static-analysis/SKILL.md) |

---

## 6. Execution Order & Slice Completion Gate

To keep dependencies strictly bottom-up (each layer can reference verified primitives from earlier slices):

- **Wave 1 — Audio I/O, Real-Time Streaming & Speech DSP Front-End (Slices 1–6):**
  1. `cpp-audio-engineering`
  2. `cpp-real-time-audio-streaming`
  3. `cpp-digital-signal-processing`
  4. `cpp-acoustic-echo-cancellation`
  5. `cpp-acoustic-noise-processing`
  6. `cpp-voice-activity-detection`
- **Wave 2 — Classical Non-AI Speech Recognition, Verification & Catalog (Slices 7–13):**
  7. `cpp-speech-feature-extraction`
  8. `cpp-phonetic-modeling`
  9. `cpp-classical-speech-recognition`
  10. `cpp-grammar-constrained-recognition`
  11. `cpp-speech-decoding`
  12. `cpp-audio-verification`
  13. `README.md` catalog integration & final cross-skill audit

**Mandatory Gate per Slice:** Before marking any slice complete:
1. Extract exact math/constants/traps from its assigned `refs/` source files and PDFs (using `./apps/pdfcraft/pdfcraft-cli` for PDFs).
2. Author `skills/cpp-<slug>/SKILL.md` and both `references/*.md` files.
3. Compile and execute a standalone C++23 verification harness exercising every non-trivial algorithm in the skill via:
   ```sh
   ./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run -- <harness.cpp>
   ```
   (adding `--tsan` for Slice 2's lock-free concurrency tests).
4. Verify zero warnings, zero sanitizer errors, zero leaks, zero app/OS lock-in mentions, and clean relative links.
