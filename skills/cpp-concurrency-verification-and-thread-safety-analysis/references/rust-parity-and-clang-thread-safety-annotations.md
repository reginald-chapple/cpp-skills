# Rust Concurrency Parity & Clang Thread Safety Annotations

Synthesized from **Clang Thread Safety Analysis (`clang.llvm.org/docs/ThreadSafetyAnalysis`)**, **ISO C++ Core Guidelines (`CP.20`–`CP.26`, `CP.44`)**, and empirical compiler verification on **Apple Clang 21.0.0** and **Homebrew LLVM 23.1.6** (`arm64-apple-darwin`).

## 1. Honest Rust-to-C++ Concurrency Parity Matrix

| Rust Guarantee | Closest C++23 Equivalent | Enforcement | What C++ Cannot Enforce |
|---|---|---|---|
| `Send` / `Sync` auto-traits | Opt-in `is_send<T>` / `is_sync<T>` traits + `Send` concept on `spawn()` | Compile-time (opt-in only) | Auto-deriving `Send`/`Sync` from transitive members or blocking raw `[&]` lambda captures |
| `Mutex<T>` (data owned by lock) | `Guarded<T>` exposing `T` only via `Locked` guard or `with_lock(fn)` | Compile-time (encapsulation + TSA) | Preventing caller from smuggling `&T` out inside a closure's outer capture |
| `MutexGuard<'_, T>` borrow lifetime | Non-copyable, non-movable `Locked` + `[[clang::lifetimebound]]` on `*`/`->` | Compile-time (local/return via `-Wdangling`) | Escaping guard-derived pointers into globals, `std::vector`, or heap lambdas |
| `crossbeam-epoch::Guard<'g>` | `region_guard` + `guard_ptr` (`[[gsl::Pointer]]` + `[[clang::lifetimebound]]`) | Partial intraprocedural (Apple Clang `-Xclang -flifetime-safety`) | Whole-program lifetime `'g` proof across containers, globals, or lambdas |
| `Arc<T>` (`Send` iff `T: Send + Sync`) | `std::shared_ptr<const T>` or `std::shared_ptr<Guarded<T>>` | Compile-time via `Send` concept | Blocking `const_cast` or unsynchronized interior mutation through raw pointers |
| `!Send` thread-confined types | `ThreadConfined<T>` storing `std::this_thread::get_id()` | Runtime (`assert` in debug/test) | Compile-time rejection of moving the object across thread boundaries |
| `loom` (exhaustive schedule explorer) | Relacy, CDSChecker, GenMC *(external tools; unverified in this workspace)* | Model-check (external) | Drop-in stdlib `<atomic>` interception without tool-specific wrappers/runtime |
| `Miri` (stacked-borrows UB interpreter) | `constexpr` UB oracle + ASan + UBSan + TSan | Compile-time (`constexpr`) + Dynamic | Exhaustive aliasing/provenance checking on arbitrary runtime multithreaded paths |

> **Empirical Lifetime-Safety Gap:** On Apple Clang 21, `-Xclang -flifetime-safety -Wlifetime-safety` catches `int* p; { auto h = g.lock(); p = &h->x; } return *p;` and dangling struct fields (`Holder::s = g.protect(head)`), whereas Homebrew LLVM 23.1.6 rejects `-flifetime-safety` (`unknown argument`). Even on Apple Clang 21, storing a guard-derived `Shared<Node>` into a global, `std::vector`, or returned lambda passes silently—so **ASan + stress tests remain mandatory**.

## 2. Clang Thread Safety Analysis (TSA) Attribute Reference

Enable with `-Wthread-safety -Wthread-safety-beta -Wthread-safety-negative -Wthread-safety-pointer` (Clang only; wrap in `#if defined(__clang__)` macros so GCC/MSVC erase them cleanly):

