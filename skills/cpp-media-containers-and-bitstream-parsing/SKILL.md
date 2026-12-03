---
name: cpp-media-containers-and-bitstream-parsing
description: >-
  Guides zero-copy, bounds-safe C++20/23 binary container and video bitstream
  parsing and libFuzzer hardening: constexpr SpanReader (std::span<const std::byte>,
  std::bit_cast, std::byteswap, zero raw pointer arithmetic), iterative bounded
  ISOBMFF / MP4 / fragmented MP4 / CMAF box walkers (ftyp, moov, mvhd, stsd
  86-byte VisualSampleEntry, moof/traf/tfdt/trun), Matroska/WebM EBML VINTs
  (std::countl_zero, streaming unknown-size elements), MPEG-TS 188-byte sync and
  33-bit 90 kHz PES PTS/DTS, Annex B vs. avcC/hvcC NALU framing, zero-allocation
  RBSP 0x000003 emulation-prevention stripping, Exp-Golomb (ue/se), H.264 SPS
  crop math, AV1 OBU LEB128, and LLVMFuzzerTestOneInput + ASan/UBSan verification.
  Use when probing MP4/MKV/TS containers, parsing H.264/HEVC/AV1 headers, or fuzzing media parsers in C++.
---

# C++20/23 Media Containers, Bitstream Parsing & Fuzz Hardening

Bounds-safe, `-Wunsafe-buffer-usage`-clean C++23 binary media probing synthesized from **ISO/IEC 14496-12 (`ISOBMFF` / `CMAF`)**, **RFC 8794 (`EBML` / Matroska / WebM)**, **ISO/IEC 13818-1 (`MPEG-TS`)**, **ITU-T H.264 / Iain E. Richardson (*The H.264 Advanced Video Compression Standard, 2nd Ed.*)**, and **Apple WWDC Session 513**, empirically verified with LLVM Clang 23 (`ASan` + `UBSan` + `libFuzzer`).

> **Scope Distinction:** Use **`cpp-media-containers-and-bitstream-parsing`** for custom container box/packet probing, Annex B ↔ `avcC`/`hvcC` NALU framing, Exp-Golomb/SPS header parsing, and `libFuzzer` hardening. See **`cpp-video-compression-color-and-abr`** for pixel layouts, `BT.601`/`709`/`2020`/HDR math, rational `PTS`/`DTS` clocks, and ABR ladders; **`cpp-ffmpeg-libav-and-filtergraphs`** for full `libavformat`/`libavcodec` demux/transcode pipelines; and **`cpp-hardware-video-acceleration-and-pipelines`** for GPU VideoToolbox/NVENC sessions.

## Six Mandatory Container & Bitstream Parsing Rules

1. **Ban Raw Pointer Arithmetic & `memcpy` Type Punning (`SpanReader` Only):**
   - Wrap untrusted media bytes in `std::span<const std::byte>` and slice exclusively via `.first(n)` and `.subspan(n)` after bounds checks (`n <= buf.size()`).
   - Assemble big-endian integers via `std::array<std::byte, sizeof(UInt)>` + `std::bit_cast<UInt>` + C++23 `std::byteswap`—this is `constexpr`-evaluatable, immune to unaligned `SIGBUS`/UB, and passes Clang `-Wunsafe-buffer-usage-in-libc-call` with zero warnings.
2. **Defend ISOBMFF / MP4 / CMAF Walkers Against Malformed Box DoS:**
   - **Never recurse on nested boxes** (`moov` → `trak` → `mdia` → `minf` → `stbl`); a 1 KB crafted file with 50,000 nested `moov` headers overflows thread stacks. Use a fixed-depth iterative `std::array<SpanReader, 16>` stack and cap total visited boxes.
   - Handle all 3 ISO 14496-12 box lengths: `size >= 8` (standard), `size == 1` (16-byte extended `largesize`, requiring `largesize >= 16`), and `size == 0` (extends to enclosing slice EOF). **Immediately reject `2 <= size < 8`, `largesize < 16`, `total_len > remaining`, and `timescale == 0`** to prevent unsigned underflow infinite loops and division-by-zero crashes.
   - Inside `stsd`, remember **`VisualSampleEntry` (`avc1`/`hvc1`/`av01`) is 86 bytes total** (`8` box header + `24` pre-dimension bytes + `4` `width`/`height` + **`50` post-dimension bytes**)—skipping 42 instead of 50 bytes misaligns child `avcC`/`hvcC`/`av1C`/`colr` boxes!
