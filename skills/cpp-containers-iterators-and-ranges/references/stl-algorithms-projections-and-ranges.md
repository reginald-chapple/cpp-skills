# Constrained `<ranges>` Algorithms, Projections, Views & Vocabulary Types

Distilled from **cppreference C++20/C++23 (`<ranges>`, `<algorithm>`, `<optional>`, `<variant>`)**, **ISO C++ Core Guidelines (`SL.con.*`, `ES.22`)**, and *Modern C++ From Zero to Professional* (Ch. 13–14, 27–28).

## 1. Classic `<algorithm>` vs. `std::ranges` Upgrades

| Capability | Pre-C++20 `<algorithm>` | C++20/23 `std::ranges` & `std::views` | Safety & Ergonomic Advantage |
| :--- | :--- | :--- | :--- |
| **Whole-container call** | `std::sort(v.begin(), v.end());` | `std::ranges::sort(v);` | Eliminates mismatched `(v1.begin(), v2.end())` UB (`CERT CTR53-CPP`). |
| **Member key comparison** | Custom lambda `[](auto& a, auto& b){ return a.k < b.k; }` | `std::ranges::sort(v, {}, &T::k);` | **Projections** compose cleanly with `ranges::less{}` / `ranges::greater{}` across `sort`, `find`, `lower_bound`, `min_element`, and `unique`. |
| **Rvalue lifetime guard** | `auto it = std::find(get_v().begin(), ...);` *(UB!)* | Returns `std::ranges::dangling` | Compile-time refusal to dereference iterators into destroyed rvalue containers. |
| **Chained lazy transforms** | Eager temporary `std::vector` per step | `v \| views::filter(p) \| views::transform(f)` | Zero intermediate heap allocations; single-pass demand-driven evaluation. |
| **Materialize view to STL** | Manual `std::vector<U>(view.begin(), view.end())` *(fails on sentinel-terminated views!)* | `pipe \| std::ranges::to<std::vector>()` *(C++23)* | Handles non-`common_range` iterator/sentinel pairs and calls `reserve()` automatically when `sized_range` holds! |

---

## 2. Critical `<ranges>` & `std::views` Lifetime and Caching Traps

1. **`filter_view`, `drop_while_view`, and `split_view` mutate internal state during `begin()`:**
   - To satisfy the `std::ranges::range` amortized `O(1)` `begin()` requirement, `filter_view` caches the first matching iterator inside the view object on first traversal.
   - **Consequence A (`const` trap):** `const auto evens = v | std::views::filter(is_even);` **cannot be iterated** (`for (int x : evens)` fails to compile because `filter_view::begin()` is non-`const`!). Declare view variables `auto`, never `const auto`, and take view parameters by value or forwarding reference `R&&` constrained with `std::ranges::input_range`, never `const R&`!
   - **Consequence B (stale cache UAF):** If you iterate `evens`, then mutate `v` (`push_back`, `erase`, or change elements at the front), and iterate `evens` again, `evens.begin()` returns the **stale/dangling cached iterator**! Treat views as ephemeral expressions tied to an unmutated snapshot.
2. **Never return a view over a local owning container:**
   - `return local_vec | std::views::take(5);` compiles (`ref_view` wraps `local_vec` if it is an lvalue!) and returns a **dangling pointer** to a destroyed stack `vector`! Return an owning container via `| std::ranges::to<std::vector>()` instead.
