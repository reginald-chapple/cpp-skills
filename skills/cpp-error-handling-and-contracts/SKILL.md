---
name: cpp-error-handling-and-contracts
description: >-
  Guides C++20/23 error-handling architecture, exception safety, and interface
  contracts: exceptions vs. C++23 std::expected<T, E> vs. std::error_code vs.
  std::optional<T>, Abrahams exception-safety guarantees (Nothrow, Strong,
  Basic), noexcept discipline (E.12/E.16, implicit noexcept destructors, move
  ctors/swap, CERT ERR50-CPP/FIO51-CPP std::terminate unwind hazards), RAII
  ScopeExit/ScopeFail via std::uncaught_exceptions() (E.19), polymorphic catch
  by const& (E.15), extern "C"/thread/coroutine exception firewalls, and
  Expects/Ensures preconditions (E.7/E.8, C++26 contracts preview). Use when
  designing fallible C++ APIs, auditing noexcept safety, or building FFI bridges.
---

# C++20/23 Error Handling, `std::expected`, `noexcept` & Contracts

Definitive C++ error-handling architecture, exception-safety, and contract guide synthesized from **ISO C++ Core Guidelines (`E.*`)**, **SEI CERT C++ (`ERR50-CPP`–`ERR62-CPP`, `DCL57-CPP`, `FIO51-CPP`)**, **cppreference C++20/C++23**, **Eckel & Allison's *Thinking in C++, Vol. 2* (Ch. 17, 23)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 22, 34)**.

> **Scope Distinction:** Use **`cpp-error-handling-and-contracts`** for exception-safety guarantees, `noexcept` boundaries, `<expected>`, `<system_error>`, and preconditions/postconditions. Use **`cpp-raii-move-semantics-and-smart-pointers`** for ownership/smart pointers, **`cpp-containers-iterators-and-ranges`** for `std::optional`/`std::variant`, and **`cpp-embedded-and-realtime`** for `-fno-exceptions` freestanding builds.

## High-Priority Error-Handling & Contract Rules

### 1. Architectural Error-Mechanism Decision Matrix (`E.1`–`E.5`, `E.27`)
- **Throw exceptions (`E.2`, `E.5`)** when a **constructor cannot establish its class invariant**, in overloaded operators, or for rare/unrecoverable failures propagating across many stack frames. Never use exceptions for ordinary hot-loop control flow (`E.3`).
- **Return C++23 `std::expected<T, E>` (`<expected>`)** for **expected, recoverable domain/parser/network/I/O failures** handled by immediate callers (`std::unexpected{Err::...}`, monadic `.and_then()`, `.transform()`, `.transform_error()`, and `std::expected<void, E>` for fallible side effects).
- **Use `std::error_code` / `std::errc` (`<system_error>`, `E.28`)** at low-level OS/POSIX/no-alloc subsystem boundaries instead of thread-mutable global `errno`, and **`std::optional<T>`** strictly when absence is normal and needs no reason code (`find_item`).

### 2. Abrahams Exception-Safety Guarantees & RAII Rollback (`E.6`, `E.19`)
- **Classify every mutating operation:**
  1. **Nothrow / No-fail (`noexcept`):** Guaranteed never to throw (`E.16`: destructors, `operator delete`, move construction/assignment, `swap`).
  2. **Strong (Commit-or-Rollback):** On throw, observable state is **unchanged**—implement via **stage-then-`noexcept`-commit** (allocate/validate into temporary objects first, then commit via `noexcept` `swap` or move assignment!).
  3. **Basic (No-Leak Valid-State):** On throw, zero resources leak (`E.6`) and all class invariants hold, though values may have changed.
- **Automate ad-hoc C-resource/transaction rollback (`E.19`):** Use a `ScopeExit` guard for unconditional cleanup and a `ScopeFail` guard comparing `std::uncaught_exceptions()` on entry vs. destruction so rollback fires **only** when exiting via a newly thrown exception.

### 3. `noexcept` Discipline & `std::terminate()` Traps (`E.12`, `E.16`, `CERT ERR50-CPP`)
- **Destructors are implicitly `noexcept(true)` (`E.16`, `CERT DCL57-CPP`):** Allowing any exception to escape a destructor immediately calls `std::terminate()`! Provide an explicit fallible `.close()` / `.commit()` method for errors callers care about, and swallow/log inside `~T()`.
- **Always mark move constructors, move assignment, and `swap` `noexcept`:** `std::vector` (`std::move_if_noexcept`) degrades from `O(1)` pointer moves to `O(N)` deep copies during reallocation if move constructors lack `noexcept`!
- **Never slap `noexcept` on ordinary functions whose callees can throw (`E.12`, `CERT FIO51-CPP`):** If an exception escapes a `noexcept` function, `std::terminate()` halts the process **without guaranteeing stack unwinding**—skipping RAII destructors and leaving open `std::fstream`s unflushed (`CERT FIO51-CPP`)! In templates, propagate conditionally via `noexcept(noexcept(expr))`.

### 4. Polymorphic Catch Rules & Exception Firewalls (`E.14`, `E.15`, `E.31`, `CERT ERR59-CPP`)
- **Throw by value, catch by `const&` (`E.15`, `CERT ERR61-CPP`):** Catching polymorphic exceptions by value slices derived diagnostic payloads; rethrow active exceptions via bare `throw;` (never `throw e;`). Order handlers from most-derived to base (`E.31`).
- **Install `try { ... } catch (...)` firewalls at every non-unwinding boundary:** Uncaught exceptions crossing **`extern "C"` FFI boundaries** (`CERT ERR59-CPP`, UB!), C function-pointer callbacks, `std::thread`/`std::jthread` top-level entry points (`std::terminate()`!), or coroutine `unhandled_exception()` boundaries crash or corrupt the process. Translate to status codes or transport across threads with `std::exception_ptr` (`std::current_exception()`).

### 5. Preconditions, Postconditions & C++26 Contracts Preview (`E.7`, `E.8`, `E.26`)
- **Never throw recoverable errors for caller programming bugs:** Out-of-bounds indices, null non-null pointers, and broken preconditions indicate corrupted program logic—enforce narrow contracts via `static_assert` / C++20 `requires` at compile time and fail-fast `CPP_EXPECTS(cond)` / `CPP_ENSURES(cond)` checks (`std::source_location` + `std::abort()`) at runtime. Note: ISO **C++26 Contracts (`P2900`: `pre(...)`, `post(...)`, `contract_assert(...)`)** are **not** valid `-std=c++23` syntax!

## Build & Verification Commands

```sh
# Audit noexcept move/destructor discipline and exception-safety paths under ASan + UBSan
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
  -Wall -Wextra -Wpedantic -Wexceptions -Winvalid-noreturn app.cpp -o app_san
```

## References
- [Exception-Safety Guarantees, `noexcept` Discipline & FFI Firewalls](./references/exception-safety-and-noexcept-boundaries.md) — Abrahams Strong/Basic/Nothrow patterns, `noexcept` move/`vector` interaction, `ScopeFail` (`uncaught_exceptions`), and `extern "C"`/`exception_ptr` firewalls.
- [`std::expected<T, E>`, `<system_error>` Categories & Interface Contracts](./references/expected-error-code-and-contracts.md) — Error-mechanism selection table, monadic `std::expected` pipelines, zero-alloc custom `std::error_category`, and `Expects`/`Ensures` vs. C++26 `P2900` contracts.
