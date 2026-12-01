# Evaluation Order, Scoped Enums, `<=>` Spaceship & Modern Control Flow

Distilled from **C++ Core Guidelines (`ES.40–ES.44`, `ES.70–ES.79`, `Enum.1–Enum.8`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 5–6)**, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 3, 8)**.

## 1. C++17 Guaranteed Evaluation Order vs. Remaining Unsequenced UB (`ES.43`, `ES.44`)

C++17 (`P0145R3`) tightened expression sequencing to fix classic chaining bugs (`std::cout << a() << b()`), **but did NOT fix function-argument evaluation order**:

| Expression Form | C++17+ Sequencing Guarantee | Safe Example / Remaining UB Trap |
| :--- | :--- | :--- |
| **`a.b`, `a->b`, `a->*b`** | `a` is sequenced **before** `b` | `builder.step1().step2()` executes strictly `step1()` then `step2()`. |
| **Subscript `a[b]`** | `a` is sequenced **before** `b` | `m[k] = compute()` evaluates `compute()` **before** `m[k]` (via `=` rule below!). |
| **Shift `a << b`, `a >> b`** | `a` is sequenced **before** `b` | `std::cout << f() << g()` calls `f()` strictly before `g()`. |
| **Assignment `a = b`, `a += b`** | **RHS `b` is sequenced before LHS `a`** | `m[0] = m.size()` evaluates `m.size()` *before* `m[0]` inserts key `0`! |
| **Call target `postfix(args...)`** | `postfix` is sequenced before all `args` | `get_fn()(arg1(), arg2())` resolves `get_fn()` before evaluating arguments. |
| **`new T(e)`** | Allocation is sequenced before `e` | Memory allocates before constructor argument `e` runs. |
| **Logical `&&`, `\|\|`, `?:`, `,`** | Strictly left-to-right (short-circuiting) | Do **not** overload `operator&&`, `operator\|\|`, or `operator,` (kills sequencing!). |
| **Function arguments `f(a, b)`** | **Indeterminately sequenced (NO order!)** | `f(a(), b())` runs `a()` and `b()` in either order (no interleaving); **`f(i++, i++)` is UB!** |
| **Binary math `a() + b() * c()`** | **Unsequenced!** | Precedence (`*` before `+`) does **not** dictate evaluation order of `a()`, `b()`, `c()`! |

---

## 2. Scoped Enumerations, `using enum` & `std::to_underlying` (`Enum.1–Enum.8`)

- **Always prefer `enum class` over plain `enum` (`Enum.3`):** Plain `enum` leaks enumerators into the enclosing namespace and implicitly converts to `int` (allowing nonsensical comparisons between unrelated enums).
- **Specify underlying width when layout/serialization matters (`Enum.7`):** `enum class OpCode : std::uint8_t`.
- **Use C++23 `std::to_underlying(e)` (`<utility>`):** Extracts the exact `std::underlying_type_t<E>` without risking narrowing/widening mismatches if `: Type` changes later.

```cpp
#include <cstdint>
#include <string_view>
#include <utility>

enum class ChannelPerm : std::uint8_t {
    None  = 0,
    Read  = 1u << 0,
    Write = 1u << 1,
    Admin = 1u << 2,
};
static_assert(sizeof(ChannelPerm) == 1);

[[nodiscard]] constexpr ChannelPerm operator|(ChannelPerm a, ChannelPerm b) noexcept {
    return static_cast<ChannelPerm>(std::to_underlying(a) | std::to_underlying(b));
}

[[nodiscard]] constexpr ChannelPerm operator&(ChannelPerm a, ChannelPerm b) noexcept {
    return static_cast<ChannelPerm>(std::to_underlying(a) & std::to_underlying(b));
}

[[nodiscard]] constexpr bool has_perm(ChannelPerm mask, ChannelPerm req) noexcept {
    return (mask & req) == req;
}

[[nodiscard]] constexpr std::string_view perm_label(ChannelPerm p) noexcept {
    using enum ChannelPerm; // C++20: brings enumerators into local scope only
    switch (p) {
        case None:  return "none";
        case Read:  return "read";
        case Write: return "write";
        case Admin: return "admin";
    }
    // Note: an enum class variable CAN hold combined bitmask values not listed in `case`!
    return "composite";
}
```

---

## 3. Three-Way Comparison `<=>` (Spaceship) & `operator==` (`<compare>`)

### `<compare>` Ordering Categories
| Category | Meaning (`a == b` vs. Equivalence) | Standard Types Returning It |
| :--- | :--- | :--- |
| **`std::strong_ordering`** | Substitutable equality (`a == b` implies `f(a) == f(b)`); total order. | Integers, pointers, `std::string`, `std::vector<int>`, `SemVer`. |
| **`std::weak_ordering`** | Total order, but equivalent values may be distinguishable (e.g., case-insensitive strings). | Case-insensitive keys, structs comparing a subset of fields. |
| **`std::partial_ordering`** | Some values are incomparable (`unordered`, where `<, ==, >` are all `false`). | `float`, `double` (`NaN <=> 1.0` is `std::partial_ordering::unordered`). |

