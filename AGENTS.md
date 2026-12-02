# Workspace Engineering & Slice Verification Rules (`cpp-skills`)

1. **Mandatory End-of-Slice Memory & Safety Gate**
   - Before declaring any vertical slice or code change touching `.h`, `.hpp`, `.hh`, `.hxx`, `.cpp`, `.cc`, `.cxx`, `.cs`, or `.csproj` complete, run:
     ```sh
     ./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed
     ```
   - A slice is **not complete** until `check_slice_memory.sh` exits `0` across static analysis (`clang++ --analyze`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`), dynamic sanitizers + byte-exact leak verification (`ASan + UBSan + LSan` or macOS `/usr/bin/leaks --atExit`), and `.NET` interop boundary + `dotnet test` (`live_allocations == 0 && live_bytes == 0`) checks.
   - When reviewing or authoring **uncompilable code snippets** or header fragments, execute the Handle-to-Owner Provenance Table in `skills/cpp-code-review/references/memory-safety-audit.md`.

2. **Two-Track `.NET` & `MSVC v180` Interop Discipline (`cpp-dotnet-interop-and-cli`)**
   - **Track 1 (Default — Cross-Platform `.NET 8/10+` `CoreCLR` / `NativeAOT` / `MAUI`):** Keep 100% of C++ in pure ISO C++23 behind an `extern "C"` Hourglass ABI (`__cdecl`, opaque handles, `noexcept` catch-all firewall, atomic `live_allocations`/`live_bytes` probes). Consume from C# via `[LibraryImport]` + `[DisableRuntimeMarshalling]`, wrap native handles in `SafeHandleZeroOrMinusOneIsInvalid`, allocate 64-byte SIMD/`mdspan` shared buffers with `NativeMemory.AlignedAlloc(..., 64)`, and guard `[UnmanagedCallersOnly]` callbacks with `try/catch`.
   - **Track 2 (Windows-Only `MSVC v180` `C++/CLI` `/clr:netcore`):** Isolate `/clr:netcore` in a thin adapter `.dll` (never compile core math/domain C++23 with `/clr`), implement **both** `~ClassName()` (`Dispose`) and `!ClassName()` (`Finalize`), use `__nullptr` for native pointers vs. `nullptr` for managed handles, pin GC arrays exclusively via scoped `cli::pin_ptr<T>`, and root managed callbacks in native classes via `msclr::auto_gcroot<T^>`.

3. **Large Reference PDF Protocol (`refs/*.pdf`)**
   - **Never** invoke `read_file` directly on multi-megabyte PDFs (such as `refs/cpp-cpp-msvc-180.pdf`), as binary PDFs load in full and overflow the context window.
   - Always inspect PDFs incrementally via `./apps/pdfcraft/pdfcraft-cli` (`info`, `text <file.pdf> --page N`, or `run --script` with `bookmark_list` and `text_find`).
