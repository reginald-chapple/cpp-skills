---
name: cpp-iso-cpp23
description: >-
  Guides ISO/IEC 14882:2024 (C++23) programming, systems design, and C++20-to-C++23
  migration: explicit object parameters (deducing this + std::forward_like),
  multidimensional operator[i, j, k], static operator()/operator[], if consteval,
  0uz/0z literals, auto(x) decay-copy, [[assume(expr)]], range-for temporary
  lifetime extension (P2718), <expected> monadic pipelines, <print>, <mdspan>,
  <flat_map>/<flat_set>, C++23 std::views::* + std::ranges::to, std::out_ptr,
  std::move_only_function, std::start_lifetime_as, and libc++/libstdc++/MSVC
  fallback shims. Use when writing or reviewing -std=c++23 (/std:c++latest) code,
  migrating from C++20, or debugging C++23 compiler vs. stdlib portability gaps.
---

# ISO C++23 (`ISO/IEC 14882:2024`) Language, Library & Portability Idioms

Definitive ISO C++23 reference and cross-toolchain portability patterns distilled from **cppreference C++23 (`ISO/IEC 14882:2024`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 22.6, 37–39), and **Microsoft C++ (`MSVC v180`)**, empirically verified against Apple Clang 21 (`libc++` `220106`, `-std=c++23`).

> **Scope Distinction:** Use **`cpp-iso-cpp23`** whenever targeting `-std=c++23` (`__cplusplus == 202302L`), C++23 core features (`deducing this`, `operator[i, j]`, `if consteval`, `[[assume]]`), new headers (`<expected>`, `<print>`, `<mdspan>`, `<flat_map>`), or `libc++`/`libstdc++`/`MSVC` feature-test shims. Use **`cpp-templates-concepts-and-metaprogramming`** for `<concepts>`/deduction depth, **`cpp-constexpr-and-compile-time-programming`** for `.rodata` compile-time LUTs, and **`cpp-containers-iterators-and-ranges`** or **`cpp-error-handling-and-contracts`** for general STL/error architecture.

## Critical ISO C++23 Rules & Portability Gotchas

### 1. Explicit Object Parameter (`deducing this`), `operator[i, j]` & `static` Callables
- **Collapse 4x `&`/`const&`/`&&`/`const&&` overloads into one (`P0847`, `P2445`):** Write `template <typename Self> constexpr decltype(auto) get(this Self&& self) noexcept { return std::forward_like<Self>(self.m_); }`—`std::forward_like<Self>` propagates both `const` qualification and lvalue/rvalue category of `Self` onto member subobjects!
- **Boilerplate-free mixins & recursive lambdas:** Explicit `this` eliminates CRTP `<Derived>` base parameters (`struct Mixin { void run(this auto&& self); }`) and enables zero-allocation recursive lambdas (`[](this auto self, int n) -> int { ... }`) without `std::function`.
- **Multidimensional `operator[i, j, k]` (`P2128`) & `static operator()`/`[]` (`P1169`, `P2589`):** Replace custom `at(i, j)` or `operator()(i, j)` matrix accessors with `operator[](std::size_t r, std::size_t c)`. Mark stateless function objects and lambdas `static` (`static constexpr bool operator()(...)` / `[]() static { ... }`) so calls pass no dummy `this` register.

### 2. `if consteval`, `0uz`, `auto(x)`, `[[assume]]` & Range-`for` Lifetime (`P2718`)
- **`0uz` / `0z` size literals (`P0330`) & `auto(x)` decay-copy (`P0849`):** Write `for (auto i = 0uz; i < v.size(); ++i)` to eliminate signed/unsigned warnings, and `std::erase(v, auto(v.front()))` so `auto(v.front())` materializes an unaliased prvalue copy before elements shift!
- **`[[assume(expr)]]` (`P1774`) is an optimizer promise, NOT an assertion:** `expr` is **never evaluated** (side effects inside `[[assume(++i > 0)]]` vanish!) and **if `expr` is `false` at runtime, the entire program has immediate Undefined Behavior**—reserve exclusively for hot SIMD/loop alignment bounds you have already proven!
- **Range-`for` temporary lifetime fix (`P2718`):** In C++20, chained temporaries in `for (auto& x : make_temp().items())` died *before* the loop body (dangling UB!); C++23 (`__cpp_range_based_for >= 202211L`) extends all temporaries in the range initializer across the full loop.

