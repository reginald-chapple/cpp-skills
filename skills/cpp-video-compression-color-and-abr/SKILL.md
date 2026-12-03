---
name: cpp-video-compression-color-and-abr
description: >-
  Guides C++20/23 uncompressed video pixel layouts, color science, HDR transfer
  functions, rational timestamp clocks, rate control, and adaptive-bitrate (ABR)
  streaming: 64-byte strided YUV420P/NV12/P010LE (MSB-shifted [15:6]) std::mdspan
  planes, ITU-R BT.601/BT.709/BT.2020 studio (16..235 / 64..940) vs. full-range
  transforms, 4:2:0 chroma siting, SMPTE ST 2084 (PQ) and BT.2100 (HLG) EOTF/OETF,
  PSNR/SSIM/VMAF quality gates, 128-bit overflow-free rational PTS/DTS rescaling,
  33-bit 90 kHz MPEG-TS wrap unwrapping, B-frame DTS <= PTS causality, ITU-R
  BT.1359 lip-sync bounds, VBV/HRD leaky-bucket verification, closed-GOP IDR
  rendition lockstep, RFC 6381 CODECS tags, and HLS/DASH/CMAF packaging. Use when
  implementing pixel/color pipelines, timestamp sync, rate control, or ABR ladders in C++.
---

# C++20/23 Video Color Science, Rational Clocks, Rate Control & ABR Streaming

Deterministic C++23 digital video math synthesized from **ITU-R BT.601 / BT.709 / BT.2020 / BT.2100**, **SMPTE ST 2084 (`PQ`)**, **Iain E. Richardson (*The H.264 Advanced Video Compression Standard, 2nd Ed.*)**, **Thomas Sikora (*MPEG-1 & MPEG-2 Digital Video Coding Standards*)**, **RFC 6381 / RFC 8216 (`HLS` / `CMAF`)**, and **`digital_video_introduction`**, empirically verified with LLVM Clang 23 (`ASan` + `UBSan` + `-flifetime-safety`).

> **Scope Distinction:** Use **`cpp-video-compression-color-and-abr`** for pixel/plane layouts, color/HDR math, `PTS`/`DTS` rational rescaling, VBV/GOP rate control, and HLS/CMAF ABR design. Pair with **`cpp-media-containers-and-bitstream-parsing`** for binary ISOBMFF/EBML/TS/NALU parsing, **`cpp-ffmpeg-libav-and-filtergraphs`** for `libav*` C-API transcoding, and **`cpp-hardware-video-acceleration-and-pipelines`** for GPU VideoToolbox/NVENC sessions.

## Six Mandatory Color, Clock & ABR Engineering Rules

1. **Separate Active `width` from 64-Byte Aligned `stride_bytes` (`linesize`) & Honor `P010LE` MSB Shift:**
   - Never index row `y` at `y * width`! Odd/non-multiple widths (e.g., `854x480` → `896`-byte stride) pad every row to 64-byte SIMD/GPU DMA alignment (`(row_bytes + 63UZ) & ~63UZ`). Model planes via C++23 `std::mdspan<T, std::dextents<size_t, 2>, std::layout_stride>`.
   - **`P010LE` hardware surfaces (`VideoToolbox`, `NVDEC`/`NVENC`, `D3D11`, `VAAPI`) store 10-bit samples in bits `[15:6]` (`code10 << 6`)**, whereas planar `YUV420P10LE` uses bits `[9:0]`—omitting `<< 6` dims 10-bit HDR video by $64\times$!
2. **Tag Every Frame with Explicit `ColorSpace` × `ColorRange` × `ChromaSiting`:**
   - Never hardcode `BT.601` ($K_r=0.299, K_b=0.114$) on HD `BT.709` ($K_r=0.2126, K_b=0.0722$) or UHD `BT.2020` ($K_r=0.2627, K_b=0.0593$) video (shifts skin tones green/magenta).
   - Broadcast/streaming video defaults to **Studio / Limited Range** (`Y: 16..235`, `CbCr: 16..240` at 8-bit; `Y: 64..940`, `CbCr: 64..960` at 10-bit), not PC `0..255` Full Range—mismatches cause washed-out milky blacks (`16` rendered as gray) or crushed shadow detail. Honor `LeftCosited` (`[0.0, 0.5]`) vs. `Center` (`[0.5, 0.5]`) `4:2:0` chroma siting.
