---
name: cpp-core-guidelines-and-modernization
description: >-
  Guides idiomatic C++20/23 architecture, naming, GSL safety vocabulary, and
  incremental modernization of legacy C / C++98 codebases based on the ISO C++
  Core Guidelines (P, CPL, NR, Pro, GSL, NL, Appendix B) and Modern C++ From
  Zero to Professional (Ch. 31–32): expressing intent in strong types (P.1–P.13),
  safety profiles (Pro.type, Pro.bounds, Pro.lifetime), reserved-identifier and
  ALL_CAPS macro hygiene (NL.1–NL.27), debunking cargo-cult myths (NR.1–NR.7),
  gsl::not_null / narrow / finally, and refactoring macros, NULL, C-casts, raw
  new/delete, void* callbacks, and extern "C" boundaries. Use when designing
  modern C++ APIs, establishing style guides, or modernizing legacy C/C++98 code.
---

# C++ Core Guidelines, Myths & Legacy Modernization

Idiomatic design philosophy, naming hygiene, cargo-cult myth debunking, and legacy refactoring distilled from the **ISO C++ Core Guidelines** (*Stroustrup & Sutter*: `P`, `CPL`, `NR`, `Pro`, `GSL`, `NL`, `App. B`) and **Ayman Alheraki — *Modern C++ From Zero to Professional* (2026, Ch. 31–32)**.

> **Scope Distinction:** Use **`cpp-core-guidelines-and-modernization`** for overarching Core Guidelines philosophy (`P`), naming/layout (`NL`), debunking legacy myths (`NR`), GSL vocabulary, and C/C++98 -> C++20/23 migration. Use **`cpp-raii-move-semantics-and-smart-pointers`** for deep smart-pointer/move mechanics, **`cpp-classes-oop-and-design-patterns`** for class/pattern architecture, **`cpp-iso-cpp23`** for C++23-specific features, and **`cpp-code-review`** for PR audit checklists.

## High-Impact Guidelines

### 1. Core Guidelines Philosophy (`P.1–P.13`) & Safety Profiles (`Pro`)
- **Express intent directly in types (`P.1`, `P.3`, `P.4`):** Compilers do not read comments. Replace ambiguous `(int, int, bool)` signatures with strong domain types (`UserId`, `std::chrono::milliseconds`, `enum class`), `std::span<T>` over `(T*, size_t)`, and `std::variant` over naked `union`.
- **Shift errors left to compile time (`P.5`, `P.6`, `P.7`):** Enforce invariants via `static_assert`, C++20 `concepts`, and `constexpr` rather than runtime branches; keep remaining runtime checks early at API boundaries via `span` and `narrow<T>()`.
- **Default to immutability & encapsulation (`P.8`, `P.10`, `P.11`):** Mark locals and member functions `const` (using immediately-invoked lambdas `[&]{ ... }()` for complex `const` initialization); isolate unavoidable low-level pointer/C-ABI code behind RAII handles (`Pro.type`, `Pro.bounds`, `Pro.lifetime`).

### 2. Naming, Layout & Identifier Rules (`NL.1–NL.27`)
- **Never write reserved identifiers (`NL.8`):** Identifiers containing double underscores (`__`) anywhere or starting with `_` followed by an uppercase letter (`_Foo`, `_MY_GUARD_H`) are **reserved for the C++ implementation** (ill-formed / UB).
- **Reserve `ALL_CAPS` strictly for preprocessor macros (`NL.9`, `Enum.5`):** Never name `constexpr` constants or `enum class` enumerators in `ALL_CAPS`—macro text substitution ignores namespaces and scopes.
- **Readable names & literals (`NL.5`, `NL.7`, `NL.10`, `NL.11`, `NL.18`):** Prefer project-consistent `snake_case` (STL-aligned), never encode Hungarian type warts (`strName`, `iCount`), include units (`timeout_ms`) whenever raw scalars aren't wrapped in `<chrono>`, group digits (`1'000'000`), attach `*`/`&` to the type (`int* p`, one declaration per line `NL.21`), and write `f()` rather than C-style `f(void)` (`NL.25`).

### 3. Reject Cargo-Cult C++ Non-Rules (`NR.1–NR.7` & Ch. 31–32)
- **`NR.1` (All variables declared at top of function):** Leaves uninitialized state! Declare and initialize at first use (`ES.20`/`ES.21`).
- **`NR.2` & `NR.6` (Single `return` / `goto exit` cleanup):** Introduces mutable status flags and skips RAII clarity. Use early guard `return`s, exceptions, and RAII destructors.
- **`NR.3` (Blanket "never use exceptions"):** Without RAII, error codes leak just as easily; reserve `-fno-exceptions` for hard-real-time or restricted embedded targets with measured constraints.
- **`NR.4`, `NR.5`, `NR.7` & OOP/STL myths:** Do not force Java-style 1-class-per-file or a single root `Object` hierarchy; ban two-phase `Init()`/`Cleanup()` (`NR.5`—establish invariants in constructors); never make data members `protected` (`NR.7`); prefer composition over inheritance-for-reuse (Ch. 32.5) and STL containers/algorithms over hand-rolled C arrays (`P.13`).

### 4. GSL Vocabulary & Legacy C / C++98 -> C++20/23 Modernization (`CPL`, `App. B`)
- **Systematic upgrades:** `#define` constants/functions -> `inline constexpr` / `consteval` / templates / `std::source_location`; `NULL`/`0` -> `nullptr`; `typedef` -> `using`; raw `new`/`delete`/`malloc` -> `std::make_unique` / `std::vector`; `(T)x` C-casts -> `static_cast` / `std::bit_cast` / `gsl::narrow`; `void*` callbacks -> `std::invocable` templates / `std::move_only_function`; `va_list` -> variadic templates / `std::format`.
- **GSL & `extern "C"` firewalls (`CPL.3`):** Enforce non-null pointers with `not_null<T*>`, checked narrowing with `narrow<T>()`, and wrap C handles in custom-deleter `std::unique_ptr<c_handle, Deleter>` + `std::span` facades.

## Verification Workflow

```sh
# Flag C-style casts, literal 0/NULL pointers, narrowing, and shadowing
clang++ -std=c++23 -Wall -Wextra -Wpedantic -Werror -Wold-style-cast \
  -Wzero-as-null-pointer-constant -Wconversion -Wsign-conversion -Wshadow -c legacy_port.cpp

# Automated Core Guidelines & C++20/23 modernization check
clang-tidy legacy_port.cpp -checks='-*,cppcoreguidelines-*,modernize-*,-modernize-use-trailing-return-type' -- -std=c++23
```

## References
- [Core Guidelines Philosophy, Profiles, Naming & Myths](./references/core-guidelines-philosophy-naming-and-myths.md) — `P.1–P.13`, `Pro.type/bounds/lifetime`, `NL.1–NL.27` hygiene, and `NR.1–NR.7` before/after debunkings.
- [Legacy C / C++98 Modernization Playbook & GSL Wrappers](./references/legacy-cpp98-and-c-style-modernization.md) — 16-row C++98->C++23 conversion table, standalone `not_null`/`narrow`/`finally` helpers, and `extern "C"` RAII wrappers.