### 3. Flagship C++23 Library (`<expected>`, `<print>`, `<mdspan>`, `<flat_map>`, `ranges::to`)
- **Value-or-error pipelines (`<expected>`, `P0323`, `P2505`):** Return `std::expected<T, Err>` (`std::unexpected(Err::Bad)`) and chain `.and_then`, `.transform`, `.or_else`, and `.transform_error` (also added to `std::optional` in `P0798`).
- **Formatted I/O (`<print>`, `P2093`, `P2286`):** Prefer `std::println("vec = {}", vec);` over `<iostream>`—formats ranges/tuples directly with `{:?}` debug escaping and avoids locale/`std::endl` stream overhead.
- **Zero-overhead tensors & contiguous maps:** Use `std::mdspan<const double, std::dextents<size_t, 2>>` (`<mdspan>`, `layout_right`/`layout_left`) for non-owning 2D/3D views, `<flat_map>`/`<flat_set>` for sorted cache-local lookup tables, and `| std::ranges::to<std::vector>()` (`P1206`) to materialize views.

### 4. Compiler vs. Standard Library Split (`libc++` vs. `libstdc++` vs. `MSVC`) & `out_ptr` Trap
- **`__cplusplus == 202302L` proves *compiler* parsing, NOT standard library completeness!** (On MSVC, always pass `/Zc:__cplusplus` so `__cplusplus` is not stuck at `199711L`.)
  - **Empirically absent in Apple Clang 21 (`libc++` `220106`, `-std=c++23`):** Headers `<spanstream>`, `<stacktrace>`, `<generator>`, and `<stdfloat>` are **missing** (`__has_include == 0`), and `std::move_only_function`, `std::start_lifetime_as`, `std::views::enumerate`, `views::chunk`, `views::slide`, `views::stride`, `views::cartesian_product`, `views::as_const`, and `constexpr <cmath>` are **unimplemented**! Always guard with `<version>` `__cpp_lib_*` macros and shims (e.g., `views::zip(views::iota(0td), rng)` for `enumerate`).
- **Deadly `std::out_ptr(h)` full-expression trap (`P1132`):** `out_ptr_t` writes the C `T**` handle into `h.reset(...)` inside **`~out_ptr_t()` at the semicolon `;`**! Writing `if (c_open(std::out_ptr(h)) == 0 && *h)` dereferences a **null `h`** before `~out_ptr_t()` runs—always split with an init-statement semicolon: `if (int rc = c_open(std::out_ptr(h)); rc == 0 && *h)`.

### 5. Breaking C++23 Removals & Deprecations (`P2166`, `P1413`, `P2128`)
- **`std::string(nullptr)` & `std::string_view(nullptr)` are deleted (`P2166R1`):** Passing `nullptr` (or `0` literal matching `nullptr_t`) is now a compile error instead of instant runtime UB (passing a null `const char*` variable remains runtime UB—check pointers first!).
- **`std::aligned_storage` & `std::aligned_union` are deprecated (`P1413R3`):** Replace broken `aligned_storage_t<sizeof(T), alignof(T)>` structs with **`alignas(T) std::byte buf[sizeof(T)];`** + `std::construct_at` / `std::launder` / `std::destroy_at`.

## Build & Verification Commands

```sh
# Strict ISO C++23 build (Clang / GCC); on MSVC use: cl /std:c++latest /Zc:__cplusplus /W4 /EHsc
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wconversion -Wshadow app.cpp -o app

# Audit C++23 lifetimes (P2718, out_ptr, [[assume]]) under AddressSanitizer + UBSan
clang++ -std=c++23 -g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra app.cpp -o app_san
```

## References
- [ISO C++23 Core Language & `deducing this` Idioms](./references/cpp23-core-language-and-deducing-this.md) — Explicit object parameters (`P0847`) + `std::forward_like`, `operator[i, j]`, `static` callables, `0uz`, `auto(x)`, `[[assume]]`, `P2718` range-`for`, and C++23 removals.
- [C++23 Standard Library: `<expected>`, `<mdspan>`, `<print>`, `<flat_map>` & Ranges](./references/cpp23-stdlib-expected-mdspan-and-ranges.md) — Monadic `expected`/`optional`, `mdspan` layouts, `flat_map`, C++23 `views::*` + `ranges::to`, `out_ptr` lifetime rules, and `resize_and_overwrite`.
- [C++23 Toolchain Support Matrix (`libc++` / `libstdc++` / `MSVC`) & Portable Shims](./references/cpp23-toolchain-support-and-shims.md) — Empirically verified Apple Clang 21 (`libc++` 22) vs GCC 14+ vs MSVC `v180` matrix, `cpp23_compat.hpp` fallback shims (`enumerate`, `MoveOnlyFn`, `read_implicit_wire`), and `aligned_storage` replacement.
