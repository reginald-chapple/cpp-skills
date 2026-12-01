# C++23 Standard Library: `<expected>`, `<mdspan>`, `<print>`, `<flat_map>` & Ranges

Distilled from **cppreference C++23 (`ISO/IEC 14882:2024`)** and **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 22.6, 37), compile-verified under Apple Clang 21 (`-std=c++23`).

## 1. Monadic Error Pipelines: `std::expected<T, E>` (`<expected>`) & `std::optional<T>`

C++23 introduces `std::expected<T, E>` (`P0323R12`) and adds four monadic combinators (`P2505R5`, `P0798R8`) so fallible pipelines compose without exceptions or nested `if (!res)` boilerplate:

| Combinator | `std::expected<T, E>` Signature Shape | `std::optional<T>` | Semantics |
| :--- | :--- | :---: | :--- |
| **`.and_then(f)`** | `T -> std::expected<U, E>` | Yes (`T -> optional<U>`) | Calls `f(*val)` if engaged; propagates `E` (or `nullopt`) unchanged. |
| **`.transform(f)`** | `T -> U` (wraps into `expected<U, E>`) | Yes (`T -> U`) | Maps success value without changing error type `E`. |
| **`.or_else(f)`** | `E -> std::expected<T, F>` | Yes (`() -> optional<T>`) | Recovers from error or translates error type `E -> F`. |
| **`.transform_error(f)`** | `E -> F` (wraps into `expected<T, F>`) | N/A | Maps error payload cleanly across subsystem boundaries. |

```cpp
#include <charconv>
#include <cstdint>
#include <expected>
#include <string_view>

enum class NetErr : std::uint8_t { Empty = 1, BadSyntax = 2, PrivilegedPort = 3 };

[[nodiscard]] constexpr std::expected<int, NetErr> parse_raw_int(std::string_view sv) noexcept {
    if (sv.empty()) return std::unexpected(NetErr::Empty);
    int v = 0;
    auto [ptr, ec] = std::from_chars(sv.data(), sv.data() + sv.size(), v);
    if (ec != std::errc{} || ptr != sv.data() + sv.size()) {
        return std::unexpected(NetErr::BadSyntax);
    }
    return v;
}

[[nodiscard]] constexpr std::expected<std::uint16_t, NetErr> parse_user_port(std::string_view sv) noexcept {
    return parse_raw_int(sv).and_then([](int p) -> std::expected<std::uint16_t, NetErr> {
        if (p < 1024 || p > 65535) return std::unexpected(NetErr::PrivilegedPort);
        return static_cast<std::uint16_t>(p);
    });
}
static_assert(parse_user_port("8080").value() == 8080U);
static_assert(parse_user_port("80").error() == NetErr::PrivilegedPort);
```

---

## 2. `<mdspan>`, `<flat_map>` / `<flat_set>` & `<print>`

### Non-Owning Multidimensional Views (`<mdspan>`, `P0009R18`)
- `std::mdspan<ElementType, Extents, LayoutPolicy, AccessorPolicy>` wraps a raw pointer into a zero-overhead `N`-D view indexed with C++23 `m[i, j, k]`.
- **Mix compile-time and runtime dimensions:** `std::extents<std::size_t, std::dynamic_extent, 4>` fixes stride `4` at compile time (enabling auto-vectorization!) while keeping row count dynamic; `std::dextents<std::size_t, 2>` makes all `2` dimensions dynamic.
- **Layouts:** `std::layout_right` (default C/C++ row-major, unit stride on last index), `std::layout_left` (Fortran/BLAS/LAPACK column-major, unit stride on first index), `std::layout_stride` (arbitrary submatrix/transposed slices).

### Contiguous Sorted Adaptors (`<flat_map>`, `<flat_set>`, `P0429`, `P1222`) & `<print>` (`P2093`)
- `std::flat_map<K, V>` stores keys and values in **two separate contiguous `std::vector`s** (`KeyContainer` + `MappedContainer`)—eliminating `std::map` red-black tree node allocations and pointer chasing for read-heavy lookup tables! Pass `std::sorted_unique` when bulk-loading pre-sorted data to skip `O(N log N)` re-sorting.
- `<print>` (`std::print`, `std::println`) writes UTF-8 directly to `stdout` / `FILE*` without `<iostream>` synchronization/locale bloat, and C++23 `P2286R8` formats ranges, tuples, and `{:?}` escaped strings directly:

