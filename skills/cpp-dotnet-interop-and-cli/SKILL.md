---
name: cpp-dotnet-interop-and-cli
description: >-
  Guides memory-safe C++20/23 and .NET (CoreCLR / NativeAOT / MAUI .NET 8/10+
  and Windows MSVC C++/CLI /clr) interoperability, ABI boundaries, and hybrid
  leak/safety verification: Track 1 cross-platform extern "C" Hourglass ABIs
  with source-generated [LibraryImport], SafeHandle lifetime ref-counting, GC
  pinning, NativeMemory.AlignedAlloc(64) for SIMD/SoA/mdspan kernels,
  [UnmanagedCallersOnly] callbacks, and atomic native-allocation telemetry;
  Track 2 Windows MSVC v180 C++/CLI (/clr:netcore) ref class Dispose/Finalizer
  patterns, pin_ptr, gcroot, __nullptr, SEH, and CRT/ASan/dotnet-counters
  diagnostics. Use whenever C++ interfaces with C#, .NET, P/Invoke, or /clr.
---

# C++20/23 & `.NET` Interop (`[LibraryImport]`, `SafeHandle`, SIMD ABI & `C++/CLI`)

Two-track managed/native C++ engineering synthesized from **`.NET 8/10` Native Interop**, **Microsoft Visual C++ Language Reference (`MSVC v180`)**, and **Hybrid `ASan`/`LSan` + `CoreCLR` Diagnostics**, empirically verified with `.NET 10` + LLVM Clang 23.

> **Scope Distinction:** Use **`cpp-dotnet-interop-and-cli`** whenever C++ crosses into `.NET` (`CoreCLR`, `NativeAOT`, `MAUI`, or Windows `/clr` `C++/CLI`). Pair with **`cpp-compilers-portability-and-msvc`** for pure native DLL visibility/CRT flags, **`cpp-simd-and-linear-algebra`** for `alignas(64)`/`mdspan` kernels, and **`cpp-verification-and-static-analysis`** for end-of-slice leak & lifetime gates.

## Two-Track Architecture Decision

1. **Track 1 — Cross-Platform `.NET 8/10+` (`[LibraryImport]` + `extern "C"` Hourglass ABI) *(Default)***
   - Keep **100% of C++ in pure ISO C++23** compiled into a native `.dylib`/`.so`/`.dll` behind a narrow `extern "C"` C99 boundary (`__cdecl`, opaque struct pointers, explicit `uint8_t`/`size_t` spans, status codes).
   - Consume from C# with `.NET 7+` source-generated **`[LibraryImport]`** + `[assembly: DisableRuntimeMarshalling]`—preserves full Clang Static Analyzer, `clang-tidy`, `-flifetime-safety`, `ASan`/`UBSan`/`LSan`, and `NativeAOT` support across macOS, Linux, and Windows.
2. **Track 2 — Windows-Only MSVC `C++/CLI` (`/clr:netcore` Mixed-Mode IJW)**
   - Use **only** when wrapping large legacy C++ class hierarchies on Windows. Isolate `/clr` inside a thin bridge `.dll`—Clang tools and `/fsanitize=address` cannot instrument `/clr` MSIL functions, C++20 `<coroutine>`/`<atomic>`/`module` headers are rejected in `/clr` TUs, and `/clr:pure` / `/clr:safe` are removed (`MSVC v180`).

## Six Mandatory Managed ↔ Native Memory-Safety Rules

1. **Wrap Every Native Handle in `SafeHandle` (Never Raw `IntPtr` + `~Wrapper()`):** The `.NET` JIT can collect a wrapper *while* its last P/Invoke call is still executing on another thread (`GC.KeepAlive` race). Derive from `SafeHandleZeroOrMinusOneIsInvalid` so the runtime reference-counts active native calls automatically.
2. **Treat `fixed` / `Span<T>` Pointers as Synchronous Borrows Only:** Never store a pointer into a C# `T[]` or `string` inside a C++ struct, async coroutine, or thread—GC compaction moves the array as soon as the call returns (`UAF` / heap corruption). Copy into C++ storage or hold a `MemoryHandle` (`Memory<T>.Pin()`) outliving the native user.
3. **Never Pass GC Arrays to `alignas(64)` / `std::assume_aligned<64>` Kernels:** `.NET` GC arrays are only 8-byte (or 16-byte POH) aligned. Allocate shared SoA/`mdspan` buffers via `NativeMemory.AlignedAlloc(byteCount, 64)` (freed with `NativeMemory.AlignedFree`) or inside C++.
4. **Enforce Single-Heap Deallocation & Explicit `bool` Width:** Every pointer allocated in C++ must be released by a paired `extern "C"` C++ destroy function—never `Marshal.FreeHGlobal`/`FreeCoTaskMem`. Use `uint8_t` (or `[MarshalAs(UnmanagedType.U1)] bool`), never default 4-byte Win32 `BOOL`.
5. **Root Callbacks & Erect Bidirectional Exception Firewalls:** Prefer stateless `delegate* unmanaged[Cdecl]<...>` + `[UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]` wrapped in `try/catch` (unhandled exceptions across `[UnmanagedCallersOnly]` fail-fast the process!), paired with `extern "C" ... noexcept` `try/catch (...)` on the C++ side. If passing a delegate instance, keep a `GCHandle` / field root alive.
6. **Windows `C++/CLI` (`/clr`) Lifetime Rules:** Always use `__nullptr` for native null pointers and `nullptr` for managed handles (`MSVC v180`), hold managed refs inside native classes exclusively via `msclr::auto_gcroot<T^>`, scope `cli::pin_ptr<T>` tightly before calling native functions, and implement **both** `~Wrap()` (`IDisposable::Dispose`) and `!Wrap()` (Finalizer) freeing the native pointer via a shared idempotent helper.

## Two-Stage Hybrid Leak & Safety Verification

Running raw `ASan`/`LSan` or `/usr/bin/leaks` directly on `dotnet test` aborts or floods output with intentional CoreCLR JIT/GC allocations. Always verify `.NET + C++` slices in two stages:

```sh
# Stage 1: Verify the pure C++ library + native unit test under ASan + UBSan + LSan (or leaks)
./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh native/

# Stage 2: Run .NET interop tests asserting C++ atomic live_allocations == 0 && live_bytes == 0
dotnet test dotnet/ --nologo
# Optional live unmanaged vs. GC heap telemetry / leak triage:
# dotnet-counters collect --process-id <PID> --counters System.Runtime
# dotnet-gcdump collect -p <PID>
```

## References
- [Cross-Platform `.NET 8/10` `[LibraryImport]`, `SafeHandle`, 64-Byte SIMD Buffers & Native Leak Telemetry](./references/dotnet-libraryimport-safehandle-and-simd-abi.md) — Compile-verified C++23 Hourglass ABI + C# `.NET 10` `SafeHandle`, `AlignedBuffer64`, `[UnmanagedCallersOnly]`, and deterministic zero-leak test harness.
- [Windows `MSVC v180` `C++/CLI` (`/clr`), SEH, `__declspec` & Hybrid Sanitizer/Diagnostic Workflows](./references/msvc-cpp-cli-clr-seh-and-hybrid-diagnostics.md) — `ref class` `~T`/`!T` pattern, `pin_ptr` & `auto_gcroot`, `__nullptr`, SEH `/EHsc` vs. `/EHa`, CRT `_CrtMemDifference`, CoreCLR `ASAN_OPTIONS`, and `dotnet-counters`/`dotnet-gcdump`.
