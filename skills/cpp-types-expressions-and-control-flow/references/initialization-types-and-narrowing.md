# Initialization, Fundamental Types, Narrowing & Deduction Traps

Distilled from **C++ Core Guidelines (`ES.11`, `ES.20–ES.27`, `ES.46–ES.49`, `ES.64`, `ES.100–ES.107`, `Con.1–Con.5`)** and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 4–5)**.

## 1. Fundamental Types, Literals & Cross-Platform Width Discipline

| Category | Modern C++20/23 Choice | Avoid / Legacy Trap | Key Semantic & Portability Rule |
| :--- | :--- | :--- | :--- |
| **Counts, loop deltas, math** | `int`, `std::int64_t`, `std::ptrdiff_t` (`std::ssize(c)`) | `unsigned` for "never negative" (`ES.106`) | Signed underflow (`0 - 1`) is detectable by UBSan; unsigned wraps to `SIZE_MAX`. |
| **Sizes & `sizeof` match** | `std::size_t` with C++23 `0uz` literal | Bare `unsigned int` (32-bit on 64-bit OS!) | `std::max(vec.size(), 1uz)` deduces `std::size_t` cleanly without cast noise. |
| **Raw bytes / wire buffers** | `std::byte` (`<cstddef>`) or `std::uint8_t` | Plain `char` | Plain `char` is signed on x86_64 macOS/Linux and unsigned on ARM64 Linux! |
| **UTF-8 / Unicode units** | `char8_t` (`u8"..."`), `char16_t`, `char32_t` | `wchar_t` (16-bit Windows, 32-bit POSIX) | `u8"text"` has type `const char8_t[N]` in C++20+, distinct from `const char[N]`. |
| **Exact ABI integers** | `std::int32_t`, `std::uint64_t` (`<cstdint>`) | `long` (32-bit LLP64 Win64, 64-bit LP64 Unix) | Never assume `sizeof(long) == 8` in cross-platform MSVC + Clang/GCC code. |
| **Extended IEEE 754 floats** | `double` / guarded `<stdfloat>` (`std::float64_t`) | Unguarded `#include <stdfloat>` | Apple Clang 21 `libc++` lacks `<stdfloat>`; always guard with `__has_include`. |
| **Null pointer constant** | `nullptr` (`std::nullptr_t`) | `0` or `NULL` (`ES.47`) | `0` deduces as `int` in templates and silently picks integer overloads. |

### Portable `<stdfloat>` Shim Pattern
```cpp
#include <limits>
#if __has_include(<stdfloat>)
#  include <stdfloat>
using f64 = std::float64_t;
#else
using f64 = double;
static_assert(std::numeric_limits<f64>::is_iec559 && sizeof(f64) == 8);
#endif
```

---

## 2. `{}` Direct-List Initialization vs. `()` Direct Initialization

| Initialization Form | Syntax Example | Narrowing Check? | `explicit` Ctor Allowed? | `std::initializer_list` Hijack? |
| :--- | :--- | :---: | :---: | :---: |
| **Default init** | `int x;` / `Widget w;` | N/A | Yes | No (**Trap:** built-ins left indeterminate! `ES.20`) |
| **Value / Direct-list `{}`** | `int x{};` / `int y{42};` | **Yes (error)** | Yes | **Yes** — strongly prefers `initializer_list` ctor |
| **Copy-list `= {}`** | `Widget w = {1, 2};` | **Yes (error)** | **No** | **Yes** — strongly prefers `initializer_list` ctor |
| **Direct `()`** | `std::vector<int> v(5, 2);` | No (truncates) | Yes | **No** — calls `(size_type, const T&)` ctor |
| **Copy `=`** | `auto n = 42;` | No (truncates) | **No** | No |

### Anti-Pattern vs. Idiomatic Fix: `initializer_list` Hijack & C++20 Parenthesized Aggregates
```cpp
#include <cassert>
#include <utility>
#include <vector>

struct Point3D {
    double x{};
    double y{};
    double z{};
};

template <typename T, typename... Args>
T factory_create(Args&&... args) {
    // C++20 P0960 allows `T(args...)` to initialize aggregates (like Point3D) too,
    // WITHOUT triggering std::initializer_list hijack on containers like std::vector!
    return T(std::forward<Args>(args)...);
}

void verify_init_semantics() {
    std::vector<int> hijacked{5, 2};   // [5, 2]          -> size() == 2
    std::vector<int> repeated(5, 2);   // [2, 2, 2, 2, 2] -> size() == 5
    auto v = factory_create<std::vector<int>>(5uz, 2);
    auto p = factory_create<Point3D>(1.0, 2.5, -3.0); // Works in C++20+!
    assert(hijacked.size() == 2uz && repeated.size() == 5uz && v.size() == 5uz && p.y == 2.5);
}
```

---

