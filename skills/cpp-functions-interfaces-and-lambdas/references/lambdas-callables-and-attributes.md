# Lambda Lifetimes, C++20/23 Lambda Idioms, Callables & Attributes

Distilled from **C++ Core Guidelines (`F.50–F.54`, `C.170`)** and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 8, 26)**.

## 1. Lambda Capture Modes & Lifetime Safety Rules (`F.52–F.54`)

| Capture Syntax | What Is Stored in Closure | Safe Scope | Critical Lifetime / C++20/23 Trap |
| :--- | :--- | :--- | :--- |
| **`[]`** (stateless) | Empty (`sizeof == 1`) | Anywhere | Implicitly converts to raw function pointer `R(*)(Args...)`; default-constructible in C++20+. |
| **`[&]`** / **`[&x]`** | Reference(s) to stack locals | **Synchronous local calls only** (`F.52`) | **Lethal dangling UB (`F.53`)** if stored, returned, queued to async executor, or detached! |
| **`[x, y]`** | Value copies (`const` call op by default) | Async / returned / stored | Does **not** deep-copy pointees if `x` is a raw pointer, `std::span`, or `std::string_view`! |
| **`[=]` inside method** | Copies locals + **raw `this` pointer!** | **Deprecated in C++20!** (`F.54`) | Emits `-Wdeprecated-this-capture`; silently dangles if `*this` is destroyed before invocation! |
| **`[=, this]`** (C++20) | Copies locals + explicit `this` pointer | Only while `*this` stays alive | Makes pointer capture explicit; still dangles if `*this` dies early. |
| **`[*this]`** (C++17+) | **Full value copy of `*this` object** | Async / detached tasks | Safe independent snapshot of member state even after original object is destroyed. |
| **`[p = std::move(p)]`** | Init-capture (moves/constructs member) | Move-only resources (`unique_ptr`) | Makes closure move-only (**cannot** be stored in copy-requiring `std::function`!). |

### Anti-Pattern vs. Idiomatic Fix: Detached Lambda Lifetimes
```cpp
#include <functional>
#include <memory>
#include <string>
#include <vector>

struct TelemetrySession {
    std::string endpoint = "https://metrics.internal";
    int retry_limit = 3;

    // ANTI-PATTERN (F.53, F.54):
    // auto bad_callback(int code) {
    //     return [&](int attempt) { return attempt < retry_limit && code == 200; };
    //     // Dangles on BOTH `code` (dead stack int) AND `this` (if TelemetrySession moves/dies)!
    // }

    // IDIOMATIC: `[*this]` snapshots members by value; init-capture moves owned buffer
    [[nodiscard]] auto make_upload_job(std::vector<std::uint8_t> payload) const {
        return [*this, data = std::move(payload)](int attempt) noexcept -> bool {
            return attempt <= retry_limit && !endpoint.empty() && !data.empty();
        };
    }
};
```

---

## 2. Modern C++20 & C++23 Lambda Upgrades

```cpp
#include <cassert>
#include <cstddef>
#include <set>
#include <span>
#include <vector>

void demo_cpp20_cpp23_lambdas() {
    // 1. C++20 Stateless lambdas in unevaluated contexts + default construction!
    //    Defines a custom-ordered std::set without boilerplate comparator structs:
    using AbsLess = decltype([](int a, int b) noexcept {
        const int ua = a < 0 ? -a : a;
        const int ub = b < 0 ? -b : b;
        return ua < ub;
    });
    std::set<int, AbsLess> by_magnitude{-10, 2, -5};
    assert(*by_magnitude.begin() == 2);

    // 2. C++20 Explicit template parameter lists on lambdas (`[]<typename T>(...)`)
    //    Enforces matching element types T directly without `decltype(x)::value_type`:
    auto copy_prefix = []<typename T>(std::span<const T> src, std::span<T> dst) noexcept {
        const std::size_t n = src.size() < dst.size() ? src.size() : dst.size();
        for (std::size_t i = 0; i < n; ++i) {
            dst[i] = src[i];
        }
        return n;
    };
    const std::vector<int> a{1, 2, 3, 4};
    std::vector<int> b(2, 0);
    assert(copy_prefix(std::span<const int>{a}, std::span<int>{b}) == 2uz && b[1] == 2);

    // 3. C++23 Deducing `this` (`P0847R7`) for zero-overhead recursive lambdas!
    //    Replaces slow, heap-allocating `std::function<int(int)> fib = [&](int n) { ... };`
    auto tree_sum = [](this auto&& self, int depth) noexcept -> int {
        if (depth <= 0) return 1;
        return self(depth - 1) + self(depth - 1);
    };
    assert(tree_sum(4) == 16);
}
```

