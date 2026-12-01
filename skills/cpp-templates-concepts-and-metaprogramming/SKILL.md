---
name: cpp-templates-concepts-and-metaprogramming
description: >-
  Guides C++20/C++23 generic programming, template deduction, concepts, and
  compile-time metaprogramming: function/class/variable/alias templates, CTAD
  and custom deduction guides, std::type_identity_t non-deduced contexts,
  forwarding references (T&& + std::forward<T>) vs concrete rvalue references,
  greedy forwarding constructor hijack guards, variadic parameter packs and fold
  expressions, <concepts> requires clauses and atomic subsumption, <type_traits>
  (std::remove_cvref_t, std::is_trivially_copyable_v), if constexpr with P2593
  static_assert(false), and CRTP vs C++23 deducing this. Use when designing
  type-safe generic libraries, constraining templates, or debugging deduction/SFINAE errors.
---

# C++20/23 Templates, Concepts & Generic Metaprogramming

Definitive generic programming rules and deduction idioms distilled from **ISO C++ Core Guidelines (`T: Templates and generic programming`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 23–25), **Eckel's *Thinking in C++*** (Ch. 16), and **cppreference C++20/C++23**, verified under Clang (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-templates-concepts-and-metaprogramming`** for templates, CTAD, forwarding references, variadic folds, `<concepts>`, `<type_traits>`, `if constexpr`, and CRTP mixins. Use **`cpp-constexpr-and-compile-time-programming`** for `constexpr`/`consteval`/`constinit` evaluation rules and compile-time lookup tables, **`cpp-classes-oop-and-design-patterns`** for virtual polymorphism and OOP hierarchies, and **`cpp-iso-cpp23`** for full `ISO/IEC 14882:2024` language/stdlib portability.

## Critical Generic Programming Rules & Deduction Traps

### 1. Templates, Aliases, Variable Templates & CTAD Deduction Guides
- **Prefer alias (`_t`) and variable (`_v`) templates (`T.42`, `T.43`, `T.142`):** Expose `using value_t = ...;` and `inline constexpr bool is_wire_safe_v = ...;` instead of `typedef` or `::value` boilerplate.
- **Never specialize function templates (`T.144`):** Function template specializations do not participate in overload resolution cleanly and bind unexpectedly after overloads; use **constrained overloads** (`requires`) or class template partial specialization instead.
- **Block unwanted deduction with `std::type_identity_t<T>`:** In `lerp(T a, T b, std::type_identity_t<T> t)`, `T` is deduced solely from `(a, b)`, so `lerp(0.0, 10.0, 0.5f)` promotes `0.5f` to `double` instead of failing deduction with conflicting `double` vs `float`.
- **Audit CTAD for pointer/view decay:** Write explicit deduction guides (e.g., `Packet(const char*) -> Packet<std::string>;`) whenever implicit CTAD from string literals or arrays would deduce a dangling `const char*`.

### 2. Forwarding References (`T&&`) vs. Rvalue References & Constructor Hijack
- **`T&&` is a forwarding reference ONLY when `T` is deduced in *that* call:**
  - `template <typename T> void f(T&& x)` and `auto&& x = expr;` are forwarding references (`T` deduces as `U&` for lvalues and `U` for rvalues; forward with `std::forward<T>(x)`).
  - `void push(std::vector<T>&& v)`, `const T&&`, and `void set(T&& v)` inside `template <typename T> class Slot` (where `T` was already fixed at class instantiation!) are **concrete rvalue references**—use `std::move(v)`, never `std::forward<T>(v)`.
- **Greedy forwarding constructor hijack trap (`T.47`):** An unconstrained `template <typename U> Widget(U&&)` is a **better overload match** for a non-`const` lvalue `Widget w; Widget w2(w);` (`U = Widget&`, exact match) than `Widget(const Widget&)` (adds `const`)! Always constrain forwarding constructors with `requires (!std::derived_from<std::remove_cvref_t<U>, Widget>) && std::constructible_from<Member, U>`.