## 3. Mixed Signed/Unsigned Safety & Checked Narrowing (`ES.100`, `ES.46`)

When signed and unsigned operands of equal or unsigned-greater rank meet in `<, <=, >, >=, ==, +, -`, the signed operand converts modulo `2^N` to the unsigned type:
- `int a = -1; unsigned b = 1u; (a < b)` evaluates `4294967295u < 1u` -> **`false`**!
- Subtracting two `std::size_t` values (`if (vec.size() - 1 >= 0)`) is an **infinite-loop / out-of-bounds bug** when `vec.empty()`, because `0uz - 1uz` wraps to `SIZE_MAX`.

```cpp
#include <cstdint>
#include <optional>
#include <utility>

// GOOD: Mathematically exact signed/unsigned comparisons via C++20 <utility>
[[nodiscard]] constexpr bool index_valid(std::ptrdiff_t idx, std::size_t len) noexcept {
    return std::cmp_greater_equal(idx, 0) && std::cmp_less(idx, len);
}

// GOOD: Lossless range check before narrowing cast (replaces ad-hoc bounds checks)
template <typename Target, typename Source>
[[nodiscard]] constexpr std::optional<Target> checked_narrow(Source value) noexcept {
    if (std::in_range<Target>(value)) {
        return static_cast<Target>(value);
    }
    return std::nullopt;
}

static_assert(index_valid(0, 1uz) && !index_valid(-1, 1uz));
static_assert(checked_narrow<std::uint16_t>(65535) == 65535u);
static_assert(!checked_narrow<std::uint16_t>(-1).has_value());
static_assert(!checked_narrow<std::int8_t>(200).has_value());
```

---

## 4. `auto`, `decltype(auto)` & Complex `const` Initialization (`ES.11`, `ES.28`)

### Deduction Cheat Sheet & Classic Traps
1. **`auto` strips top-level cv-qualifiers and references:**
   - `const std::string& name_ref = user.name();`
   - `auto copy = name_ref;` -> `std::string` (**allocates/copies**!). Use `const auto& alias = name_ref;`.
2. **Brace deduction split (`N3922`):**
   - `auto a{10};` -> `int` (single element required).
   - `auto b = {10};` -> `std::initializer_list<int>` (never use unless specifically constructing an initializer list, whose backing array dies at the end of the full-expression if returned!).
3. **Proxy reference trap (`std::vector<bool>`):**
   - `std::vector<bool>::operator[]` returns a by-value proxy object holding a pointer/mask into the bit-vector.
   - `auto bit = flags[0];` deduces `std::vector<bool>::reference` (the proxy, **not** `bool`!). If `flags` is a temporary (`auto bit = get_flags()[0];`), `bit` immediately **dangles**! Force `bool bit = flags[0];` or `auto bit = static_cast<bool>(flags[0]);`.
4. **`decltype(auto)` parenthesization trap:**
   - `decltype(expr)` inspects the declared type if `expr` is an unparenthesized id-expression (`x`), **but** inspects value category if `expr` is any general lvalue expression (`(x)` -> `T&`)!

```cpp
#include <cstdint>
#include <utility>

// ANTI-PATTERN: Parenthesizing a local variable in `decltype(auto)` returns dangling `int&`!
// decltype(auto) broken() { int x = 42; return (x); } // UB: returns int& to dead stack local!

// IDIOMATIC: Perfect return-type forwarding wrapper using `decltype(auto)`
template <typename Fn, typename... Args>
decltype(auto) trace_call(Fn&& fn, Args&&... args) {
    return std::forward<Fn>(fn)(std::forward<Args>(args)...);
}

// IDIOMATIC: Immediately-Invoked Lambda Expression (IILE) for complex `const` init (ES.28, Con.4)
[[nodiscard]] std::uint32_t compute_baud_divisor(int mode, std::uint32_t clk_hz) noexcept {
    const std::uint32_t divisor = [&]() noexcept -> std::uint32_t {
        switch (mode) {
            case 0:  return clk_hz / 9600u;
            case 1:  return clk_hz / 115200u;
            default: return clk_hz / 1000000u;
        }
    }(); // Note trailing `()` — initializes `divisor` once as `const` without mutable scratch state!
    return divisor;
}
```

### Named Cast Discipline (`ES.48–ES.50`)
- Ban C-style casts `(T)x` and functional casts `T(x)` on pointers/unrelated types because `(T)x` silently tries `const_cast`, `static_cast`, and `reinterpret_cast` in sequence (and can cast to an inaccessible base class!).
- Use `static_cast<T>(x)` for well-defined numeric/hierarchy conversions, `std::bit_cast<To>(from)` (`<bit>`, C++20) for type-punning same-sized `TriviallyCopyable` values (**never** `reinterpret_cast` or `union` punning, which violates strict aliasing UB `C.183`!), and treat `const_cast` on an originally `const` object as **Undefined Behavior** (`ES.50`).