> **Note on `mutable` lambdas:** By default, a lambda's `operator()` is `const`, so value-captured variables cannot be modified. Adding `mutable` (`[count = 0]() mutable { return ++count; }`) makes the closure **stateful and non-`const`-callable**—never share a `mutable` lambda across threads without synchronization, and avoid copying it accidentally (copies fork the internal counter!).

---

## 3. Selecting the Right Callable Wrapper (`std::invocable` vs. `std::function` vs. `std::move_only_function`)

| Mechanism | Heap Alloc? | Inlineable? | Move-Only Captures? | Best Use Case |
| :--- | :---: | :---: | :---: | :--- |
| **`template <std::invocable<Args...> F>`** | **Never** | **Yes (100%)** | **Yes** | Algorithms, visitor/retry helpers, hot loops in headers. |
| **Raw function pointer `R(*)(Args...)`** | **Never** | Indirect call | No (stateless `[]` only) | C FFI callbacks (`qsort`, OS hooks with `void* user_data`). |
| **`std::function<R(Args...)>`** | If `> SBO` (~16–32B) | Indirect call | **No (compile error!)** | Copyable event handlers / multi-subscriber registries. |
| **`std::move_only_function<R(Args...)>`** | If `> SBO` | Indirect call | **Yes (`unique_ptr` ok)** | Single-owner task queues, async continuations (C++23). |

### `std::move_only_function` Portability Guard (`libc++` Note)
C++23 `std::move_only_function` fixes three major `std::function` flaws: it accepts move-only captures, honors `const`/`noexcept` in the signature (`std::move_only_function<int() const noexcept>`), and has **no** overhead check throwing `std::bad_function_call` (invoking an empty one is precondition UB, like a raw function pointer). **However, Apple Clang 21 `libc++` does not yet ship `std::move_only_function`!**

```cpp
#include <concepts>
#include <functional>
#include <memory>
#include <type_traits>
#include <utility>

// 1. Hot-path synchronous higher-order function: constrain with <concepts>, use std::invoke!
template <typename Range, typename Proj = std::identity>
    requires std::invocable<Proj&, const int&>
[[nodiscard]] long sum_projected(const Range& items, Proj proj = {}) {
    long acc = 0;
    for (const int x : items) {
        acc += std::invoke(proj, x); // Works for lambdas, function ptrs, AND `&Struct::member`!
    }
    return acc;
}

// 2. Portable Move-Only Task wrapper with `#ifdef __cpp_lib_move_only_function` fallback
#if defined(__cpp_lib_move_only_function) && __cpp_lib_move_only_function >= 202110L
using TaskFn = std::move_only_function<void()>;
#else
class TaskFn {
    struct Concept {
        virtual ~Concept() = default;
        virtual void invoke() = 0;
    };
    template <typename F>
    struct Model final : Concept {
        F fn;
        explicit Model(F&& f) : fn{std::move(f)} {}
        void invoke() override { fn(); }
    };
    std::unique_ptr<Concept> ptr_;
public:
    TaskFn() = default;
    template <typename F>
        requires (!std::same_as<std::remove_cvref_t<F>, TaskFn>) && std::invocable<F&>
    TaskFn(F&& f) : ptr_{std::make_unique<Model<std::decay_t<F>>>(std::forward<F>(f))} {}
    explicit operator bool() const noexcept { return ptr_ != nullptr; }
    void operator()() { ptr_->invoke(); }
};
#endif
```

---

## 4. Standard Function & Type Attributes Cheat Sheet

| Attribute | Where to Apply | Real-World Effect & Pitfall |
| :--- | :--- | :--- |
| **`[[nodiscard("reason")]]`** | Pure functions (`empty()`, `size()`), factories, error enums/`Status` structs, RAII lock guards | Applying `[[nodiscard]]` directly to `struct [[nodiscard]] Error` protects **every** function returning `Error` automatically! |
| **`[[maybe_unused]]`** | Parameters/variables used only inside `assert(...)` or `#ifdef` blocks | Eliminates `-Wunused-parameter` / `-Wunused-variable` cleanly in `-DNDEBUG` release builds. |
| **`[[noreturn]]`** | Termination, panic, or unconditional `throw` helpers | Allows compiler to omit dead epilogue code and silences "control reaches end of non-void function". **UB if it ever returns!** |
| **`[[deprecated("use v2")]]`** | Superseded overloads, types, enum constants | Emits actionable migration diagnostics under `-Wdeprecated-declarations`. |
| **`[[likely]]` / `[[unlikely]]`** | Statements/branches inside `if (...) [[unlikely]]` or `case` labels | Guides basic-block layout; **only** annotate overwhelmingly cold error paths (`< 1%`) or profiler-verified hot branches. |
