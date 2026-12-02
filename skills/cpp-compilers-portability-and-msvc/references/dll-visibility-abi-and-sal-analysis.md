# Shared Library Visibility, Windows DLLs, CRT/ABI & MSVC SAL

Distilled from **Microsoft Visual Studio DLL, CRT & SAL Documentation (`cpp-overview-msvc-180`)**, **GCC/Clang Visibility Wiki**, and ***Modern C++ From Zero to Professional* (Ch. 33.4, 47.11)**.

## 1. Cross-Platform Symbol Visibility (`PKG_API` Export Header)

POSIX ELF/Mach-O shared libraries export **every non-static symbol by default** (causing bloated dynamic symbol tables, slower startup, and accidental symbol interposition), whereas Windows PE/COFF `.dll` targets export **zero symbols by default** unless marked `__declspec(dllexport)` (or listed in a `.def` file).

Unify all three platforms by compiling targets with `CXX_VISIBILITY_PRESET hidden` + `VISIBILITY_INLINES_HIDDEN ON` (`-fvisibility=hidden -fvisibility-inlines-hidden`) and annotating intentional public symbols with one macro:

```cpp
// include/codec/export.hpp (or auto-generated via CMake `include(GenerateExportHeader)`)
#ifndef CODEC_EXPORT_HPP
#define CODEC_EXPORT_HPP

#if defined(CODEC_STATIC_DEFINE)
  // Static library (.a / .lib): NO dllexport/dllimport attributes!
  #define CODEC_API
  #define CODEC_LOCAL
#elif defined(_WIN32) || defined(__CYGWIN__)
  #if defined(CODEC_BUILDING_DLL)
    #define CODEC_API __declspec(dllexport) // Defined PRIVATE when compiling codec.dll
  #else
    #define CODEC_API __declspec(dllimport) // Seen by downstream consumers of codec.dll
  #endif
  #define CODEC_LOCAL
#elif defined(__GNUC__) || defined(__clang__)
  #define CODEC_API   __attribute__((visibility("default")))
  #define CODEC_LOCAL __attribute__((visibility("hidden")))
#else
  #define CODEC_API
  #define CODEC_LOCAL
#endif

#endif // CODEC_EXPORT_HPP
```

### Matching CMake Shared/Static Target Setup
```cmake
add_library(codec src/codec_c_api.cpp)
set_target_properties(codec PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON
)
target_compile_definitions(codec
  PRIVATE $<$<BOOL:${BUILD_SHARED_LIBS}>:CODEC_BUILDING_DLL>
  PUBLIC  $<$<NOT:$<BOOL:${BUILD_SHARED_LIBS}>>:CODEC_STATIC_DEFINE>
)
```

---

## 2. Why C++ STL Types & CRT Mismatches Corrupt DLL Heaps

| Cross-Boundary Hazard | What Breaks at Runtime | Root Cause |
| :--- | :--- | :--- |
| **Mixing `/MD` and `/MDd` (or `/MT`)** | Immediate heap corruption / `RtlValidateHeap` crash on `delete` or `~string()` | `/MD` (`ucrtbase.dll`) and `/MDd` (`ucrtbased.dll`) maintain **separate CRT heaps**, and `/MDd` sets `_ITERATOR_DEBUG_LEVEL=2`, changing `sizeof(std::string)` and `sizeof(std::vector)`! |
| **Returning `std::string` / `std::vector` across DLL** | Crash or silent memory overwrite when caller resizes or destroys returned container | Inline destructor in caller runs `operator delete` against caller's CRT/allocator instead of the DLL's allocator; `libstdc++` vs. `libc++` vs. `MSVC STL` layouts are binary-incompatible. |
| **Throwing C++ exceptions across DLL / plugin** | `std::terminate()` or `SEH` access violation during stack unwind | Exception RTTI (`type_info`), unwind tables (DWARF vs. SEH), or C++ runtime (`libstdc++` vs. `libc++`) mismatch across dynamic boundaries. |
| **Exporting C++ classes with STL members (`C4251`)** | MSVC emits `warning C4251: class 'std::vector<T>' needs to have dll-interface` | Caller inline accessors touch unexported template instantiations whose layout shifts across compiler flags/versions. |

