---
name: cpp-raii-move-semantics-and-smart-pointers
description: >-
  Guides C++20/23 deterministic RAII, ownership modeling, move semantics, smart
  pointers, and non-owning views: Rule of Zero vs Rule of Five, silent move
  suppression from user-declared destructors, lvalue/prvalue/xvalue categories,
  mandatory noexcept move constructors and swap for std::vector reallocation,
  NRVO and guaranteed copy elision (-Wpessimizing-move), std::unique_ptr with
  stateless C deleters and C++23 std::out_ptr/std::inout_ptr, std::shared_ptr
  and std::weak_ptr control-block retention traps, enable_shared_from_this, and
  raw T*/T&/std::span bounds-vs-lifetime safety (R.1-R.37, C.20-C.22, C.60-C.66,
  F.48). Use when managing memory or OS handles, writing move constructors,
  wrapping C APIs, breaking reference cycles, or hunting use-after-free bugs.
---

# C++20/23 RAII, Move Semantics, Smart Pointers & Lifetime Safety

Deterministic resource ownership and zero-overhead lifetime rules distilled from the **C++ Core Guidelines (`R`, `C.20–C.22`, `C.60–C.66`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 9, 10, 19–21)**, **Safeguard's *Modern C++ Security: Smart Pointers & Static Analysis***, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 6, 11, 13)**, verified under Clang (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-raii-move-semantics-and-smart-pointers`** for RAII handles, Rule of Zero/Five, move semantics, smart pointers, and C handle interop. Use **`cpp-classes-oop-and-design-patterns`** for polymorphic bases and object slicing, **`cpp-performance-and-low-level-memory`** for custom allocators/arenas/placement `new`, and **`cpp-secure-coding-and-hardening`** for hardened standard-library CI gates.

## Critical Ownership & Move-Semantics Rules

### 1. Deterministic RAII, Rule of Zero & Silent Move Suppression (`R.1`, `R.5`, `C.20`, `C.21`)
- **Default to Scoped Objects & Rule of Zero (`R.5`, `C.20`):** Allocate values on the stack whenever possible and compose classes exclusively from RAII members (`std::string`, `std::vector`, `std::unique_ptr`) with **zero** user-declared destructor, copy, or move members.
- **Silent move-suppression trap:** Declaring *any* destructor—even `~Widget() = default;` or a logging `~Widget() {}`—**deletes implicit move generation**, silently turning `std::move(w)` into a deep copy!
- **Rule of Five (`C.21`, `C.36–C.37`):** Only low-level single-responsibility resource wrappers (POSIX `fd`, `mmap`, GPU buffer) should define a destructor—and must explicitly define or `= delete` all 5 special members, use `std::exchange(other.h_, invalid)` on move, and keep destructors unconditionally `noexcept`.

### 2. Value Categories, Mandatory `noexcept` Moves & NRVO (`C.64`, `C.66`, `F.48`, `ES.56`)
- **`std::move` is only a cast (`static_cast<T&&>`):** It produces an `xvalue` and performs no work by itself. Inside `void sink(Widget&& w)`, the named parameter `w` has an address and is an **`lvalue`**—pass `std::move(w)` to forward its guts! Moving a `const Widget` yields `const Widget&&`, which **silently calls the copy constructor**.
- **Always mark move ctor, move assign & `swap` `noexcept` (`C.66`, `C.85`):** `std::vector` reallocation queries `std::is_nothrow_move_constructible_v<T>` (`std::move_if_noexcept`); omitting `noexcept` forces `std::vector` to **copy every element** during growth!
- **Never `return std::move(local);` (`F.48`):** C++17 guarantees zero-copy elision on `return Widget{...};` (prvalues) and applies NRVO (or implicit move) on `return local;`. Wrapping `local` in `std::move` inhibits NRVO (`-Wpessimizing-move`).
- **Moved-from invariant (`C.64`):** Leave moved-from objects in a valid, destructible, reassignable state—never assume callers will only run the destructor.

