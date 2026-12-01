# `std::jthread`, Deadlock-Free Locks, Condition Variables & C++20 Sync Primitives

Distilled from **ISO C++ Core Guidelines (`CP.20`–`CP.26`, `CP.42`–`CP.44`, `CP.50`)**, **SEI CERT C++ (`CON50-CPP`–`CON56-CPP`)**, and **cppreference C++20/C++23**.

## 1. Synchronization Primitive Selection Matrix

| Primitive | Header | Primary Use Case | Critical Pitfall to Avoid |
| :--- | :--- | :--- | :--- |
| **`std::jthread`** | `<thread>` | Scoped worker threads with cooperative `std::stop_token` (`CP.25`). | Declare `jthread` **LAST** in class fields so it joins *before* sibling fields destroy! |
| **`std::scoped_lock`** | `<mutex>` | Single or multi-mutex RAII critical sections (`CP.20`, `CP.21`). | **Always name the variable** (`std::scoped_lock lk{m};`—unnamed `std::scoped_lock{m};` unlocks immediately `CP.44`!). |
| **`std::unique_lock`** | `<mutex>` | Deferred/movable lock ownership; required by `condition_variable::wait`. | Higher state overhead than `scoped_lock`; use only when unlocking early or waiting on a CV. |
| **`std::shared_mutex`** | `<shared_mutex>` | Read-heavy, coarse-grained caches (`shared_lock` read / `scoped_lock` write). | Reader-count cache-line bouncing makes `shared_mutex` *slower* than `std::mutex` on tiny (`<50 ns`) critical sections! |
| **`std::condition_variable_any`** | `<condition_variable>` | Blocking event/queue wait integrated with `std::stop_token` (`CP.42`). | Calling `.wait(lk)` **without a predicate** breaks on spurious wakeups and lost wakeups! |
| **`std::latch` / `std::barrier`** | `<latch>` / `<barrier>` | Single-use countdown (`latch`) or reusable phased team sync (`barrier`). | Calling `count_down(n)` past zero is UB; ensure thread count matches barrier initialization. |
| **`std::counting_semaphore<N>`** | `<semaphore>` | Connection/task-slot throttling; cross-thread acquire/release signaling. | Unlike `std::mutex`, a semaphore has no owning thread—leaking `.release()` stalls pool callers forever. |

---

## 2. Classic Multithreading Bugs vs. Idiomatic Fixes

1. **`std::thread` Unjoined Termination & `.detach()` UAF (`CP.25`, `CP.26`):**
   - If an exception is thrown after `std::thread t{fn};` before `t.join()`, `~thread()` calls **`std::terminate()`**! Calling `t.detach()` avoids `terminate()` only by letting `t` race against stack unwinding and `static` destruction (`exit()`). Always use `std::jthread`.
2. **Condition Variable Lost-Wakeup & Spurious-Wakeup Bug (`CP.42`):**
   - **Bug A (No predicate):** OS futexes wake threads spuriously without any `notify_*()` call; furthermore, if the producer sets `ready = true` and calls `notify_one()` *before* the consumer enters `wait()`, a predicate-less `cv.wait(lk)` sleeps forever!
   - **Bug B (Mutating state without holding the mutex):** Modifying a non-atomic or even `std::atomic<bool> ready` outside `mtx_` between the consumer checking the predicate and entering kernel sleep causes a **lost wakeup**! Always mutate predicate state while holding `mtx_`, then unlock before `notify_one()`.
3. **Callback Deadlock & Lock-Order Inversion (`CP.21`, `CP.22`):**
   - Never lock `m1` then `m2` in one path and `m2` then `m1` in another—acquire both simultaneously with `std::scoped_lock lk{m1, m2};` (`std::lock` deadlock-avoidance algorithm). Copy listener/callback vectors under the lock and invoke callbacks **after** releasing the lock (`CP.22`).

---

## 3. Compile-Verified `jthread` Queue, `scoped_lock`, `latch` & `semaphore`

