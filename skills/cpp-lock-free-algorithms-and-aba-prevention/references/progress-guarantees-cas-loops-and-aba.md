# Progress Guarantees, CAS Loops, ABA Prevention & Tagged Treiber Stack

Distilled from **Pöter's thesis (§1.1, §2.1, §4.1.3)**, **ISO C++ Core Guidelines (`CP.100`–`CP.102`)**, **Herlihy & Shavit (*The Art of Multiprocessor Programming*, Ch. 3 & 11)**, and **xenium (`marked_ptr.hpp`, `backoff.hpp`)**.

---

## 1. Progress Guarantee Hierarchy & Linearizability

| Guarantee | Formal Definition (Pöter §1.1) | Immune to Stalled Thread? | Starvation-Free? | Typical C++ Example |
| :--- | :--- | :--- | :--- | :--- |
| **Blocking** | One paused/preempted thread can prevent all other threads from completing. | No | Only with fair lock | `std::mutex`, spinlock, single-slot seqlock reader |
| **Obstruction-free** | A thread finishes in finite steps if it runs **in isolation** (no contention). | Yes (if other threads stop) | No (livelock possible) | Contention-managed transactional structures |
| **Lock-free** | Infinitely often, **some** thread finishes in finite steps (system-wide progress). | Yes | No (individual starvation allowed) | Treiber stack, Michael-Scott queue, Harris-Michael list |
| **Wait-free** | **Every** thread finishes its operation in a bounded number of steps. | Yes | Yes | Wait-free SPSC ring, `xenium::left_right::read()`, `fetch_add` |

- **Linearizability:** A concurrent object is linearizable if every completed operation appears to take effect instantaneously at a single **linearization point** between its call and return, matching a valid sequential specification. On a lock-free stack, `push` linearizes at its winning `head_.compare_exchange_weak`; `pop` linearizes at its winning CAS (or empty `load`).
- **`CP.100`–`CP.102` Gate:** Do not write custom lock-free code unless locks measurably fail throughput/latency/real-time budgets (`CP.100`). Distrust compiler/CPU combinations and re-test every toolchain or architecture upgrade under TSan + stress tests (`CP.101`). Study the exact published proof before weakening a single `memory_order` (`CP.102`).

---

## 2. CAS-Loop Idioms & Backoff

- **Always use `compare_exchange_weak` in a loop:** On LL/SC architectures (ARMv8.0 without LSE, POWER), `compare_exchange_strong` emits an inner retry loop; `compare_exchange_weak` lets your outer loop handle spurious failures in one pass.
- **Exploit automatic reload of `expected`:** On CAS failure, `expected` is updated to the current atomic value—do not issue a redundant `load()` unless you must re-traverse from a root.
- **Asymmetric memory ordering:** A CAS can specify `(success_order, failure_order)`. On `push`, `(release, relaxed)` publishes the new node on success and needs no acquire fence on failure; on `pop`, `(acquire, acquire)` ensures the reloaded `old` pointer can be safely dereferenced on the next iteration.
- **Bounded exponential backoff:** Under high contention, tight CAS loops thrash the shared cache line across cores. Pause (`__builtin_ia32_pause()` on x86, `yield` on ARM64) for `1, 2, 4, ...` spins up to a cap (e.g., `1024`), then call `std::this_thread::yield()` (cf. `xenium::exponential_backoff<Max>`).

---

## 3. The ABA Problem & Mitigation Matrix

**ABA Interleaving (IBM System/370, 1983; Pöter §2.1 fn. 2):** On a raw-pointer Treiber stack `[A -> B -> C]`:
1. `T1` reads `head = A` and `next = A->next` (`B`), then is preempted.
2. `T2` pops `A`, pops `B`, frees/reuses `B`, and pushes `A` back onto `[C]` → stack is `[A -> C]`.
3. `T1` resumes and runs `CAS(&head, A, B)` — **it succeeds** because `head == A`, corrupting `head` to point to the already-popped (or freed!) node `B`.

| Mitigation | How It Works | Portability & Hardware Hazards | Fixes UAF? |
| :--- | :--- | :--- | :--- |
| **Low-bit `MarkedPtr<T, Bits>`** | Borrows `Bits` zero low-order bits guaranteed by `alignof(T) >= (1 << Bits)` (Pöter §4.1.3). | **Portable** across 32/64-bit, Intel LA57 (57-bit VA), ARM64 TBI/MTE/PAC. Used for state flags (logical delete), *not* long-lived ABA counters (only 1–6 bits). | **No** |
| **High-bit pointer tagging** | Stuffs a 16-bit counter into bits `[63:48]` of a 64-bit pointer. | **FRAGILE — AVOID.** Breaks on Intel 5-level paging (`LA57`, 57-bit VA), ARM64 Top-Byte Ignore (`TBI`), Memory Tagging (`MTE`), and Pointer Authentication (`PAC`). | **No** |
| **16-byte Tagged DWCAS** | `struct alignas(16) { T* ptr; uint64_t tag; };` updated via `CASP` (ARM64 LSE) or `CMPXCHG16B` (x86-64 `-mcx16`). | Verify with `static_assert(std::atomic<TaggedPtr>::is_always_lock_free)`. Verified `always=1` on macOS arm64 (Apple Clang 21 & LLVM 23). | **No** (needs pool or SMR) |
| **Safe Memory Reclamation (SMR)** | Delays freeing/reusing any retired node while any thread holds a guard/epoch (HP, EBR, QSBR, RCU). | **Solves both UAF and node-reuse ABA** without wide CAS. See `cpp-safe-memory-reclamation-schemes` and `cpp-hazard-pointers-and-rcu`. | **Yes** |

