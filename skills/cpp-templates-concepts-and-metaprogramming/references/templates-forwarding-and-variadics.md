# Templates, CTAD, Forwarding References, Variadic Folds & CRTP

Distilled from **ISO C++ Core Guidelines (`T.40–T.144`)**, **Alheraki's *Modern C++ From Zero to Professional*** (Ch. 23), **Eckel's *Thinking in C++*** (Ch. 16), and **cppreference C++20/C++23**.

## 1. Template Entities, Non-Deduced Contexts & CTAD Rules

| Template Mechanism | Idiomatic C++20/23 Form | Core Rule & Pitfall |
| :--- | :--- | :--- |
| **Function template** | `template <std::integral T> constexpr T sqr(T x)` | **Never partially/explicitly specialize function templates (`T.144`)**—use constrained overloads instead. |
| **Class template** | `template <typename T, std::size_t N> struct Ring` | Supports full and partial specialization (`struct Ring<T*, N>`). |
| **Alias template (`T.42`)** | `template <typename R> using val_t = std::ranges::range_value_t<R>;` | Cannot be specialized directly; wrap a trait struct if partial specialization is needed. |
| **Variable template (`T.142`)** | `template <typename T> inline constexpr bool is_pod_wire_v = ...;` | Always mark namespace-scope variable templates `inline constexpr` to guarantee single ODR address. |
| **Non-deduced parameter** | `lerp(T a, T b, std::type_identity_t<T> t)` | Excludes `t` from template argument deduction so mixed scalar calls (`double`, `double`, `float`) succeed. |
| **CTAD deduction guide** | `Packet(const char*) -> Packet<std::string>;` | Prevents `Packet{"lit"}` from deducing `Packet<const char*>` (dangling pointer risk) or `Packet<char[4]>`. |
| **C++20/23 CTAD upgrades** | Aggregate CTAD (C++20) + Inherited-ctor CTAD (`P2582`, C++23) | Aggregates deduce directly from brace initializers without boilerplate deduction guides in C++20+. |

---

## 2. Forwarding References (`T&&`) vs. Concrete Rvalue References

A parameter of the form `X&&` is a **forwarding reference** (binding both lvalues as `U&` via reference collapsing `& && -> &` and rvalues as `U`) **if and only if** `X` is an cv-unqualified template parameter deduced *by that specific function/lambda call*:

| Declaration Site | Forwarding Ref? | Value Category Bound | Correct Transfer Expression |
| :--- | :---: | :--- | :--- |
| `template <typename T> void fn(T&& x)` | **YES** | Lvalues (`T = U&`) & rvalues (`T = U`) | `std::forward<T>(x)` |
| `[](auto&& x) { ... }` / `auto&& r = expr;` | **YES** | Lvalues & rvalues | `std::forward<decltype(x)>(x)` |
| `template <typename T> void fn(const T&& x)` | **NO** (`const` disqualifies!) | `const` rvalues only | Avoid (`const` rvalues inhibit move!). |
| `template <typename T> void fn(std::vector<T>&& v)` | **NO** (`vector<T>`, not `T`) | Rvalue `std::vector<T>` only | `std::move(v)` |
| `void push(T&& v)` inside `template <class T> class Box` | **NO** (`T` fixed by `Box<T>`) | Rvalue `T` only | `std::move(v)` (`push(const T&)` needed for lvalues!) |

### Compile-Verified CTAD, `type_identity_t` & Hijack-Safe Forwarding Constructor

An unconstrained forwarding constructor `template <typename U> Slot(U&& v)` silently **hijacks the copy constructor** when called with a mutable lvalue (`Slot s1{"a"}; Slot s2{s1};` deduces `U = Slot&`, beating `Slot(const Slot&)`!). Always constrain out self/derived types using `std::remove_cvref_t<U>`:

```cpp
#include <concepts>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>

// 1. Non-deduced `t` via C++20 std::type_identity_t<T>
template <std::floating_point T>
[[nodiscard]] constexpr T lerp_clamped(T a, T b, std::type_identity_t<T> t) noexcept {
    return a + t * (b - a); // lerp_clamped(0.0, 10.0, 0.5f) deduces T = double cleanly
}

// 2. CTAD with explicit decay-safe deduction guides
template <typename T>
struct Packet {
    T payload;
    explicit constexpr Packet(T v) : payload(std::move(v)) {}
};
Packet(const char*) -> Packet<std::string>;
Packet(std::string_view) -> Packet<std::string>;

// 3. Distinguishing class-fixed T&& from deduced U&& + Hijack Guard
template <typename T>
class Slot {
    T value_;
public:
    Slot(const Slot&) = default;
    Slot(Slot&&) noexcept = default;
    Slot& operator=(const Slot&) = default;
    Slot& operator=(Slot&&) noexcept = default;

    // Rvalue-only: T was fixed when Slot<T> was instantiated
    constexpr void set_rvalue_only(T&& v) noexcept(std::is_nothrow_move_assignable_v<T>) {
        value_ = std::move(v);
    }

    // Hijack-safe forwarding constructor: excludes Slot and any subclass of Slot!
    template <typename U>
        requires (!std::derived_from<std::remove_cvref_t<U>, Slot>) &&
                 std::constructible_from<T, U>
    explicit constexpr Slot(U&& v) noexcept(std::is_nothrow_constructible_v<T, U>)
        : value_(std::forward<U>(v)) {}
};
```

