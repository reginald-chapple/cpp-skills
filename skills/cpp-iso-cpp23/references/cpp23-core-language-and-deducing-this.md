# ISO C++23 Core Language & `deducing this` Idioms

Distilled from **cppreference C++23 (`ISO/IEC 14882:2024`)**, **Alheraki's *Modern C++ From Zero to Professional***, and **WG21 C++23 papers (`P0847`, `P2128`, `P1169`, `P1938`, `P0330`, `P0849`, `P1774`, `P2718`, `P2266`)**.

## 1. Complete ISO C++23 Core Language Feature Summary

| C++23 Feature & Paper | Syntax / Feature-Test Macro | Key ISO C++23 Rule & Gotcha |
| :--- | :--- | :--- |
| **Standard version macro** | `#if __cplusplus >= 202302L` | Pass `/Zc:__cplusplus` on MSVC (`cl.exe` otherwise reports `199711L`!). |
| **Explicit object (`deducing this`, `P0847`)** | `decltype(auto) get(this Self&& self)` (`__cpp_explicit_this_parameter`) | Cannot be `virtual` or carry trailing `const`/`&`/`&&` qualifiers; `this` inside body is **disallowed** (use `self`). |
| **Multidimensional `operator[]` (`P2128`)** | `T& operator[](std::size_t r, std::size_t c)` (`__cpp_multidimensional_subscript`) | Unparenthesized `m[i, j]` now calls 2-arg `operator[]` (write `m[(i, j)]` only for C comma expressions). |
| **`static operator()` & `static operator[]` (`P1169`, `P2589`)** | `static constexpr bool operator()(int a, int b)` / `[]() static { ... }` | Eliminates hidden dummy `this` pointer parameter in stateless comparators, hashers, and lambdas! |
| **`if consteval` (`P1938`)** | `if consteval { ... } else { ... }` (`__cpp_if_consteval >= 202106L`) | **No `()` around condition, `{}` braces mandatory!** Allows calling `consteval` fns in the true block. |
| **`size_t` / signed-size literals (`P0330`)** | `auto n = 0uz; auto d = -1z;` (`__cpp_size_t_suffix >= 202011L`) | `uz`/`UZ` produces `std::size_t`; `z`/`Z` produces the corresponding signed size type (`std::ptrdiff_t`). |
| **Decay-copy `auto(x)` / `auto{x}` (`P0849`)** | `erase(v, auto(v.front()));` (`__cpp_auto_cast >= 202110L`) | Produces a prvalue `std::decay_t<decltype(x)>` copy directly in language syntax. |
| **Optimizer assumption (`P1774`)** | `[[assume(n > 0 && (n % 16) == 0)]];` (`__has_cpp_attribute(assume)`) | **Expression is NOT evaluated; if false at runtime, immediate Undefined Behavior!** |
| **Range-`for` lifetime fix (`P2718`)** | `for (auto& x : get_tmp().items())` (`__cpp_range_based_for >= 202211L`) | Extends *all* temporaries inside the range initializer across the loop body (fixed C++20 dangling bug!). |
| **Simpler implicit move (`P2266`)** | `return local_var;` (`__cpp_implicit_move >= 202207L`) | Treats returned local variables/parameters uniformly as xvalues whenever move-eligible. |
| **Preprocessor & syntax cleanups** | `#elifdef`, `#elifndef` (`P2334`), `#warning` (`P2437`), `for (using T = ...; ...)` (`P2360`) | Labels allowed at end of compound block (`END: }`, `P2324`); `\N{...}` & `\x{...}` delimited escapes (`P2071`, `P2290`). |

---

## 2. Explicit Object Parameters (`deducing this`, `P0847`) + `std::forward_like` (`P2445`)

Before C++23, forwarding a member subobject with exact value category and `const`ness required **four nearly identical overloads** (`&`, `const&`, `&&`, `const&&`). Combining `this Self&& self` with `std::forward_like<Self>(self.member)` collapses all four into one template:

```cpp
#include <array>
#include <cstddef>
#include <type_traits>
#include <utility>

// 1. Deduplicating `&`, `const&`, `&&`, `const&&` accessors in a single member template
template <typename T>
class Box {
    T item_;
public:
    explicit constexpr Box(T v) : item_(std::move(v)) {}

    template <typename Self>
    [[nodiscard]] constexpr decltype(auto) value(this Self&& self) noexcept {
        // `forward_like<Self>` transfers both constness AND lvalue/rvalue category of `Self`!
        return std::forward_like<Self>(self.item_);
    }
};

// Proof of exact 4-way value-category + const preservation:
static_assert(std::is_same_v<decltype(std::declval<Box<int>&>().value()), int&>);
static_assert(std::is_same_v<decltype(std::declval<const Box<int>&>().value()), const int&>);
static_assert(std::is_same_v<decltype(std::declval<Box<int>&&>().value()), int&&>);
static_assert(std::is_same_v<decltype(std::declval<const Box<int>&&>().value()), const int&&>);

// 2. Zero-overhead recursive stateless lambda (no `std::function` heap/indirect-call tax!)
inline constexpr auto gcd_u32 = [](this auto self, unsigned a, unsigned b) constexpr noexcept -> unsigned {
    return b == 0U ? a : self(b, a % b);
};
static_assert(gcd_u32(48U, 18U) == 6U);

// 3. By-value `this` (`this SmallVal self`) passes small trivially-copyable structs in CPU registers!
struct Counter {
    std::size_t n{0};
    [[nodiscard]] constexpr Counter next(this Counter self) noexcept {
        ++self.n;
        return self;
    }
};
```

> **Why `std::forward_like<Self>(self.item_)` Instead of `std::forward<Self>(self).item_`?** For direct non-reference data members the two match, **but** if `item_` is accessed through a pointer/span/container (`self.vec_[i]`), `std::forward<Self>(self).vec_[i]` yields an **lvalue** `T&` even when `Self` is an rvalue `Box&&`! `std::forward_like<Self>(self.vec_[i])` always applies `Self`'s exact rvalue/const qualification.

---

## 3. Multidimensional `operator[i, j]`, `static` Functors, `auto(x)` & `[[assume]]`

```cpp
#include <array>
#include <cstddef>
#include <utility>
#include <vector>

// 1. C++23 multidimensional subscript `operator[r, c]` (`P2128`) + `deducing this`
template <typename T, std::size_t Rows, std::size_t Cols>
struct FixedMatrix {
    std::array<T, Rows * Cols> data{};

    template <typename Self>
    [[nodiscard]] constexpr decltype(auto) operator[](this Self&& self,
                                                      std::size_t r,
                                                      std::size_t c) noexcept {
        return std::forward_like<Self>(self.data[r * Cols + c]);
    }
};

// 2. `static operator()` (`P1169`) + `0uz` (`P0330`) + guarded `[[assume]]` (`P1774`)
struct AlignUp64 {
    [[nodiscard]] static constexpr std::size_t operator()(std::size_t n) noexcept {
#if __has_cpp_attribute(assume)
        [[assume(n <= (static_cast<std::size_t>(-1) - 63uz))]];
#endif
        return (n + 63uz) & ~63uz;
    }
};

// 3. `auto(x)` decay-copy (`P0849`) prevents self-aliasing UB during container mutation!
inline void erase_matching_front(std::vector<int>& v) {
    if (!v.empty()) {
        // BAD in C++20: `std::erase(v, v.front())` passes `const int&` aliasing `v[0]`,
        // which mutates mid-compaction! `auto(v.front())` snapshots an independent prvalue `int`:
        std::erase(v, auto(v.front()));
    }
}
```

---

## 4. Breaking C++23 Core Language Changes & Removals

1. **Comma inside `a[i, j]` repurposed (`P2128R6`):** In C++98–C++17, `arr[1, 2]` invoked the built-in comma operator (`(1, 2) -> 2`) and silently indexed `arr[2]`. C++20 deprecated unparenthesized comma in `[]`; C++23 makes `m[1, 2]` call 2-parameter `operator[](1, 2)` (a hard compile error on built-in pointers/arrays!).
2. **Garbage collection & pointer-safety APIs removed (`P2186R2`):** `std::declare_reachable`, `std::undeclare_reachable`, `std::declare_no_pointers`, and `std::pointer_safety` are deleted from `<memory>`.
3. **Mixed wide-string literal concatenation ill-formed (`P2201R1`) & multicharacter `wchar_t` ill-formed (`P2362R3`):** Expressions like `u"utf16" L"wide"` or `L'ab'` no longer compile.
4. **Declaration-order layout mandated (`P1847R4`):** Non-static data members even across separate `public:`/`private:` access blocks are now strictly guaranteed to be laid out in declaration order.
