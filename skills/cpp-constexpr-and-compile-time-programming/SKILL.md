---
name: cpp-constexpr-and-compile-time-programming
description: >-
  Guides C++20/C++23 compile-time programming, constant evaluation, and zero-cost
  .rodata table generation: exact constexpr vs consteval vs constinit triad
  semantics, eliminating the Static Initialization Order Fiasco with constinit,
  C++23 if consteval (P1938) vs the if constexpr (std::is_constant_evaluated())
  bug, calling immediate consteval validators, transient constexpr dynamic
  allocations (std::vector, std::string, std::unique_ptr) baked into std::array,
  constexpr custom classes/destructors, static_assert invariants, and libc++
  constexpr <cmath> portability shims. Use when shifting work to compile time,
  building compile-time parsers/lookup tables, or fixing constant-evaluation errors.
---

# C++20/23 `constexpr`, `consteval`, `constinit` & Compile-Time Programming

Definitive constant-evaluation rules and `.rodata` table-generation idioms distilled from **ISO C++ Core Guidelines (`Con.5`, `Per.11`, `T.123`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 38), **`cpp23m`** (`10.04`, `12.05`), and **cppreference C++20/C++23**, verified against Apple Clang 21 (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-constexpr-and-compile-time-programming`** for `constexpr`/`consteval`/`constinit`, `if consteval`, transient compile-time heap containers, and `.rodata` lookup tables. Use **`cpp-templates-concepts-and-metaprogramming`** for template deduction, forwarding references, variadic folds, and `<concepts>`, **`cpp-iso-cpp23`** for broader C++23 language/library features, and **`cpp-performance-and-low-level-memory`** for runtime cache layout and arenas.

## Critical Compile-Time Rules & Constant-Evaluation Gotchas

### 1. Exact Triad Semantics: `constexpr` vs. `consteval` vs. `constinit`
- **`constexpr` functions are *dual-mode*, NOT forced compile-time (`T.123`):** Marking a function `constexpr` (implicitly `inline`—keep definitions in headers or module interfaces!) only makes it *eligible* for constant evaluation. Calling `int y = compute(x);` runs **at runtime** unless the result initializes a `constexpr`/`constinit` variable, `static_assert`, array bound, or template non-type argument!
- **`constexpr` objects are compile-time initialized AND `const` (`Con.5`):** For large lookup tables inside functions, always write **`static constexpr`**, not local `constexpr`, so the array resides once in `.rodata` instead of copying onto every stack frame.
- **`consteval` immediate functions guarantee compile-time execution:** Every call to a `consteval` function must produce a compile-time constant or fail compilation—zero runtime symbol is emitted. Throw an exception (`throw std::out_of_range("...");`) inside an untaken branch of a `consteval` validator to surface descriptive compile-time domain/format errors!

### 2. Eliminate the Static Initialization Order Fiasco with `constinit`
- **`constinit` = compile-time init + runtime mutability:** Applies exclusively to `static` or `thread_local` variables (`constinit uint64_t g_seed = splitmix64(42);`, `thread_local constinit int t_depth = 0;`).
- Unlike `constexpr`, `constinit` **does not imply `const`** and does not require a `constexpr` destructor—it guarantees static zero/constant initialization before *any* dynamic constructor runs across translation units (**eliminating SIOF** and removing hidden TLS guard branches on `thread_local` reads!).

### 3. C++23 `if consteval` (`P1938`) vs. The `is_constant_evaluated()` Trap
- **NEVER write `if constexpr (std::is_constant_evaluated())`:** Because an `if constexpr` condition is *itself* manifestly constant-evaluated, `std::is_constant_evaluated()` **always returns `true`**, silently deleting your fast `else` runtime branch!
- **Prefer C++23 `if consteval { ... } else { ... }` (and `if !consteval`):** Written **without parentheses** and **with mandatory braces `{}`**, `if consteval` prevents the `if constexpr` bug *and* establishes an immediate context—allowing you to **call `consteval` functions directly inside `if consteval { ... }`** (which was illegal inside C++20 `if (std::is_constant_evaluated())`!).

### 4. Transient `constexpr` Heap Allocations (`vector`, `string`, `unique_ptr`)
- **Heap allocations cannot cross the compile-time/runtime boundary:** C++20 supports `constexpr std::vector` and `std::string` (`__cpp_constexpr_dynamic_alloc`), and C++23 adds `constexpr std::unique_ptr` (`P2273`), `std::bitset` (`P2417`), and integral `std::to_chars`/`std::from_chars` (`P2291`)—but **every dynamic allocation must be freed before constant evaluation ends** (`constexpr std::vector<int> v{1, 2};` is ill-formed!).
- **Two-phase `.rodata` bake pattern:** Build, sort, and deduplicate inside a `constexpr` helper returning `std::vector<T>`; invoke `constexpr std::size_t N = builder().size();` in pass 1 to size `std::array<T, N>`, then copy `builder()` into `std::array<T, N>` in pass 2 (note: `builder` must be `constexpr` or a stateless lambda `[]{}`, not `consteval`, if passed as `template <auto Builder>`).

### 5. `constexpr` Classes, C++23 Relaxations & `libc++` `<cmath>` Portability
- **Literal custom types (`cpp23m` `12.05`):** Provide `constexpr` constructors and a `constexpr` destructor (`constexpr ~T() noexcept = default;`). Non-`constexpr` member functions (e.g., I/O) may coexist on the same class.
- **C++23 constant-evaluation relaxations (`P2647R1`, `P2242R3`, `P2564R3`):** `static constexpr` local lookup tables are now legal inside `constexpr` functions (`P2647`), non-literal variables/labels may appear in unreached runtime branches (`P2242`), and `constexpr` functions calling `consteval` helpers escalate cleanly (`P2564`).
- **Enforce layout and table invariants with `static_assert`:** Pair every compile-time table or wire struct with `static_assert` boundary checks; under C++23 `P1401R5`, narrowing conversions to `bool` inside `static_assert` are ill-formed—always write explicit comparisons (`static_assert(sizeof(T) > 0);`).
- **`libc++` `constexpr <cmath>` gap:** Even under `-std=c++23`, Apple Clang 21 (`libc++` 220106) has **not** implemented `P0533R9` (`__cpp_lib_constexpr_cmath` is undefined; `std::abs(-3.5)` and `std::sqrt(2.0)` fail in `constexpr`!). Dispatch via `if consteval` to pure arithmetic/Newton-Raphson at compile time and `<cmath>` in `else`.

## Build & Verification Commands

```sh
# Clang / Apple Clang: C++23 build with raised constant-interpreter step limit for large LUTs
clang++ -std=c++23 -O2 -fconstexpr-steps=10000000 -Wall -Wextra -Wpedantic app.cpp -o app

# GCC: C++23 build with raised operation and loop limits for heavy compile-time table generation
g++ -std=c++23 -O2 -fconstexpr-ops-limit=67108864 -fconstexpr-loop-limit=1048576 -Wall -Wextra -Wpedantic app.cpp -o app
```

## References
- [`constexpr`, `consteval`, `constinit` & `if consteval` Rules](./references/constexpr-consteval-constinit-rules.md) — Complete specifier comparison matrix, SIOF-proof `constinit` globals/TLS, `if consteval` dispatch, literal classes, and `libc++`/`libstdc++`/`MSVC` `<cmath>` portability.
- [Compile-Time Containers, `.rodata` Lookup Tables & `static_assert`](./references/compile-time-containers-and-lookup-tables.md) — Transient `constexpr std::vector`/`std::unique_ptr`/`from_chars` rules, two-phase `bake_to_array` idiom, CRC-32C `.rodata` generator, and compile-time budget flags.
