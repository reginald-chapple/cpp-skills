# cpp-skills

A curated collection of **20 progressive-disclosure C++20 / C++23 engineering skills** for AI coding agents, covering modern ISO C++23 language & library idioms, RAII & ownership, generic programming & Concepts, concurrency & coroutines, Modern CMake (`3.28+`) & C++20 modules, GCC/Clang/MSVC (`v180`) cross-platform portability, OpenSSF & SEI CERT C++ binary hardening, and high-performance embedded, SIMD/linear-algebra, and async networking domains.

## Architecture & Design Principles

Each skill under [`skills/`](./skills/) is structured for **progressive disclosure** so agents keep a minimal context footprint until deep domain detail is needed:

```text
skills/
└── cpp-<skill-name>/
    ├── SKILL.md            # ~55–65 lines: high-signal rules, traps, Scope Distinction, CLI checks
    └── references/
        └── *.md            # ~120–220 lines: comparison tables, compile-verified C++20/23 code & shims
```

- **Modern C++20 / C++23 First:** Defaults to Rule of Zero, `std::unique_ptr`, `std::span` / `std::mdspan`, `<concepts>`, `constexpr` / `consteval` / `constinit`, `<format>` / `<print>`, `std::expected`, `std::jthread`, and target-centric Modern CMake (`3.28+`).
- **Compile- & Sanitizer-Verified:** Standalone code examples across all 44 reference guides were compiled under strict warnings (`-std=c++23 -Wall -Wextra -Wpedantic -Werror`) and validated with AddressSanitizer, UndefinedBehaviorSanitizer, and ThreadSanitizer.
- **Empirically Verified Toolchain Portability:** Explicitly documents compiler vs. standard-library splits across **LLVM Clang / Apple Clang (`libc++`)**, **GCC (`libstdc++`)**, and **Microsoft Visual C++ (`MSVC v180` STL)** with `<version>` SD-6 feature-test guards and portable fallbacks.

---

## Skill Catalog (20 Skills Across 6 Tiers)

### Tier 1 — Core Language, Ownership & Object Model

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-types-expressions-and-control-flow`](./skills/cpp-types-expressions-and-control-flow/SKILL.md) | Fixed-width integers & `<stdfloat>`, `{}` vs. `()` `initializer_list` hijack traps, `std::cmp_less`/`in_range`, `enum class` + `std::to_underlying`, evaluation order, structured bindings, `P2718` range-`for` lifetime, and `<compare>` `<=>` | `initialization-types-and-narrowing.md`, `expressions-enums-and-spaceship.md` |
| [`cpp-functions-interfaces-and-lambdas`](./skills/cpp-functions-interfaces-and-lambdas/SKILL.md) | Core Guidelines parameter-passing matrix (`F.15–F.21`), `string_view`/`span` boundaries, `[[nodiscard]]`, lambda capture lifetime safety (`F.53`), recursive `this auto` lambdas, and `move_only_function` vs. `std::function` | `parameter-passing-and-api-boundaries.md`, `lambdas-callables-and-attributes.md` |
| [`cpp-raii-move-semantics-and-smart-pointers`](./skills/cpp-raii-move-semantics-and-smart-pointers/SKILL.md) | Deterministic RAII, Rule of Zero vs. Rule of Five, `noexcept` move constructors, NRVO (`-Wpessimizing-move`), `unique_ptr` custom deleters & `std::out_ptr`, `shared_ptr`/`weak_ptr`, and spatial (`span`) vs. temporal safety | `rule-of-zero-five-and-move-semantics.md`, `smart-pointers-views-and-c-interop.md` |
| [`cpp-classes-oop-and-design-patterns`](./skills/cpp-classes-oop-and-design-patterns/SKILL.md) | `struct` vs. `class` invariants (`C.2`), `explicit` ctors, `-Wreorder`, hidden `friend` operators, polymorphic base destructor & slicing rules (`C.35`, `C.67`), and `virtual` vs. `std::variant` vs. Concepts vs. Type Erasure | `class-invariants-and-operator-overloading.md`, `polymorphism-variants-and-modern-patterns.md` |

### Tier 2 — Generic Programming, Compile-Time & ISO C++23

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-templates-concepts-and-metaprogramming`](./skills/cpp-templates-concepts-and-metaprogramming/SKILL.md) | Forwarding references (`T&&` + `std::forward`), constrained greedy ctors, CTAD, fold expressions, `<type_traits>` + `if constexpr` (`P2593`), C++20 `concept` / `requires` subsumption, and CRTP vs. `deducing this` | `templates-forwarding-and-variadics.md`, `concepts-type-traits-and-if-constexpr.md` |
| [`cpp-constexpr-and-compile-time-programming`](./skills/cpp-constexpr-and-compile-time-programming/SKILL.md) | `constexpr` vs. `consteval` vs. `constinit` (eliminating SIOF), C++23 `if consteval` vs. `is_constant_evaluated()` trap, transient `constexpr` `vector`/`string` baked into `.rodata` `std::array` LUTs | `constexpr-consteval-constinit-rules.md`, `compile-time-containers-and-lookup-tables.md` |
| [`cpp-iso-cpp23`](./skills/cpp-iso-cpp23/SKILL.md) | ISO/IEC 14882:2024 reference: `deducing this` + `forward_like`, `operator[i, j]`, `0uz`, `auto(x)`, `[[assume]]`, `<expected>` monadic ops, `<print>`, `<mdspan>`, `<flat_map>`, `ranges::to`, `out_ptr` trap, and `libc++`/`libstdc++`/`MSVC` shims | `cpp23-core-language-and-deducing-this.md`, `cpp23-stdlib-expected-mdspan-and-ranges.md`, `cpp23-toolchain-support-and-shims.md` |