> **Never silence MSVC `C4251` with `#pragma warning(disable: 4251)` on a public SDK!** Either keep the internal library strictly static/same-toolchain, hide private STL fields behind a Pimpl whose special members run inside the DLL, or expose a **C-ABI Hourglass boundary**.

---

## 3. Compile-Verified C-ABI Hourglass Pattern + MSVC SAL Annotations

The **Hourglass Pattern** uses rich modern C++23 *inside* the `.dll`/`.so`/`.dylib`, narrows the binary boundary to a stable C99/C11 ABI (`extern "C"`, opaque struct handles, sized byte buffers, integer status codes, `noexcept` catch-all barrier), and provides an inline header-only C++ RAII wrapper on the consumer side!

### Step 1: Stable `extern "C"` Boundary with Portable MSVC SAL (`codec_c_api.h`)
```c
#ifndef CODEC_C_API_H
#define CODEC_C_API_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
  #if defined(CODEC_BUILDING_DLL)
    #define CODEC_API __declspec(dllexport)
  #elif defined(CODEC_USING_DLL)
    #define CODEC_API __declspec(dllimport)
  #else
    #define CODEC_API
  #endif
#elif defined(__GNUC__) || defined(__clang__)
  #define CODEC_API __attribute__((visibility("default")))
#else
  #define CODEC_API
#endif

/* Portable MSVC SAL (`<sal.h>`) buffer/nullability annotations for `cl /analyze` */
#if defined(_MSC_VER)
  #include <sal.h>
#else
  #define _In_reads_bytes_(n)
  #define _Out_writes_bytes_to_(cap, actual)
  #define _Out_
  #define _Outptr_
  #define _Check_return_
  #define _Success_(expr)
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CodecContext CodecContext;

typedef enum CodecStatus {
    CODEC_OK                   = 0,
    CODEC_ERR_NULL_ARG         = 1,
    CODEC_ERR_BUFFER_TOO_SMALL = 2,
    CODEC_ERR_OUT_OF_MEMORY    = 3,
    CODEC_ERR_INTERNAL         = 4
} CodecStatus;

_Check_return_ _Success_(return == CODEC_OK)
CODEC_API CodecStatus codec_create(_Outptr_ CodecContext** out_ctx);

/* Always destroy opaque handles inside the SAME DLL that allocated them! */
CODEC_API void codec_destroy(CodecContext* ctx);

_Check_return_ _Success_(return == CODEC_OK)
CODEC_API CodecStatus codec_encode(
    CodecContext* ctx,
    _In_reads_bytes_(in_len) const uint8_t* in_buf,
    size_t in_len,
    _Out_writes_bytes_to_(out_cap, *out_len) uint8_t* out_buf,
    size_t out_cap,
    _Out_ size_t* out_len);

#ifdef __cplusplus
}
#endif

#endif /* CODEC_C_API_H */
```

