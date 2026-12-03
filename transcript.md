Learning to engineer a production-grade C++ media engine "properly"—so that it stays leak-free, ABI-stable across `.dylib`/`.dll` updates, thread-safe during cancellation, and modular enough to grow without rewrites—comes down to mastering **five core pillars** rather than memorizing FFmpeg API calls.

### 1. C++ Library & ABI Architecture (The Hourglass Boundary)

Most C++ tutorials teach application code, not shared-library engineering. When shipping a native `.dylib`/`.dll` consumed by .NET, your primary enemies are ABI breakage, symbol collisions, exception propagation across language boundaries, and tight coupling.

* ***API Design for C++, 2nd Edition* by Martin Reddy (Morgan Kaufmann, updated for C++20/23):** The single best textbook on building long-lived C++ shared libraries. Focus on the chapters covering **Flat C APIs**, **Pimpl / Bridge idioms**, **Symbol Visibility** (`-fvisibility=hidden` / `__declspec(dllexport)`), and **Backward-Compatible Versioning**.


* ***C++ Software Design* by Klaus Iglberger (O'Reilly):** Essential for designing the *inside* of `Eight.MediaEngine` so you can add future stages (subtitles, audio normalization, trick-play sprite sheets, DRM) without turning your pipeline into spaghetti. Pay close attention to **Strategy**, **Bridge**, and **Type Erasure** (modern C++20 value-based polymorphism without deep inheritance trees).


* **`JarnoRalli/hourglass-c-api` & `reliasolve/Hourglass` (GitHub):** Concrete reference repositories showing how to narrow rich C++ classes down to an opaque-pointer `extern "C"` ABI with `try/catch` walls, uniform status enums, error string retrieval, and callback user-data `void*` pointers.

### 2. Video Compression & Streaming Fundamentals (Codec & ABR Theory)

Calling `libavcodec` without understanding GOP structures, presentation vs. decode timestamps (`PTS`/`DTS`), or bitrate ladders leads to subtle bugs like audio drift or HLS segments that stall on Apple TV.

* ***Video Encoding by the Numbers* by Jan Ozer:** The practical bible for VOD and adaptive-bitrate (ABR) streaming engineers. It teaches *why* you pick specific resolutions, bitrates, I/P/B frame intervals, keyframe alignment across renditions, and CMAF/HLS segment durations.
* ***The H.264 Advanced Video Compression Standard (2nd Ed.)* by Iain E. Richardson:** Read the introductory architecture and NAL-unit / slice / frame-type chapters. Once you grasp how H.264 organizes macroblocks, reference frames, and timebases, HEVC and AV1 follow naturally.
* **`awesome.video` (`awesome.video` web directory) & `leandromoreira/digital_video_introduction` (GitHub):** Structured, visual primers on chroma subsampling (`4:2:0`), color spaces (`BT.709` vs `BT.2020`), containers vs. codecs, and HLS/CMAF manifest mechanics.

### 3. Systems-Level Concurrency, Memory & Cancellation in C++20/23

Video transcoding is a bounded producer-consumer problem: a demux thread reads compressed packets, a decode stage produces frames, filter/scale stages transform them, and multiple hardware encoders emit segments—all while respecting a cancellation flag from the UI.

* ***C++ Concurrency in Action (2nd Ed.)* by Anthony Williams (plus C++20 `<atomic>` / `std::jthread` docs):** Study lock-free atomic flags (`std::atomic<bool>` with `memory_order_relaxed`/`acquire` for your `cancel_flag`), bounded thread-safe queues (critical so a fast demuxer doesn't read a 5 GB `.mov` file into RAM waiting on a slower encoder), and clean pipeline teardown on user abort.


* **C++ Core Guidelines (`isocpp.github.io/CppCoreGuidelines`):** Specifically sections **R (Resource Management)**, **I (Interfaces)**, and **CP (Concurrency)**. Treat rule **R.1 (RAII)** as law for wrapping every C `AVPacket*`, `AVFrame*`, `AVFormatContext*`, and OS file handle.

### 4. Modern Cross-Platform Build, Sanitizers & Testing

Native bugs (1-byte buffer overruns in MP4 box parsing or leaked `AVFrame` refcounts) silently corrupt host processes unless your build system enforces strict verification from day one.

* ***Professional CMake: A Practical Guide* (22nd Edition, Craig Scott):** Written by a CMake co-maintainer. Read the sections on **`CMakePresets.json`**, **Target-based visibility (`PRIVATE` vs `PUBLIC`)**, **RPATH / `@rpath` handling on macOS app bundles**, **Symbol Exporting (`GenerateExportHeader`)**, and **CTest integration**.


* **LLVM Sanitizers & Fuzzing Documentation (`clang.llvm.org/docs`):**
* **AddressSanitizer (`-fsanitize=address`) & UndefinedBehaviorSanitizer (`-fsanitize=undefined`):** Keep a dedicated `macos-arm64-asan` preset in `CMakePresets.json` and run every CTest suite under it to catch out-of-bounds reads and leak regressions immediately.


* **`libFuzzer` (`-fsanitize=fuzzer`):** Since Thin Slice #1 writes a custom C++20 MP4/MKV binary header parser, a 15-line `LLVMFuzzerTestOneInput` harness feeding mutated byte spans into `eight_media_probe` will harden your parser against malformed or truncated user files in minutes.





### 5. .NET Native Interop Discipline

Even a rock-solid C++ library will crash if the C# marshaling layer allows the Garbage Collector to finalize a handle mid-call or passes non-blittable types across the boundary.

* **Microsoft Learn — *Native Interoperability Best Practices* (`[learn.microsoft.com/en-us/dotnet/standard/native-interop/best-practices](https://learn.microsoft.com/en-us/dotnet/standard/native-interop/best-practices)`):** Official, regularly updated guidance covering `[LibraryImport]` compile-time source generation, custom `SafeHandle` subclasses (preventing GC handle-recycling races), blittable struct layout rules (`[StructLayout(LayoutKind.Sequential)]`), and zero-allocation function pointers with `[UnmanagedCallersOnly]`.



---

### Suggested Practice Progression (Before Writing Full Production Code)

| Kata / Lab | What You Build in Isolation | What "Done Properly" Means |
| --- | --- | --- |
| **1. Fuzz-Tested Binary Reader** | Standalone C++23 static lib parsing MP4 `ftyp`/`moov`/`mvhd`/`tkhd` using `std::span<const std::byte>` and `std::byteswap`. | Zero raw pointer arithmetic; survives 100,000 `libFuzzer` runs on corrupted files under ASan + UBSan with 0 leaks or crashes. |
| **2. RAII `libav*` Transcode Sandbox** | CLI tool that demuxes an MP4, hardware-decodes, splits via `libavfilter` into 720p + 480p, and writes CMAF `.m4s` HLS. | Every FFmpeg struct owned by a `unique_ptr` custom deleter; bounded packet/frame queues; mid-stream `cancel_flag` exits cleanly with 0 bytes leaked under `leaks` (macOS) / ASan. |
| **3. Hourglass + P/Invoke Stress Harness** | Expose Lab #1 & #2 behind `eight_media.h` and call 1,000 concurrent/sequential probe + cancel loops from xUnit via `SafeHandle`. | Zero C++ exceptions cross ABI; C# steps cleanly into generated `[LibraryImport]` stubs; `SafeHandle` survives forced `GC.Collect()` mid-operation. |