### Critical `<=>` Rule: Defaulted vs. Custom Synthesis
1. **`auto operator<=>(const T&) const = default;`** compares bases and members in declaration order and **implicitly declares `bool operator==(const T&) const = default;`** as well—giving you all 6 relational operators (`==, !=, <, <=, >, >=`) in one line!
2. **Custom `operator<=>` does NOT generate `operator==`!** Why? Because equality on `std::string` or `std::vector` checks `.size() == rhs.size()` in `O(1)` before touching heap memory, whereas `<=>` must scan elements lexicographically from index `0`. If you write a custom `operator<=>`, **you must also write (or `= default`) `operator==`**, otherwise `a == b` fails to compile!

```cpp
#include <compare>
#include <string>

struct Endpoint {
    std::string host;
    std::uint16_t port{};

    // One line synthesizes ==, !=, <, <=, >, >= (with fast O(1) string length check on ==!)
    auto operator<=>(const Endpoint&) const noexcept = default;
};

struct CiSymbol {
    std::string name; // Case-insensitive ordering -> std::weak_ordering!

    [[nodiscard]] static constexpr unsigned char fold(unsigned char c) noexcept {
        return (c >= 'A' && c <= 'Z') ? static_cast<unsigned char>(c + ('a' - 'A')) : c;
    }

    // Must provide explicit operator== alongside custom operator<=>:
    [[nodiscard]] bool operator==(const CiSymbol& rhs) const noexcept {
        if (name.size() != rhs.name.size()) return false; // O(1) fast path
        for (std::size_t i = 0; i < name.size(); ++i) {
            if (fold(static_cast<unsigned char>(name[i])) !=
                fold(static_cast<unsigned char>(rhs.name[i]))) return false;
        }
        return true;
    }

    [[nodiscard]] std::weak_ordering operator<=>(const CiSymbol& rhs) const noexcept {
        const std::size_t min_len = name.size() < rhs.name.size() ? name.size() : rhs.name.size();
        for (std::size_t i = 0; i < min_len; ++i) {
            if (auto cmp = fold(static_cast<unsigned char>(name[i])) <=>
                           fold(static_cast<unsigned char>(rhs.name[i])); cmp != 0) {
                return cmp;
            }
        }
        return name.size() <=> rhs.name.size();
    }
};
```

---

## 4. Structured Bindings, Init-Statements & Range-`for` Lifetimes (`ES.6`, `ES.71`, `P2718`)

### Structured Binding Value/Reference Semantics
- `auto [x, y] = get_pair();` **copies/moves** the whole pair into a hidden anonymous variable `e`, then binds `x` and `y` as aliases into `e`.
- `const auto& [k, v] = *map_it;` and `auto& [k, v] = *map_it;` bind the hidden variable by reference—**zero copies** when iterating maps!

### Init-Statements & The Range-`for` Temporary Lifetime Trap (`P2718R0`)
In C++11 through C++20, a range-`for` loop expanded roughly to `auto&& __range = range_expr;`, which extended **only the outermost temporary**, destroying intermediate temporaries inside chained calls before the first iteration!

```cpp
#include <map>
#include <string>
#include <vector>

struct Frame {
    std::vector<int> samples{1, 2, 3, 4};
    [[nodiscard]] const std::vector<int>& view_samples() const noexcept { return samples; }
};
[[nodiscard]] Frame read_next_frame() { return Frame{}; }

void modern_control_flow_patterns(std::map<std::string, int>& table) {
    // 1. C++17 `if` init-statement + structured binding confines iterator `it` to the `if/else` scope
    if (auto [it, inserted] = table.try_emplace("alpha", 10); !inserted) {
        it->second += 1;
    }

    // 2. TRAP in C++11/14/17/20 (Fixed in C++23 by P2718R0, `__cpp_range_based_for >= 202211L`):
    //    `for (int s : read_next_frame().view_samples())`
    //    In C++20, temporary `Frame` died at `;` while `view_samples()` returned a `const vector&` -> DANGLING UB!

    // 3. PORTABLE C++20 & C++23 FIX: Pin the owning temporary in the C++20 range-for init-statement!
    int total = 0;
    for (Frame frame = read_next_frame(); const int s : frame.view_samples()) {
        total += s;
    }
    table["total"] = total;
}
```

### `switch` & Loop Hygiene (`ES.70–ES.79`)
- Mark every intentional `switch` fallthrough with `[[fallthrough]];` directly before the next `case` label (`ES.78`), so `-Wimplicit-fallthrough` flags accidental missing `break`s.
- When switching over a `enum class` without a `default:` branch so the compiler (`-Wswitch`) catches newly added enumerators at compile time, place an unreachable/defensive return *after* the `switch` block because an `enum class` variable can still hold out-of-enumerator values via `static_cast`.
