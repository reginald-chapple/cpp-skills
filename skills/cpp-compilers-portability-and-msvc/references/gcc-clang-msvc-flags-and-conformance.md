# GCC, Clang & MSVC (`v180`) Flags, Conformance & `<version>` Macros

Distilled from **Microsoft Visual Studio C++ Documentation (`cpp-overview-msvc-180`)**, ***Modern C++ From Zero to Professional* (Ch. 2, 47)**, and **ISO C++ SD-6 Feature Testing (`<version>`)**.

## 1. Cross-Compiler Flag Rosetta Matrix

| Capability | GCC (`g++ 13+`) | LLVM Clang / `AppleClang` | MSVC (`cl.exe` v143 / v180) | Key Portability Note |
| :--- | :--- | :--- | :--- | :--- |
| **Strict C++20 / C++23** | `-std=c++20` / `-std=c++23` | `-std=c++20` / `-std=c++23` | `/std:c++20` / `/std:c++latest` (`/std:c++23preview`) | Never use `-std=gnu++23` in portable targets (`CXX_EXTENSIONS OFF` in CMake). |
| **Standards conformance** | `-Wpedantic` | `-Wpedantic` | `/permissive-` (default under `/std:c++20+`) | Rejects two-phase lookup omissions, missing `typename`/`template`, rvalue-to-lvalue binds. |
| **Correct `__cplusplus`** | Built-in (`202302L`) | Built-in (`202302L`) | **`/Zc:__cplusplus`** *(mandatory!)* | Without `/Zc:__cplusplus`, `cl.exe` defines `__cplusplus == 199711L`! |
| **Standard preprocessor** | Built-in | Built-in | **`/Zc:preprocessor`** *(mandatory!)* | Enables C99/C++20 token-based preprocessor (`_MSVC_TRADITIONAL == 0`, `__VA_OPT__`). |
| **Strip unreferenced inline** | Default | Default | `/Zc:inline` | Shrinks `.obj` size and avoids unresolved references inside dead inline functions. |
| **UTF-8 source & literals** | `-finput-charset=UTF-8` (default) | UTF-8 default | **`/utf-8`** | Sets both source and execution charsets to UTF-8; prevents `C4819` locale failures. |
| **High warning baseline** | `-Wall -Wextra` | `-Wall -Wextra` | **`/W4`** *(never `/Wall`!)* | MSVC `/Wall` floods builds with system-header noise; pair `/W4` with targeted `/w1...`. |
| **Narrowing / sign warnings** | `-Wconversion -Wsign-conversion` | `-Wconversion -Wsign-conversion` | `/w14242 /w14254 /w14265 /w14287 /w14388` | Elevates silent narrowing, signed/unsigned mismatch, and missing `virtual` dtor on MSVC. |
| **Warnings as errors (CI)** | `-Werror` | `-Werror` | `/WX` | Enable ONLY in CI presets (`CMAKE_COMPILE_WARNING_AS_ERROR=ON`), not consumer builds! |
| **Mute 3rd-party headers** | `-isystem <dir>` | `-isystem <dir>` | `/external:I <dir> /external:W0` | CMake `SYSTEM` on `target_include_directories` / `find_package` maps to these automatically. |
| **Exception model** | Enabled by default | Enabled by default | **`/EHsc`** | Standard C++ stack unwinding; assumes `extern "C"` functions never throw C++ exceptions. |
| **Debug symbols + Opt** | `-O2 -g` | `-O2 -g` | `/O2 /Zi` + linker `/DEBUG` | Always archive `.pdb` (Windows), `.dSYM` (macOS), or split DWARF for production crash dumps. |
| **Large template `.obj`** | Default (64-bit ELF) | Default | **`/bigobj`** | Raises COFF section limit from `65,535` to `2^31`; required for heavy ranges/template TUs. |

---

## 2. Five Classic MSVC & Windows SDK Portability Traps

### Trap 1: `__cplusplus == 199711L` Without `/Zc:__cplusplus`
Historically, MSVC froze `__cplusplus` at `199711L` so legacy code checking `#if __cplusplus > 199711L` wouldn't activate partial C++11 branches, exposing the real standard version in `_MSVC_LANG` instead.
- **Fix:** Always pass `/Zc:__cplusplus` in `CMakeLists.txt`. When authoring a public header consumed by external projects whose flags you do not control, write:
  ```cpp
  #if defined(_MSVC_LANG)
    #define PKG_CPLUSPLUS _MSVC_LANG
  #else
    #define PKG_CPLUSPLUS __cplusplus
  #endif
  ```