---

## 3. Variadic Templates & C++17 Fold Expressions

Never write C++11 recursive base-case + head/tail overloads when a C++17 **fold expression** expresses the pack reduction in one zero-overhead expression:

| Fold Form | Syntax | Expansion for Pack `(e1, e2, e3)` | Empty Pack `()` Behavior |
| :--- | :--- | :--- | :--- |
| **Unary right fold** | `(args op ...)` | `e1 op (e2 op e3)` | Legal **only** for `&&` (`true`), `\|\|` (`false`), `,` (`void()`). **Ill-formed for `+`, `*`, `^`!** |
| **Unary left fold** | `(... op args)` | `(e1 op e2) op e3` | Same empty-pack restriction as unary right fold. |
| **Binary left fold (Preferred)** | `(init op ... op args)` | `(((init op e1) op e2) op e3)` | **Always legal!** Evaluates to `init` when `args...` is empty; required for `os << ... << args`. |
| **Binary right fold** | `(args op ... op init)` | `e1 op (e2 op (e3 op init))` | Always legal; evaluates to `init` when `args...` is empty. |

```cpp
#include <concepts>
#include <cstddef>
#include <type_traits>
#include <utility>
#include <vector>

// Empty-pack-safe binary left fold constrained across every pack element
template <typename... Args>
    requires (std::integral<std::remove_cvref_t<Args>> && ...)
[[nodiscard]] constexpr std::size_t sum_sizes(Args... args) noexcept {
    return (std::size_t{0} + ... + static_cast<std::size_t>(args));
}
static_assert(sum_sizes() == 0uz && sum_sizes(4, 8, 12) == 24uz);

// Single-allocation variadic append via unary comma fold (strictly left-to-right!)
template <typename T, typename... Args>
    requires (std::constructible_from<T, Args> && ...)
void append_pack(std::vector<T>& dst, Args&&... args) {
    dst.reserve(dst.size() + sizeof...(Args));
    (dst.emplace_back(std::forward<Args>(args)), ...);
}
```

> **Fold Precedence Gotcha:** Fold expressions **always require outer parentheses** `( ... )`, and any cast or ternary operator inside a fold pattern must also be parenthesized (`(0uz + ... + (cond ? a : b))`).

---

## 4. Static Mixins: Classic CRTP vs. C++23 `deducing this` (`P0847`)

In C++17/20 **Curiously Recurring Template Pattern (CRTP)**, always make the CRTP base constructor `private` and befriend `Derived` so `struct Bug : Mixin<WrongType>` fails immediately at compile time instead of causing an invalid `static_cast` UB at runtime. In **C++23 (`__cpp_explicit_this_parameter >= 202110L`)**, an explicit object parameter eliminates the `<Derived>` template parameter and `static_cast` entirely:

```cpp
#include <utility>

// C++20 CRTP Mixin (guarded against mismatched Derived parameter)
template <typename Derived>
class ScaleCrtp {
    ScaleCrtp() = default;
    friend Derived; // Blocks `struct Bad : ScaleCrtp<OtherDerived>`
public:
    constexpr void double_in_place() {
        static_cast<Derived&>(*this).scale(2.0);
    }
};

struct Vec1D : ScaleCrtp<Vec1D> {
    double x{};
    explicit constexpr Vec1D(double v) : x(v) {}
    constexpr void scale(double k) noexcept { x *= k; }
};

// C++23 Explicit Object Parameter Mixin: non-template base class, zero static_cast!
struct ScaleMixin {
    template <typename Self>
    constexpr void double_in_place(this Self&& self) {
        std::forward<Self>(self).scale(2.0);
    }
};

struct Vec1DCpp23 : ScaleMixin {
    double x{};
    constexpr void scale(double k) noexcept { x *= k; }
};
```

---

## 5. Template & Deduction Feature-Test Matrix (`<version>`)

| Feature | Macro & Value | GCC | Clang | Apple Clang 21 | MSVC |
| :--- | :--- | :---: | :---: | :---: | :---: |
| Fold expressions | `__cpp_fold_expressions >= 201603L` | 6+ | 3.6+ | **Yes** (`201603L`) | 19.12+ |
| CTAD & deduction guides | `__cpp_deduction_guides >= 201703L` | 7+ | 5+ | **Yes** (`201703L`) | 19.14+ |
| `std::type_identity_t` | `__cpp_lib_type_identity >= 201806L` | 9+ | 8+ | **Yes** (`201806L`) | 19.21+ |
| Explicit object (`deducing this`) | `__cpp_explicit_this_parameter >= 202110L` | 14+ | 18+ | **Yes** (`202110L`) | 19.32+ |
| Inherited-ctor CTAD (`P2582`) | `__cpp_deduction_guides >= 202207L` | 14+ | 19+ | Partial (`201703L`) | 19.51+ |
