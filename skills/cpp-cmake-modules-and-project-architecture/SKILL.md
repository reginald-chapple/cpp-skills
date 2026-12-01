---
name: cpp-cmake-modules-and-project-architecture
description: >-
  Guides target-centric Modern CMake (3.28+), CMakePresets.json, vcpkg manifest
  mode (vcpkg.json builtin-baseline), C++20/23 named modules (export module,
  module; global module fragment, partitions, module :private;, FILE_SET
  CXX_MODULES, clang-scan-deps), C++ Core Guidelines source-file hygiene
  (SF.1-SF.22), One-Definition Rule (ODR) discipline, Pimpl ABI/compile-time
  firewalls, canonical workspace layouts, and CTest/GoogleTest integration.
  Use when structuring multi-target C++20/23 repositories, migrating legacy
  CMake or headers to C++20 modules, fixing ODR linker errors, or configuring
  vcpkg and CTest.
---

# Modern CMake (`3.28+`), C++20/23 Modules & Project Architecture

Target-centric build engineering and physical source design distilled from the **C++ Core Guidelines (`SF: Source files`)**, **CMake `cmake-cxxmodules(7)` (`3.28+`)**, **Gakwaya's C++23 Modules/Headers Templates**, and ***Modern C++ From Zero to Professional* (Ch. 3, 39, 45, 48)**, verified with CMake 4.4, Ninja 1.13, and Clang 21.

> **Scope Distinction:** Use **`cpp-cmake-modules-and-project-architecture`** for CMake targets/presets, `vcpkg.json`, header/ODR hygiene, Pimpl firewalls, C++20/23 modules, and `CTest`/GoogleTest wiring. Use **`cpp-compilers-portability-and-msvc`** for GCC/Clang/MSVC warning flags, Windows DLL `__declspec`, and ABI boundaries; **`cpp-classes-oop-and-design-patterns`** for OOP hierarchies; and **`cpp-raii-move-semantics-and-smart-pointers`** for general smart-pointer ownership.

## Architectural & Build Rules

### 1. Target-Centric Modern CMake (`3.28+`) — Zero Directory Mutation
- **Ban directory-scoped commands:** Never call `include_directories()`, `link_libraries()`, `add_compile_options()`, `add_definitions()`, or `file(GLOB ...)` (globbing hides added/deleted `.cpp` files from Ninja regeneration and breaks hermetic CI).
- **Propagate usage requirements on targets:** Declare `target_compile_features(pkg_core PUBLIC cxx_std_23)` with `set_target_properties(pkg_core PROPERTIES CXX_EXTENSIONS OFF)`, and scope every include path, definition, and dependency with `PRIVATE` (implementation only), `PUBLIC` (implementation + consumers), or `INTERFACE` (header-only / warning bundles like `project_warnings`).
- **Dual-interface include paths:** Guard public headers with `$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>` and `$<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>` plus `add_library(pkg::core ALIAS pkg_core)` so in-tree subdirectories and `find_package(pkg CONFIG REQUIRED)` consumers use identical target names.
- **Reproducible builds (`CMakePresets.json` + `vcpkg.json`):** Drive CI and IDEs from `CMakePresets.json` (`Ninja` / `Ninja Multi-Config`) and pin third-party packages in `vcpkg.json` manifest mode with an explicit 40-char Git commit SHA in `"builtin-baseline"` (`CMAKE_TOOLCHAIN_FILE` set before `project()`).

### 2. Header Hygiene & One-Definition Rule (`SF.1`–`SF.22`)
- **Self-contained, cycle-free headers (`SF.5`, `SF.8`–`SF.11`):** Every `.cpp` file **must `#include` its own `.hpp` first** (`SF.5`) to prove the header compiles standalone without relying on caller include order. Always include every header whose symbols you directly name (`SF.10`) and break header cycles (`SF.9`).
- **Ban header namespace pollution (`SF.7`, `SF.21`):** **Never** write `using namespace ...;` at global scope in a header (`SF.7`), and **never** put an unnamed `namespace { ... }` in a header (`SF.21`—gives each TU a distinct internal copy and breaks ODR in `inline`/template callers).
- **ODR-safe definitions (`SF.2`, `SF.22`):** Keep non-template variable/function bodies out of headers unless marked `inline` or `constexpr` (`inline constexpr` for header constants). Inside `.cpp` files, wrap all file-private helper functions, structs, and constants in `namespace { ... }` (`SF.22`) rather than C `static` (which cannot give types internal linkage).

