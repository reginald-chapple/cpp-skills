---
name: cpp-types-expressions-and-control-flow
description: >-
  Guides C++20/23 fundamental types, initialization, type deduction, expressions,
  scoped enumerations, three-way comparison, and control-flow idioms: <cstdint>
  fixed-width integers, std::byte, C++23 uz/z literals, <stdfloat> portability
  guards, {} direct-list initialization vs () initializer_list hijack, mixed
  signed/unsigned safety via std::cmp_less and std::in_range (<utility>), auto
  and decltype(auto) deduction traps, enum class with std::to_underlying, C++17
  evaluation order vs unsequenced argument UB, <compare> <=> spaceship with
  defaulted operator==, structured bindings, and C++20/23 init-statement and
  range-for temporary lifetime rules (ES.11, ES.23, ES.43, ES.100-ES.107, Enum.3).
  Use when writing, reviewing, or debugging foundational C++20/23 code, narrowing
  or sign-conversion bugs, initialization surprises, or custom comparison logic.
---

# C++20/23 Types, Initialization, Expressions & Control Flow

Foundational C++20/23 language semantics and silent-UB defenses distilled from the **C++ Core Guidelines (`ES`, `Con`, `Enum`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 4–6)**, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 3, 8)**, verified under Clang (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-types-expressions-and-control-flow`** for fundamental types, `{}` vs. `()`, `auto`/`decltype(auto)`, `enum class`, `<=>`, evaluation order, and control flow. Use **`cpp-constexpr-and-compile-time-programming`** for `consteval`/`constinit` metaprogramming, **`cpp-functions-interfaces-and-lambdas`** for callables and parameter conventions, and **`cpp-iso-cpp23`** for a dedicated C++23 migration catalog.

## Critical Language Rules & Silent-UB Traps

### 1. Fixed-Width Integers, `std::byte`, `uz`/`z` Literals & `<stdfloat>` Portability
- **Exact widths & signedness (`<cstdint>`, `<cstddef>`):** Plain `char` signedness is implementation-defined (`signed` on x86_64 macOS/Linux, `unsigned` on ARM64 Linux!). Use `char` / `char8_t` strictly for text, `std::byte` for raw octets/bitmasks (no accidental arithmetic promotion), and `std::int32_t` / `std::uint64_t` for wire/ABI layouts.
- **C++23 `size_t` literals:** Prefer `0uz` (`std::size_t`) and `0z` (signed `std::size_t`) in loop counters and `std::max(len, 1uz)` template calls so template deduction never clashes between `int` and `std::size_t`.
- **`<stdfloat>` libc++ portability trap:** C++23 extended floating-point types (`std::float16_t`, `std::float64_t`, `std::bfloat16_t`) are **absent in Apple Clang 21 `libc++`** (`__has_include(<stdfloat>) == 0`). Always guard `#include <stdfloat>` with `#if __has_include(<stdfloat>)` and fall back to `float`/`double` verified via `std::numeric_limits<double>::is_iec559`.

### 2. `{}` Direct-List Init vs. `()` & the `std::initializer_list` Hijack (`ES.23`, `ES.64`)
- **Default to `{}` initialization:** `int count{};` value-initializes to `0` (`ES.20`), rejects lossy narrowing at compile time (`int x{2.9};` is ill-formed, `ES.46`), and eliminates the Most Vexing Parse (`Widget w();` declares a function, whereas `Widget w{};` constructs an object).
- **The `std::initializer_list` hijack exception:** Whenever a type defines a `std::initializer_list<U>` constructor, `{}` **strongly prefers** that overload unless narrowing fails:
  - `std::vector<int>{5, 2}` constructs **2 elements** (`[5, 2]`), whereas `std::vector<int>(5, 2)` constructs **5 elements** (`[2, 2, 2, 2, 2]`).
  - Inside generic factory templates (`make<T>(args...)`), use direct initialization `T(std::forward<Args>(args)...)` unless aggregate/brace construction is explicitly intended.

### 3. Signed/Unsigned Hazards & `<utility>` Safe Comparisons (`ES.100–ES.107`)
- **Mixed signedness silently wraps:** Under usual arithmetic conversions, `-1 < 1u` and `-1L < 1uz` evaluate to **`false`** because `-1` converts modulo `2^N` to `UINT_MAX`/`SIZE_MAX`!
- **Core Guidelines arithmetic discipline:** Use signed integers (`int`, `std::int64_t`, `std::ptrdiff_t`, `std::ssize(c)`) for quantities and subscript math (`ES.102`, `ES.106`, `ES.107`); reserve `unsigned` strictly for bit manipulation and modular arithmetic (`ES.101`).
- **Mathematically exact `<utility>` helpers (C++20):** At API boundaries mixing `int`/`long` with `std::size_t`/`uint32_t`, always use `std::cmp_less(a, b)`, `std::cmp_equal(a, b)`, and `std::in_range<TargetInt>(val)` before `static_cast<TargetInt>(val)`.

### 4. `auto` / `decltype(auto)` Traps, `enum class` & `std::to_underlying` (`ES.11`, `Enum.3`)
- **`auto` deduction rules:** Plain `auto` strips top-level `const` and `&` (`auto v = obj.heavy_vec();` deep-copies!). Bind read-only views with `const auto&`, mutating aliases with `auto&`, and forwarding references with `auto&&`. Never write `auto x = {1};` when you want `int`—copy-list-init deduces `std::initializer_list<int>`, whereas direct `auto x{1};` deduces `int`.
- **Lethal `decltype(auto)` parenthesization trap:** `decltype(x)` is `T`, whereas `decltype((x))` on an lvalue expression `(x)` is **`T&`**! Writing `decltype(auto) fn() { int x = 0; return (x); }` returns a **dangling `int&`** to a dead stack frame.
- **Scoped enumerations (`Enum.3`, `Enum.7`):** Prefer `enum class Mode : std::uint8_t`, import enumerators locally with C++20 `using enum Mode;`, and convert to integers via C++23 `std::to_underlying(e)` (`<utility>`) rather than brittle hardcoded `static_cast<int>(e)`.

### 5. Evaluation Order, `<compare>` `<=>` & Control-Flow Lifetime (`ES.43`, `P2718`)
- **C++17 evaluation order vs. argument UB:** C++17 sequences `a.b`, `a->b`, `a[b]`, `a << b`, and `a >> b` left-to-right, and `a = b` right-to-left, **but function argument evaluation `f(g(), h())` remains indeterminately sequenced** (`ES.44`), and `f(i++, i++)` is still **Undefined Behavior**!
- **`<=>` and `operator==` split (`<compare>`):** `auto operator<=>(const T&) const = default;` synthesizes `==`, `!=`, `<`, `<=`, `>`, `>=`. However, writing a **custom** `operator<=>` does **not** synthesize `operator==` (so containers can keep `O(1)` `.size()` fast-rejects); always define `operator==` alongside custom `operator<=>`. Remember floating-point `NaN <=> x` yields `std::partial_ordering::unordered`.
- **Init-statements & range-`for` temporary lifetime:** Scope map lookups via `if (auto [it, ok] = m.try_emplace(k, v); ok)` (`ES.6`). In C++11–C++20, `for (auto& x : get_batch().items_ref())` suffered **dangling-reference UB** because `get_batch()` died before iteration; C++23 (`P2718R0`) extends all temporaries in the range expression, or write `for (auto b = get_batch(); const auto& x : b.items_ref())` for 100% C++20/23 portability.

## Build & Verification Commands

```sh
# Strict C++23 build catching implicit narrowing, sign mismatches, and shadowing
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wshadow main.cpp -o app

# Runtime UndefinedBehaviorSanitizer + AddressSanitizer check
clang++ -std=c++23 -g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra main.cpp -o app_san && ./app_san
```

## References
- [Initialization, Fundamental Types, Narrowing & Deduction Traps](./references/initialization-types-and-narrowing.md) — `<cstdint>`/`std::byte`/`<stdfloat>` shims, `{}` vs. `()` decision table, `std::cmp_*`/`std::in_range`, and `auto`/`decltype(auto)` rules.
- [Evaluation Order, Scoped Enums, `<=>` Spaceship & Modern Control Flow](./references/expressions-enums-and-spaceship.md) — C++17 sequencing matrix, `enum class` + `std::to_underlying` bitmasks, `<compare>` categories, structured bindings, and `P2718` range-`for` lifetimes.