### Step 2: DLL Implementation Catching All Exceptions (`codec_c_api.cpp`)
```cpp
#define CODEC_BUILDING_DLL 1
#include "codec_c_api.h"

#include <new>
#include <span>
#include <vector>

struct CodecContext {
    std::vector<uint8_t> workspace; // Safe: lives and dies strictly inside codec DLL!
};

extern "C" CodecStatus codec_create(CodecContext** out_ctx) {
    if (!out_ctx) return CODEC_ERR_NULL_ARG;
    *out_ctx = new (std::nothrow) CodecContext{};
    return *out_ctx ? CODEC_OK : CODEC_ERR_OUT_OF_MEMORY;
}

extern "C" void codec_destroy(CodecContext* ctx) {
    delete ctx;
}

extern "C" CodecStatus codec_encode(
    CodecContext* ctx, const uint8_t* in_buf, size_t in_len,
    uint8_t* out_buf, size_t out_cap, size_t* out_len) {
    if (!ctx || (!in_buf && in_len > 0) || !out_buf || !out_len) return CODEC_ERR_NULL_ARG;
    if (out_cap < in_len) return CODEC_ERR_BUFFER_TOO_SMALL;
    try {
        ctx->workspace.resize(in_len);
        std::span<const uint8_t> src{in_buf, in_len};
        std::span<uint8_t> dst{out_buf, in_len};
        for (size_t i = 0; i < in_len; ++i) dst[i] = static_cast<uint8_t>(src[i] ^ 0x5Au);
        *out_len = in_len;
        return CODEC_OK;
    } catch (const std::bad_alloc&) {
        return CODEC_ERR_OUT_OF_MEMORY;
    } catch (...) {
        return CODEC_ERR_INTERNAL; // Hard exception firewall before `extern "C"` return!
    }
}
```

### Step 3: Header-Only C++23 Client Facade (`codec.hpp`)
Caller TUs wrap `CodecContext*` in `std::unique_ptr<CodecContext, CodecDeleter>` where `CodecDeleter::operator()` calls `codec_destroy(p)`—restoring ergonomic RAII, `std::span`, and `std::expected` without exposing any ABI-fragile C++ symbols!

---

## 4. Essential MSVC SAL & `/analyze` Quick Reference

Run MSVC static analysis + C++ Core Guidelines checkers via:
`cl /std:c++20 /W4 /permissive- /analyze /EHsc codec_c_api.cpp`

| SAL Annotation | Contract Checked by `cl /analyze` (`C6001`–`C6386`, `C264xx`) |
| :--- | :--- |
| `_In_` / `_In_opt_` | Non-null (or nullable `_opt_`) read-only scalar/struct pointer; must be initialized by caller (`C6001`). |
| `_In_z_` / `_In_reads_(n)` | Null-terminated string (`_z_`) or readable array of `n` elements (`C6385` overrun check). |
| `_Out_` / `_Outptr_` | Caller provides storage; callee **must** write before returning (`C6101`). `_Outptr_` guarantees non-null `*p` on success. |
| `_Out_writes_(n)` / `_Out_writes_to_(cap, len)` | Callee writes up to `cap` elements and initializes `len` elements (`C6386` buffer write overrun check). |
| `_Check_return_` | Equivalent to `[[nodiscard]]` for C/Win32 interfaces; flags ignored status returns (`C6031`). |

---

## 5. `MSVC v180` `__declspec` Layout, Aliasing & SEH Rules (`refs/cpp-cpp-msvc-180.pdf`)

- **`__declspec(empty_bases)` (p. 1084):** Activates full Empty Base Class Optimization across multiple empty base classes on MSVC. **ABI-breaking**—apply identically in every translation unit sharing the struct definition.
- **`__declspec(allocator)` / `restrict` / `noalias` (p. 1052, 1095):** `allocator` tags custom heap wrappers for Visual Studio Memory Profiler snapshots; `restrict` marks returned pointers unaliased (`malloc`-like); `noalias` asserts a function touches *only* direct 1st-level pointer arguments (violating it silently miscompiles!).
- **`__declspec(safebuffers)` & `no_sanitize_address` (p. 1101, 1112):** `safebuffers` suppresses `/GS` stack cookies (avoid outside audited leaf kernels); `no_sanitize_address` disables compiler ASan instrumentation on one function/global without turning off runtime interceptors.
- **Structured Exception Handling (`__try`/`__except`/`__finally`, p. 845):** Never mix SEH `__try` and C++ `try` in the same function, never use `__ptr32` on 64-bit heaps (p. 145), and remember `/EHsc` does **not** run C++ destructors on hardware SEH faults (for `.NET` & `/clr` interop, see **`cpp-dotnet-interop-and-cli`**).
