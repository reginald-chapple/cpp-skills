---
name: cpp-concurrency-atomics-and-coroutines
description: >-
  Guides C++20/23 multithreading, lock-free atomics, cache-line isolation, and
  stackless coroutines: data-race UB (CP.2) & volatile myths (CP.8), std::jthread
  & std::stop_token/stop_callback (CP.25/CP.26), deadlock-free std::scoped_lock
  (CP.20/CP.21), std::shared_mutex, predicate std::condition_variable_any
  (CP.42), <latch>/<barrier>/<semaphore>, std::atomic & std::atomic_ref memory
  ordering (seq_cst, acquire/release, relaxed), alignas(64) false-sharing
  mitigation, and <coroutine>/<generator> frame-lifetime hazards (CP.51-CP.53).
  Use when writing multithreaded services, lock-free queues, or C++20/23 coroutines.
---

# C++20/23 Concurrency, Atomics, Memory Ordering & Coroutines

Definitive multithreading, synchronization, memory-model, and coroutine guide distilled from **ISO C++ Core Guidelines (`CP.*`)**, **SEI CERT C++ (`CON50-CPP`–`CON56-CPP`, `EXP61-CPP`)**, **cppreference C++20/C++23**, **Eckel & Allison's *Thinking in C++, Vol. 2* (Ch. 21)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 35–37, 40)**.

> **Scope Distinction:** Use **`cpp-concurrency-atomics-and-coroutines`** for `<thread>`, `<mutex>`, `<condition_variable>`, `<latch>`/`<barrier>`/`<semaphore>`, `<atomic>`, and `<coroutine>`/`<generator>`. Use **`cpp-lock-free-algorithms-and-aba-prevention`** for non-blocking algorithms, ABA defenses, bounded MPMC queues, and seqlocks; **`cpp-safe-memory-reclamation-schemes`** for SMR taxonomy, internals, and `xenium`; **`cpp-hazard-pointers-and-rcu`** for C++26 `<hazard_pointer>`/`<rcu>` application APIs and snapshot publication; **`cpp-concurrency-verification-and-thread-safety-analysis`** for Rust-parity Clang TSA and TSan/ASan stress harnesses; **`cpp-networking-and-async-io`** for event-loop/socket reactor I/O; **`cpp-performance-and-low-level-memory`** for NUMA/arena tuning; and **`cpp-embedded-and-realtime`** for ISR/priority-inversion determinism.

## High-Priority Concurrency, Atomic & Coroutine Rules

### 1. Data-Race UB, `std::jthread` Lifetimes & Cooperative Stop (`CP.2`, `CP.8`, `CP.25`, `CP.26`)
- **Any unsynchronized write racing with another thread's read/write is Undefined Behavior (`CP.2`):** **`volatile` provides ZERO atomicity, fences, or thread synchronization (`CP.8`)**—use `volatile` solely for MMIO/signals (`CP.200`).
- **Prefer `std::jthread` + `std::stop_token` over `std::thread` (`CP.25`, `CP.26`):** `~thread()` calls **`std::terminate()`** if still `.joinable()`, and `.detach()` routinely causes stack/shutdown UAF (`CP.26`). `std::jthread` automatically invokes `request_stop()` and `join()` on destruction.
- **Declare `std::jthread` members LAST in classes:** Class members destroy in reverse declaration order—placing `std::jthread worker_;` last ensures `~jthread()` stops and joins the worker **before** destroying the queues, mutexes, and buffers it touches!

### 2. Deadlock-Free Locks, Predicate Waits & C++20 Sync Primitives (`CP.20`–`CP.22`, `CP.42`, `CP.44`)
- **Always use named RAII locks (`CP.20`, `CP.21`, `CP.44`):** Acquire single or multiple mutexes atomically via `std::scoped_lock lk{m1, m2};` (**never** write unnamed `std::scoped_lock{m};`, which unlocks immediately at the semicolon!). Never invoke unknown callbacks while holding a lock (`CP.22`).
- **Never `wait()` on a condition variable without a state predicate (`CP.42`):** Spurious wakeups and pre-wait `notify_one()` lost wakeups break bare `cv.wait(lk)`. Always write `cv.wait(lk, [&]{ return ready; })`, or `condition_variable_any::wait(lk, stop_token, pred)` to wake automatically on cancellation.
- **Reach for C++20 `<latch>`, `<barrier>`, and `<semaphore>` before hand-rolled CVs:** Use one-shot `std::latch` for startup/fan-in gates, reusable `std::barrier` for phased parallel loops, and `std::counting_semaphore` for bounded concurrency pools.