### Tier 3 — Standard Library, Text/I/O, Error Handling & Concurrency

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-containers-iterators-and-ranges`](./skills/cpp-containers-iterators-and-ranges/SKILL.md) | Container selection (`vector` default, transparent heterogeneous `unordered_map` lookup, `flat_map`), iterator invalidation rules, `std::erase_if`, `<ranges>` projections, lazy `views::*` & `dangling` traps | `container-selection-lookup-and-invalidation.md`, `stl-algorithms-projections-and-ranges.md` |
| [`cpp-strings-io-and-filesystem`](./skills/cpp-strings-io-and-filesystem/SKILL.md) | `string` vs. non-null-terminated `string_view`, `resize_and_overwrite`, locale-free `<charconv>`, `<format>` & `<print>` custom formatters, `<fstream>`, `<filesystem>` UTF-8/non-throwing `error_code`, `<chrono>`, and `<random>` | `strings-string-view-and-charconv.md`, `format-print-filesystem-and-chrono.md` |
| [`cpp-error-handling-and-contracts`](./skills/cpp-error-handling-and-contracts/SKILL.md) | Exceptions vs. `std::expected` vs. `std::error_code` vs. `std::optional`, Abrahams Basic/Strong/Nothrow guarantees, `noexcept` rules, `ScopeExit`/`ScopeFail`, `extern "C"` exception firewalls, and `CERT FIO51-CPP` | `exception-safety-and-noexcept-boundaries.md`, `expected-error-code-and-contracts.md` |
| [`cpp-concurrency-atomics-and-coroutines`](./skills/cpp-concurrency-atomics-and-coroutines/SKILL.md) | `std::jthread` + `stop_token`, `scoped_lock`, `condition_variable` predicates, `latch`/`barrier`/`semaphore`, `atomic`/`atomic_ref` acquire-release ordering, `alignas(64)` false sharing, and C++20/23 coroutine frame lifetime traps | `jthread-locks-and-synchronization.md`, `atomics-memory-order-and-false-sharing.md`, `coroutines-frame-lifetimes-and-generators.md` |

### Tier 4 — Build Systems, Compilers, Portability & Performance

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-cmake-modules-and-project-architecture`](./skills/cpp-cmake-modules-and-project-architecture/SKILL.md) | Target-centric Modern CMake (`3.28+`), `CMakePresets.json`, pinned `vcpkg.json` manifests, header/ODR hygiene (`SF`), out-of-line `unique_ptr<Impl>` Pimpl, C++20/23 `FILE_SET CXX_MODULES` (`clang-scan-deps`), and `CTest`/GoogleTest | `modern-cmake-presets-and-vcpkg.md`, `cpp20-modules-headers-and-odr.md`, `project-layout-pimpl-and-googletest.md` |
| [`cpp-compilers-portability-and-msvc`](./skills/cpp-compilers-portability-and-msvc/SKILL.md) | GCC / Clang / MSVC (`v180`) flag translation (`/W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /utf-8`), `NOMINMAX`, SD-6 `<version>` macros, `-fvisibility=hidden` vs. `__declspec`, C-ABI Hourglass DLLs, SAL `/analyze`, and sanitizers/LLDB/GDB | `gcc-clang-msvc-flags-and-conformance.md`, `dll-visibility-abi-and-sal-analysis.md`, `sanitizers-lldb-gdb-and-diagnostics.md` |
| [`cpp-performance-and-low-level-memory`](./skills/cpp-performance-and-low-level-memory/SKILL.md) | Data-Oriented Design (SoA, hot/cold splitting), SBO, `<memory_resource>` (`pmr::monotonic_buffer_resource`, pool allocators), `std::bit_cast` strict-aliasing safety, and `construct_at`/`launder`/`start_lifetime_as` | `cache-locality-pmr-and-arenas.md`, `bit-cast-aliasing-and-object-lifetime.md` |

