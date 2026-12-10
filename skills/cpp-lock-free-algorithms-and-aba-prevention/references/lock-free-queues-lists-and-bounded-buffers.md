# Lock-Free Queues, Lists, Bounded Buffers & Work-Stealing Deques

Distilled from **Pöter's thesis (§4.5.1–§4.5.2)**, **xenium (`michael_scott_queue.hpp`, `harris_michael_list_based_set.hpp`, `vyukov_bounded_queue.hpp`, `chase_work_stealing_deque.hpp`, `ramalhete_queue.hpp`, `nikolaev_bounded_queue.hpp`)**, **Michael & Scott (1996)**, **Harris (2001) / Michael (2002)**, **Vyukov (1024cores, 2010)**, and **Lê et al. (PPoPP 2013)**.

---

## 1. Lock-Free Container Selection Matrix

| Structure | Topology | Progress | Reclamation Required? | Primary Contention / Design Trade-off |
| :--- | :--- | :--- | :--- | :--- |
| **Vyukov Bounded MPMC** | Fixed `2^k` ring | Blocking on stalled ticket (practically lock-free) | **No** (no unlinked nodes) | Zero heap churn, zero ABA; fixed capacity; `alignas(64)` per cell avoids false sharing. |
| **Michael-Scott Queue** | Unbounded list + dummy | **Lock-free** | **Yes** (HP / EBR / QSBR) | One `new` + CAS per `enqueue`; lagging `tail` requires cooperative helping; moderate contention on `head`/`tail`. |
| **Ramalhete `FAAArrayQueue`** | Unbounded array-node list | **Lock-free** | **Yes** | `fetch_add` on array indices amortizes allocation across `entries_per_node` (default 512); pointer/small-trivial `T` only in `xenium::ramalhete_queue`. |
| **Nikolaev `SCQ` Bounded** | Dual-ring index queue | **Lock-free** (if `threads < cap`) | **No** | Uses `fetch_add` instead of CAS loops; higher scalability than Vyukov under heavy contention; requires `nothrow` move. |
| **Harris-Michael List** | Sorted singly-linked list | **Lock-free** | **Yes** (2 `guard_ptr`s max) | `O(N)` traversal; two-phase logical-mark + physical-unlink; foundation for lock-free hash-map buckets. |
| **Chase-Lev Deque** | Single-owner + N thieves | **Lock-free** | Only if resizing array | Owner pushes/pops at `bottom` without CAS (unless 1 element left); thieves CAS `top`. |

---

## 2. Michael-Scott Unbounded MPMC Queue (Thesis §4.5.2)

- **Dummy-node invariant:** `head` always points to a sentinel/dummy node; the first live element is `head->next`. `tail` points to either the last node or the second-to-last node. Separate `head` and `tail` onto distinct `alignas(64)` cache lines (`xenium/michael_scott_queue.hpp`, Listing 4.52).
- **Cooperative tail helping (`enqueue`, Listing 4.53):**
  1. Acquire a reclamation guard `t` on `tail`. Read `next = t->next.load(relaxed)`.
  2. If `next != nullptr`, another producer linked a node but hasn't swung `tail` yet—**help** via `tail.compare_exchange_weak(t, next, relaxed)` and retry. Without helping, a paused producer would stall all later producers (destroying lock-freedom).
  3. Otherwise, attempt `t->next.compare_exchange_weak(null, new_node, release, relaxed)`. On success, try to swing `tail` to `new_node` (failure is safe—a helper already moved it).