```cpp
#include <atomic>
#include <cassert>
#include <condition_variable>
#include <deque>
#include <latch>
#include <mutex>
#include <optional>
#include <semaphore>
#include <stop_token>
#include <thread>

// 1. Cooperative Blocking Queue using condition_variable_any + stop_token (CP.20, CP.42)
template <class T>
class WorkQueue {
    mutable std::mutex mtx_;
    std::condition_variable_any cv_;
    std::deque<T> items_;

public:
    void push(T item) {
        {
            std::scoped_lock lk{mtx_}; // Named RAII guard (CP.44); mutates state under mtx_!
            items_.push_back(std::move(item));
        } // Unlock BEFORE notify_one() so woken consumer doesn't immediately block on mtx_
        cv_.notify_one();
    }

    // Wakes cleanly on EITHER new item OR worker.request_stop()—no poisoned sentinel values needed!
    [[nodiscard]] std::optional<T> pop_wait(std::stop_token st) {
        std::unique_lock lk{mtx_};
        if (!cv_.wait(lk, st, [this] { return !items_.empty(); })) {
            return std::nullopt; // Stop requested and queue is drained
        }
        T val = std::move(items_.front());
        items_.pop_front();
        return val;
    }
};

// 2. Deadlock-Free Multi-Mutex Acquisition via std::scoped_lock (CP.21)
struct Account {
    std::mutex mtx;
    long balance{0};
};

void transfer_safe(Account& from, Account& to, long amount) {
    if (&from == &to) {
        return; // Guard self-lock UB on non-recursive std::mutex!
    }
    std::scoped_lock lk{from.mtx, to.mtx};
    from.balance -= amount;
    to.balance += amount;
}

// 3. Service Class Member-Destruction Ordering Discipline
class WorkerService {
    WorkQueue<int> queue_;
    std::atomic<int> processed_{0};
    // CRITICAL: Declare std::jthread LAST!
    // ~WorkerService() destroys members bottom-up: `worker_` requests stop & joins FIRST,
    // while `queue_` and `processed_` are still 100% alive!
    std::jthread worker_;

public:
    WorkerService()
        : worker_([this](std::stop_token st) {
              while (auto job = queue_.pop_wait(st)) {
                  processed_.fetch_add(*job, std::memory_order_relaxed);
              }
          }) {}

    void submit(int v) { queue_.push(v); }
    void shutdown() {
        worker_.request_stop();
        if (worker_.joinable()) {
            worker_.join();
        }
    }
    [[nodiscard]] int total() const noexcept { return processed_.load(std::memory_order_relaxed); }
};

void verify_synchronization() {
    Account a{.mtx = {}, .balance = 100}, b{.mtx = {}, .balance = 50};
    std::latch start_gate{2};
    std::counting_semaphore<4> concurrency_limiter{2};

    {
        std::jthread t1([&] {
            start_gate.arrive_and_wait(); // Release contenders simultaneously for TSan testing
            concurrency_limiter.acquire();
            transfer_safe(a, b, 20);
            concurrency_limiter.release();
        });
        std::jthread t2([&] {
            start_gate.arrive_and_wait();
            concurrency_limiter.acquire();
            transfer_safe(b, a, 5);
            concurrency_limiter.release();
        });
    }
    assert(a.balance == 85 && b.balance == 65);

    WorkerService svc;
    svc.submit(10);
    svc.submit(32);
    while (svc.total() < 42) {
        std::this_thread::yield();
    }
    svc.shutdown();
    assert(svc.total() == 42);
}
```

---

## 4. `std::stop_callback` & One-Time Initialization (`std::call_once`)

- **Bridge `std::stop_token` to legacy C/OS blocking APIs with `std::stop_callback`:** Register `std::stop_callback cancel_cb{st, [&]{ ::shutdown(sock_fd, SHUT_RDWR); }};` on the stack around blocking I/O. If stop is requested concurrently, `~stop_callback()` blocks until the callback finishes, preventing dangling stack references!
- **Never hand-roll Double-Checked Locking (`CP.110`):** Use block-scope `static const Config cfg = load_cfg();` (thread-safe since C++11!) or `std::once_flag` + `std::call_once`.