```cpp
#include <array>
#include <flat_map>
#include <mdspan>
#include <print>
#include <span>
#include <string>

[[nodiscard]] constexpr double trace_2d(std::span<const double> buf, std::size_t n) noexcept {
    std::mdspan<const double, std::dextents<std::size_t, 2>> mat(buf.data(), n, n);
    double sum = 0.0;
    for (auto i = 0uz; i < mat.extent(0); ++i) {
        sum += mat[i, i]; // C++23 multidimensional subscript!
    }
    return sum;
}

inline void demo_flat_map_and_print() {
    std::flat_map<std::string, int> status{{"/health", 200}, {"/ready", 204}};
    std::println("endpoints (range-formatted) = {}", status); // Prints `{"/health": 200, "/ready": 204}`
}
```

---

## 3. C++23 `<ranges>` Views, `std::ranges::to` & Algorithms

| C++23 Range Addition | Header & Paper | Purpose & `libc++` 22 Status |
| :--- | :--- | :--- |
| `std::ranges::to<Container>()` / `std::from_range` | `<ranges>` (`P1206R7`) | Materializes any pipeline into `vector`, `string`, `flat_map`, etc. (**Yes** in `libc++` 22). |
| `views::zip`, `zip_transform`, `adjacent<N>`, `adjacent_transform<N>` | `<ranges>` (`P2321R2`) | Lockstep multi-range iteration & sliding fixed-`N` tuple windows (**Yes** in `libc++` 22). |
| `views::chunk_by`, `views::join_with`, `views::repeat`, `views::as_rvalue` | `<ranges>` (`P2443`, `P2441`, `P2474`, `P2446`) | Predicate grouping, delimiter join, infinite/bounded repeat, move iteration (**Yes** in `libc++` 22). |
| `views::enumerate`, `chunk`, `slide`, `stride`, `cartesian_product`, `as_const` | `<ranges>` (`P2164`, `P2442`, `P1899`, `P2374`, `P2278`) | **Missing in Apple Clang 21 `libc++` 22!** Guard with `__cpp_lib_ranges_*` (see shims). |
| `ranges::fold_left`, `contains`, `starts_with`, `ends_with`, `find_last` | `<algorithm>` (`P2322`, `P2302`, `P1659`, `P1223`) | Left/right folds and containment queries (**Yes** in `libc++` 22; note `__cpp_lib_ranges_fold` macro still unset). |

---

## 4. C Interop (`std::out_ptr`), `resize_and_overwrite` & `<utility>` Helpers

```cpp
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <memory>
#include <string>
#include <utility>

extern "C" inline int c_alloc_int(int** out) {
    *out = static_cast<int*>(std::malloc(sizeof(int)));
    if (!*out) return -1;
    **out = 99;
    return 0;
}

inline bool safe_c_interop_and_fast_string() {
    std::unique_ptr<int, decltype([](int* p) { std::free(p); })> handle;

    // CRITICAL LIFETIME RULE: `std::out_ptr(handle)` calls `handle.reset(raw)` inside
    // `~out_ptr_t()` at the semicolon `;`! NEVER write `if (c_alloc_int(out_ptr(handle)) == 0 && *handle)`
    // — `handle` is still NULL until `;`! Always separate with an `if (init; cond)` semicolon:
    if (int rc = c_alloc_int(std::out_ptr(handle)); rc != 0 || !handle) {
        return false;
    }

    // `resize_and_overwrite` (`P1072R10`): writes directly into uninitialized string buffer (skips memset!)
    std::string hex;
    hex.resize_and_overwrite(8uz, [](char* buf, std::size_t cap) noexcept {
        auto [end, ec] = std::to_chars(buf, buf + cap, 0xCAFEU, 16);
        return static_cast<std::size_t>(end - buf);
    });
    return *handle == 99 && hex.contains("cafe"); // `string::contains` (`P1679R3`)
}
```
- **Additional C++23 `<utility>` / `<bit>` one-liners:** `std::to_underlying(enum_val)` (`P1682`—replaces verbose `static_cast<std::underlying_type_t<E>>(e)`), `std::byteswap(u32)` (`<bit>`, `P1272`), `std::unreachable()` (`<utility>`, `P0627`), and `std::bind_back` / `std::invoke_r<R>` (`<functional>`).
