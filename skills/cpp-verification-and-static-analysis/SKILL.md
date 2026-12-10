---
name: cpp-verification-and-static-analysis
description: >-
  Verifies whether C++20/23 code is written properly using multi-layer compiler,
  static-analysis, compile-time, negative-test, and sanitizer proofs distilled
  from LLVM Clang Sema/AST, Clang Static Analyzer, clang-tidy, and libc++
  hardening: standalone header/ODR gates, Polonius-style Lifetime Safety
  (-flifetime-safety, [[clang::lifetimebound]], [[gsl::Owner]]/[[gsl::Pointer]]),
  Safe Buffers (-Wunsafe-buffer-usage), Thread Safety (-Wthread-safety),
  Function Effect Analysis ([[clang::nonblocking]]/[[clang::nonallocating]]),
  path-sensitive clang++ --analyze symbolic execution, NOLINT governance,
  constexpr ByteCode UB/leak oracles, -Xclang -verify negative compile-fail
  tests, and hardened libc++ + ASan/UBSan/TSan/TySan/RTSan verification. Use
  whenever asked to verify, prove correctness, static-analyze, or validate C++
  source files, headers, templates, or build targets.
---

# C++20/23 Multi-Layer Code Verification & Static/Dynamic Analysis

Compiler-grade verification workflow synthesized from **LLVM Clang `Sema` / `AST` (`ByteCode` interpreter)**, **Clang Lifetime / Safe-Buffers / Thread-Safety / Function-Effect Analyses**, **Clang Static Analyzer**, **`clang-tidy`**, and **`libc++` Hardening**, empirically verified on Apple Clang 21.

> **Scope Distinction:** Use **`cpp-verification-and-static-analysis`** to mechanically *prove* C++ code is sound across compiler front-end contracts, symbolic execution, `constexpr` UB oracles, negative compile-fail tests, and sanitizers. Pair with **`cpp-concurrency-verification-and-thread-safety-analysis`** for Rust-parity `Guarded<T>` / Clang TSA / TSan+ASan lock-free stress harnesses, **`cpp-code-review`** for human PR diff checklists, **`cpp-secure-coding-and-hardening`** for release binary exploit mitigations (`_FORTIFY_SOURCE=3`, CET/PAC, SBOMs), and **`cpp-compilers-portability-and-msvc`** for MSVC/GCC/DLL ABI portability.

## The 6-Layer C++ Verification Ladder

Never declare C++ code "verified" from a plain default compile. Execute all applicable layers in order:

1. **Layer 1 — Self-Contained Headers, Strict ISO Sema & ODR Hygiene**
   - Compile every `.hpp`/`.h` standalone (`clang++ -std=c++23 -x c++-header -fsyntax-only`) to catch missing `#include`s, header-scope `using namespace`, and non-`inline` ODR landmines.
   - Enforce `-std=c++23 -Wall -Wextra -Wpedantic -Werror -Wconversion -Wsign-conversion -Wshadow -Wnon-virtual-dtor -Wold-style-cast -Woverloaded-virtual -Wnull-dereference -Wformat=2` (no `-std=gnu++23`).

2. **Layer 2 — Clang CFG Ownership, Bounds, Concurrency & Realtime Contracts**
   - **Lifetime Safety:** Pass `-Xclang -flifetime-safety -Wlifetime-safety-permissive -Wlifetime-safety-validations -Wdangling -Wdangling-gsl -Wreturn-stack-address` *(note: Clang 21 requires `-Xclang -flifetime-safety` to activate the CFG loan pass!)*. Annotate view-returning APIs with `[[clang::lifetimebound]]`, non-escaping callbacks with `[[clang::noescape]]`, and custom types with `[[gsl::Owner]]` / `[[gsl::Pointer]]`; always **move-first-then-alias**.
   - **Safe Buffers:** Audit raw pointer indexing/arithmetic and `std::span(ptr, wrong_size)` discontinuities with `-Wunsafe-buffer-usage` + `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST`, quarantining C boundaries inside `#pragma clang unsafe_buffer_usage begin/end`.
   - **Thread & Realtime Effects:** Enforce `-Wthread-safety -Wthread-safety-negative` (`CAPABILITY`, `SCOPED_CAPABILITY`, `GUARDED_BY`, `REQUIRES`, `EXCLUDES`) on mutex-guarded state and `-Wfunction-effects` (`noexcept [[clang::nonblocking]]` / `[[clang::nonallocating]]`) on lock-/heap-free hot paths.

