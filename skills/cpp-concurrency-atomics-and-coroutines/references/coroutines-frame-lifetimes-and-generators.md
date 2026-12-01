# C++20/23 Stackless Coroutines, Suspension-Point Lifetimes & `Generator<T>`

Distilled from **ISO C++ Core Guidelines (`CP.51`–`CP.53`)**, **SEI CERT C++ (`EXP61-CPP`)**, **cppreference C++20/C++23 (`<coroutine>`, `<generator>`)**, and *Modern C++ From Zero to Professional* (Ch. 40).

## 1. Stackless Coroutine Architecture & Suspension Hazards

Any C++20 function containing `co_await`, `co_yield`, or `co_return` is lowered by the compiler into a state machine stored inside a dynamically allocated **coroutine activation frame** (elided by HALO only when lifetime is strictly nested and statically visible).

| Hazard Rule | Buggy Code Pattern | Failure Mechanism at First Suspension (`co_await` / `co_yield`) | Mandatory Idiomatic Fix |
| :--- | :--- | :--- | :--- |
| **`CP.51`: Capturing coroutine lambda** | `auto t = [&x]() -> Task { co_await io(); use(x); }();` | Captures live in the **lambda closure object**, *not* the coroutine frame! Temporary closure dies at `;` -> **instant UAF on resume!** | **Never write capturing coroutine lambdas.** Write named coroutine functions taking parameters **by value**! |
| **`CP.53`: Reference / view parameters** | `Task run(const std::string& url)` called as `co_await run(host + "/v1");` | If `initial_suspend()` suspends (lazy task/generator), temporary `host + "/v1"` is destroyed before `run` executes line 1! | Take owning coroutine parameters **by value** (`Task run(std::string url)`), which copies/moves them into the coroutine frame! |
| **`CP.52`: Holding locks across suspend** | `std::scoped_lock lk{m_}; co_await send();` | Resuming on a **different pool thread** unlocks `m_` from the wrong OS thread (**UB**!); resuming re-entrantly on the **same thread** **deadlocks**! | Restrict `std::scoped_lock` to an inner `{ ... }` scope that closes **strictly before** `co_await` / `co_yield`! |
| **Leaked coroutine frame** | `final_suspend()` returns `suspend_always` without `~Task()` calling `h.destroy()` | Frame stays allocated on the heap forever so callers can read `promise()` after completion. | Wrap `std::coroutine_handle<promise_type>` in a move-only RAII type (`~Wrapper()` calls `if (h_) h_.destroy()`). |
| **Double-destroy / UAF on self-destruct** | `final_suspend()` returns `suspend_never` **and** `~Task()` also calls `h.destroy()` | Frame frees itself on `co_return`; `~Task()` later calls `destroy()` on freed memory (**double-free UB**)! | Always pair `final_suspend() -> suspend_always` with RAII `~Wrapper()` `destroy()` (except detached fire-and-forget tasks). |

---

## 2. Toolchain Portability: C++23 `<generator>` (`libc++` vs. `libstdc++` / MSVC)

- ISO C++23 standardized synchronous ranges-integrated `std::generator<Ref, V>` in `<generator>` (`__cpp_lib_generator >= 202207L`).
- **Compiler/Library Reality Check:** `<generator>` ships in **GCC 14+ (`libstdc++`)** and **MSVC 19.39+**, **but `<generator>` is NOT YET implemented in Apple Clang 21 `libc++` (`'generator' file not found`)**!
- When targeting macOS / cross-platform `libc++` builds, guard `#if __has_include(<generator>)` and provide a compact, move-only RAII `Generator<T>` wrapper around `std::coroutine_handle<promise_type>`.

---

## 3. Anti-Patterns vs. Compile-Verified RAII `Generator<T>` & `CP.51`–`CP.53`

