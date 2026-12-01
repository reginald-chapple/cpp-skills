---
name: cpp-functions-interfaces-and-lambdas
description: >-
  Guides C++20/23 function signatures, API boundary design, overload resolution,
  attributes, lambda expressions, and callable wrappers: Core Guidelines parameter
  passing (by-value vs const T&, std::string_view, std::span, sink T + std::move,
  returning structs/std::expected over out-parameters), const char*-to-bool
  overload hijacks, designated-initializer option structs, [[nodiscard("reason")]]
  and [[maybe_unused]]/[[likely]], lambda capture lifetime safety (dangling [&],
  [=, this] vs [*this], init-captures, C++20 template lambdas, C++23 recursive
  this auto&& self), and std::invocable vs std::function vs std::move_only_function
  (F.15-F.24, F.43-F.54, I.4, I.13, I.24). Use when designing C++ APIs, choosing
  parameter/return types, debugging dangling lambdas, or selecting callable types.
---

# C++20/23 Functions, API Boundaries, Lambdas & Callables

Modern C++ interface and callable engineering distilled from the **C++ Core Guidelines (`I`, `F`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 8, 26)**, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 7, 9)**, verified under Clang (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-functions-interfaces-and-lambdas`** for parameter/return conventions, overload safety, attributes, lambdas, and callable wrappers. Use **`cpp-raii-move-semantics-and-smart-pointers`** for smart-pointer ownership and move constructors, **`cpp-templates-concepts-and-metaprogramming`** for advanced Concept hierarchies, and **`cpp-error-handling-and-contracts`** for exception/`std::expected` architecture.

## Critical Interface & Callable Rules

### 1. Core Guidelines Parameter-Passing & Return Matrix (`F.15–F.21`, `F.48–F.49`, `F.60`)
- **In-only cheap types (`<= 2–3` machine words, `TriviallyCopyable`):** Pass **by value** (`int`, `double`, pointers, `std::string_view`, `std::span<const T>`, tiny `Vec2` structs) so values stay in registers without pointer-aliasing reloads (`F.16`).
- **In-only heavy types:** Pass by **`const T&`** (`F.16`); if "no argument" is valid, pass **`const T*`** (`nullptr` allowed) rather than `const T&` (`F.60`).
- **Sink ("will-store") parameters:** Pass cheap-to-move owned types (`std::string`, `std::vector`) **by value `T` and `std::move` into storage** (1 move for rvalues, 1 copy + 1 move for lvalues); use `const T&` + `T&&` overloads (`F.18`) only when moving `T` itself is costly or zero extra moves is measured-critical.
- **Outputs (`F.20`, `F.21`):** Return structs, `std::optional<T>`, or `std::expected<T, E>` by value instead of out-parameters (except hot-loop buffer capacity reuse). **Never** `return const T;` (`F.49`, silently disables move semantics!) or `return std::move(local);` (`F.48`, breaks NRVO!).

### 2. `std::string_view` & `std::span` View Boundaries (`F.24`, `F.43`, `I.13`)
- **Ban `(const T* ptr, size_t len)` pairs (`I.13`):** Accept `std::span<const T>` (read-only) or `std::span<T>` (in-place mutation) **by value** (`F.24`).
- **Two `std::string_view` traps:**
  1. **Not null-terminated:** Never pass `sv.data()` to C APIs expecting `const char*` (`fopen`, `printf("%s")`); materialize a `std::string` or pass explicit length `static_cast<int>(sv.size())`.
  2. **Lifetime blindness (`F.43`):** Returning `std::string_view` or `std::span` referencing a function-local or temporary container causes immediate use-after-free UB.

### 3. Overload Hijacks & Strong API Signatures (`I.4`, `I.24`, `F.51`)
- **Defeat silent `"literal"` -> `bool` hijacks:** Overloading `f(bool)` alongside `f(std::string)` **or even `f(std::string_view)`** routes `f("enabled")` to **`f(bool)` (`true`)**, because `const char[N]` -> `const char*` -> `bool` is a Standard Conversion whereas `std::string_view` is a User-Defined Conversion! Constrain `bool` overloads via `template <std::same_as<bool> B> void f(B)`.
- **Eliminate positional transposition bugs (`I.24`):** Replace adjacent `bool`/`int` parameters (`connect("db", 5432, true, false)`) with strongly typed enums or C++20 designated-initializer option structs (`connect({.host = "db", .port = 5432, .tls = true})`).
- **Default arguments (`F.51` vs. `C.140`):** Prefer default arguments over wrapper overloads on non-virtual functions, **never** on `virtual` functions (default arguments bind statically to the static pointer/reference type!).

### 4. Lambda Capture Lifetimes, `[*this]` & C++23 `this auto&&` (`F.50–F.54`)
- **Local vs. detached capture rule (`F.52`, `F.53`):** `[&]` is ideal for synchronous STL/Ranges calls (`std::ranges::count_if`), **fatal UB** when stored on the heap, returned, queued to a thread pool, or registered as an event callback! Use explicit value/init captures (`[id, tok = std::move(tok)]`).
- **Deprecated `[=]` with `this` (`F.54`):** Inside member functions, `[=]` captures the raw `this` pointer—**not** a copy of the object (deprecated in C++20 `-Wdeprecated-this-capture`). Write `[=, this]` when `this` guaranteedly outlives the lambda, or **`[*this]`** to snapshot an independent value copy!
- **Modern C++20/23 lambda forms:** Use template heads `[]<typename T>(std::span<const T> s)` over `auto` + `decltype` noise, and C++23 explicit object parameters **`[](this auto&& self, int n) -> int`** for zero-overhead recursive lambdas without `std::function`.

### 5. Callable Selection & Standard Attributes (`[[nodiscard]]`, `[[likely]]`)
- **Pick the lightest callable abstraction:**
  - Non-stored parameter: `template <std::invocable<int> Fn> void run(Fn&& fn)` (inlined, zero allocation, supports move-only captures).
  - Stored copyable callback: `std::function<R(Args...)>` (heap-allocates beyond ~16–32B SBO; rejects `unique_ptr` captures).
  - Stored move-only callback: C++23 `std::move_only_function<R(Args...) const noexcept>` (**Note:** absent in Apple Clang 21 `libc++`—guard with `#if defined(__cpp_lib_move_only_function) && __cpp_lib_move_only_function >= 202110L`!).
- **Attributes:** Annotate pure queries, factories, error types, and RAII guards with `[[nodiscard("reason")]]`; silence intentional unused items via `[[maybe_unused]]`; apply `[[unlikely]]` only to cold failure branches.

## Build & Verification Commands

```sh
# Strict C++23 compile catching deprecated [=] this capture, discarded nodiscard, and conversions
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wconversion -Wdeprecated-this-capture main.cpp -o app

# Verify callback/lambda lifetimes at runtime under AddressSanitizer + UBSan
clang++ -std=c++23 -g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra main.cpp -o app_san && ./app_san
```

## References
- [Parameter-Passing Matrix, View Boundaries & Overload Safety](./references/parameter-passing-and-api-boundaries.md) — Complete `F.15–F.21` table, sink trade-offs, `string_view`/`span` rules, `"literal"`->`bool` fix, and designated-init structs.
- [Lambda Lifetimes, C++20/23 Lambda Idioms, Callables & Attributes](./references/lambdas-callables-and-attributes.md) — `[*this]` vs. `[&]` UB patterns, `this auto&&` recursion, `std::move_only_function` portability shim, and `[[nodiscard]]` taxonomy.