3. **Never Apply Linear Scaling or SDR Gamma to HDR `PQ` / `HLG` Signals:**
   - `SMPTE ST 2084 (PQ)` encodes absolute luminance up to $10,000\text{ cd/m}^2$ ($100\text{ cd/m}^2$ SDR diffuse white $\approx 0.5081$ PQ code); convert to linear light via the exact ST 2084 EOTF before scaling, compositing, or tone-mapping, and propagate `MaxCLL`/`MaxFALL` metadata.
4. **Ban Floating-Point Timestamps — Use 128-Bit Integer Rational Rescaling (`PTS` / `DTS`):**
   - Accumulating `float` `1001.0f / 60000.0f` (`59.94 fps`) drifts `> 50 ms` inside two hours, violating **ITU-R BT.1359 lip-sync bounds (`[-45 ms, +15 ms]`)**. Represent all clocks as integer ticks in `Rational{num, den}` and rescale via 128-bit `rescale_q(ts, src_tb, dst_tb)` (`kNoPts = INT64_MIN` pass-through).
   - Unwrap 33-bit 90 kHz `MPEG-TS` timestamps across the $2^{33}$-tick (`26h 30m 43.718s`) rollover using signed half-period modulo arithmetic, and enforce **`DTS` strict monotonicity + `DTS <= PTS` causality** across B-frame reorder pyramids.
5. **Constrain ABR Rate Control with a VBV / HRD Leaky Bucket (`maxrate` + `bufsize`):**
   - Uncapped `CRF` spikes bitrate on complex motion, overflowing network pipes and stalling hardware decoders. Always pair `CRF` or 2-pass `ABR` with `vbv-maxrate` ($\approx 1.25\text{–}1.5\times$ target) and `vbv-bufsize` ($\approx 1\text{–}2\times$ target) so per-AU bit removal never underflows the CPB.
6. **Lock Closed-GOP IDR Keyframes Across Every ABR Rendition (`CMAF` / `HLS` / `DASH`):**
   - Seamless ABR rendition switching requires **identical closed-GOP IDR `PTS` timestamps** across all ladder rungs (`keyint = min_keyint`, `scenecut = 0` or synced forced keyframes), `#EXT-X-INDEPENDENT-SEGMENTS`, `#EXT-X-MAP:URI="init.mp4"`, and exact **RFC 6381 `CODECS`** strings (`avc1.PPCCLL`, `hvc1`, `av01.P.LLT.DD`).

## Build & Verification Commands

```sh
# Run all 9 static, lifetime, safe-buffers, clang-tidy & ASan/UBSan/LSan gates
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- color_planes_hdr_psnr_test.cpp timebase_vbv_cmaf_abr_test.cpp
```

## References
- [64-Byte Strided Pixel Layouts, `BT.601`/`709`/`2020` Studio/Full Matrices, `P010LE`, `PQ`/`HLG` HDR & `PSNR`/`SSIM`](./references/pixel-layouts-color-spaces-and-hdr-math.md) — Memory layouts (`YUV420P`, `NV12`, `P010LE`), C++23 `layout_stride` `mdspan`, color/range/siting kernels, ST 2084/HLG math, and quality gates.
- [128-Bit Rational `PTS`/`DTS` Clocks, 33-Bit TS Rollover, B-Frame Causality, VBV & CMAF ABR Ladders](./references/rational-timebases-gop-rate-control-and-cmaf-abr.md) — Exact rational rescaling, MPEG-TS unwrapping, lip-sync & HRD/VBV verifiers, RFC 6381 `CODECS`, and HLS v7 CMAF playlist generation.