### 3. `std::unique_ptr`, Zero-Overhead C Deleters & C++23 `std::out_ptr` (`R.20–R.23`)
- **Exclusive ownership default (`R.21`, `R.23`):** Construct via `std::make_unique<T>(...)` (or C++20 `std::make_unique_for_overwrite<std::byte[]>(n)` to skip redundant zeroing before I/O reads).
- **Stateless `struct` deleters over function pointers:** `std::unique_ptr<FILE, FileCloser>` with an empty `struct FileCloser` compiles to **8 bytes** (`sizeof(FILE*)`), whereas `std::unique_ptr<FILE, int(*)(FILE*)>` swells to **16 bytes** and adds indirect-jump overhead.
- **C++23 C `T**` interop (`<memory>`):** Pass `std::out_ptr(uptr)` to C creation APIs (`c_open(&raw)`) and `std::inout_ptr(uptr)` to C reallocation APIs instead of error-prone raw `T*` temporaries and manual `.reset()`.

### 4. `std::shared_ptr`, `std::weak_ptr` & Control-Block Traps (`R.22`, `R.24`)
- **`make_shared` vs. `weak_ptr` memory retention:** `std::make_shared<T>(...)` allocates `T` and the reference-count control block in **one contiguous heap block**. Caveat: if a `std::weak_ptr<T>` outlives all `shared_ptr<T>`s, `~T()` runs on time, **but the entire `sizeof(T)` allocation stays pinned until the last `weak_ptr` dies**! Allocate multi-megabyte cached payloads via `std::shared_ptr<Big>(new Big(...))` if `weak_ptr` observers linger.
- **Cycles & `enable_shared_from_this` (`R.24`):** Break cycles with `std::weak_ptr` (`if (auto sp = wp.lock())`). Inherit **`public`** `std::enable_shared_from_this<Self>`, keep constructors non-public behind a `shared_ptr`-returning factory, and **never** call `shared_from_this()` inside a constructor (`std::bad_weak_ptr`).

### 5. Non-Owning Views: Bounds Safety != Lifetime Safety (`R.3`, `R.4`, `R.30–R.37`)
- **Smart pointers in signatures (`R.30`):** Pass smart pointers *only* when transferring/sharing ownership (`unique_ptr<T>` sink `R.32`, `shared_ptr<T>` co-owner `R.34`). Functions that merely inspect/mutate an object must take `T&`, `const T&`, or nullable `T*` (`R.3`, `R.4`).
- **Bounds vs. lifetime split:** `std::span<T>` prevents pointer+length desync (and traps out-of-bounds `operator[]` under `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST`), **but tracks zero lifetime**—any `span`, `string_view`, or `T*` into a reallocated `vector` or reset `unique_ptr` is immediate use-after-free UB!

## Build & Verification Commands

```sh
# Strict C++23 build + libc++ fast bounds hardening + pessimizing/redundant move checks
clang++ -std=c++23 -O2 -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST -Wall -Wextra -Wpedantic -Wpessimizing-move -Wredundant-move main.cpp -o app

# Detect leaks, double-free, and dangling span/view use-after-free under ASan + UBSan
clang++ -std=c++23 -g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra main.cpp -o app_san && ./app_san
```

## References
- [Rule of Zero vs. Rule of Five, Value Categories, `noexcept` Move & NRVO](./references/rule-of-zero-five-and-move-semantics.md) — Special-member generation matrix, `std::exchange` Rule-of-Five template, `vector` `noexcept` mechanics, and NRVO traps.
- [Smart Pointers, Stateless C Deleters, `std::out_ptr` & View Lifetime Rules](./references/smart-pointers-views-and-c-interop.md) — `unique_ptr`/`shared_ptr`/`weak_ptr` patterns, C++23 `out_ptr`/`inout_ptr`, `R.30–R.37` parameter rules, and dangling view hazards.