3. **Avoid expensive stateful transforms before downstream filters:**
   - In `r | views::transform(expensive_fn) | views::filter(pred)`, `expensive_fn` runs **twice** for every element that passes `pred` (once inside `filter`'s predicate evaluation, and a second time when the caller dereferences `*it`!). Reorder `filter` before `transform`, or materialize once when `transform` constructs non-trivial objects.
4. **C++23 View Portability (`libc++` vs. `libstdc++` / MSVC):**
   - `std::ranges::to`, `views::zip`, `views::join_with`, and `views::split` work in Apple Clang 21 `libc++`, GCC 14+, and MSVC.
   - `views::enumerate` and `views::chunk` are implemented in GCC 13+/MSVC, **but are still absent in Apple Clang 21 `libc++`**. Guard with `#if defined(__cpp_lib_ranges_enumerate)` and fall back to `std::views::zip(std::views::iota(0uz), rng)`.

---

## 3. Compile-Verified Projections, `dangling`, Pipelines & Vocabulary Types

```cpp
#include <algorithm>
#include <cassert>
#include <concepts>
#include <cstdint>
#include <optional>
#include <ranges>
#include <span>
#include <string>
#include <string_view>
#include <tuple>
#include <variant>
#include <vector>

struct User {
    std::uint32_t id{};
    std::string handle;
    int score{};
    bool active{true};
};

// 1. Constrained <ranges> algorithms + member projections
void rank_and_lookup(std::vector<User>& users) {
    // Sort descending by User::score without writing a comparator lambda:
    std::ranges::sort(users, std::ranges::greater{}, &User::score);

    // Binary search projected member directly on the score-ordered vector:
    auto it = std::ranges::lower_bound(users, 150, std::ranges::greater{}, &User::score);
    assert(it != users.end() && it->score <= 150);
}

// 2. Lazy views pipeline + C++23 std::ranges::to<std::vector>() materialization
[[nodiscard]] std::vector<std::string> top_active_handles(std::span<const User> users, std::size_t limit) {
    // Keep `pipeline` non-const because views::filter caches begin() on first traversal!
    auto pipeline = users
        | std::views::filter(&User::active)
        | std::views::take(limit)
        | std::views::transform(&User::handle);

    return pipeline | std::ranges::to<std::vector<std::string>>();
}

// 3. std::ranges::dangling protection vs. borrowed_range (span, string_view, subrange)
void verify_dangling_guard() {
    auto make_ids = [] { return std::vector<int>{10, 20, 30}; };

    // Passing an rvalue owning vector yields std::ranges::dangling (compile error if dereferenced!):
    auto bad_it = std::ranges::find(make_ids(), 20);
    static_assert(std::same_as<decltype(bad_it), std::ranges::dangling>);

    // Borrowed ranges do not own their elements, so rvalue slices safely return real iterators:
    constexpr std::string_view sv = "alpha=42";
    auto eq_it = std::ranges::find(sv.substr(0, 6), '=');
    static_assert(!std::same_as<decltype(eq_it), std::ranges::dangling>);
    assert(*eq_it == '=');
}

// 4. Vocabulary Types: std::optional, std::variant + Overload visitor, std::tuple
template <class... Ts>
struct Overload : Ts... {
    using Ts::operator()...; // Aggregate CTAD works directly in C++20/23
};

using ConfigValue = std::variant<std::int64_t, double, std::string>;

[[nodiscard]] std::optional<std::tuple<std::string_view, std::string>>
describe_entry(std::string_view key, const ConfigValue& val) {
    if (key.empty()) {
        return std::nullopt;
    }
    // GOTCHA: Plain std::visit requires identical return types across all arms.
    // C++20 std::visit<R> explicitly converts compatible return types (std::string + const char*) to R!
    std::string rendered = std::visit<std::string>(Overload{
        [](std::int64_t i)       { return "int:" + std::to_string(i); },
        [](double d)             { return d >= 0.0 ? "pos-f64" : "neg-f64"; },
        [](const std::string& s) { return "str:" + s; }
    }, val);
    return std::tuple{key, std::move(rendered)};
}

void verify_vocabulary_types() {
    std::vector<User> users{
        {1, "ada", 120, true},   {2, "grace", 250, true},
        {3, "edsger", 190, false}, {4, "bjarne", 150, true},
    };
    rank_and_lookup(users);
    auto handles = top_active_handles(users, 2);
    assert((handles == std::vector<std::string>{"grace", "bjarne"}));

    // Portable indexed iteration (works even where views::enumerate is missing in libc++):
    for (auto [idx, h] : std::views::zip(std::views::iota(0uz), handles)) {
        assert(idx < 2 && !h.empty());
    }

    // C++23 monadic std::optional chaining (.transform / .and_then / .or_else):
    auto desc_len = describe_entry("timeout", ConfigValue{std::int64_t{30}})
        .transform([](const auto& kv) {
            const auto& [k, text] = kv;
            return k.size() + text.size();
        })
        .value_or(0uz);
    assert(desc_len == 13uz);
}
```

---

## 4. Vocabulary Type Safety Rules (`optional`, `variant`, `tuple`)

- **Never dereference `std::optional` via `*opt` or `opt->m` without a dominating `if (opt)` check:** Unchecked `*opt` on `std::nullopt` is **Undefined Behavior** (does *not* throw `std::bad_optional_access`—only `.value()` throws!). Prefer C++23 `.transform()` / `.and_then()` / `.value_or(fallback)` or `if (auto v = compute()) { use(*v); }`.
- **Never store raw references inside `std::optional<T&>` (pre-C++26) or `std::variant<T&>`:** Wrap non-owning references in `std::reference_wrapper<T>` (`std::optional<std::reference_wrapper<const User>>`) or return `const User*`.
- **Exhaustive `std::visit` over `std::get_if` chains:** Using `Overload{...}` without a catch-all `[](const auto&)` arm forces a **compile-time error** whenever a new alternative is added to `std::variant<Ts...>`, preventing silent unhandled cases.