---

## 4. Compile-Verified Low-Bit `MarkedPtr<T, Bits>` (Pöter §4.1.3)

**Incomplete-type trap:** Node structs embed `std::atomic<MarkedPtr<Node, 1>> next;` while `Node` is incomplete. Place `static_assert(alignof(T) >= (1 << Bits))` inside a member function body, **never** at class scope.

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan, sema
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <thread>

template <class T, unsigned Bits>
class MarkedPtr {
    static_assert(Bits >= 1 && Bits <= 6, "use 1..6 low bits");
    static constexpr std::uintptr_t kMask = (std::uintptr_t{1} << Bits) - 1;
    std::uintptr_t bits_ = 0;

public:
    constexpr MarkedPtr() noexcept = default;
    explicit MarkedPtr(T* p, std::uintptr_t mark = 0) noexcept
        : bits_(reinterpret_cast<std::uintptr_t>(p) | mark) {
        static_assert(alignof(T) >= (std::uintptr_t{1} << Bits),
                      "alignof(T) leaves too few zero low bits: add alignas(1 << Bits) to T");
        assert((reinterpret_cast<std::uintptr_t>(p) & kMask) == 0 && "pointer occupies mark bits");
        assert(mark <= kMask && "mark exceeds reserved bits");
    }
    [[nodiscard]] T* get() const noexcept { return reinterpret_cast<T*>(bits_ & ~kMask); }
    [[nodiscard]] std::uintptr_t mark() const noexcept { return bits_ & kMask; }
    T* operator->() const noexcept { return get(); }
    friend bool operator==(MarkedPtr, MarkedPtr) = default;  // compares pointer AND mark
};

struct Node {
    int key = 0;
    std::atomic<MarkedPtr<Node, 1>> next{};  // mark bit 1 == "this node is logically deleted"
};
using MP = MarkedPtr<Node, 1>;
static_assert(std::atomic<MP>::is_always_lock_free, "marked pointer must fit one CAS word");

bool insert_after(Node& pred, Node& n) noexcept {
    MP succ = pred.next.load(std::memory_order_acquire);
    for (;;) {
        if (succ.mark() != 0) return false;  // pred logically deleted: caller must re-find()
        n.next.store(MP{succ.get()}, std::memory_order_relaxed);
        if (pred.next.compare_exchange_weak(succ, MP{&n}, std::memory_order_release,
                                            std::memory_order_acquire))
            return true;
    }
}

void remove_after(Node& pred, Node& victim) noexcept {
    MP succ = victim.next.load(std::memory_order_acquire);
    while (!victim.next.compare_exchange_weak(succ, MP{succ.get(), 1}, std::memory_order_acq_rel,
                                              std::memory_order_acquire)) {
    }
    MP expected{&victim};
    // Unlinked node is NOT freed here: a concurrent reader may still hold it -> retire() via SMR.
    pred.next.compare_exchange_strong(expected, MP{succ.get()}, std::memory_order_release,
                                      std::memory_order_relaxed);
}

int main() {
    Node a{1};
    MP m{&a, 1};
    assert(m.get() == &a && m.mark() == 1 && m != MP{&a});

    int inserted_runs = 0;
    for (int round = 0; round < 300; ++round) {
        Node head{0}, b{2}, tail{3}, x{9};
        head.next.store(MP{&b});
        b.next.store(MP{&tail});
        bool inserted = false;
        {
            std::jthread t1([&] { inserted = insert_after(b, x); });
            std::jthread t2([&] { remove_after(head, b); });
        }
        bool saw_b = false, saw_x = false;
        for (Node* p = head.next.load().get(); p != nullptr; p = p->next.load().get()) {
            saw_b |= (p == &b);
            saw_x |= (p == &x);
        }
        assert(!saw_b && saw_x == inserted);
        inserted_runs += inserted ? 1 : 0;
    }
    std::printf("marked_ptr OK: %d/300 inserts won the race, none lost\n", inserted_runs);
}
```

---

## 5. Compile-Verified 16-Byte Tagged Treiber Stack & ABA Replay

> **Reclamation Note:** The 64-bit `tag` prevents ABA on recycled addresses, **not** Use-After-Free. In `pop()`, `old.ptr->next.load(relaxed)` executes *before* the CAS; if `old.ptr` were `delete`d by another thread, that load would be UAF. This program is memory-safe because all nodes live in a fixed `pool` that outlives all worker threads. For unbounded dynamic allocation, replace the pool with Hazard Pointers or EBR (`cpp-safe-memory-reclamation-schemes`).

```cpp
// Verified: Apple Clang 21 & LLVM 23 (-std=c++23 -Wall -Wextra -Wpedantic -Werror), ASan+UBSan, TSan, sema
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <thread>
#include <vector>

