---
name: cpp-hardware-video-acceleration-and-pipelines
description: >-
  Guides C++20/23 GPU hardware video encoding/decoding, zero-copy media
  pipelines, and .NET Hourglass shared-library ABIs: Apple VideoToolbox
  (VTCompressionSession, VTDecompressionSession, VT*SessionInvalidate before
  CFRelease, CVPixelBufferPool IOSurface zero-copy, VTMultiPassStorage), NVIDIA
  Video Codec SDK 13.1 (nvEncodeAPI.h / cuviddec.h RAII resource/bitstream locks,
  UB-free struct-versioning, DPB surface-pool sizing), FFmpeg AVHWFramesContext
  zero-copy rules, TSan-clean BoundedMediaQueue backpressure with stop_token
  abort, SBO value-based Type-Erased pipeline stages, and versioned extern "C"
  Hourglass ABIs with .NET 8/10 [LibraryImport] SafeHandle stress verification.
  Use when building GPU video codecs, transcode pipelines, or C++/.NET media engines.
---

# C++20/23 Hardware Video Acceleration, Bounded Media Pipelines & Hourglass ABIs

Production C++23 GPU codec and shared-library media-engine architecture synthesized from **Apple WWDC Session 513 (`VideoToolbox`)**, **NVIDIA Video Codec SDK `13.1` (`NVENC` / `NVDEC`)**, **Martin Reddy (*API Design for C++*)**, **Klaus Iglberger (*C++ Software Design*)**, **Anthony Williams (*C++ Concurrency in Action, 2nd Ed.*)**, **`Hourglass` / `hourglass-c-api`**, and **Microsoft `.NET 8/10` Native Interop**, empirically verified on Apple Silicon (`VideoToolbox` + `ASan`/`UBSan`/`TSan` + `.NET 10`).

> **Scope Distinction:** Use **`cpp-hardware-video-acceleration-and-pipelines`** for direct GPU video SDKs (`VideoToolbox`, `NVENC`/`NVDEC`, `D3D11VA`, `VAAPI`), FFmpeg `hw_frames_ctx` zero-copy rules, bounded multi-threaded media queues, extensible pipeline stage architecture, and `.NET` media-engine Hourglass ABIs. Pair with **`cpp-ffmpeg-libav-and-filtergraphs`** for `libav*` demux/filter/mux details, **`cpp-video-compression-color-and-abr`** for `NV12`/`P010LE` color/HDR/ABR math, **`cpp-media-containers-and-bitstream-parsing`** for container/NALU probing, and **`cpp-dotnet-interop-and-cli`** for general `.NET` / `C++/CLI` rules.

## Six Mandatory GPU Codec, Pipeline & Hourglass ABI Rules

1. **Keep Frames Resident on Zero-Copy GPU Surfaces (`NV12` / `P010LE`):**
   - Never over-specify `BGRA` or OpenGL keys in `VTDecompressionSession` `pixelBufferAttributes` unless rendering to GL, and never insert CPU-only `libavfilter` nodes between hardware decode and encode without `hwupload`/`scale_vt`/`scale_cuda` (triggers silent PCIe `av_hwframe_transfer_data` readback!). Allocate source buffers from `VTCompressionSessionGetPixelBufferPool`.
2. **Call `VT*SessionInvalidate` *Before* `CFRelease` & Guard `CVPixelBuffer` Locks:**
   - `VTCompressionSessionRef` and `VTDecompressionSessionRef` retain internal callback state; custom `unique_ptr` deleters **must** call `VTCompressionSessionInvalidate` / `VTDecompressionSessionInvalidate` before `CFRelease`.
   - `CFRetain` callback `CMSampleBufferRef`s if queued past callback return, guard CPU plane writes with RAII `ScopedPixelBufferLock`, and query `VTDecompressionSessionCanAcceptFormatDescription` before recreating decoders on mid-stream SPS/PPS changes.
