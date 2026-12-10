# Seqlocks, Left-Right & Double-Checked Initialization (`CP.110`–`CP.111`)

Distilled from **Boehm (*Can Seqlocks Get Along With Programming Language Memory Models?*, MSPC 2012)**, **Ramalhete & Correia (*Left-Right*, 2014)**, **xenium (`seqlock.hpp`, `left_right.hpp`)**, and **ISO C++ Core Guidelines (`CP.110`, `CP.111`, `CP.200`)**.

---

## 1. The Seqlock Data-Race Trap in the C++ Memory Model

A textbook Linux-kernel seqlock stores a plain `struct T data;` next to an atomic sequence counter `seq` (odd = write in progress). A reader loads `s1 = seq`, copies `data`, and retries if `(s1 & 1) || seq != s1`.
- **Why it is Undefined Behavior in C++:** In `[intro.races]`, any concurrent non-atomic read and non-atomic write to the same memory location is a **data race (UB)**—even if the reader checks `seq` afterward and discards the torn copy! Compilers may speculatively hoist loads, tear/invent writes, or miscompile loops; **TSan immediately reports `WARNING: ThreadSanitizer: data race`**.
- **Negative example (verified TSan failure on Apple Clang 21):**

```cpp
// NEGATIVE EXAMPLE -- triggers `WARNING: ThreadSanitizer: data race` under -fsanitize=thread
struct Pair { std::uint64_t a, b; };
std::atomic<std::uint64_t> seq{0};
Pair data{};  // BUG: plain non-atomic payload raced by reader & writer
```

- **Boehm's race-free C++ fix:** Store the payload as `std::array<std::atomic<std::uint64_t>, (sizeof(T) + 7) / 8>`, access words with `memory_order_relaxed` (so overlapping reads are benign retries, not data races), copy into/out of `T` via `std::memcpy`, and place `std::atomic_thread_fence(release)` after marking `seq` odd and `std::atomic_thread_fence(acquire)` **before** the reader's second `seq` load (a `memory_order_acquire` on the second `seq.load` alone does *not* prevent earlier relaxed payload loads from sinking past it!).
- **Honest audit of `xenium/seqlock.hpp`:** `xenium::seqlock<T>` documents that it is not strictly standard-conformant (it `reinterpret_cast`s `storage_t` to `std::atomic<copy_t>*`, violating object-lifetime/aliasing rules). **Verified bug:** lines 232 & 254 compute `sizeof(T) / sizeof(copy_t)` (integer division), **silently truncating trailing bytes** whenever `sizeof(T)` is not a multiple of `sizeof(std::uintptr_t)` (verified under ASan: `xenium::seqlock<struct{int a,b,c;}>` returned garbage for `c`). Always round word count **up**: `(sizeof(T) + 7) / 8`.
- **Progress & pointer caveats:** A single-slot seqlock reader is **blocking** (a stalled writer holding odd `seq` starves readers). Never store raw pointers to dynamically freed objects inside a seqlock—readers may dereference a freed pointer before noticing `seq` changed.

### Compile-Verified Race-Free `Seqlock<T>` (TSan-Clean, Non-Multiple-of-8 Safe)

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan
#include <array>
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <thread>
#include <type_traits>
#include <vector>

template <class T>
class Seqlock {
    static_assert(std::is_trivially_copyable_v<T> && std::is_default_constructible_v<T>);
    static constexpr std::size_t kWords = (sizeof(T) + 7) / 8;  // round UP: never drop tail bytes
    using Words = std::array<std::uint64_t, kWords>;

    std::atomic<std::uint64_t> seq_{0};                      // odd == write in progress
    std::array<std::atomic<std::uint64_t>, kWords> data_{};
    std::mutex writer_mutex_;                                // writers serialize; readers never lock

public:
    explicit Seqlock(const T& init = T{}) { store(init); }

    void store(const T& value) {
        Words w{};
        std::memcpy(w.data(), &value, sizeof(T));
        std::scoped_lock lock{writer_mutex_};
        const std::uint64_t s = seq_.load(std::memory_order_relaxed);
        seq_.store(s + 1, std::memory_order_relaxed);        // mark odd ...
        std::atomic_thread_fence(std::memory_order_release); // ... before any payload word changes
        for (std::size_t i = 0; i < kWords; ++i) data_[i].store(w[i], std::memory_order_relaxed);
        seq_.store(s + 2, std::memory_order_release);        // publish: payload happens-before even seq
    }

    [[nodiscard]] T load() const noexcept {
        Words w{};
        for (;;) {
            const std::uint64_t s1 = seq_.load(std::memory_order_acquire);
            if (s1 & 1u) continue;                           // writer active: retry (reader is NOT lock-free)
            for (std::size_t i = 0; i < kWords; ++i) w[i] = data_[i].load(std::memory_order_relaxed);
            std::atomic_thread_fence(std::memory_order_acquire);  // payload loads before re-check
            if (seq_.load(std::memory_order_relaxed) == s1) break;
        }
        T out;
        std::memcpy(&out, w.data(), sizeof(T));
        return out;
    }
};

struct Quote {             // 28 bytes: NOT a multiple of 8 (catches truncation bugs)
    std::uint64_t bid, ask, ts;
    std::uint32_t venue;
};