inline void cpu_relax() noexcept {
#if defined(__x86_64__) || defined(__i386__)
    __builtin_ia32_pause();          // MSVC: _mm_pause() from <intrin.h>
#elif defined(__aarch64__) || defined(__arm__)
    __asm__ __volatile__("yield");   // MSVC ARM64: __yield()
#endif
}

struct Backoff {
    unsigned spins = 1;
    void operator()() noexcept {
        for (unsigned i = 0; i < spins; ++i) cpu_relax();
        if (spins < 1024) spins <<= 1; else std::this_thread::yield();
    }
};

struct Node {
    std::atomic<Node*> next{nullptr};  // atomic: a stale popper may read it while the node is reused
    std::uint64_t value = 0;           // non-atomic: only the current exclusive owner touches it
};

struct alignas(16) TaggedPtr {
    Node* ptr;
    std::uint64_t tag;
};
static_assert(std::atomic<TaggedPtr>::is_always_lock_free,
              "no lock-free DWCAS: on x86-64 Linux build with -mcx16 (or -march=x86-64-v2)");

class TaggedStack {
    alignas(64) std::atomic<TaggedPtr> head_{TaggedPtr{nullptr, 0}};

public:
    void push(Node* n) noexcept {
        TaggedPtr old = head_.load(std::memory_order_relaxed);
        for (Backoff backoff;; backoff()) {
            n->next.store(old.ptr, std::memory_order_relaxed);
            if (head_.compare_exchange_weak(old, TaggedPtr{n, old.tag + 1},
                                            std::memory_order_release, std::memory_order_relaxed))
                return;
        }
    }
    Node* pop() noexcept {
        TaggedPtr old = head_.load(std::memory_order_acquire);
        for (Backoff backoff;; backoff()) {
            if (old.ptr == nullptr) return nullptr;
            Node* next = old.ptr->next.load(std::memory_order_relaxed);
            if (head_.compare_exchange_weak(old, TaggedPtr{next, old.tag + 1},
                                            std::memory_order_acquire, std::memory_order_acquire))
                return old.ptr;
        }
    }
};

void demonstrate_aba() {
    Node a, b, c;
    std::atomic<Node*> raw{&a};
    a.next = &b; b.next = &c;
    Node* t1_old = raw.load();
    Node* t1_next = t1_old->next.load();
    raw.store(&c);
    a.next = &c; raw.store(&a);
    bool raw_cas = raw.compare_exchange_strong(t1_old, t1_next);
    assert(raw_cas && raw.load() == &b);            // BUG: head == B, already popped!

    std::atomic<TaggedPtr> tagged{TaggedPtr{&a, 7}};
    TaggedPtr t1 = tagged.load();
    tagged.store(TaggedPtr{&c, 8});
    tagged.store(TaggedPtr{&a, 9});
    bool tagged_cas = tagged.compare_exchange_strong(t1, TaggedPtr{&b, t1.tag + 1});
    assert(!tagged_cas && t1.tag == 9);             // version mismatch: ABA detected
    std::printf("ABA replay: raw CAS wrongly succeeded=%d, tagged CAS succeeded=%d\n", raw_cas,
                tagged_cas);
}

int main() {
    demonstrate_aba();

    constexpr std::size_t kThreads = 4, kIters = 20000, kPool = 64;
    auto pool = std::make_unique<Node[]>(kPool);    // never freed until all threads joined
    TaggedStack free_list, items;
    for (std::size_t i = 0; i < kPool; ++i) free_list.push(&pool[i]);

    std::atomic<std::uint64_t> produced{0}, consumed{0};
    {
        std::vector<std::jthread> workers;
        for (std::size_t t = 0; t < kThreads; ++t)
            workers.emplace_back([&, t] {
                for (std::size_t i = 0; i < kIters; ++i) {
                    if (Node* n = free_list.pop()) {
                        n->value = static_cast<std::uint64_t>(t * kIters + i + 1);
                        produced.fetch_add(n->value, std::memory_order_relaxed);
                        items.push(n);
                    }
                    if (Node* n = items.pop()) {
                        consumed.fetch_add(n->value, std::memory_order_relaxed);
                        free_list.push(n);  // recycle: same address re-enters circulation
                    }
                }
            });
    }
    std::size_t nodes = 0;
    while (Node* n = items.pop()) { consumed += n->value; free_list.push(n); }
    while (free_list.pop()) ++nodes;
    assert(produced == consumed && nodes == kPool);
    std::printf("tagged Treiber OK: checksum %llu conserved, %zu/%zu nodes accounted\n",
                static_cast<unsigned long long>(consumed.load()), nodes, kPool);
}
```