- **Dequeue protocol (`try_dequeue`, Listing 4.54):**
  1. Guard `h = head`, then guard `next = h->next` with `memory_order_acquire` (synchronizing with `enqueue`'s `release` CAS). Re-check `head == h` (restart if stale).
  2. If `next == nullptr`, the queue is empty. If `h == tail`, `tail` is lagging behind an in-flight `enqueue`—help advance `tail` to `next` and retry.
  3. **Read `next->value` *before* the `head` CAS** (or move after winning CAS if `T` is move-only, keeping `next` guarded). Swing `head` from `h` to `next`; on success, **`retire(h)`** (the *old* dummy node)—`next` becomes the new dummy!
- **Trap — Never free `h` directly:** Concurrent dequeuers may still hold `h` before their `head == h` re-check. Always delegate `h` to an SMR scheme (`cpp-safe-memory-reclamation-schemes`).

---

## 3. Harris-Michael Sorted List: Two-Phase Logical Deletion (Thesis §4.5.1)

A naive single-CAS `pred->next = victim->next` loses concurrent insertions: if `T1` inserts `X` after `victim` while `T2` unlinks `victim`, `X` is silently orphaned alongside `victim`.
- **Phase 1 — Logical deletion:** Atomically set the low mark bit on `victim->next` (`MarkedPtr<Node, 1>`, see `progress-guarantees-cas-loops-and-aba.md`). This is the **linearization point** of `remove`. Once marked, `victim->next` is immutable: any concurrent `insert` trying to CAS `victim->next` from `{succ, 0}` fails and re-runs `find()`.
- **Phase 2 — Physical unlink & helping (`find()`, Listing 4.49):** Both `remove()` and any traversing `find()` that encounters a marked node attempt `prev->compare_exchange_strong(cur, succ, release, relaxed)` to snip it out and `retire(cur)` on success. Traversal holds at most **two** `guard_ptr`s (`cur` and `save` for `pred`).

---

## 4. Chase-Lev Work-Stealing Deque Memory-Order Subtleties

In `chase_work_stealing_deque` (Chase & Lev 2005; C11/C++11 proof by Lê et al., PPoPP 2013):
- **`push(item)` (owner only):** Write `buf[b]`, then `bottom.store(b + 1, release)`—pairs with thief's `acquire` load of `bottom`.
- **`pop()` (owner only) — the `seq_cst` fence trap:** Owner decrements `bottom` (`bottom.store(b - 1, relaxed)`) and then loads `top`. On x86-TSO and ARM64/POWER, a `relaxed` store followed by an `acquire` load can **reorder (StoreLoad)**, letting both the owner and a concurrent thief read stale bounds and steal/pop the **same last element**! You **must** place `std::atomic_thread_fence(std::memory_order_seq_cst)` between `bottom.store(b - 1, relaxed)` and `top.load(relaxed)` (paired with `seq_cst` on the thief's `top` CAS / `bottom` load). When `t == b` (last item), the owner races the thieves with `top.compare_exchange_strong(t, t + 1, seq_cst, relaxed)` and restores `bottom` to `b + 1`.
- **`steal()` (thieves):** Load `top` (`acquire`), fence `seq_cst`, load `bottom` (`acquire`). If `t < b`, speculatively read `buf[t]` **before** claiming via `top.compare_exchange_strong(t, t + 1, seq_cst, relaxed)`—therefore `buf` elements must be trivially/atomically readable (e.g., `std::atomic<T*>`), and growing the circular array requires deferred reclamation of old arrays.

---

## 5. Compile-Verified Vyukov Bounded MPMC Queue (Zero Reclamation, Zero ABA)

Per-cell monotonic `std::atomic<std::size_t> seq` replaces pointers: no node is ever unlinked, so **no SMR and no ABA**. Note the honest progress nuance: if a producer is preempted between claiming `enqueue_pos_` and storing `cell.seq = pos + 1`, consumers see `diff < 0` and return `std::nullopt` until that producer finishes.

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan, sema
#include <atomic>
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <new>
#include <optional>
#include <thread>
#include <type_traits>
#include <utility>
#include <vector>

inline constexpr std::size_t kCacheLine = 64;

template <class T, std::size_t Capacity>
class BoundedMpmcQueue {
    static_assert(Capacity >= 2 && (Capacity & (Capacity - 1)) == 0, "Capacity must be 2^k");
    static_assert(std::is_nothrow_move_constructible_v<T> && std::is_nothrow_destructible_v<T>);
    static constexpr std::size_t kMask = Capacity - 1;

    struct alignas(kCacheLine) Cell {
        std::atomic<std::size_t> seq{0};
        alignas(T) std::byte storage[sizeof(T)];
        T* slot() noexcept { return std::launder(reinterpret_cast<T*>(storage)); }
    };

    std::unique_ptr<Cell[]> cells_ = std::make_unique<Cell[]>(Capacity);
    alignas(kCacheLine) std::atomic<std::size_t> enqueue_pos_{0};
    alignas(kCacheLine) std::atomic<std::size_t> dequeue_pos_{0};

public:
    BoundedMpmcQueue() noexcept {
        for (std::size_t i = 0; i < Capacity; ++i) cells_[i].seq.store(i, std::memory_order_relaxed);
    }
    BoundedMpmcQueue(const BoundedMpmcQueue&) = delete;
    BoundedMpmcQueue& operator=(const BoundedMpmcQueue&) = delete;
    ~BoundedMpmcQueue() { while (try_pop()) {} }  // destroy still-enqueued elements

    template <class... Args>
    [[nodiscard]] bool try_push(Args&&... args) {
        std::size_t pos = enqueue_pos_.load(std::memory_order_relaxed);
        for (;;) {
            Cell& cell = cells_[pos & kMask];
            const std::size_t seq = cell.seq.load(std::memory_order_acquire);  // pairs with pop's release
            const auto diff = static_cast<std::ptrdiff_t>(seq - pos);          // modular, wrap-safe
            if (diff == 0) {                       // cell free for lap `pos`: claim the ticket
                if (enqueue_pos_.compare_exchange_weak(pos, pos + 1, std::memory_order_relaxed)) {
                    ::new (static_cast<void*>(cell.storage)) T(std::forward<Args>(args)...);
                    cell.seq.store(pos + 1, std::memory_order_release);  // publish payload
                    return true;
                }
            } else if (diff < 0) {
                return false;                      // full: cell still holds lap pos - Capacity
            } else {
                pos = enqueue_pos_.load(std::memory_order_relaxed);  // another producer won
            }
        }
    }

    [[nodiscard]] std::optional<T> try_pop() {
        std::size_t pos = dequeue_pos_.load(std::memory_order_relaxed);
        for (;;) {
            Cell& cell = cells_[pos & kMask];
            const std::size_t seq = cell.seq.load(std::memory_order_acquire);  // pairs with push's release
            const auto diff = static_cast<std::ptrdiff_t>(seq - (pos + 1));
            if (diff == 0) {
                if (dequeue_pos_.compare_exchange_weak(pos, pos + 1, std::memory_order_relaxed)) {
                    std::optional<T> out{std::move(*cell.slot())};
                    std::destroy_at(cell.slot());
                    cell.seq.store(pos + Capacity, std::memory_order_release);  // free for next lap
                    return out;
                }
            } else if (diff < 0) {
                return std::nullopt;  // empty OR a claimed-but-unpublished push
            } else {
                pos = dequeue_pos_.load(std::memory_order_relaxed);
            }
        }
    }
};

int main() {
    {   // Move-only payload + destructor drain (ASan/LSan: no leaks, no double destroy).
        BoundedMpmcQueue<std::unique_ptr<int>, 4> q;
        int pushed = 0;
        for (int i = 0; i < 5; ++i) pushed += q.try_push(std::make_unique<int>(i)) ? 1 : 0;
        std::optional<std::unique_ptr<int>> first = q.try_pop();
        assert(pushed == 4 && first && **first == 0);   // 5th push rejected: full; FIFO order
    }   // 3 elements destroyed by ~BoundedMpmcQueue

    constexpr std::uint64_t kProducers = 4, kConsumers = 4, kPerProducer = 50000;
    BoundedMpmcQueue<std::uint64_t, 1024> q;
    std::atomic<std::uint64_t> sum{0};
    std::atomic<std::uint64_t> popped{0};
    {
        std::vector<std::jthread> threads;
        for (std::uint64_t p = 0; p < kProducers; ++p)
            threads.emplace_back([&, p] {
                for (std::uint64_t i = 1; i <= kPerProducer; ++i)
                    while (!q.try_push(p * kPerProducer + i))
                        std::this_thread::yield();
            });
        for (std::uint64_t c = 0; c < kConsumers; ++c)
            threads.emplace_back([&] {
                while (popped.load(std::memory_order_relaxed) < kProducers * kPerProducer) {
                    if (auto v = q.try_pop()) {
                        sum.fetch_add(*v, std::memory_order_relaxed);
                        popped.fetch_add(1, std::memory_order_relaxed);
                    } else {
                        std::this_thread::yield();
                    }
                }
            });
    }
    const std::uint64_t n = kProducers * kPerProducer;
    assert(popped == n && sum == n * (n + 1) / 2);
    std::printf("Vyukov MPMC OK: %llu items, checksum %llu\n",
                static_cast<unsigned long long>(popped.load()),
                static_cast<unsigned long long>(sum.load()));
}
```
