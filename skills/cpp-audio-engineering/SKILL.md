---
name: cpp-audio-engineering
description: >-
  Guides portable, OS-agnostic C++20/23 audio engineering, PCM sample formats,
  WAV framing, channel layouts, device stream abstractions, and resampling
  boundaries: normalized float32 ([-1.0, +1.0]) DSP pipelines, asymmetric
  int16/int24/int32/uint8 scaling & NaN-safe clamping, 2-LSB high-pass TPDF
  dithering, planar vs. interleaved std::mdspan views, canonical
  AudioStreamFormat and monotonic int64_t sample-index clocks, bounds-safe
  little-endian RIFF/WAV parsing (JUNK/odd-byte pad, fact chunk,
  WAVE_FORMAT_EXTENSIBLE), RAII PortAudio/WebRTC-style device lifecycle with
  XRUN flags and headless mock parity, and downmix-before-resample ordering.
  Use when ingesting, converting, framing, or streaming PCM audio in C++.
---

# C++20/23 Audio Engineering: PCM Formats, WAV Framing & Portable Device Boundaries

Clean-room, OS-agnostic ISO C++23 audio engineering synthesized from **PortAudio (MIT)**, **WebRTC `common_audio` & `audio_device` (BSD-3-Clause)**, **libsamplerate (BSD-2-Clause)**, and the **Microsoft RIFF/WAVE & `WAVE_FORMAT_EXTENSIBLE` specification**, empirically verified with LLVM Clang 23 (`ASan` + `UBSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-audio-engineering`** for PCM sample representation, TPDF dithering, planar ↔ interleaved `std::mdspan` channel views, canonical stream descriptors & sample-index clocks, bounds-safe RIFF/WAV framing, and portable RAII audio device/resampling boundaries. Delegate lock-free SPSC queues and real-time audio callbacks (`[[clang::nonblocking]]`) to **`cpp-real-time-audio-streaming`**, FFT/STFT/biquad/polyphase sinc filter kernels to **`cpp-digital-signal-processing`**, and synthetic SNR/THD metrology to **`cpp-audio-verification`**. Pair with **`cpp-raii-move-semantics-and-smart-pointers`**, **`cpp-performance-and-low-level-memory`**, and **`cpp-simd-and-linear-algebra`** for ownership, arena control, and vectorization.

## Five Mandatory Audio Engineering Rules

1. **Normalize Internal DSP to `float32` (`[-1.0, +1.0]`) & Eliminate Asymmetric PCM Quantization Traps:**
   - Convert signed integer PCM using exact power-of-two denominators: `int16_t` by `1.0f / 32768.0f`, packed 24-bit LE (`S24_LE`) by `1.0f / 8388608.0f` (lossless bit-exact round-trip in IEEE-754 binary32), and `int32_t` via `double` by `1.0 / 2147483648.0` (avoiding `float(INT32_MAX) == 2^31` overflow). Never divide `int16_t` by `32767.0f` (breaks uniform LSB step size and overflows `-32768`).
   - On quantization back to integer PCM, sanitize `!std::isfinite(x)` to `0.0f`, clamp to `[-32768.0f, 32767.0f]` (route `UInt8` through signed `int` before adding `128` to avoid negative-float-to-unsigned UB), and apply **2-LSB high-pass TPDF dithering** when reducing bit depth to 16-bit or 8-bit PCM.
2. **Model Planar vs. Interleaved Audio via C++23 `std::mdspan` (Zero Raw Pointer Arithmetic):**
   - Isolate interleaved hardware/file buffers (`[frame, channel]`, `layout_right`) at the I/O edge and deinterleave into channel-major planar buffers (`[channel, frame]`, `layout_right` or 64-byte strided `layout_stride`) before SIMD DSP kernels; ban raw `T**` channel pointer arrays and unchecked stride math.
3. **Carry a Canonical `AudioStreamFormat` & Monotonic `int64_t` Sample-Index Clocks:**
   - Pair every audio block with explicit `sample_rate_hz`, `channels`, `sample_format`, `channel_layout`, and `frames_per_block`. Track stream position as an exact `int64_t sample_index` counter (never accumulated `float` seconds, which drifts by tens of milliseconds over long sessions) and convert to nanoseconds via 128-bit integer scaling.
4. **Parse & Write RIFF/WAV Strictly via Bounds-Safe Little-Endian Byte Readers:**
   - Never cast raw byte buffers to `#pragma pack` structs or assume host endianness. Walk chunks iteratively with a bounded chunk limit, skip unknown metadata chunks (`JUNK`, `LIST`, `bext`, `cue `), advance past every odd-length chunk by `chunk_size + (chunk_size & 1U)` per RIFF 2-byte word alignment, handle `PCM (0x0001)`, `IEEE_FLOAT (0x0003)` (emitting the mandatory `fact` chunk), and `WAVE_FORMAT_EXTENSIBLE (0xFFFE)` (`SubFormat` GUID + `dwChannelMask`), and reject `data` sizes exceeding remaining bytes or inconsistent `block_align` / `byte_rate`.
5. **Isolate Audio Devices & Resamplers Behind a Portable RAII Boundary with Headless Parity:**
   - Wrap device lifecycle in a non-copyable RAII state machine (`Closed -> Opened -> Started -> Stopped -> Closed`, modeled on PortAudio / WebRTC `AudioDeviceModule`) with explicit `StreamStatusFlags` (`InputOverflow`, `OutputUnderflow`, `PrimingOutput`), graceful device-loss recovery, and a deterministic headless mock/file backend so DSP/ASR suites run mic-free in CI.
   - When changing both channel count and sample rate, always **downmix before resampling** and **resample before upmixing** (`AudioConverter` invariant), reject overlapping `src`/`dst` spans, validate ratios in `[1/256, 256]`, and require explicit `reset()` after `end_of_input` flushing.

## Build & Verification Commands

```sh
# Multi-layer Sema, -flifetime-safety, -Wunsafe-buffer-usage, clang-tidy & ASan/UBSan/leak gate
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- pcm_wav_mdspan_test.cpp audio_device_stream_test.cpp
```

## References
- [PCM Sample Formats, TPDF Dithering, `std::mdspan` Layouts & Bounds-Safe RIFF/WAV Framing](./references/pcm-formats-wav-and-sample-conversion.md) — Sample format precision matrix, asymmetric scaling & high-pass TPDF dither math, planar ↔ interleaved `std::mdspan` views, RIFF/WAV hazard matrix (`WAVE_FORMAT_EXTENSIBLE`, odd-byte padding, `fact`), and verified C++23 code.
- [Portable Audio Device Streams, Callback Lifecycle, Headless Parity & Resampling Boundaries](./references/portable-audio-devices-callbacks-and-resampling.md) — Permissive vs. GPL audio library matrix, PortAudio/WebRTC RAII stream state machine, XRUN & device-loss recovery, pull/push headless mock parity, and downmix/SRC boundary contracts.
