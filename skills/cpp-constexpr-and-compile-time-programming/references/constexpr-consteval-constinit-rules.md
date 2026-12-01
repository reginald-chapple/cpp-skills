# `constexpr`, `consteval`, `constinit` & `if consteval` Rules

Distilled from **ISO C++ Core Guidelines (`Con.5`, `Per.11`, `T.123`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 38), **`cpp23m`** (`10.04`, `12.05`), and **cppreference C++20/C++23**.

## 1. The Compile-Time Specifier Matrix (`const` vs. `constexpr` vs. `consteval` vs. `constinit`)

| Specifier | Valid Targets | Init Timing | Runtime Mutable? | Can Run at Runtime? | Key Guarantee & Gotcha |
| :--- | :--- | :--- | :---: | :---: | :--- |
| **`const`** | Variables, member fns | Compile or runtime | **No** | N/A | `const int n = read_io();` is dynamic init—**not** a constant expression! |
| **`constexpr` (object)** | Local, static, member vars | **Compile time** | **No** (implies `const`) | N/A | Requires literal type (`constexpr` ctor + `constexpr` dtor). Use `static constexpr` for local LUTs! |
| **`constexpr` (fn)** | Functions, ctors, dtors, `virtual` fns | N/A | N/A | **Yes** | Dual-mode; implicitly `inline`. Only evaluates at compile time when context demands a constant expression. |
| **`consteval` (C++20)** | Functions, constructors | N/A | N/A | **Never!** | Immediate function: **every** call folds to a compile-time constant or fails compilation; emits zero object code. |
| **`constinit` (C++20)** | `static` or `thread_local` vars **only** | **Compile time** | **Yes!** | N/A | Prevents Static Initialization Order Fiasco (SIOF) and TLS init-guard overhead while staying mutable. |

> **Forcing Compile-Time Evaluation in Expressions:** In C++23 (`P0849`), `auto(expr)` decays a value, while a helper `template <auto V> inline constexpr auto force_consteval_v = V;` or assigning to a `constexpr` local (`constexpr auto k = fn(4);`) guarantees compile-time folding even when `fn` is `constexpr` rather than `consteval`.

---

## 2. `consteval` Validators & SIOF-Proof `constinit` State

```cpp
#include <cstdint>
#include <stdexcept>

// 1. `consteval` domain validator: `throw` in untaken branch is legal; if reached,
// the compiler halts compilation and prints the exact diagnostic string!
consteval std::uint16_t checked_user_port(int port) {
    if (port < 1024 || port > 65535) {
        throw std::out_of_range("TCP/UDP port must be in [1024, 65535]");
    }
    return static_cast<std::uint16_t>(port);
}
constexpr std::uint16_t kMetricsPort = checked_user_port(9090); // OK
static_assert(kMetricsPort == 9090U);
// constexpr auto kBad = checked_user_port(80);                 // COMPILE ERROR!

// 2. `constinit` eliminates Static Initialization Order Fiasco (SIOF)
consteval std::uint64_t splitmix64_seed(std::uint64_t x) noexcept {
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

// Placed directly in `.data` at link time before any TU's dynamic constructors run,
// yet freely mutable at runtime (unlike `constexpr`)!
inline constinit std::uint64_t g_rng_state = splitmix64_seed(42ULL);

// `thread_local constinit` avoids generating hidden `__cxa_guard` / TLS-init branches on every access!
thread_local constinit std::uint32_t t_reentry_depth = 0U;
```

---

## 3. C++23 `if consteval` (`P1938`) vs. `std::is_constant_evaluated()`

### Why `if constexpr (std::is_constant_evaluated())` Is Always Broken
1. **`if constexpr (std::is_constant_evaluated())` (BUG):** The condition of `if constexpr` is *manifestly constant-evaluated*, so `is_constant_evaluated()` evaluates to **`true` unconditionally**, discarding the fast runtime `else` branch!
2. **`if (std::is_constant_evaluated())` (C++20):** Works for runtime vs compile-time branching, **but cannot call `consteval` functions** inside its `if` block because a plain `if` does not create an immediate function context.
3. **`if consteval { ... } else { ... }` (C++23 `P1938R3`):** **No parentheses** around the condition, **braces `{}` required**, supports `if !consteval { ... }`, prevents the `if constexpr` typo syntactically, **and** turns the true branch into an immediate context where calling `consteval` helpers is legal!