3. **Eliminate `(1 << 31)` Macro UB in `nvEncodeAPI.h` & Size `NVDEC` Pools for Full DPB:**
   - Official `nvEncodeAPI.h` (`13.1`) defines `NV_ENC_LOCK_BITSTREAM_VER` with `(1 << 31)` (C++ signed-shift UB / `-Wsign-conversion` / `-Wold-style-cast`). Compute struct versions via a `constexpr uint32_t nvenc_struct_version(ver, msb)` helper, wrap `nvEncLockBitstream` / `nvEncMapInputResource` in RAII unlockers, and set `CUVIDDECODECREATEINFO::ulNumDecodeSurfaces >= max_ref_frames + async_depth + 2` (`22` for 16-ref H.264).
4. **Enforce Bounded Backpressure (`BoundedMediaQueue<T>`) & Bidirectional Cancel Wakeups:**
   - Fast demuxers reading into unbounded queues OOM on multi-GB `.mov` files waiting on slower encoders. Block `push()` when `size() == capacity` and wake **both** `not_full_` and `not_empty_` via `std::condition_variable_any` (`std::stop_token` + `close()`).
5. **Model Extensible Pipeline Stages with SBO Value-Based Type Erasure (`AnyMediaStage`):**
   - Use Klaus Iglberger's non-intrusive, inline-SBO `AnyMediaStage` (`alignas(std::max_align_t) std::array<std::byte, 48>`) instead of deep `virtual` inheritance hierarchies so stages (ABR scale, `EBU R128` loudness, trick-play sprites, DRM) compose with value semantics and zero per-frame heap allocations.
6. **Narrow Shared Libraries to a Versioned Hourglass `extern "C"` ABI for `.NET` `SafeHandle`s:**
   - Export only `-fvisibility=hidden` + explicit `EIGHT_API` C99 functions: stamp option structs with `uint32_t struct_size = sizeof(Opts)` (Reddy binary ABI guard), expose variable-length stream metadata via visitor callbacks (`void* user_ctx`), wrap callbacks in `[UnmanagedCallersOnly]` `try/catch` + C++ `noexcept` `try/catch (...)`, and verify `live_allocations == 0 && live_bytes == 0` under concurrent `.NET` `SafeHandle` + `GC.Collect()` stress tests.

## Build & Verification Commands

```sh
# 1. macOS VideoToolbox hardware H.264 round-trip + NVIDIA NVENC 13.1 RAII verification
/opt/homebrew/opt/llvm/bin/clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Wconversion -Werror \
  -Wunsafe-buffer-usage -Irefs/Video_Codec_Interface_13.1.24/Interface -fsanitize=address,undefined \
  -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreFoundation \
  hw_videotoolbox_nvenc_test.cpp -o vt_roundtrip && ./vt_roundtrip

# 2. TSan + ASan/UBSan + .NET 10 1,000-iteration SafeHandle concurrent cancel stress gate
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run --tsan \
  -- eight_media.h eight_media.cpp pipeline_tsan_test.cpp
./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh hourglass_slice_dir/
```

## References
- [Apple `VideoToolbox`, NVIDIA `NVENC`/`NVDEC 13.1` & Zero-Copy GPU Video Surfaces](./references/videotoolbox-nvenc-nvdec-and-zero-copy-gpu.md) — Cross-platform GPU video SDK matrix, `FFmpeg` `AVHWFramesContext` zero-copy rules, live-verified `VideoToolbox` H.264 hardware encode/decode round-trip, and `NVENC 13.1` RAII wrappers.
- [TSan-Clean `BoundedMediaQueue`, SBO Type-Erased Stages & `.NET 10` Hourglass Stress Harness](./references/bounded-media-pipelines-type-erasure-and-hourglass-abi.md) — Backpressure/cancellation design, Iglberger SBO `AnyMediaStage`, Reddy/`Hourglass` versioned `eight_media.h`, and 1,000-loop `.NET 10` `[LibraryImport]` + `SafeHandle` zero-leak stress test.