### 3. Variadic Parameter Packs & C++17 Fold Expressions
- **Replace recursive pack unpacking with fold expressions:** Use `sizeof...(Args)` for pack arity and unary comma folds `(dst.push_back(std::forward<Args>(args)), ...);` for strictly sequenced left-to-right side effects.
- **Prefer binary left folds `(init op ... op args)` over unary folds `(args op ...)`:** Only `&&` (`true`), `||` (`false`), and `,` (`void()`) have built-in empty-pack values for unary folds—`(args + ...)` **fails to compile on an empty pack**, whereas `(std::size_t{0} + ... + args)` evaluates cleanly to `0` and associates left-to-right (`((0 + a) + b) + c`), which is also mandatory for `std::cout << ... << args`.

### 4. C++20 `<concepts>`, Compound Requirements & Subsumption
- **Constrain every template with semantic `<concepts>` (`T.10`, `T.11`, `T.20`):** Prefer standard concepts (`std::integral`, `std::floating_point`, `std::same_as`, `std::derived_from`, `std::invocable`, `std::ranges::contiguous_range`) over raw SFINAE (`std::enable_if_t`).
- **Compound requirement return-type trap:** Inside `requires(const H& h, const K& k) { { h(k) } noexcept -> std::convertible_to<std::size_t>; }`, the token after `->` **must be a concept** (`std::same_as<R>` or `std::convertible_to<R>`)—writing a concrete type `{ h(k) } -> std::size_t;` is a syntax error!
- **Atomic constraint subsumption:** Compiler partial ordering only decomposes **named `concept` definitions** (`&&`/`||` trees of atomic constraints)—it **never** peers inside `constexpr bool` traits (`std::is_integral_v<T>`). Define refined concepts (`concept ContiguousByteBuf = ByteBuf<R> && std::ranges::contiguous_range<R>;`) so overloads order unambiguously without `!` negation hacks (`T.25`).

### 5. `<type_traits>`, `if constexpr` (`P2593R1`) & CRTP vs. C++23 `deducing this`
- **Strip references and qualifiers first:** Inspect `using U = std::remove_cvref_t<T>;` before querying `std::is_integral_v<U>`, `std::is_scoped_enum_v<U>`, or `std::is_trivially_copyable_v<U>`—otherwise `T = const int&` evaluates `std::is_integral_v<const int&>` as **`false`**!
- **`if constexpr` exhaustive `else` diagnostics:** C++23 DR `P2593R1` (`__cpp_static_assert >= 202306L`, GCC 13+, Clang 17+, Apple Clang 16+, MSVC 19.40+) legalizes `static_assert(false, "...");` directly in uninstantiated `if constexpr` branches; use `always_false_v<T>` only when targeting older C++17/20 compilers.
- **CRTP vs. C++23 explicit object parameter:** In C++20 CRTP (`class Base<Derived>`), make `Base()` `private` and `friend Derived;` to block `class Wrong : Base<Other>`. In C++23 (`P0847`), replace CRTP mixins with `template <typename Self> constexpr decltype(auto) fn(this Self&& self)`—zero `<Derived>` base parameter or `static_cast`.

## Build & Verification Commands

```sh
# Compile generic C++23 code with full concept/template diagnostics and warning hygiene
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wconversion -ftemplate-backtrace-limit=16 app.cpp -o app
```

## References
- [Templates, CTAD, Forwarding References, Variadic Folds & CRTP](./references/templates-forwarding-and-variadics.md) — Deduction rules, `std::type_identity_t`, hijack-safe forwarding constructors, binary vs unary fold tables, and CRTP vs C++23 `deducing this`.
- [C++20 Concepts, Subsumption, `<type_traits>` & `if constexpr`](./references/concepts-type-traits-and-if-constexpr.md) — `<concepts>` catalog, compound `requires` syntax, atomic constraint subsumption proofs, `remove_cvref_t` traps, and `P2593R1` `if constexpr` dispatch.
