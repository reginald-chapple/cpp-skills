---
name: cpp-containers-iterators-and-ranges
description: >-
  Guides C++20/23 STL container selection, iterator/reference lifetime safety,
  constrained <ranges> algorithms, lazy views, and vocabulary types: std::vector
  default (SL.con.1/SL.con.2), std::array, std::deque, std::unordered_map
  transparent string_view lookup (is_transparent), C++23 <flat_map>, reallocation
  UAF invalidation traps, std::erase/std::erase_if, projections (&User::score),
  std::views::* pipelines, filter_view const-iteration caching traps,
  std::ranges::dangling, std::ranges::to<std::vector>(), and std::optional,
  std::variant, and std::tuple. Use when choosing STL data structures, writing
  range pipelines, eliminating map lookup allocations, or auditing iterator UAF.
---

# C++20/23 Containers, Iterators, Algorithms & Ranges

Definitive STL data-structure, iterator-validity, and `<ranges>` guide distilled from **ISO C++ Core Guidelines (`SL.con.*`)**, **cppreference C++20/C++23**, **Eckel & Allison's *Thinking in C++, Vol. 2* (Ch. 17–18)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 11–14, 27–28)**.

> **Scope Distinction:** Use **`cpp-containers-iterators-and-ranges`** for STL containers, iterator invalidation, `<algorithm>`/`<ranges>` pipelines, and `optional`/`variant`/`tuple`. Use **`cpp-strings-io-and-filesystem`** for `string`/`string_view`/`<format>`, **`cpp-error-handling-and-contracts`** for `std::expected<T, E>`, and **`cpp-performance-and-low-level-memory`** for `std::pmr`, custom arenas, and SoA memory layouts.

## High-Priority Container, Iterator & Range Rules

### 1. Container Selection, Heterogeneous Lookup & `<flat_map>` (`SL.con.1`, `SL.con.2`)
- **Default to `std::vector<T>` (`SL.con.2`)** (or `std::array<T, N>` for fixed compile-time `N`). Contiguous cache-line prefetching beats node-based `std::list`/`std::map` even for moderate middle insertions; call `vec.reserve(n)` when upper bounds are known.
- **Eliminate temporary `std::string` allocations on associative lookups:** Standard `std::unordered_map<std::string, V>` allocates a heap `std::string` every time `.find("literal")` or `.find(sv)` is called! Always supply a transparent hash (`using is_transparent = void;` hashing `std::string_view`) plus `std::equal_to<>`—and use `.find(sv)` / `.contains(sv)` (**never** `map[sv]` on read paths, which default-inserts missing keys).
- **Prefer C++23 `std::flat_map` / `std::flat_set` for read-heavy sorted tables:** Stores sorted keys and values in two contiguous random-access containers (`O(log N)` binary search without red-black tree pointer chasing; guard with `#if __has_include(<flat_map>)` on older GCC/Clang toolchains).

### 2. Iterator, Pointer & Reference Invalidation Discipline (`SL.con.3`, `CERT CTR51-CPP`)
- **Never hold `&vec[i]`, raw pointers, `std::span`, or iterators across `push_back` / `emplace_back` / `insert`:** Whenever `size() == capacity()`, `std::vector` reallocates and frees the old buffer—turning any saved element reference into an immediate **Use-After-Free (UAF)**! Store integer indices (`std::size_t`) across growth phases or `reserve()` exact capacity up front (`assert(v.size() < v.capacity())`).
- **Know container-specific stability guarantees:** `std::deque` preserves element pointers/references on `push_front`/`push_back` (though **all iterators** invalidate!), whereas middle insert/erase invalidates everything. `std::unordered_map` rehash (`max_load_factor` exceeded) invalidates **all iterators** while keeping node pointers/references valid.
- **Replace the erase-remove idiom with C++20 `std::erase` / `std::erase_if`:** Calling `std::remove(v.begin(), v.end(), x)` without `.erase(..., v.end())` leaves unspecified moved-from tail elements! `std::erase(c, val)` and `std::erase_if(c, pred)` work safely across `vector`, `deque`, `string`, `map`, and `unordered_map`.

### 3. Constrained `<ranges>` Algorithms, Projections & `std::ranges::dangling`
- **Exploit projections instead of boilerplate lambdas:** Every `std::ranges::*` algorithm accepts a projection callable (`std::ranges::sort(users, std::ranges::greater{}, &User::score);`, `std::ranges::lower_bound(users, 150, std::ranges::greater{}, &User::score);`).
- **Respect `std::ranges::dangling`:** Passing an rvalue *owning* container (`std::ranges::find(make_vec(), 42)`) returns the un-dereferenceable sentinel type `std::ranges::dangling` at compile time instead of a UAF iterator. Non-owning **borrowed ranges** (`std::span`, `std::string_view`, `std::ranges::subrange`) safely return valid iterators.

### 4. Lazy `std::views::*` Pipelines, `filter_view` Caching & `std::ranges::to`
- **`views::filter` caches `begin()`—breaking `const` iteration and mutating-source reuse:** To guarantee amortized `O(1)` `begin()`, `filter_view` (along with `drop_while_view` and `split_view`) memoizes the first matching iterator inside the view object. Consequently:
  1. Iterating a **`const` `filter_view` fails to compile** (`auto v = ...` works; `const auto v = ...` cannot call non-`const` `begin()`).
  2. Mutating the underlying container after iterating a `filter_view` reads a **stale/dangling cached iterator**—reconstruct views immediately before traversal!
- **Never return a view bound to a function-local container**, and materialize lazy pipelines cleanly in C++23 with `| std::ranges::to<std::vector>()` (note: on Apple Clang 21 `libc++`, `views::zip` and `views::split` are supported, whereas `views::enumerate` and `views::chunk` require `views::zip(views::iota(0uz), r)` fallbacks unless `__cpp_lib_ranges_enumerate` is defined).

### 5. Vocabulary Types (`std::optional`, `std::variant`, `std::tuple`)
- **Model domain states in types:** Use `std::optional<T>` when absence is normal (`opt.value_or(def)`, C++23 monadic `.and_then()`/`.transform()`—never unchecked `*opt` without checking `if (opt)`!). Use `std::variant<Ts...>` for closed sum types visited exhaustively via `std::visit<R>(Overload{...}, v)` (`<R>` unifies convertible arm return types like `const char*` and `std::string`), and unpack `std::tuple` / map entries with structured bindings (`for (const auto& [k, v] : tbl)`).

## Build & Verification Commands

```sh
# Compile C++23 containers & ranges with hardened libc++ bounds/iterator assertions + ASan/UBSan
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
  -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG \
  -Wall -Wextra -Wpedantic app.cpp -o app_san

# GCC libstdc++ equivalent full iterator-invalidation & bounds debug mode
g++ -std=c++23 -O1 -g -fsanitize=address,undefined -D_GLIBCXX_DEBUG -Wall -Wextra -Wpedantic app.cpp -o app_dbg
```

## References
- [Container Selection, Heterogeneous Lookup & Iterator Invalidation](./references/container-selection-lookup-and-invalidation.md) — Complexity/locality matrix, zero-alloc `is_transparent` `unordered_map` + `<flat_map>`, complete invalidation table, reallocation UAF fixes, and `std::erase_if`.
- [Constrained `<ranges>` Algorithms, Projections, Views & Vocabulary Types](./references/stl-algorithms-projections-and-ranges.md) — Projections, `std::ranges::dangling` vs. `borrowed_range`, `filter_view` caching traps, `std::ranges::to`, `libc++` view portability, and `optional`/`variant`/`tuple` idioms.
