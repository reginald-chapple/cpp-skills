# `<atomic>`, `atomic_ref`, Memory-Ordering Patterns & False-Sharing Isolation

Distilled from **ISO C++ Core Guidelines (`CP.2`, `CP.8`, `CP.100`–`CP.102`, `CP.200`)**, **cppreference C++20/C++23 (`<atomic>`, `std::memory_order`)**, and *Modern C++ From Zero to Professional* (Ch. 36–37).

## 1. ISO C++ `std::memory_order` Reference Matrix

| Memory Order | Hardware Cost (x86-64 vs. ARM64) | Visibility / Synchronization Guarantee | Valid Idiomatic Use Case |
| :--- | :--- | :--- | :--- |
| **`memory_order_seq_cst`** *(default)* | x86: `LOCK XCHG` / `MFENCE` on stores; ARM64: `LDAR` / `STLR` | Single global total order across all `seq_cst` operations + acquire/release semantics. | **Default (`CP.100`)** whenever multi-variable ordering hasn't been formally proven. |
| **`memory_order_release`** *(store)* | x86: plain `MOV` (TSO); ARM64: `STLR` | Prevents preceding reads/writes (including **non-atomic** writes!) from reordering *after* this store. | Producer publishing a filled message slot, SPSC ring index, or initialized node pointer. |
| **`memory_order_acquire`** *(load)* | x86: plain `MOV` (TSO); ARM64: `LDAR` | Prevents subsequent reads/writes from reordering *before* this load; pairs with `release` store. | Consumer reading a ready flag/index before reading the producer's non-atomic payload, or spinlock lock. |
| **`memory_order_acq_rel`** *(RMW)* | x86: `LOCK CMPXCHG`/`XADD`; ARM64: `LDAXR`/`STLXR` | Both `acquire` and `release` on a single Read-Modify-Write (`fetch_sub`, CAS). | Reference-count decrement (`if (rc.fetch_sub(1, acq_rel) == 1) delete p;`!). |
| **`memory_order_relaxed`** | Plain aligned load/store/RMW (no barrier) | **Atomicity & single-variable modification order ONLY**—zero cross-variable visibility! | Standalone telemetry counters, PRNG/ID increments (`fetch_add`), initial load before a CAS loop. |

> **ARM64 / Apple Silicon Hardware Trap (`CP.101`):** x86-64's strong Total Store Order (TSO) masks buggy `memory_order_relaxed` publication in local tests because plain x86 loads/stores already have acquire/release ordering! On weakly-ordered **ARM64 (Apple M-series, AWS Graviton)**, using `relaxed` to publish a buffer immediately reorders the flag store ahead of the payload writes—corrupting data in production. Always validate under **ThreadSanitizer (`-fsanitize=thread`)**!

---

## 2. Critical `<atomic>` & Cache-Line Pitfalls

