---
name: cpp-code-review
description: >-
  Guides systematic, severity-tiered code review and pre-merge auditing of
  C++20/23 source files, headers, modules, and CMakeLists.txt synthesized from
  the ISO C++ Core Guidelines, SEI CERT C++, OpenSSF Hardening Guide (2026), and
  LLVM clang-tidy: mechanical compiler/stdlib-hardening/ASan+UBSan+TSan gates,
  dangling string_view/span/coroutine/lambda lifetimes, string_view C-API null
  traps, iterator invalidation, virtual/protected dtors, slicing, noexcept move
  and dtor safety, type-punning UB, lock-across-co_await races, greedy
  forwarding ctors, return std::move pessimizations, ODR, and target-based CMake.
  Use when reviewing C++ pull requests, auditing modules, or gating CI merges.
---

# C++20/23 Code Review & Pre-Merge Audit Workflow

A structured, severity-tiered C++ review workflow synthesized from the **ISO C++ Core Guidelines**, **CMU SEI CERT C++**, **OpenSSF Compiler Hardening Guide (2026)**, and **LLVM `clang-tidy` check suites**.

> **Scope Distinction:** Use **`cpp-code-review`** to audit diffs, pull requests, headers, and `CMakeLists.txt` with a prioritized checklist. Pair with **`cpp-verification-and-static-analysis`** to execute multi-layer mechanical proofs (`-flifetime-safety`, `-Wunsafe-buffer-usage`, `-Wthread-safety`, `[[clang::nonblocking]]`, `clang++ --analyze`, `constexpr` UB oracles, `-Xclang -verify` negative tests, and `scripts/verify_cpp.sh`). Dive into **`cpp-secure-coding-and-hardening`** for binary hardening/crypto/SBOM setup, **`cpp-core-guidelines-and-modernization`** for legacy refactoring patterns, **`cpp-concurrency-atomics-and-coroutines`** for deep async mechanics, and **`cpp-cmake-modules-and-project-architecture`** for full build architecture.

## Review Procedure

1. **Step 0 — Automated Mechanical Gate (Or Snippet Symbolic-Trace Fallback)**
   - **Compilable files / slices:** Run `./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh <paths...>` (executes strict warnings, `-flifetime-safety`, `clang++ --analyze`, `clang-tidy`, hardened `ASan`+`UBSan`+`LSan`/`leaks`, and `.NET` interop checks):
   ```sh
   ./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh include/ src/ tests/
   ```
   - **Uncompilable code snippets, header fragments, math/`mdspan` kernels, or `.NET` boundaries:** Immediately switch to **[Line-by-Line Memory & Lifetime Provenance Audit](./references/memory-safety-audit.md)** and emit the mandatory **Handle -> Backing Owner -> Invalidation Line** provenance table before approving!

2. **Pass 1 — Blocker / High (Lifetime, UB, Concurrency & Security)**
   - **Dangling views, lambdas & coroutines:** Returning `std::string_view`/`std::span`/references to locals or temporaries; storing `string_view`/`span` members bound to rvalues; `[&]` lambdas outliving stack frames (`EXP61-CPP`); coroutine functions taking `string_view`/`const T&` parameters or temporaries across `co_await`!
   - **C-API null-termination & invalidation:** Passing `sv.data()` (not guaranteed `\0`-terminated!) to `fopen`/`strlen`/`printf("%s")`; holding iterators, pointers, or `span`s across `vector::push_back`, `erase`, or `unordered_map` rehash.
   - **Polymorphism & exception/move safety:** Base class with `virtual` functions missing `virtual ~Base() = default;` (or `protected ~Base()` if non-owning) or missing `= delete` copy/move (`OOP51-CPP` slicing); calling `virtual` methods in ctors/dtors (`OOP50-CPP`); potentially throwing destructors; move ctor/assignment missing `noexcept` (forces `std::vector` resize to copy!).
   - **Type-punning, integer & concurrency UB:** `reinterpret_cast` or inactive `union` reads instead of `std::bit_cast`/`std::variant`; signed overflow, negative/over-width bit shifts, or unchecked allocation math; unsynchronized shared mutation, `volatile` used as thread sync, or holding a `std::mutex`/`lock_guard` across a `co_await` suspension point; unpinned `FetchContent` branches (`main`).

3. **Pass 2 — Medium (API Contracts, Ownership, ODR & CMake)**
   - **Ownership & parameter passing:** Raw owning `new`/`delete` instead of `make_unique`/containers; taking `const std::string&` for read-only text instead of `std::string_view`; `return std::move(local)` (inhibits NRVO!) or `std::move` on `const T` (silently copies!).
   - **Overload & header traps:** Unconstrained `template <class T> Foo(T&&)` hijacking non-`const` copy construction; missing `explicit` on single-arg ctors, `[[nodiscard]]` on error/query returns, or `override`; `using namespace` at header scope, non-`inline` functions/variables in headers (ODR), or reserved `_FOO_H`/`__` identifiers.
   - **CMake hygiene:** Directory-scoped `include_directories()`/`link_libraries()`/`add_definitions()` instead of `target_*` (`PUBLIC`/`PRIVATE`/`INTERFACE`), or `file(GLOB)` for sources.

4. **Pass 3 — Low (Idioms, Performance & Clarity)**
   - C-style `(T)x` casts; raw index loops replaceable by `<ranges>`/`<algorithm>`; missing `vector::reserve()`, `try_emplace`, or transparent `std::less<>` heterogeneous lookup on associative containers; magic literals; comments restating syntax instead of *why*.

## Reporting Format

Group findings by severity (`Blocker`, `High`, `Medium`, `Low`), citing `file:line`, the concrete failure/UB scenario, and a minimal C++20/23 fix before polish nitpicks.

## References
- [Complete C++20/23 Review Checklist & `.clang-tidy` Baseline](./references/cpp-review-checklist-and-clang-tidy.md) — 6 category-by-category audit tables (`Anti-Pattern` vs. `Preferred Fix`), production `.clang-tidy` config, and PR report template.
- [Line-by-Line Memory & Lifetime Provenance Audit (`memory-safety-audit`)](./references/memory-safety-audit.md) — Mandatory Handle-to-Owner provenance table for uncompilable snippets, `std::mdspan`/`Eigen`/`ScratchArena` math views, async lambdas/coroutines, and `.NET` P/Invoke & `/clr` boundaries.