### Trap 2: `<windows.h>` Macro Pollution (`min`, `max`, `near`, `ERROR`, `<winsock.h>`)
Never `#include <windows.h>` directly inside a public `.hpp` header! Confine Win32 calls to `.cpp` files behind a clean wrapper header:
```cpp
// src/win32_platform.hpp — Internal Win32 include shim (NEVER included by public headers!)
#ifndef PKG_WIN32_PLATFORM_HPP
#define PKG_WIN32_PLATFORM_HPP

#ifdef _WIN32
  #ifndef WIN32_LEAN_AND_MEAN
    #define WIN32_LEAN_AND_MEAN // Excludes legacy <winsock.h>, DDE, RPC, Shell, Cryptography
  #endif
  #ifndef NOMINMAX
    #define NOMINMAX            // Prevents #define min(a,b) / max(a,b) breaking std::max!
  #endif
  #ifndef STRICT
    #define STRICT              // Enforces distinct HWND, HDC, HINSTANCE handle types
  #endif
  #include <windows.h>
#endif

#endif // PKG_WIN32_PLATFORM_HPP
```

### Trap 3: `[[no_unique_address]]` Ignored by MSVC ABI
MSVC (`cl.exe` and `clang-cl` targeting MSVC ABI) ignores standard `[[no_unique_address]]` to preserve binary compatibility across VS 2019/2022 toolsets, providing `[[msvc::no_unique_address]]` instead!
```cpp
#if defined(_MSC_VER) && __has_cpp_attribute(msvc::no_unique_address)
  #define PKG_NO_UNIQUE_ADDRESS [[msvc::no_unique_address]]
#elif __has_cpp_attribute(no_unique_address)
  #define PKG_NO_UNIQUE_ADDRESS [[no_unique_address]]
#else
  #define PKG_NO_UNIQUE_ADDRESS
#endif
```

### Trap 4: Dependent Names & Two-Phase Lookup (`/permissive-`)
Legacy MSVC deferred template body parsing until instantiation time, silently accepting missing `typename` and `.template` disambiguators that fail immediately on GCC, Clang, and `cl /permissive-`:
```cpp
template <typename Container>
auto first_rebind(const Container& c) -> typename Container::value_type {
    using Alloc = typename Container::allocator_type;
    // Standard C++ requires `typename` for dependent types and `template` for dependent templates:
    using Rebound = typename std::allocator_traits<Alloc>::template rebind_alloc<int>;
    (void)Rebound{};
    return c.front();
}
```

### Trap 5: Evaluation Order, `char` Signedness & Narrow `wchar_t`
- **Plain `char` signedness is implementation-defined:** Signed by default on x86_64 Linux/macOS/Windows, **unsigned by default on ARM64 Linux (`aarch64-linux-gnu`)**! Always use `std::uint8_t` or `std::byte` for raw bytes, `std::int8_t` for signed 8-bit math, and cast to `unsigned char` before calling `<cctype>` (`std::isalpha(static_cast<unsigned char>(ch))`).
- **`sizeof(long)` and `sizeof(wchar_t)` diverge (LP64 vs. LLP64):**
  - Linux / macOS 64-bit (**LP64**): `sizeof(long) == 8`, `sizeof(wchar_t) == 4` (UTF-32).
  - Windows 64-bit (**LLP64**): **`sizeof(long) == 4`**, **`sizeof(wchar_t) == 2`** (UTF-16LE)!
  - **Rule:** Never use `long` assuming 64 bits—always use `<cstdint>` (`std::int64_t`, `std::uint64_t`, `std::size_t`, `std::ptrdiff_t`) and UTF-8 `std::string` / `std::string_view` internally (converting to UTF-16 `std::wstring` *only* at Win32 `*W` API boundaries or via `std::filesystem::path`).

---

## 3. Standard Library Triumvirate & SD-6 `<version>` Feature Detection