### 3. Atomics, Memory Ordering & Cache-Line False Sharing (`<atomic>`, `CP.100`–`CP.102`)
- **Verify lock-freedom & alignment:** Assert `static_assert(std::atomic<T>::is_always_lock_free)` on hot lock-free paths, and align targets of C++20 `std::atomic_ref<T>` to `std::atomic_ref<T>::required_alignment`. Remember `compare_exchange_weak` (use in loops) overwrites its `expected` argument on failure!
- **Choose the right `std::memory_order`:** Default to `memory_order_seq_cst` (`CP.100`); use **`memory_order_release` (producer store) + `memory_order_acquire` (consumer load)** to publish non-atomic payloads safely; restrict `memory_order_relaxed` strictly to standalone counters (**never** pointer/buffer publication!).
- **Eliminate cache-line false sharing with `alignas(64)` (or `128` on Apple Silicon):** Separate per-thread atomic counters/SPSC indices onto distinct cache lines. Prefer an explicit project constant (`inline constexpr size_t kCacheLineBytes = 64;`) in public struct headers—`std::hardware_destructive_interference_size` triggers GCC `-Winterference-size` ODR/ABI warnings across `-march` flags and was absent on older `libc++` releases.

### 4. Stackless Coroutine Frame-Lifetime Traps (`CP.51`–`CP.53`, `<coroutine>`, `<generator>`)
- **NEVER write capturing lambdas that are coroutines (`CP.51`, `CERT EXP61-CPP` — #1 coroutine UAF!):** Lambda captures live inside the *closure object*, **not** the heap coroutine frame! When `[&x]() -> Task { co_await ...; }()` suspends, the temporary lambda closure dies at the semicolon—turning every capture into an instant **Use-After-Free** on resume! Write named coroutine functions instead.
- **Pass coroutine arguments by value (`CP.53`) and drop locks before `co_await`/`co_yield` (`CP.52`):** Reference/`string_view` arguments bound to caller temporaries dangle across suspension points! Holding `std::mutex` across `co_await` causes self-deadlock or UB when resumed on a different worker thread.
- **Own `std::coroutine_handle` via move-only RAII:** Destroy suspended frames in `~Task()`/`~Generator()`. Guard C++23 `<generator>` with `#if __has_include(<generator>)` (present in GCC 14+/MSVC, **absent in Apple Clang 21 `libc++`**).

## Build & Verification Commands

```sh
# 1. Detect data races, lock-order inversions, and thread leaks under ThreadSanitizer (CP.9)
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -fsanitize=thread -Wall -Wextra -Wpedantic app.cpp -o app_tsan

# 2. Detect coroutine frame UAF / dangling lambda captures under AddressSanitizer + UBSan
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra -Wpedantic coro.cpp -o coro_asan
```

## References
- [`std::jthread`, Deadlock-Free Locks, Condition Variables & C++20 Sync Primitives](./references/jthread-locks-and-synchronization.md) — Cooperative `stop_token` queues, member-destruction ordering, `scoped_lock`, `shared_mutex`, and `<latch>`/`<barrier>`/`<semaphore>`.
- [`<atomic>`, `atomic_ref`, Memory-Ordering Patterns & False-Sharing Isolation](./references/atomics-memory-order-and-false-sharing.md) — `seq_cst` vs. `acquire`/`release` vs. `relaxed`, `alignas(64)` SPSC ring buffer, CAS loops, and interference-size ABI notes.
- [C++20/23 Stackless Coroutines, Suspension-Point Lifetimes & `Generator<T>`](./references/coroutines-frame-lifetimes-and-generators.md) — `CP.51`–`CP.53` UAF breakdowns, promise/handle RAII lifecycle, and a portable move-only `Generator<T>` for `libc++`/`libstdc++`.
