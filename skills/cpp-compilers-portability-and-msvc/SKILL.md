---
name: cpp-compilers-portability-and-msvc
description: >-
  Guides cross-platform C++20/23 portability across GCC, LLVM Clang, Apple
  Clang, and MSVC (cl.exe / clang-cl): strict warning and conformance flags
  (/W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /EHsc /utf-8 vs -Wall
  -Wextra -Wpedantic -Wconversion), Windows <windows.h> NOMINMAX hygiene,
  libstdc++ vs libc++ vs Microsoft STL differences, <version> SD-6 feature-test
  macros, shared-library visibility (-fvisibility=hidden vs __declspec
  dllexport/dllimport), CRT/ABI hourglass boundaries, MSVC SAL annotations and
  /analyze, and ASan/UBSan/TSan + LLDB/GDB/VS diagnostics. Use when porting C++
  between Linux/macOS/Windows, designing ABI-safe DLLs, or triaging toolchain bugs.
---

# Cross-Platform Compilers, Portability, ABI & MSVC (`v180`)

Multi-toolchain C++ engineering distilled from **Microsoft Visual Studio C++ Documentation (`MSVC v180`)**, ***Modern C++ From Zero to Professional* (Ch. 2, 33, 47)**, and **ISO C++ SD-6 (`<version>`)**, verified on Clang 21.

> **Scope Distinction:** Use **`cpp-compilers-portability-and-msvc`** for GCC/Clang/MSVC compiler flags, `<windows.h>`/CRT pitfalls, STL implementation divergence, DLL visibility/ABI boundaries, SAL `/analyze`, and sanitizer/debugger workflows. Use **`cpp-dotnet-interop-and-cli`** for `.NET` (`[LibraryImport]`, `SafeHandle`, `NativeAOT`, and Windows `/clr` `C++/CLI`) interop; **`cpp-cmake-modules-and-project-architecture`** for CMake targets/presets and C++20 modules; **`cpp-iso-cpp23`** for C++23 language/library features; and **`cpp-secure-coding-and-hardening`** for binary hardening flags (`_FORTIFY_SOURCE`, `/guard:cf`, `/Qspectre`).

## Cross-Toolchain Portability & ABI Rules

### 1. Equivalent Strict Warning & Conformance Profiles
- **GCC / Clang / AppleClang:** Always pass `-std=c++23` (never GNU-extension `-std=gnu++23`) with `-Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow -Wnon-virtual-dtor -Wold-style-cast -Woverloaded-virtual -Wnull-dereference -Wformat=2`.
- **MSVC (`cl.exe`):** Pass `/std:c++20` or `/std:c++latest` (or `/std:c++23preview`) together with **`/W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /Zc:inline /EHsc /utf-8`**:
  - **The `__cplusplus == 199711L` trap:** Without **`/Zc:__cplusplus`**, MSVC permanently reports `__cplusplus` as `199711L` (even under `/std:c++latest`!), breaking portable `#if __cplusplus >= 202002L` guards.
  - **The legacy preprocessor trap:** Without **`/Zc:preprocessor`**, MSVC defaults to its traditional text preprocessor (`_MSVC_TRADITIONAL == 1`), breaking C++20 `__VA_OPT__` and standard variadic macro rescanning.
  - **Avoid MSVC `/Wall`:** Unlike GCC/Clang `-Wall`, MSVC `/Wall` enables thousands of off-by-default informational diagnostics inside Windows SDK and STL headers—use **`/W4`** (plus `/external:anglebrackets /external:W0` for third-party headers).

### 2. Windows SDK Hygiene (`NOMINMAX`, `WIN32_LEAN_AND_MEAN`, `/utf-8`)
- **Neutralize `<windows.h>` macro landmines:** Define `NOMINMAX` and `WIN32_LEAN_AND_MEAN` (via `target_compile_definitions` or before `#include <windows.h>`). Without `NOMINMAX`, `<windef.h>` `#define`s `min` and `max` macros that corrupt `std::numeric_limits<T>::max()` and `std::min(a, b)`; without `WIN32_LEAN_AND_MEAN`, `<windows.h>` pulls in legacy `<winsock.h>`, colliding with `<winsock2.h>`.
- **Source encoding portability:** Pass **`/utf-8`** on MSVC so UTF-8 source files without BOM do not miscompile string literals or fail with `C4819` on East Asian Windows locales.

