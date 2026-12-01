# Compile-Time Containers, `.rodata` Lookup Tables & `static_assert`

Distilled from **ISO C++ Core Guidelines (`Per.11`, `Con.5`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 38), and **cppreference C++20/C++23**.

## 1. Transient `constexpr` Dynamic Allocation Rules (`C++20` & `C++23`)

C++20 (`__cpp_constexpr_dynamic_alloc >= 201907L`) and C++23 allow heap allocations via `std::allocator<T>`, `new`/`delete`, `std::vector<T>`, `std::string`, and `std::unique_ptr<T>` during constant evaluation—subject to the **Transient Allocation Rule**:

1. **Every compile-time heap block must be freed before constant evaluation ends:**
   - `constexpr std::vector<int> kBad{1, 2, 3};` -> **COMPILE ERROR** (the `vector`'s heap pointer cannot persist into runtime `.rodata`!).
   - `constexpr int sum = [] { std::vector<int> v{1, 2, 3}; return v[0] + v[2]; }();` -> **VALID** (`v`'s destructor frees the transient allocation before the constant expression completes).
2. **No `reinterpret_cast`, `union` type-punning, or uninitialized reads:** The compiler's constant-expression interpreter tracks exact active lifetimes, bounds, and provenance—any out-of-bounds access, use-after-free, signed overflow, or memory leak inside `constexpr`/`consteval` is caught as a **guaranteed compile-time error** (zero UB!).

| Standard Facility | Header & Macro | `constexpr` Status | Apple Clang 21 (`libc++`) |
| :--- | :--- | :--- | :---: |
| `std::array<T, N>`, `std::span`, `std::string_view` | `<array>`, `<span>`, `<string_view>` | Persistent `.rodata` **and** transient | **Yes** |
| `std::vector<T>` & `std::string` | `__cpp_lib_constexpr_vector >= 201907L` | **Transient only** (must destroy before exit) | **Yes** (`201907L`) |
| `<algorithm>` (`ranges::sort`, `unique`, `copy`) | `__cpp_lib_constexpr_algorithms >= 201806L` | Full compile-time sorting/searching | **Yes** (`201806L`) |
| `std::unique_ptr<T>` (`P2273R3`) | `__cpp_lib_constexpr_memory >= 202202L` | **Transient only** (C++23) | **Yes** (`202202L`) |
| `std::bitset<N>` (`P2417R2`) | `__cpp_lib_constexpr_bitset >= 202207L` | Persistent `.rodata` **and** transient (C++23) | **Yes** (`202207L`) |
| Integral `std::to_chars` / `std::from_chars` (`P2291`) | `__cpp_lib_constexpr_charconv >= 202207L` | Compile-time integer parsing/formatting (C++23) | **Yes** (`202207L`) |
| `std::optional<T>` & `std::variant<Ts...>` (`P2231`) | `__cpp_lib_optional >= 202106L` | Full `constexpr` mutation & `.emplace()` | **Yes** (`202110L`) |

---

## 2. Two-Phase Bake Pattern: `constexpr std::vector<T>` -> `.rodata` `std::array<T, N>`

When the final size of a filtered, deduplicated, or parsed table is not known ahead of time, run a `constexpr` builder twice inside a `consteval` wrapper: **Pass 1** queries `.size()` as a constant expression to fix `N`, and **Pass 2** copies the elements into an exact-sized `std::array<T, N>` stored in read-only `.rodata`:

```cpp
#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

// IMPORTANT: Make `Builder` `constexpr` (or pass a stateless lambda `[] { ... }`), NOT `consteval`!
// Pointers to `consteval` immediate functions CANNOT be non-type template arguments (`template <auto>`).
constexpr std::vector<std::uint32_t> build_unique_http_codes() {
    std::vector<std::uint32_t> v{404, 200, 500, 200, 301, 404, 204};
    std::ranges::sort(v);
    auto [first, last] = std::ranges::unique(v);
    v.erase(first, last);
    return v;
}

template <auto Builder>
consteval auto bake_to_array() {
    constexpr std::size_t N = Builder().size(); // Pass 1: exact element count; temp vector freed
    using Elem = typename decltype(Builder())::value_type;
    std::array<Elem, N> out{};
    auto tmp = Builder();                       // Pass 2: copy elements; temp vector freed on return
    std::ranges::copy(tmp, out.begin());
    return out;
}

// Emitted as a 20-byte read-only `.rodata` array `{200, 204, 301, 404, 500}`—zero runtime init!
inline constexpr auto kHttpCodes = bake_to_array<build_unique_http_codes>();
static_assert(kHttpCodes.size() == 5uz && kHttpCodes[0] == 200U && kHttpCodes[4] == 500U);
```

---

## 3. Zero-Cost `.rodata` Lookup Tables & C++23 Compile-Time Parsing

```cpp
#include <array>
#include <charconv>
#include <cstdint>
#include <memory>
#include <string_view>

// 1. 1 KiB CRC-32C (Castagnoli) table generated at compile time into `.rodata`
consteval std::array<std::uint32_t, 256> make_crc32c_table() noexcept {
    std::array<std::uint32_t, 256> tbl{};
    for (std::uint32_t i = 0; i < 256U; ++i) {
        std::uint32_t crc = i;
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc >> 1) ^ ((crc & 1U) ? 0x82F63B78U : 0U);
        }
        tbl[i] = crc;
    }
    return tbl;
}

inline constexpr auto kCrc32cTable = make_crc32c_table();
static_assert(kCrc32cTable[0] == 0U && kCrc32cTable[1] == 0xF26B8303U);

// 2. C++23 `constexpr std::unique_ptr` (`P2273`) + `constexpr std::from_chars` (`P2291`)
consteval int sum_csv_ints(std::string_view csv) {
    auto acc = std::make_unique<int>(0); // Heap-allocated at compile time; freed at return!
    while (!csv.empty()) {
        int val = 0;
        auto [ptr, ec] = std::from_chars(csv.data(), csv.data() + csv.size(), val);
        if (ec == std::errc{}) {
            *acc += val;
        }
        auto comma = csv.find(',');
        if (comma == std::string_view::npos) break;
        csv.remove_prefix(comma + 1uz);
    }
    return *acc;
}

static_assert(sum_csv_ints("10,25,7") == 42);
```

---

## 4. `static_assert` Discipline & Compiler Step-Limit Flags

1. **Single-argument & C++26 user-generated messages:** `static_assert(expr);` (C++17) and `static_assert(expr, "literal");` enforce layout (`sizeof(Header) == 64`), alignment (`alignof(Slot) == 64`), trivial copyability, and LUT boundary values directly in headers.
2. **C++23 Narrowing Contextual Conversions Rejected (`P1401R5`):** Narrowing conversions to `bool` inside `static_assert` and `if constexpr` (such as `static_assert(sizeof(T));` on some non-boolean/pointer-like conversions) were tightened in C++23—always write explicit predicates (`static_assert(sizeof(T) > 0);`).
3. **Raising Interpreter Step & Allocation Budgets for Large LUTs:**

| Compiler | Step / Ops Limit Flag | Loop / Depth Flag | Default Step Limit |
| :--- | :--- | :--- | :--- |
| **Clang / Apple Clang** | `-fconstexpr-steps=N` | `-fconstexpr-depth=M` | `1,048,576` steps (`512` depth) |
| **GCC (`g++`)** | `-fconstexpr-ops-limit=N` | `-fconstexpr-loop-limit=K` / `-fconstexpr-depth=M` | `33,554,432` ops (`262,144` loop) |
| **MSVC (`cl.exe`)** | `/constexpr:stepsN` | `/constexpr:depthM` | `1,000,000` steps (`512` depth) |
