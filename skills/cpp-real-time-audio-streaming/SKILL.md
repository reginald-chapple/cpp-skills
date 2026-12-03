---
name: cpp-real-time-audio-streaming
description: >-
  Guides hard real-time C++20/23 audio streaming, wait-free SPSC ring buffers,
  callback-to-DSP frame bridging, adaptive jitter buffers, latency budgeting,
  and multi-stream session isolation: [[clang::nonblocking]] and
  [[clang::nonallocating]] audio callback proofs, cache-line-isolated
  alignas(64) power-of-two acquire/release SPSC rings, zero-heap
  FineAudioBuffer-style variable-to-fixed 10 ms frame bridging, sample-based
  end-to-end latency budgets, rate-normalized CPU-load & XRUN telemetry,
  wrap-safe sequence-ordered jitter buffers with smooth PLC fade-out, and
  std::jthread / std::stop_token teardown. Use when building real-time audio
  threads, SPSC queues, frame adapters, or networked PCM jitter buffers in C++.
---

# C++20/23 Real-Time Audio Streaming: Lock-Free Rings, Frame Bridging & Jitter Control

Clean-room, OS-agnostic ISO C++23 real-time audio streaming synthesized from **PortAudio (`pa_ringbuffer`, `pa_cpuload`, MIT)**, **WebRTC (`FineAudioBuffer`, `common_audio/ring_buffer`, BSD-3-Clause)**, and **SpeexDSP (`jitter.c`, `buffer.c`, BSD-3-Clause)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `ASan` + `UBSan` + `TSan` + `-flifetime-safety` + `-Wunsafe-buffer-usage`).

> **Scope Distinction:** Use **`cpp-real-time-audio-streaming`** for real-time audio thread contracts, wait-free SPSC rings, arbitrary callback-to-DSP frame-size bridging, adaptive packet jitter buffers, latency budgets, and session thread topology. Pair with **`cpp-audio-engineering`** for PCM formats, WAV framing, and device lifecycles; **`cpp-digital-signal-processing`** for FFT/STFT/filter math; and **`cpp-concurrency-atomics-and-coroutines`**, **`cpp-embedded-and-realtime`**, and **`cpp-verification-and-static-analysis`** for memory ordering, zero-heap containers, and static/TSan/RTSan verification.

## Five Mandatory Real-Time Audio Streaming Rules

1. **Prove Every Audio Callback `[[clang::nonblocking]]` & `noexcept`:**
   - Inside real-time audio callbacks, ban `new`/`delete`, `std::vector` growth, `std::mutex`/locks, syscalls/logging/file/network I/O, C++ exceptions, and unbounded loops. Annotate callbacks and every helper they call with `[[clang::nonblocking]]` (behind a `__has_cpp_attribute` portability guard) so LLVM Clang `-Wfunction-effects` rejects accidental allocations or locks at compile time.
2. **Isolate Wait-Free Power-of-Two SPSC Ring Indices on Separate 64-Byte Cache Lines:**
   - Never use raw non-atomic counters with ad-hoc memory barriers (UB under C++11/23 & TSan) or pack `write_index_` and `read_index_` on the same cache line (false sharing stalls audio cores). Use `alignas(64) std::atomic<std::size_t>` with `std::has_single_bit(Capacity)`, `relaxed` loads for the owning thread's own index, `acquire` loads for the peer's index, `release` stores after copying, and wait-free partial transfers returning exact element counts.
3. **Bridge Arbitrary Hardware Callback Sizes to Exact DSP Frames Without Heap Growth:**
   - Hardware callbacks deliver variable frame quanta (`64`, `128`, `256`, `441`, `480`, `512`), whereas speech pipelines require exact `10 ms` (`160` samples @ `16 kHz`) or `20 ms` frames. Use a pre-allocated circular staging buffer (`FixedFrameBridge`, zero `memmove`, zero dynamic reallocation—fixing WebRTC `FineAudioBuffer`'s grow-on-append trap) that drains fixed frames cleanly.
4. **Track End-to-End Latency Budgets in Exact Samples & Surface Atomic XRUN/CPU Telemetry:**
   - Budget total latency explicitly as `device_period + ring_target + frame_bridge + dsp_hop + algo_lookahead` in samples. Zero-fill any playback underrun tail immediately (preventing stale DAC buzz), record dropped capture/playback samples in cache-line-isolated relaxed atomics, and compute rate-normalized smoothed CPU load (`elapsed / block_budget`, PortAudio `pa_cpuload` pattern).
5. **Bound Network/IPC Jitter Buffers with Wrap-Safe Sequence Math, Smooth PLC & Clean `stop_token` Teardown:**
   - Order bursty PCM packets inside a fixed-capacity slot pool using wrap-safe RFC 1982 32-bit serial arithmetic (`static_cast<int32_t>(a - b)`), dropping late and duplicate packets while holding a configurable prefetch margin. Conceal missing packets with smooth exponential attenuation PLC (avoiding hard clicks to zero), isolate per-session state with zero mutable globals, and tear down DSP worker threads deterministically via `std::jthread` + `std::stop_token`.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema (-Wfunction-effects [[clang::nonblocking]], -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy, ASan+UBSan+leak check AND ThreadSanitizer (--tsan)
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run --tsan \
  -- rt_spsc_nonblocking_test.cpp frame_bridge_jitter_latency_test.cpp
```

## References
- [Lock-Free SPSC Ring Buffers, Wait-Free Audio Callbacks & `[[clang::nonblocking]]` Proofs](./references/lock-free-ring-buffers-wait-free-callbacks-and-nonblocking.md) — Real-time thread hazard matrix, wait-free vs. single-threaded rings, `alignas(64)` acquire/release SPSC proof, rate-normalized CPU-load meter, and TSan-verified C++23 code.
- [Callback-to-DSP Frame Bridging, Adaptive Jitter Buffers, Latency Budgets & Thread Topology](./references/frame-bridging-jitter-buffers-latency-and-thread-topology.md) — Thread topology diagram, zero-heap `FixedFrameBridge`, exact sample latency budgeting, wrap-safe SpeexDSP-style jitter buffer with smooth PLC fade-out, and multi-stream session isolation.