3. **Separate EBML Element IDs from Data Sizes & Guard MPEG-TS PES Markers:**
   - In Matroska/WebM (`RFC 8794`), compute VINT octet width via `std::countl_zero(first_byte) + 1` (rejecting `first_byte == 0x00`). Preserve the VINT length-descriptor bit for **Element IDs** (`0x1A45DFA3`), strip it for **Data Sizes**, and treat all-1s payload bits (`(1ULL << 7*w) - 1`) as live/streaming **unknown size** rather than a multi-petabyte allocation!
   - In `MPEG-TS` (`188`-byte packets starting with `0x47`), validate `adaptation_field_length` (`<= 182` when `afc == 3`, `== 183` when `afc == 2`) and verify all three `1`-valued marker bits before unpacking 5-byte, 33-bit 90 kHz `PES` `PTS`/`DTS` timestamps.
4. **Never Confuse Annex B Start Codes with Length-Prefixed `avcC` / `hvcC`:**
   - MPEG-TS and raw `.h264`/`.hevc` streams frame NALUs with `00 00 01` / `00 00 00 01` start codes and in-band SPS/PPS; MP4/CMAF and `VideoToolbox` `CMSampleBuffer` store out-of-band SPS/PPS inside `avcC`/`hvcC` and prefix each NALU with a big-endian byte length (`(flags & 0x03) + 1`, rejecting invalid length size `3`).
5. **Strip `0x00 0x00 0x03` Emulation-Prevention Bytes & Bound Exp-Golomb Shifts:**
   - Encoders insert `0x03` after `0x00 0x00` inside NAL payloads (`EBSP`) whenever the next byte is `0x00..0x03`. Strip `0x03` on the fly inside `RbspBitReader` (zero heap allocation!) **before** reading `ue(v)`/`se(v)` or SPS fields, and reject `0x00 0x00 0x03` followed by `> 0x03`.
   - Cap leading zeros in `ue(v)` at `M <= 31` (`1ULL << M`) to prevent shift UB, decode `se(v)` without `INT32_MIN` negation UB, and apply H.264 `CropUnitX`/`CropUnitY` (`1920x1088` macroblocks → `1920x1080` display height!).
6. **Gate Every Binary Parser with `libFuzzer` + `ASan` + `UBSan`:**
   - Pair every container/bitstream probe with a 15-line `LLVMFuzzerTestOneInput` target seeded with valid `.mp4`/`.ts`/`.mkv` headers and run `>= 100,000` mutations under `-fsanitize=fuzzer,address,undefined` with zero leaks or crashes.

## Build & Verification Commands

```sh
# 1. Multi-layer static analyzer, -Wunsafe-buffer-usage, clang-tidy & ASan/UBSan gate
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- container_probe_test.cpp bitstream_nal_sps_fuzz.cpp

# 2. 100,000-iteration libFuzzer + ASan + UBSan fuzzing gate
/opt/homebrew/opt/llvm/bin/clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Werror -Wunsafe-buffer-usage \
  -DFUZZING_BUILD_MODE -fsanitize=fuzzer,address,undefined bitstream_nal_sps_fuzz.cpp -o nal_sps_fuzzer
./nal_sps_fuzzer -runs=100000 -max_len=1024 corpus/
```

## References
- [ISOBMFF / MP4 / CMAF Boxes, Matroska/WebM EBML VINTs & MPEG-TS Packet Probing](./references/isobmff-mp4-cmaf-ebml-and-ts-containers.md) — Container hazard matrix, `constexpr` `SpanReader`, iterative MP4/CMAF box walker (including 86-byte `VisualSampleEntry`), EBML `VINT` decoder, and MPEG-TS `PAT`/`PES` 33-bit `PTS` probe.
- [Annex B ↔ `avcC` NALU Framing, RBSP Emulation Prevention, Exp-Golomb, SPS & `libFuzzer`](./references/nal-bitstreams-exp-golomb-sps-and-libfuzzer.md) — Bitstream framing rules, zero-allocation `RbspBitReader`, `ue(v)`/`se(v)`, H.264 SPS cropped-dimension parser, AV1 OBU `LEB128`, and `LLVMFuzzerTestOneInput` harness.