| Standard Library | Default Compilers | Identifying Macro (After `#include <version>`) | Key Ecosystem Quirks |
| :--- | :--- | :--- | :--- |
| **GNU `libstdc++`** | `g++`, Linux `clang++` (default) | `_GLIBCXX_RELEASE` | Newer GCC releases (`13`–`15`) aggressively strip implicit `<cstdint>` / `<algorithm>` includes. |
| **LLVM / Apple `libc++`** | `AppleClang`, `clang++ -stdlib=libc++` | `_LIBCPP_VERSION` | `AppleClang` gates some C++20/23 runtime symbols (`std::pmr`, `<format>`, `std::jthread`) on `CMAKE_OSX_DEPLOYMENT_TARGET`. |
| **Microsoft STL** | `cl.exe`, Windows `clang-cl` | `_MSVC_STL_UPDATE` | Fast C++23 adoption (`<print>`, `<expected>`, `<mdspan>`), debug iterator checks (`_ITERATOR_DEBUG_LEVEL == 2` in `/MDd`). |

### Portable SD-6 Feature-Test Pattern (`<version>`)
Never guess library availability from `#ifdef _MSC_VER` or `#ifdef __clang__` (`clang++` on Ubuntu uses `libstdc++` from the installed GCC version!). Query ISO SD-6 `<version>` macros directly:

```cpp
#include <version>

// 1. Guard optional C++23 headers + library feature macros together
#if __has_include(<expected>)
  #include <expected>
#endif

#if defined(__cpp_lib_expected) && __cpp_lib_expected >= 202202L
  #define PKG_HAS_STD_EXPECTED 1
#else
  #define PKG_HAS_STD_EXPECTED 0
#endif

// 2. Guard C++23 explicit lifetime functions (absent in AppleClang 21 libc++ & older libstdc++!)
#if defined(__cpp_lib_start_lifetime_as) && __cpp_lib_start_lifetime_as >= 202207L
  #define PKG_HAS_START_LIFETIME_AS 1
#else
  #define PKG_HAS_START_LIFETIME_AS 0
#endif
```

---

## 4. Transitive Header Checklist & Scoped Warning Push/Pop

### Frequently Missing Direct `#include`s Across `libstdc++` / `libc++` / `MSVC STL`
- `<cstdint>`: `std::uint8_t`, `std::int32_t`, `std::uint64_t`, `std::uintptr_t`
- `<cstddef>`: `std::size_t`, `std::ptrdiff_t`, `std::byte`, `std::nullptr_t`
- `<utility>`: `std::move`, `std::forward`, `std::exchange`, `std::pair`, `std::in_place`
- `<algorithm>`: `std::min`, `std::max`, `std::clamp`, `std::sort`, `std::ranges::find`
- `<memory>`: `std::unique_ptr`, `std::make_unique`, `std::construct_at`, `std::addressof`
- `<cstring>`: `std::memcpy`, `std::memmove`, `std::memcmp`, `std::strlen`

### Portable `_Pragma` Scoped Warning Suppression (Around Unmodifiable Vendor Code Only)
Note that `clang-cl` on Windows defines **both** `_MSC_VER` and `__clang__`—always test `!defined(__clang__)` before selecting MSVC `__pragma(warning(...))`!

```cpp
#if defined(_MSC_VER) && !defined(__clang__)
  #define PKG_DO_PRAGMA(x)               __pragma(x)
  #define PKG_DIAG_PUSH()                PKG_DO_PRAGMA(warning(push))
  #define PKG_DIAG_POP()                 PKG_DO_PRAGMA(warning(pop))
  #define PKG_DIAG_IGNORE_MSVC(code)     PKG_DO_PRAGMA(warning(disable : code))
  #define PKG_DIAG_IGNORE_GCC_CLANG(opt)
#elif defined(__clang__)
  #define PKG_DO_PRAGMA(x)               _Pragma(#x)
  #define PKG_DIAG_PUSH()                PKG_DO_PRAGMA(clang diagnostic push)
  #define PKG_DIAG_POP()                 PKG_DO_PRAGMA(clang diagnostic pop)
  #define PKG_DIAG_IGNORE_MSVC(code)
  #define PKG_DIAG_IGNORE_GCC_CLANG(opt) PKG_DO_PRAGMA(clang diagnostic ignored opt)
#elif defined(__GNUC__)
  #define PKG_DO_PRAGMA(x)               _Pragma(#x)
  #define PKG_DIAG_PUSH()                PKG_DO_PRAGMA(GCC diagnostic push)
  #define PKG_DIAG_POP()                 PKG_DO_PRAGMA(GCC diagnostic pop)
  #define PKG_DIAG_IGNORE_MSVC(code)
  #define PKG_DIAG_IGNORE_GCC_CLANG(opt) PKG_DO_PRAGMA(GCC diagnostic ignored opt)
#endif
```