| Macro / Attribute | Meaning & Contract |
|---|---|
| `CAPABILITY("mutex")` | Marks a class as a lock/capability type (e.g., `Mutex`). Define `const Mutex& operator!() const` to enable `!mu` negative capabilities. |
| `SCOPED_CAPABILITY` | Marks an RAII lock wrapper (`UniqueLock`, `SharedLock`, `Guarded::Locked`). Constructor/destructor bodies are not analyzed; their attributes are the contract. |
| `GUARDED_BY(mu)` / `PT_GUARDED_BY(mu)` | Requires holding `mu` to read/write the variable itself (`GUARDED_BY`) or the pointee (`PT_GUARDED_BY`). |
| `ACQUIRED_BEFORE(mu2)` | Declares a strict lock ordering (`mu1` must be acquired before `mu2`); warns on inversions. |
| `REQUIRES(mu)` / `REQUIRES_SHARED(mu)` | Caller must hold `mu` exclusively / shared on entry. Use `REQUIRES(!mu)` with `-Wthread-safety-negative` to forbid holding `mu` (prevents self-deadlock). |
| `ACQUIRE(mu)` / `RELEASE(mu)` | Function acquires / releases `mu` (plus `ACQUIRE_SHARED`, `RELEASE_SHARED`, `TRY_ACQUIRE(true)`). |
| `EXCLUDES(mu)` | Caller must not hold `mu` on entry (legacy form; `REQUIRES(!mu)` is stricter under `-Wthread-safety-negative`). |
| `ASSERT_CAPABILITY(mu)` | Tells TSA a runtime assertion proved `mu` is held. |
| `NO_THREAD_SAFETY_ANALYSIS` | Disables TSA for one function body (e.g., `Guarded::lock()` returning a `SCOPED_CAPABILITY` by value). |

### Empirical `_LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS` Findings
Tested on **Apple Clang 21.0.0** and **Homebrew LLVM 23.1.6** (`-D_LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS -Wthread-safety`):
- **Works out of the box:** `std::mutex`, `std::lock_guard<std::mutex>`, `std::scoped_lock`, manual `std::mutex::lock()/unlock()`, and `std::shared_mutex` with `lock_guard` or manual `lock_shared()/unlock_shared()`.
- **Fails (not annotated in `libc++`):** `std::unique_lock<std::mutex>` and `std::shared_lock<std::shared_mutex>` emit false-positive *"requires holding mutex"* warnings because movable/deferrable locks cannot be statically tracked.
- **Negative-capability trap:** `std::mutex` has no `operator!()`, so `-Wthread-safety-negative` flags `std::scoped_lock lk{mu}` with *"requires negative capability `!mu`"*. **Rule:** Use a thin `Mutex` / `UniqueLock` / `SharedLock` wrapper (below) whenever you need `shared_lock`, `ACQUIRED_BEFORE`, or `-Wthread-safety-negative`.

## 3. Compile-Verified `Guarded<T>`, `Send` Concept & `ThreadConfined<T>`

Verified clean with `-std=c++23 -Wall -Wextra -Wpedantic -Werror -Wthread-safety -Wthread-safety-beta -Wdangling` under ASan+UBSan and TSan on both Apple Clang 21 and Homebrew LLVM 23:

```cpp
#include <cassert>
#include <cstdio>
#include <memory>
#include <shared_mutex>
#include <string>
#include <thread>
#include <type_traits>
#include <utility>
#include <vector>

#if defined(__clang__)
#define TSA_(x) __attribute__((x))
#else
#define TSA_(x)
#endif
#define CAPABILITY(x)             TSA_(capability(x))
#define SCOPED_CAPABILITY         TSA_(scoped_lockable)
#define GUARDED_BY(x)             TSA_(guarded_by(x))
#define ACQUIRE(...)              TSA_(acquire_capability(__VA_ARGS__))
#define RELEASE(...)              TSA_(release_capability(__VA_ARGS__))
#define NO_THREAD_SAFETY_ANALYSIS TSA_(no_thread_safety_analysis)

class CAPABILITY("mutex") Mutex {
public:
    Mutex() = default;
    Mutex(const Mutex&) = delete;
    Mutex& operator=(const Mutex&) = delete;
    void lock() ACQUIRE() { m_.lock(); }
    void unlock() RELEASE() { m_.unlock(); }
    const Mutex& operator!() const { return *this; }
private:
    std::shared_mutex m_;
};

template <class T>
class Guarded {
public:
    template <class... A>
    explicit Guarded(std::in_place_t, A&&... a) : value_(std::forward<A>(a)...) {}
    Guarded(const Guarded&) = delete;
    Guarded& operator=(const Guarded&) = delete;

    class SCOPED_CAPABILITY Locked {
    public:
        explicit Locked(Guarded& g) ACQUIRE(g.mu_) : mu_(g.mu_), p_(&g.value_) { mu_.lock(); }
        ~Locked() RELEASE() { mu_.unlock(); }
        Locked(const Locked&) = delete;            // pinned to scope like MutexGuard<'_, T>
        Locked& operator=(const Locked&) = delete;
        T& operator*() const [[clang::lifetimebound]] { return *p_; }
        T* operator->() const [[clang::lifetimebound]] { return p_; }
    private:
        Mutex& mu_;
        T* p_;
    };

    [[nodiscard]] Locked lock() ACQUIRE(mu_) NO_THREAD_SAFETY_ANALYSIS { return Locked{*this}; }
private:
    mutable Mutex mu_;
    T value_ GUARDED_BY(mu_);
};

template <class T> struct is_sync : std::bool_constant<std::is_const_v<T> && std::is_trivially_copyable_v<T>> {};
template <class T> struct is_sync<Guarded<T>> : std::true_type {};
template <class T> struct is_send : std::bool_constant<std::is_arithmetic_v<T> || std::is_enum_v<T>> {};
template <> struct is_send<std::string> : std::true_type {};
template <class T> struct is_send<std::vector<T>> : is_send<T> {};
template <class T> struct is_send<std::unique_ptr<T>> : is_send<T> {};
template <class T> struct is_send<std::shared_ptr<T>> : is_sync<T> {};
template <class T> struct is_send<T*> : std::false_type {};
template <class T> concept Send = is_send<std::remove_cvref_t<T>>::value;

template <class F, class... Args>
    requires(Send<Args> && ...)
[[nodiscard]] std::jthread spawn(F&& f, Args&&... args) {
    return std::jthread(std::forward<F>(f), std::forward<Args>(args)...);
}

static_assert(Send<std::shared_ptr<const int>> && Send<std::shared_ptr<Guarded<int>>>);
static_assert(!Send<int*> && !Send<std::shared_ptr<int>>);

template <class T>
class ThreadConfined {
public:
    explicit ThreadConfined(T v) : owner_(std::this_thread::get_id()), v_(std::move(v)) {}
    [[nodiscard]] bool on_owner_thread() const noexcept { return std::this_thread::get_id() == owner_; }
    T& get() noexcept { assert(on_owner_thread()); return v_; }
private:
    std::thread::id owner_;
    T v_;
};

int main() {
    auto shared = std::make_shared<Guarded<std::vector<int>>>(std::in_place);
    {
        std::vector<std::jthread> ts;
        for (int t = 0; t < 4; ++t)
            ts.push_back(spawn([](std::shared_ptr<Guarded<std::vector<int>>> g, int id) {
                for (int i = 0; i < 500; ++i) g->lock()->push_back(id);
            }, shared, t));
    }
    ThreadConfined<std::string> ui{"main-only"};
    bool rejected = false;
    std::jthread([&] { rejected = !ui.on_owner_thread(); }).join();
    std::size_t n = shared->lock()->size();
    std::printf("n=%zu confined=%s rejected=%d\n", n, ui.get().c_str(), rejected);
    return (n == 2000 && rejected) ? 0 : 1;
}
```

## 4. Negative Proof Suite (`-Xclang -verify`)

Proves TSA rejects bugs at compile time (verified PASS on both Apple Clang 21 and Homebrew LLVM 23 with `-std=c++23 -fsyntax-only -Xclang -verify -Wthread-safety -Wthread-safety-beta -Wthread-safety-negative -Wthread-safety-pointer`):

```cpp
// Assumes thread_safety.hpp defining Mutex, UniqueLock, GUARDED_BY, PT_GUARDED_BY, ACQUIRED_BEFORE, REQUIRES.
class Account {
public:
    void unguarded_write(int v) { balance_ = v; } // expected-warning {{writing variable 'balance_' requires holding mutex 'mu_' exclusively}}
    void missing_unlock() REQUIRES(!mu_) {
        mu_.lock(); // expected-note {{mutex acquired here}}
        balance_ += 1;
    } // expected-warning {{mutex 'mu_' is still held at the end of function}}
    void lock_inversion() REQUIRES(!mu_, !audit_mu_) {
        UniqueLock b{audit_mu_};
        UniqueLock a{mu_}; // expected-warning {{mutex 'mu_' must be acquired before 'audit_mu_'}}
    }
    void self_deadlock() REQUIRES(!mu_) {
        UniqueLock a{mu_};
        deposit(1); // expected-warning {{cannot call function 'deposit' while mutex 'mu_' is held}}
    }
    void deposit(int v) REQUIRES(!mu_) { UniqueLock a{mu_}; balance_ += v; }
    int& escape_ref() REQUIRES(!mu_) {
        UniqueLock a{mu_};
        return balance_; // expected-warning {{returning variable 'balance_' by reference requires holding mutex 'mu_' exclusively}}
    }
    void lambda_under_lock() REQUIRES(!mu_) {
        UniqueLock a{mu_};
        auto f = [this] { balance_ = 2; }; // expected-warning {{writing variable 'balance_' requires holding mutex 'mu_' exclusively}}
        auto g = [this]() REQUIRES(mu_) { balance_ = 3; }; // OK: lambda declares REQUIRES(mu_)
        f(); g();
    }
private:
    mutable Mutex mu_ ACQUIRED_BEFORE(audit_mu_);
    Mutex audit_mu_;
    int balance_ GUARDED_BY(mu_) = 0;
};
```