### 3. Standard Library Triumvirate (`libstdc++`, `libc++`, `MSVC STL`) & SD-6 Macros
- **Never rely on transitive STL `#include`s:** `MSVC STL` or older `libstdc++` often transitively pull `<cstdint>`, `<algorithm>`, `<utility>`, or `<memory>` through `<vector>`/`<iostream>`, whereas `libc++` and newer GCC `libstdc++` strip transitive includes and fail cleanly. Include every header you directly use.
- **Test features, never compiler brands:** `clang-cl` on Windows defines `_MSC_VER`, and Linux `clang++` defaults to GNU `libstdc++`! `#include <version>` and guard library features with SD-6 macros (`#if defined(__cpp_lib_expected) && __cpp_lib_expected >= 202202L`), headers with `__has_include(<flat_map>)`, and attributes with `__has_cpp_attribute(no_unique_address)` (`[[msvc::no_unique_address]]` on MSVC!).

### 4. Shared Libraries, Windows DLLs & the C-ABI Hourglass Pattern
- **Unify default-hidden symbol visibility:** ELF/Mach-O exports **all** symbols by default, while Windows DLLs export **none**. Compile shared libraries with `-fvisibility=hidden -fvisibility-inlines-hidden` on GCC/Clang and mark ONLY public entry points with a single `PKG_API` macro expanding to `__declspec(dllexport)` / `__declspec(dllimport)` on Windows and `__attribute__((visibility("default")))` on POSIX.
- **Never pass STL types, `new`/`delete` ownership, or exceptions across DLL/CRT boundaries:** Mixing `/MD` (Release UCRT) and `/MDd` (Debug UCRT, `_ITERATOR_DEBUG_LEVEL == 2`), or mixing compiler versions/STLs across a `.dll`/`.so` boundary changes `sizeof(std::string)`/`std::vector` layouts and routes `free()` to the wrong CRT heap! Expose a narrow `extern "C"` **Hourglass ABI** (opaque pointers, `uint8_t*` + `size_t`, status codes, `try`/`catch (...)` firewall) wrapped by an inline C++ RAII client header.

### 5. Static Analysis (`SAL` + `/analyze`) & Sanitizer Matrix
- **Pair static and dynamic checks:** Annotate C/DLL buffer contracts with MSVC SAL (`_In_reads_`, `_Out_writes_`, `_Check_return_`) verified under `cl /analyze`, and run CI tests under ASan + UBSan (`-fsanitize=address,undefined` on Clang/GCC; `/fsanitize=address /Zi` on MSVC—disabling incompatible `/RTC1` and incremental linking `/INCREMENTAL:NO`).

## Build & Verification Commands

```sh
# Strict Clang / GCC cross-platform verification build
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow app.cpp -o app

# Equivalent strict MSVC Developer Command Prompt build
# cl /std:c++20 /W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /Zc:inline /EHsc /utf-8 /DNOMINMAX app.cpp

# Verify shared library exports ONLY intended API symbols (macOS / Linux)
nm -gU libpkg.dylib   # Linux: nm -D --defined-only libpkg.so | c++filt
```

## References
- [GCC, Clang & MSVC (`v180`) Flags, Conformance & `<version>` Macros](./references/gcc-clang-msvc-flags-and-conformance.md) — Side-by-side compiler flag translation table, MSVC `/permissive-` & `/Zc:*` traps, `<windows.h>` isolation, and SD-6 feature-detection idioms.
- [Shared Library Visibility, Windows DLLs, CRT/ABI & MSVC SAL](./references/dll-visibility-abi-and-sal-analysis.md) — Portable `PKG_API` export header, CRT `/MD` vs. `/MDd` heap traps, compile-verified C-ABI Hourglass pattern, and SAL + `/analyze` annotations.
- [Sanitizers (`ASan`/`UBSan`/`TSan`), `LLDB`/`GDB`/VS Debuggers & Linker Triage](./references/sanitizers-lldb-gdb-and-diagnostics.md) — Cross-toolchain sanitizer recipes, `LLDB`/`GDB`/`WinDbg` command rosetta stone, and diagnosing `LNK2019`/`LNK2005`/`LNK4098` linker errors.