```cpp
#include <cassert>
#include <coroutine>
#include <exception>
#include <mutex>
#include <optional>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

// 1. Portable Move-Only RAII Generator<T> (works cleanly on Apple Clang 21 libc++, GCC, and MSVC)
template <class T>
class [[nodiscard]] Generator {
public:
    struct promise_type {
        std::optional<T> current_value{};
        std::exception_ptr exception{};

        Generator get_return_object() noexcept {
            return Generator{std::coroutine_handle<promise_type>::from_promise(*this)};
        }
        // Lazy start: coroutine body does NOT run until first next() call!
        std::suspend_always initial_suspend() const noexcept { return {}; }
        // Keep frame alive at completion so ~Generator() deterministically owns destroy():
        std::suspend_always final_suspend() const noexcept { return {}; }

        std::suspend_always yield_value(T value) noexcept(std::is_nothrow_move_constructible_v<T>) {
            current_value.emplace(std::move(value));
            return {};
        }
        void return_void() const noexcept {}
        // Coroutine firewall: capture uncaught exceptions and rethrow on caller's resume!
        void unhandled_exception() noexcept { exception = std::current_exception(); }
    };

    using Handle = std::coroutine_handle<promise_type>;

    explicit Generator(Handle h) noexcept : handle_(h) {}
    Generator(Generator&& other) noexcept : handle_(std::exchange(other.handle_, nullptr)) {}
    Generator& operator=(Generator&& other) noexcept {
        if (this != &other) {
            if (handle_) {
                handle_.destroy();
            }
            handle_ = std::exchange(other.handle_, nullptr);
        }
        return *this;
    }
    Generator(const Generator&) = delete;
    Generator& operator=(const Generator&) = delete;

    ~Generator() {
        if (handle_) {
            handle_.destroy();
        }
    }

    [[nodiscard]] std::optional<T> next() {
        if (!handle_ || handle_.done()) {
            return std::nullopt;
        }
        handle_.resume();
        if (handle_.promise().exception) {
            std::rethrow_exception(handle_.promise().exception);
        }
        if (handle_.done()) {
            return std::nullopt;
        }
        return std::move(handle_.promise().current_value);
    }

private:
    Handle handle_{nullptr};
};

// 2. ANTI-PATTERNS (DO NOT WRITE!) vs. SAFE COROUTINE SIGNATURE (CP.51, CP.52, CP.53)
/*
 * ANTI-PATTERN A (CP.51 — Dangling Lambda Closure UAF):
 *   std::string pfx = "job";
 *   auto bad_gen = [&pfx]() -> Generator<std::string> {
 *       co_yield pfx + "#0"; // CRASH/UAF: temporary lambda closure died at `;` before resume()!
 *   }();
 *
 * ANTI-PATTERN B (CP.53 — Dangling Reference Parameter on Lazy Coroutine):
 *   Generator<std::string> bad_seq(const std::string& prefix);
 *   auto bad = bad_seq(std::string{"tmp"}); // Temporary string dies at `;` while suspended at initial_suspend!
 *   bad.next();                             // CRASH/UAF reading `prefix`!
 *
 * ANTI-PATTERN C (CP.52 — Holding Mutex Across Suspension Point):
 *   std::scoped_lock lk{mtx};
 *   co_yield item; // Caller runs arbitrary code (or resumes on another thread!) while mtx is locked!
 */

// IDIOMATIC FIX:
// - Named coroutine function (no lambda closure object to dangle, CP.51)
// - Owns `std::string prefix` BY VALUE inside the coroutine frame (CP.53)
// - Drops `std::scoped_lock` inside a tight block BEFORE `co_yield` (CP.52)
Generator<std::string> tagged_sequence(std::string prefix,
                                       int count,
                                       std::mutex& audit_mtx,
                                       int& audit_hits) {
    for (int i = 0; i < count; ++i) {
        {
            std::scoped_lock lk{audit_mtx};
            ++audit_hits;
        } // Lock released BEFORE suspension!
        co_yield prefix + "#" + std::to_string(i);
    }
}

void verify_coroutines() {
    std::mutex mtx;
    int hits = 0;

    // Temporary rvalue `std::string{"job"}` is moved directly into the coroutine frame:
    auto gen = tagged_sequence(std::string{"job"}, 3, mtx, hits);

    std::vector<std::string> out;
    while (auto item = gen.next()) {
        out.push_back(std::move(*item));
    }
    assert((out == std::vector<std::string>{"job#0", "job#1", "job#2"}));
    assert(hits == 3);
}
```

---

## 4. Symmetric Transfer (`await_suspend` Returning `coroutine_handle<>`)

- When building asynchronous `Task<T>` continuations (`co_await child_task()`), returning `void` or `bool` from `await_suspend(std::coroutine_handle<> caller)` and calling `continuation.resume()` directly grows the C call stack on every chained `co_await`—causing **stack overflow (`SIGSEGV`)** on loops of 10,000+ completed awaits!
- **Idiomatic C++20 Symmetric Transfer:** Have `final_suspend()`'s awaiter return `std::coroutine_handle<>` (`return continuation ? continuation : std::noop_coroutine();`). The compiler tail-calls into the target frame in constant `O(1)` stack space!