3. **Layer 3 — Path-Sensitive Symbolic Execution (`--analyze`), `clang-tidy` & `NOLINT` Audit**
   - Run `clang++ --analyze` with `core`, `cplusplus` (`NewDeleteLeaks`, `Move`, `InnerPointer`), `optin.cplusplus` (`VirtualCall`, `UninitializedObject:Pedantic=true`), `security.ArrayBound`, and `unix`—works natively even without `clang-tidy` installed.
   - When `compile_commands.json` exists, run `clang-tidy -p build --verify-config` and reject bare `// NOLINT` or wildcard `NOLINT(*)` suppressions lacking an explicit check name and justification.

4. **Layer 4 — Compile-Time `constexpr` UB & Leak Oracle (`ByteCode` Interpreter)**
   - Evaluate `constexpr`-eligible algorithms/containers inside `static_assert([] consteval { ... }())` under `-fexperimental-new-constant-interpreter`: ISO C++ makes **every** UB (signed overflow, OOB pointer math, `DeadBlock` UAF, uninitialized/inactive-union reads, TBAA aliasing, and unfreed `new`) a hard compile error.

5. **Layer 5 — Negative Compile-Fail Proofs (`-Xclang -verify` & Minimal Archetypes)**
   - Prove invalid uses are *rejected*: test Concept boundaries with minimal archetypes (`static_assert(!CanInvoke<BadType>)`) and `.verify.cpp` suites (`clang++ -std=c++23 -fsyntax-only -Xclang -verify`) asserting exact `// expected-error {{...}}` / `// expected-warning {{...}}` diagnostics.

6. **Layer 6 — Hardened Stdlib, Dynamic Sanitizers & Byte-Exact Leak Gate (C++23 & `.NET`)**
   - Execute tests under `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG` (GCC: `-D_GLIBCXX_DEBUG`) + `-O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined,nullability,implicit-integer-truncation,local-bounds,float-divide-by-zero` with `ASAN_OPTIONS=detect_stack_use_after_return=1:strict_string_checks=1:check_initialization_order=1:detect_leaks=1` (automatically falling back to `MallocStackLogging=1 /usr/bin/leaks --atExit` on Apple Clang where `LSan` is absent), plus `dotnet test` + atomic `live_allocations == 0` checks for `.NET` P/Invoke slices (see **`cpp-dotnet-interop-and-cli`**).

## Automated Multi-Pass & End-of-Slice Runners

Run `check_slice_memory.sh` before marking any C++23, `.NET` interop, or `C++/CLI` vertical slice complete (also enforced automatically by `.agents/hooks.json` `Stop` hook):

```sh
# End-of-slice gate (partitions ISO C++, C++/CLI & .NET C#, runs all static + runtime leak gates, writes pass stamp):
./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed
./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh slices/my_slice/

# Direct C++ multi-pass runner (auto-discovers Homebrew LLVM clang-tidy + LSan / macOS leaks):
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --safe-buffers --run include/ src/ tests/
```

## References
- [Clang Sema Contracts: Lifetime Safety, Safe Buffers, Thread Safety & Function Effects](./references/clang-sema-lifetime-buffers-and-effects.md) — Attribute contracts, Apple Clang 21 `-Xclang -flifetime-safety` nuance, `unsafe_forge_span`, RAII `SCOPED_CAPABILITY` header, and `[[clang::nonblocking]]` rules.
- [Clang Static Analyzer (`--analyze`), `clang-tidy` & `NOLINT` Governance](./references/static-analyzer-clang-tidy-and-nolint-audit.md) — Symbolic execution checker configurations, AST/ODR inspection (`-ast-dump`, `-Wodr`), high-signal `clang-tidy` mapping, and `NOLINT` audit rules.
- [`constexpr` UB Oracles, `-Xclang -verify` Negative Tests, `libc++` Hardening & Sanitizers](./references/constexpr-oracles-negative-tests-and-sanitizers.md) — Dual `constexpr`+runtime harnesses, `.verify.cpp` + minimal Concept archetypes, `libc++` assertion semantics, and the ASan/UBSan/TSan/MSan/TySan/RTSan matrix.
