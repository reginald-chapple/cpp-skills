# C++20 Concepts, Subsumption, `<type_traits>` & `if constexpr`

Distilled from **ISO C++ Core Guidelines (`T.10–T.31`, `T.120–T.150`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 24–25), and **cppreference C++20/C++23**.

## 1. Four Equivalent Ways to Constrain Templates (`T.10`, `T.13`)

| Syntax Form | Example | Best Use Case |
| :--- | :--- | :--- |
| **Type-constraint (`T.13`)** | `template <std::integral T> constexpr T gcd(T a, T b);` | **Default choice** when a single unary/multi-arg concept constrains `T` (`template <std::derived_from<Base> D>`). |
| **Abbreviated function (`auto`)** | `constexpr auto norm_sq(std::floating_point auto x)` | Concise one-off generic helpers where `T` is not named again in the body. |
| **Leading `requires` clause** | `template <typename T> requires std::integral<T> && (sizeof(T) >= 4)` | Combining multiple concepts, compile-time size checks, or multi-type relations. |
| **Trailing `requires` clause** | `constexpr void clear() requires std::is_trivially_destructible_v<T>;` | Conditionally enabling **non-template member functions** inside a class template! |

> **Core Guideline `T.150`:** Verify concrete types against your concepts at definition sites with `static_assert(MyConcept<ConcreteType>);` so missing operations fail at the class definition rather than deep inside caller instantiations.

---

## 2. Standard `<concepts>` & `<ranges>` Concept Catalog (`T.11`)

| Header | Standard Concepts | Key Semantic Guarantee |
| :--- | :--- | :--- |
| `<concepts>` | `std::same_as<T, U>`, `std::derived_from<D, B>`, `std::convertible_to<From, To>` | `same_as` is **symmetric** (`same_as<T, U>` subsumes `same_as<U, T>`), unlike `is_same_v`! |
| `<concepts>` | `std::integral<T>`, `std::signed_integral<T>`, `std::unsigned_integral<T>`, `std::floating_point<T>` | Built-in arithmetic categories (note: `bool` and `char` satisfy `std::integral`!). |
| `<concepts>` | `std::destructible<T>`, `std::constructible_from<T, Args...>`, `std::move_constructible<T>`, `std::copyable<T>` | Lifecycle & construction requirements (`std::movable<T>` + copy = `std::copyable<T>`). |
| `<concepts>` | `std::semiregular<T>`, `std::regular<T>`, `std::totally_ordered<T>` | Value-type foundations (`regular` = `semiregular` + `equality_comparable`). |
| `<concepts>` | `std::invocable<F, Args...>`, `std::regular_invocable<F, Args...>`, `std::predicate<F, Args...>` | Callables (functions, lambdas, member pointers via `std::invoke`). |
| `<ranges>` | `std::ranges::input_range`, `forward_range`, `random_access_range`, `contiguous_range`, `sized_range` | Range hierarchy with built-in subsumption (`contiguous_range` subsumes `random_access_range`). |

---

## 3. Writing Custom `concept`s & Atomic Constraint Subsumption

### Four Requirement Kinds Inside a `requires` Expression
```cpp
#include <concepts>
#include <cstddef>

template <typename H, typename Key>
concept NothrowHashFor = requires(const H& h, const Key& k) {
    typename H::result_type;                                  // 1. Type requirement
    h(k);                                                     // 2. Simple requirement (valid expr)
    { h(k) } noexcept -> std::convertible_to<std::size_t>;    // 3. Compound requirement
    requires (sizeof(typename H::result_type) >= 4);          // 4. Nested boolean requirement!
};
```
- **Compound `->` Trap #1:** `{ expr } -> ConcreteType;` is a **compile error** in C++20/23! Always write `{ expr } -> std::same_as<ConcreteType>;` or `{ expr } -> std::convertible_to<ConcreteType>;`.
- **Nested `requires` Trap #2:** Inside `requires(...) { ... }`, writing bare `sizeof(T) >= 4;` only tests whether `sizeof(T) >= 4` is *syntactically well-formed* (**always true**, even when `sizeof(T) == 1`!). Prefix boolean predicates with `requires`: `requires (sizeof(T) >= 4);`.

### Subsumption Rules: Why `concept` Beats `constexpr bool` Traits
During overload resolution, constraint `P` **subsumes** constraint `Q` only when `P`'s conjunctive/disjunctive normal form of **atomic constraints** logically implies `Q`. The compiler expands **named `concept`s**, but treats any `constexpr bool` variable (`std::is_integral_v<T>`) as an **opaque, indivisible atom**:

```cpp
#include <cstdint>
#include <ranges>

// GOOD: Named concept hierarchy -> clean subsumption without `!` negation hacks (`T.25`)
template <typename R>
concept ByteBuffer = std::ranges::input_range<R> &&
                     (sizeof(std::ranges::range_value_t<R>) == 1);

template <typename R>
concept ContiguousByteBuffer = ByteBuffer<R> && std::ranges::contiguous_range<R>;

template <ByteBuffer R>
constexpr int dispatch_io(const R&) noexcept { return 1; } // General O(N) iterator path

template <ContiguousByteBuffer R>
constexpr int dispatch_io(const R&) noexcept { return 2; } // Wins unambiguously for span/array/vector!

constexpr std::uint8_t kPacket[4] = {0xDE, 0xAD, 0xBE, 0xEF};
static_assert(dispatch_io(kPacket) == 2);
```
- **Broken pattern to avoid:** Defining `inline constexpr bool is_byte_buf_v = ...;` and `inline constexpr bool is_contig_byte_buf_v = is_byte_buf_v<R> && ...;` causes **ambiguous call errors** because two distinct `constexpr bool` expressions never subsume each other!

---

## 4. `<type_traits>` Hygiene & `if constexpr` (`P2593R1` vs. C++20)

### Critical `<type_traits>` Transformations & Queries
| Trait (`<type_traits>`) | Purpose & Trap Prevention |
| :--- | :--- |
| `std::remove_cvref_t<T>` (C++20) | **Mandatory before value-type queries** on forwarding references (`T = const int&` -> `int`). |
| `std::decay_t<T>` | Strips cvref **and** decays `U[N] -> U*` and `Fn -> Fn*` (use when storing values in tuples/closures). |
| `std::is_trivially_copyable_v<T>` | Required before `std::bit_cast`, `std::memcpy`, DMA, or lock-free `std::atomic<T>`. |
| `std::is_scoped_enum_v<T>` (C++23) | Distinguishes `enum class E` from unscoped C `enum` (`std::is_enum_v<T>` matches both). |
| `std::reference_converts_from_temporary_v<T, U>` (C++23) | Detects dangling wrapper constructors (`const std::string&` constructed from `const char*`). |

### Compile-Time Branching with `if constexpr` & Exhaustive `static_assert`
In `if constexpr (cond)`, untaken branches are **discarded** during template instantiation (so type-specific operations like `std::to_underlying(val)` only need to be valid for that branch's `T`). However, non-dependent syntax and pre-C++23 `static_assert(false)` are still checked eagerly on older compilers:

```cpp
#include <concepts>
#include <cstdint>
#include <type_traits>
#include <utility>

template <typename...>
inline constexpr bool always_false_v = false;

template <typename T>
[[nodiscard]] constexpr std::uint64_t encode_wire_u64(T&& val) noexcept {
    using U = std::remove_cvref_t<T>; // Strip `const` and `&` BEFORE querying traits!

    if constexpr (std::is_scoped_enum_v<U>) {
        return static_cast<std::uint64_t>(std::to_underlying(val));
    } else if constexpr (std::same_as<U, bool>) {
        return val ? 1ULL : 0ULL;     // Handle `bool` explicitly since std::integral<bool> is true!
    } else if constexpr (std::integral<U>) {
        return static_cast<std::uint64_t>(val);
    } else {
        // C++23 DR P2593R1 / CWG2518 (GCC 13+, Clang 17+, Apple Clang 16+, MSVC 19.40+)
        // legalizes `static_assert(false)` directly inside uninstantiated branches:
#if defined(__cpp_static_assert) && __cpp_static_assert >= 202306L
        static_assert(false, "encode_wire_u64 requires bool, integral, or enum class");
#else
        static_assert(always_false_v<U>, "encode_wire_u64 requires bool, integral, or enum class");
#endif
    }
}
```

---

## 5. Concepts, Type Traits & `if constexpr` Toolchain Matrix (`<version>`)

| Feature | Macro & Value | GCC | Clang | Apple Clang 21 | MSVC |
| :--- | :--- | :---: | :---: | :---: | :---: |
| C++20 `concept` / `requires` | `__cpp_concepts >= 202002L` | 10+ | 10+ | **Yes** (`202002`) | 19.30+ |
| `<concepts>` library | `__cpp_lib_concepts >= 202002L` | 10+ | 13+ | **Yes** (`202207L`) | 19.30+ |
| `std::remove_cvref_t` | `__cpp_lib_remove_cvref >= 201711L` | 9+ | 8+ | **Yes** (`201711L`) | 19.21+ |
| `std::is_scoped_enum_v` | `__cpp_lib_is_scoped_enum >= 202011L` | 11+ | 12+ | **Yes** (`202011L`) | 19.30+ |
| `static_assert(false)` in `if constexpr` (`P2593`) | `__cpp_static_assert >= 202306L` | 13+ | 17+ | **Yes** (`202306L`) | 19.40+ |