### 3. Compile-Time Firewalls (Pimpl) & Incomplete-Type Destructor Rule
- **Forward declarations & Pimpl:** When heavy private dependencies (`<windows.h>`, `<openssl/...>`, vendor SDKs) inflate rebuild times or leak ABI details, hold private state behind `struct Impl; std::unique_ptr<Impl> impl_;`.
- **Mandatory out-of-line special members:** `std::unique_ptr<Impl>` instantiates `std::default_delete<Impl>` (`static_assert(sizeof(Impl) > 0)`) wherever the destructor or move-assignment operator is generated. **Declare `~Widget();`, `Widget(Widget&&) noexcept;`, and `Widget& operator=(Widget&&) noexcept;` in `.hpp`, and define them `= default;` in `.cpp` *after* `struct Widget::Impl` is complete!**

### 4. C++20/23 Named Modules (`FILE_SET CXX_MODULES`) & Toolchain Traps
- **Strict module unit grammar:** Follow the exact ISO C++20 order: `module;` (global module fragment—the **only** place legacy `#include` preprocessor directives belong!) -> `export module pkg.core;` -> `import` declarations -> exported/module-linkage declarations.
- **Single-TU `:private` vs. multi-TU partitions:** `module :private;` hides implementation details inside a primary interface unit, **only** when that file is the sole module unit of the module (`[module.private.frag]/1`; combining `module :private;` with partitions or `module M;` `.cpp` units is IFNDR). For multi-file modules, re-export interface partitions (`export import :types;`) and import internal partitions (`module pkg.core:detail;`) inside `.cpp` implementation units (`module pkg.core;`), **not** inside `export module` interfaces (`-Wimport-implementation-partition-unit-in-interface-unit`).
- **CMake `3.28+` + Ninja `1.11+` + AppleClang trap:** Register module interfaces via `target_sources(pkg_core PUBLIC FILE_SET CXX_MODULES FILES ...)`. **macOS gotcha:** Xcode's `AppleClang` omits `clang-scan-deps` (`P1689R5` scanner) and defaults to `-fno-cxx-modules`, failing CMake generation—use upstream LLVM Clang (`brew install llvm`, `clang-scan-deps` on `PATH`), GCC `14+`, or MSVC `19.34+` (`VS 2022 17.4+`).

### 5. Canonical Multi-Target Layout & `CTest` / `GoogleTest`
- **Separate library from `main()`:** Keep `apps/main.cpp` as a thin CLI wrapper linking `pkg::core` so `tests/` links the exact same library target via `include(CTest)` (`BUILD_TESTING`) and `gtest_discover_tests()`.

## Build & Verification Commands

```sh
# Configure, build, and run tests via CMakePresets.json + Ninja
cmake --preset dev-debug
cmake --build --preset dev-debug
ctest --preset dev-debug --output-on-failure

# Verify every public header is self-contained (SF.11)
for h in include/**/*.hpp; do
  clang++ -std=c++23 -Wall -Wextra -Wpedantic -fsyntax-only -Iinclude "$h"
done
```

## References
- [Modern CMake (`3.28+`), `CMakePresets.json` & `vcpkg` Manifests](./references/modern-cmake-presets-and-vcpkg.md) — Target usage requirements (`PUBLIC`/`PRIVATE`/`INTERFACE`), `project_warnings`, generator expressions, `CMakePresets.json`, and pinned `vcpkg.json` templates.
- [C++20/23 Modules, Header Hygiene & ODR Rules (`SF`)](./references/cpp20-modules-headers-and-odr.md) — `FILE_SET CXX_MODULES`, `module;`/`export module`/partitions/`:private`, AppleClang vs. LLVM `clang-scan-deps` setup, and ODR linkage tables.
- [Canonical Workspace Layout, Pimpl Firewall & GoogleTest](./references/project-layout-pimpl-and-googletest.md) — Multi-target directory blueprint, compile-verified `std::unique_ptr<Impl>` Pimpl idiom, and `CTest` + `gtest_discover_tests` integration.