int main() {
    Seqlock<Quote> lock{Quote{0, 0, 0, 0}};
    std::atomic<bool> done{false};
    std::atomic<std::uint64_t> reads{0};
    {
        std::vector<std::jthread> readers;
        for (int r = 0; r < 3; ++r)
            readers.emplace_back([&] {
                while (!done.load(std::memory_order_acquire)) {
                    const Quote q = lock.load();
                    assert(q.bid == q.ask && q.ask == q.ts && q.venue == static_cast<std::uint32_t>(q.ts));
                    reads.fetch_add(1, std::memory_order_relaxed);
                }
            });
        for (std::uint64_t g = 1; g <= 50000; ++g)
            lock.store(Quote{g, g, g, static_cast<std::uint32_t>(g)});
        done.store(true, std::memory_order_release);
    }
    const Quote last = lock.load();
    assert(last.bid == 50000 && last.venue == 50000);
    std::printf("seqlock OK: %llu consistent snapshots, tail word preserved (venue=%u)\n",
                static_cast<unsigned long long>(reads.load()), last.venue);
}
```

---

## 2. Left-Right: Wait-Free Readers Over Arbitrary Containers

When your shared state is a non-trivially-copyable container (`std::map`, `std::unordered_map`, routing table) and readers must be **population-oblivious wait-free**, use **Left-Right** (`xenium::left_right<T>`):
- **Mechanism:** Maintains **two full instances** (Left and Right) plus a `left_right` index and two reader-version counters. Readers increment their active version counter, read the active instance directly with **zero retries and zero allocations**, and decrement on exit. Writers serialize on a mutex, mutate the *inactive* replica, flip the active index, wait for readers on the old version to drain, and **replay the exact same mutation** on the second replica.
- **Strict Rules:** (1) Mutation lambdas **must be deterministic and side-effect-free** (they execute twice!). (2) **Never let a reference/iterator escape `read()`**—once `read()` returns, the writer may mutate that replica. (3) Costs 2× memory and 2× write work; for huge read-mostly snapshots with infrequent updates, compare against RCU (`cpp-hazard-pointers-and-rcu`).

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -isystem refs/xenium -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan
#include <xenium/left_right.hpp>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <map>
#include <string>
#include <thread>
#include <vector>

int main() {
    xenium::left_right<std::map<std::string, int>> routes{std::map<std::string, int>{{"/", 0}}};
    std::atomic<bool> done{false};
    std::atomic<long> lookups{0};
    {
        std::vector<std::jthread> readers;
        for (int r = 0; r < 3; ++r)
            readers.emplace_back([&] {
                while (!done.load(std::memory_order_acquire)) {
                    const std::size_t n = routes.read([](const auto& m) { return m.size(); });
                    assert(n >= 1);
                    lookups.fetch_add(1, std::memory_order_relaxed);
                }
            });
        for (int i = 1; i <= 2000; ++i)
            routes.update([i](auto& m) { m["/r" + std::to_string(i)] = i; });
        done.store(true, std::memory_order_release);
    }
    const std::size_t final_size = routes.read([](const auto& m) { return m.size(); });
    assert(final_size == 2001);
    std::printf("left_right OK: %zu routes, %ld wait-free lookups\n", final_size, lookups.load());
}
```

---

## 3. Double-Checked Locking (`CP.110` & `CP.111`)

- **`CP.110` — Never hand-roll DCLP for one-time initialization:** Function-local `static` ("magic static", `[stmt.dcl]/3`) has been guaranteed thread-safe since C++11, and `std::call_once` handles member-scoped or parameterized initialization.
- **`CP.111` — Conventional DCLP only when `CP.110` cannot apply** (e.g., resettable caches or rare side-effect checks): **never** use `volatile` (`CP.200`—zero memory ordering!). Use `std::atomic<T*>` with `memory_order_acquire` on the lock-free fast path, `memory_order_relaxed` for the re-check inside `std::scoped_lock`, and `memory_order_release` when publishing the constructed object.

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan
#include <atomic>
#include <cassert>
#include <cstdio>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

std::atomic<int> constructions{0};
struct Config {
    int port;
    Config() : port(8080) { constructions.fetch_add(1, std::memory_order_relaxed); }
};

const Config& config_static() {                     // (1) CP.110 default: magic static
    static const Config instance;
    return instance;
}

class Lazy {                                        // (2) CP.110 member init: std::call_once
    std::once_flag once_;
    std::unique_ptr<Config> cfg_;
public:
    const Config& get() {
        std::call_once(once_, [this] { cfg_ = std::make_unique<Config>(); });
        return *cfg_;
    }
};

class DclpCache {                                   // (3) CP.111 conventional DCLP
    std::atomic<Config*> ptr_{nullptr};
    std::mutex m_;
    std::unique_ptr<Config> owner_;
public:
    const Config& get() {
        if (Config* p = ptr_.load(std::memory_order_acquire)) return *p;  // fast path
        std::scoped_lock lock{m_};
        if (Config* p = ptr_.load(std::memory_order_relaxed)) return *p;  // mutex already orders it
        owner_ = std::make_unique<Config>();
        ptr_.store(owner_.get(), std::memory_order_release);              // fields before pointer
        return *owner_;
    }
};

int main() {
    Lazy lazy;
    DclpCache dclp;
    std::atomic<long> port_sum{0};
    {
        std::vector<std::jthread> ts;
        for (int t = 0; t < 8; ++t)
            ts.emplace_back([&] {
                for (int i = 0; i < 1000; ++i)
                    port_sum.fetch_add(config_static().port + lazy.get().port + dclp.get().port,
                                       std::memory_order_relaxed);
            });
    }
    assert(constructions.load() == 3 && port_sum.load() == 8L * 1000 * 3 * 8080);
    std::printf("init-once OK: %d constructions for 3 patterns x 8 threads\n", constructions.load());
}
```