### Tier 5 — Security, Modernization & Code Review

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-secure-coding-and-hardening`](./skills/cpp-secure-coding-and-hardening/SKILL.md) | `_LIBCPP_HARDENING_MODE_FAST` / `_GLIBCXX_ASSERTIONS` / MSVC `/sdl`, OpenSSF (2026) flags (`_FORTIFY_SOURCE=3`, `-fstrict-flex-arrays=3`, `-fzero-call-used-regs`, CET/PAC+BTI, RELRO/PIE), SEI CERT C++ rules, `SecretBuffer`, `libFuzzer`, and SHA-pinned SBOMs | `openssf-compiler-stdlib-and-linker-hardening.md`, `cert-cpp-memory-lifetime-and-oop-rules.md`, `fuzzing-sanitizers-and-supply-chain-sbom.md` |
| [`cpp-core-guidelines-and-modernization`](./skills/cpp-core-guidelines-and-modernization/SKILL.md) | Core Guidelines philosophy (`P.1–P.13`), naming/layout (`NL`), debunking C++ myths (`NR`), GSL (`not_null`, `narrow`), and legacy C / C++98 -> C++20/23 refactoring playbooks (`CPL`, `App. B`) | `core-guidelines-philosophy-naming-and-myths.md`, `legacy-cpp98-and-c-style-modernization.md` |
| [`cpp-code-review`](./skills/cpp-code-review/SKILL.md) | Severity-tiered C++ PR & codebase audit workflow: mechanical compiler/sanitizer/`clang-tidy` gate + Blocker/High/Medium/Low review passes | `cpp-review-checklist-and-clang-tidy.md` |

### Tier 6 — Domain-Specific Systems, Numerics & Async Networking

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-embedded-and-realtime`](./skills/cpp-embedded-and-realtime/SKILL.md) | Freestanding & `-fno-exceptions -fno-rtti -fno-threadsafe-statics` C++, `P1152`-clean policy-typed `MmioReg` (`W1C` safety), link-time `operator new` poisoning, `StaticVector`, `consteval` Flash `.rodata` tables, and ISR-safe `SpscRing` | `mmio-volatile-isr-and-freestanding-cpp.md`, `deterministic-memory-no-rtti-and-rom-tables.md` |
| [`cpp-simd-and-linear-algebra`](./skills/cpp-simd-and-linear-algebra/SKILL.md) | LU/Cholesky/QR/SVD solver selection, C++23 `std::mdspan` (`layout_right`/`layout_left`) zero-copy CBLAS/LAPACK/Accelerate/OpenBLAS interop, `Eigen` `auto` lazy-proxy trap & `EIGEN_RUNTIME_NO_MALLOC`, SoA + `<arm_neon.h>`/`AVX2` FMA, and IEEE 754 Neumaier summation | `mdspan-eigen-and-blas-lapack-interop.md`, `simd-intrinsics-soa-and-ieee754-stability.md` |
| [`cpp-networking-and-async-io`](./skills/cpp-networking-and-async-io/SKILL.md) | `Boost.Asio` / standalone `Asio` C++20 `awaitable<T>` coroutines, per-session `strand` + single-writer channel pumps, `cancel_after` & `parallel_group`, `Boost.Beast` HTTP/1.1 & WebSocket smuggling/DoS defenses, TLS SNI, and POSIX `UniqueFd` `kqueue`/`epoll` | `asio-coroutines-strands-and-lifetimes.md`, `beast-http-websocket-and-posix-io.md` |

---

## Installation

### Project-Scoped (Shared via Version Control)
Copy or symlink all skills (or selected skills) into your repository's `.agents/skills/` directory:

```sh
mkdir -p /path/to/your-cpp-project/.agents/skills
cp -R skills/cpp-* /path/to/your-cpp-project/.agents/skills/
```

### Machine-Global (Available Across All Workspaces)
Symlink into your global agent configuration directory:

```sh
mkdir -p ~/.gemini/config/skills
ln -sfn "$(pwd)"/skills/cpp-* ~/.gemini/config/skills/
```

---

## Primary Sources & Attribution

Guidance across this collection is synthesized and verified against:
- **ISO/IEC 14882:2024 (`C++23`)** & **cppreference C++23** feature specifications
- **ISO C++ Core Guidelines** — Bjarne Stroustrup & Herb Sutter
- **OpenSSF Best Practices Working Group** — *Compiler Options Hardening Guide for C and C++* (2026)
- **CMU Software Engineering Institute (SEI)** — *SEI CERT C++ Coding Standard*
- **Microsoft Learn** — *Microsoft C++, C, and Assembler Documentation (`MSVC v180`)*
- **Ayman Alheraki** — *Modern C++ From Zero to Professional* (2026)
- **Bruce Eckel** — *Thinking in C++, 2nd Edition*

## License

Released under the [MIT License](./LICENSE).