1. **Why `volatile` Is Broken for Concurrency (`CP.8`, `CP.200`):**
   - In ISO C++ (unlike Java/C# `volatile`!), `volatile int flag` is **neither atomic nor ordered**—concurrent access is still a **data race UB (`CP.2`)**, and both the compiler and CPU can reorder surrounding non-`volatile` buffer writes past a `volatile` store!
2. **`compare_exchange_weak` vs. `compare_exchange_strong` Reload Semantics:**
   - Both `compare_exchange_weak(expected, desired, ...)` and `compare_exchange_strong` take `expected` **by non-`const` reference** and **overwrite `expected` with the current atomic value whenever the CAS fails**!
   - Never pass a constant or forget that `expected` mutated if recomputing `desired` inside the loop. Prefer `compare_exchange_weak` in retry loops (compiles to a single LL/SC pass per iteration on ARM64 instead of a nested loop).
3. **Reference Counting Decrement Ordering Trap:**
   - Incrementing a shared refcount only needs `fetch_add(1, memory_order_relaxed)`, **but decrementing MUST use `fetch_sub(1, memory_order_acq_rel)`** so all prior mutations on other threads happen-before `delete ptr` runs on the last thread!
4. **False Sharing & `hardware_destructive_interference_size` ABI Warning:**
   - Placing independent `std::atomic<uint64_t>` counters for different cores in an adjacent `std::array<std::atomic<uint64_t>, N>` causes fierce MESI cache-line invalidations across cores.
   - Pad per-worker structs/indices with `alignas(64)` (or `alignas(128)` on Apple Silicon M-series, whose L2 coherence sector is 128 bytes).
   - **Portability/ABI Note:** Using `std::hardware_destructive_interference_size` (`<new>`) inside public header structs triggers GCC `-Winterference-size` warnings because changing `-mtune` flags changes `sizeof(Struct)` across translation units (ODR violation!), and older `libc++` (`< 19`) omitted it. Define an explicit project constant `inline constexpr std::size_t kCacheLineBytes = 64;` instead.

---

## 3. Compile-Verified `alignas(64)` SPSC Ring Buffer, CAS Loop & `atomic_ref`

```cpp
#include <array>
#include <atomic>
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <thread>

// Explicit cache-line constant avoids GCC -Winterference-size header ABI drift
// (set to 128 when specifically targeting Apple Silicon M-series L2 coherence granules):
inline constexpr std::size_t kCacheLineBytes = 64;

// 1. False-Sharing-Free Lock-Free SPSC Ring Buffer (Acquire / Release Publication)
template <class T, std::size_t CapacityPow2>
class SpscRing {
    static_assert((CapacityPow2 & (CapacityPow2 - 1)) == 0, "CapacityPow2 must be a power of 2");
    static_assert(std::atomic<std::size_t>::is_always_lock_free);

    // Isolate producer head_, consumer tail_, and data slots onto separate cache lines:
    alignas(kCacheLineBytes) std::atomic<std::size_t> head_{0};
    alignas(kCacheLineBytes) std::atomic<std::size_t> tail_{0};
    alignas(kCacheLineBytes) std::array<T, CapacityPow2> ring_{};

public:
    [[nodiscard]] bool try_push(const T& item) noexcept {
        // Only the producer writes head_ -> relaxed load of own index is safe:
        const std::size_t h = head_.load(std::memory_order_relaxed);
        const std::size_t next = (h + 1) & (CapacityPow2 - 1);
        // Acquire load synchronizes-with consumer's release store to tail_:
        if (next == tail_.load(std::memory_order_acquire)) {
            return false; // Queue full
        }
        ring_[h] = item; // Non-atomic write safely published by release store below!
        head_.store(next, std::memory_order_release);
        return true;
    }

    [[nodiscard]] std::optional<T> try_pop() noexcept {
        // Only the consumer writes tail_ -> relaxed load of own index is safe:
        const std::size_t t = tail_.load(std::memory_order_relaxed);
        // Acquire load synchronizes-with producer's release store to head_:
        if (t == head_.load(std::memory_order_acquire)) {
            return std::nullopt; // Queue empty
        }
        T item = ring_[t]; // Guaranteed to observe producer's non-atomic write to ring_[t]!
        tail_.store((t + 1) & (CapacityPow2 - 1), std::memory_order_release);
        return item;
    }
};

// 2. Lock-Free Monotonic Maximum via compare_exchange_weak
void atomic_update_max(std::atomic<std::uint64_t>& peak, std::uint64_t sample) noexcept {
    std::uint64_t cur = peak.load(std::memory_order_relaxed);
    while (cur < sample &&
           !peak.compare_exchange_weak(cur, sample,
                                       std::memory_order_relaxed,
                                       std::memory_order_relaxed)) {
        // `cur` is automatically updated to the latest value of `peak` on every failed CAS!
    }
}

// 3. C++20 std::atomic_ref<T> + Atomic Wait/Notify
void verify_atomics_and_ring() {
    SpscRing<int, 8> q;
    int sum = 0;

    {
        std::jthread prod([&] {
            for (int i = 1; i <= 20; ++i) {
                while (!q.try_push(i)) { std::this_thread::yield(); }
            }
        });
        std::jthread cons([&] {
            for (int n = 0; n < 20;) {
                if (auto v = q.try_pop()) {
                    sum += *v;
                    ++n;
                } else {
                    std::this_thread::yield();
                }
            }
        });
    }
    assert(sum == 210);

    std::atomic<std::uint64_t> peak{10};
    atomic_update_max(peak, 42);
    atomic_update_max(peak, 15);
    assert(peak.load(std::memory_order_relaxed) == 42);

    // std::atomic_ref<T>: performs atomic operations on existing aligned non-atomic buffers
    // CRITICAL: No non-atomic reads/writes may race concurrently while atomic_ref is active!
    alignas(std::atomic_ref<std::uint32_t>::required_alignment) std::uint32_t cell = 0;
    {
        std::atomic_ref<std::uint32_t> aref{cell};
        aref.fetch_add(9u, std::memory_order_relaxed);
    }
    assert(cell == 9u);
}
```