### Portable `<cmath>` Dispatch Across `libc++` / `libstdc++` / MSVC
Apple Clang 21 (`libc++` 220106) still lacks C++23 `P0533R9` (`__cpp_lib_constexpr_cmath` is undefined—even `std::abs(-3.5)` and `std::sqrt(2.0)` fail in constant expressions on macOS!). Use `if consteval` to pair a `consteval` algorithm with hardware `<cmath>` at runtime:

```cpp
#include <cmath>
#include <stdexcept>

consteval double newton_sqrt_ct(double x) {
    if (x < 0.0) throw std::domain_error("sqrt domain error: x < 0");
    if (x == 0.0) return 0.0;
    double g = x;
    for (int i = 0; i < 32; ++i) {
        g = 0.5 * (g + x / g);
    }
    return g;
}

[[nodiscard]] constexpr double portable_sqrt(double x) {
    if consteval {
        return newton_sqrt_ct(x); // Legal in C++23 `if consteval`!
    } else {
        return std::sqrt(x);      // Emits single hardware FSQRT / VSQRTSD at runtime
    }
}

static_assert(portable_sqrt(2.0) > 1.41421356 && portable_sqrt(2.0) < 1.41421357);
```

---

## 4. `constexpr` Custom Classes & C++23 Constant-Evaluation Relaxations

A user-defined class is a **literal type** (usable in `constexpr` variables and non-type template parameters when structural) when it provides at least one `constexpr` constructor and a **`constexpr` destructor** (`constexpr ~T() noexcept = default;`). Non-`constexpr` member functions (e.g., logging/printing) may coexist freely on the same class (`cpp23m` `12.05`):

```cpp
#include <cstdint>
#include <stdexcept>

class Time24 {
    std::uint8_t hour_{0};
    std::uint8_t min_{0};
public:
    constexpr Time24(int h, int m)
        : hour_(static_cast<std::uint8_t>(h)), min_(static_cast<std::uint8_t>(m)) {
        if (h < 0 || h >= 24 || m < 0 || m >= 60) {
            throw std::invalid_argument("Time24 requires h in [0,23], m in [0,59]");
        }
    }
    constexpr ~Time24() noexcept = default;
    [[nodiscard]] constexpr int total_minutes() const noexcept { return hour_ * 60 + min_; }
};

// C++23 P2647R1: `static constexpr` local lookup tables ARE now permitted inside `constexpr` functions!
[[nodiscard]] constexpr char hex_nibble(unsigned v) noexcept {
    static constexpr char kDigits[] = "0123456789ABCDEF";
    return kDigits[v & 0xFU];
}

static_assert(Time24{14, 30}.total_minutes() == 870 && hex_nibble(15U) == 'F');
```

---

## 5. Constant-Evaluation Feature-Test Matrix (`<version>`)

| C++20/23 Feature | Feature-Test Macro | GCC | Clang | Apple Clang 21 (`libc++`) | MSVC |
| :--- | :--- | :---: | :---: | :---: | :---: |
| `consteval` + `P2564` upward propagation | `__cpp_consteval >= 202211L` | 14+ (`201811L` in 11+) | 17+ | **Yes** (`202211L`) | 19.52+ (`19.29+` base) |
| `constinit` | `__cpp_constinit >= 201907L` | 10+ | 10+ | **Yes** (`201907L`) | 19.29+ |
| `if consteval` (`P1938`) | `__cpp_if_consteval >= 202106L` | 12+ | 14+ | **Yes** (`202106L`) | 19.44+ |
| `static constexpr` in `constexpr` fn (`P2647`) | `__cpp_constexpr >= 202211L` | 13+ | 16+ | **Yes** (`202211L`) | 19.51+ |
| `constexpr <cmath>` (`P0533R9`) | `__cpp_lib_constexpr_cmath >= 202202L` | Partial (builtin ext) | **No** | **Missing!** (Use `if consteval`) | 19.52+ |
