# TSan, ASan & Stress Harnesses for Lock-Free Code

Synthesized from **Clang ThreadSanitizer & AddressSanitizer docs**, **IREE Sanitizer Guide**, **Pöter's *Effective Memory Reclamation for Lock-Free Data Structures in C++* (§4.2)**, and **ISO C++ Core Guidelines (`CP.9`)**, empirically verified on **Apple Clang 21.0.0** and **Homebrew LLVM 23.1.6**.

## 1. TSan Capabilities, Options & Blind Spots

ThreadSanitizer (`-fsanitize=thread`) instruments memory accesses, atomics, and mutexes using vector clocks (~5–15x CPU, ~5–10x memory overhead). It detects data races, lock-order inversions (`detect_deadlocks=1`), thread leaks, and mutex misuse.

| `TSAN_OPTIONS` Flag | Default | Why Set It in Concurrency Tests |
|---|---|---|
| `halt_on_error=1` | `false` | Fail fast on the first race instead of flooding stderr. |
| `history_size=7` | `0` | Expand per-thread access history (0–7) to eliminate *"failed to restore the stack"* reports. |
| `exitcode=66` | `66` | Remember TSan exits with `66` (not `1`) on error; check `!= 0` in CI scripts. |
| `force_seq_cst_atomics=1` | `false` | Debugging aid: if a race disappears under `force_seq_cst_atomics=1`, you have a weak-ordering bug. |
| `enable_adaptive_delay=1` | `false` | Injects jitter (`adaptive_delay_aggressiveness=50..200`) at sync points to widen race windows. |
| `ignore_noninstrumented_modules=1` | `true` (Apple) / `false` (Linux) | Avoids false positives from uninstrumented system/3rd-party dylibs (on Linux, consider a TSan-built `libc++`/`libstdc++` per IREE guide). |

### Critical TSan Blind Spots
1. **Mutually exclusive with ASan:** Clang rejects `-fsanitize=address,thread` in one binary. **You MUST build and run two separate binaries** (one ASan+UBSan, one TSan).
2. **TSan misses happens-before-ordered UAF:** If Thread A unlinks and `delete`s a node, and a synchronization edge orders that `delete` *before* Thread B dereferences its stale pointer, **TSan reports zero errors** because there is no concurrent data race—only **ASan** catches the `heap-use-after-free` (verified below).
3. **Standalone `std::atomic_thread_fence` false positives:** TSan does **not** track synchronization through standalone `std::atomic_thread_fence(release/acquire)` paired with `relaxed` atomics—both Apple Clang 21 and Homebrew LLVM 23 emit a false-positive `WARNING: ThreadSanitizer: data race` on valid ISO C++ fence-synchronized code. Prefer `release`/`acquire` on the atomic variable itself, or annotate the fence for TSan:

```cpp
#if defined(__has_feature)
#  if __has_feature(thread_sanitizer)
#    include <sanitizer/tsan_interface.h>
#    define TSAN_RELEASE(addr) __tsan_release(addr)
#    define TSAN_ACQUIRE(addr) __tsan_acquire(addr)
#  endif
#endif
#ifndef TSAN_RELEASE
#  define TSAN_RELEASE(addr) ((void)0)
#  define TSAN_ACQUIRE(addr) ((void)0)
#endif
// Producer: payload = 42; TSAN_RELEASE(&ready); atomic_thread_fence(release); ready.store(1, relaxed);
// Consumer: while (!ready.load(relaxed)) {} atomic_thread_fence(acquire); TSAN_ACQUIRE(&ready); use(payload);
```

## 2. ASan for Reclamation UAF & Leak Verification

AddressSanitizer (`-fsanitize=address,undefined`) replaces `malloc`/`free` with quarantined red-zoned allocations (~2x CPU, ~3x memory). For lock-free reclamation tests:
- **Keep freed nodes poisoned longer:** `ASAN_OPTIONS=quarantine_size_mb=64:detect_stack_use_after_return=1:strict_string_checks=1`.
- **macOS leak verification:** Apple Clang's ASan runtime omits LeakSanitizer (`detect_leaks=1` unsupported on Apple Clang); run a non-sanitized build under `MallocStackLogging=1 /usr/bin/leaks --atExit -- ./bin` and verify `0 leaks for 0 total leaked bytes`.

### Deterministic "Delete After Unlink" Negative Demo
Empirically verified on both Apple Clang 21 and Homebrew LLVM 23: **ASan deterministically aborts with `ERROR: AddressSanitizer: heap-use-after-free`**, while **TSan exits `0` silently** because `writer_deleted` creates a happens-before edge:

```cpp
#include <atomic>
#include <cstdio>
#include <latch>
#include <thread>

struct Node { int value = 42; };

int main() {
    std::atomic<Node*> shared{new Node{42}};
    std::latch reader_loaded{1}, writer_deleted{1};
    std::jthread reader([&] {
        Node* p = shared.load(std::memory_order_acquire);
        reader_loaded.count_down();   // force reader to hold raw pointer across unlink
        writer_deleted.wait();        // happens-before hides this from TSan, NOT from ASan!
        std::printf("stale=%d\n", p->value); // ASan: heap-use-after-free
    });
    std::jthread writer([&] {
        reader_loaded.wait();
        delete shared.exchange(nullptr, std::memory_order_acq_rel); // BUG: immediate delete
        writer_deleted.count_down();
    });
    return 0;
}
```

## 3. Stress-Harness Design & Compile-Verified Fixed Reclamation

A credible lock-free reclamation harness must include **five elements**:
1. **`std::latch` simultaneous start** so readers and writers collide immediately rather than finishing sequentially.
2. **Deliberate perturbation** (`std::this_thread::yield()`) between pointer load/protect and dereference to widen reclamation races.
3. **A stalled reader** pinning one node for the entire writer burst—proving bounded retire-list growth (for Hazard Pointers) or exposing unbounded memory growth (for naive EBR).
4. **Thread churn** (short-lived threads retiring nodes and exiting mid-run) to test orphan adoption and slot reuse.
5. **Exact shutdown invariants:** `live_nodes == 0` (every `new` matched by `delete`) and `peak_retired <= bound`.

Verified clean on **Apple Clang 21** and **Homebrew LLVM 23** under ASan+UBSan, TSan (`halt_on_error=1 history_size=7`), and macOS `leaks --atExit`:

```cpp
#include <algorithm>
#include <array>
#include <atomic>
#include <cassert>
#include <cstddef>
#include <cstdio>
#include <latch>
#include <mutex>
#include <thread>
#include <vector>

struct Node {
    static inline std::atomic<long> live_nodes{0};
    int value;
    explicit Node(int v) : value(v) { live_nodes.fetch_add(1, std::memory_order_relaxed); }
    ~Node() { live_nodes.fetch_sub(1, std::memory_order_relaxed); }
};

class HpDomain {
public:
    static constexpr std::size_t kMaxSlots = 64, kScanThreshold = 8;
    struct Slot { std::atomic<bool> in_use{false}; alignas(64) std::atomic<Node*> hazard{nullptr}; };

    Slot* acquire_slot() {
        for (auto& s : slots_) {
            bool f = false;
            if (s.in_use.compare_exchange_strong(f, true, std::memory_order_acq_rel)) return &s;
        }
        assert(false && "exceeded kMaxSlots"); return nullptr;
    }
    void release_slot(Slot* s) { s->hazard.store(nullptr, std::memory_order_release); s->in_use.store(false, std::memory_order_release); }
    Node* protect(Slot* s, const std::atomic<Node*>& src) {
        Node* p = src.load(std::memory_order_relaxed);
        for (;;) {
            s->hazard.store(p, std::memory_order_seq_cst);
            Node* v = src.load(std::memory_order_seq_cst);
            if (v == p) return p;
            p = v;
        }
    }
    void retire(std::vector<Node*>& r, Node* p, std::size_t& peak) {
        if (!p) return;
        r.push_back(p);
        if (r.size() >= kScanThreshold) scan(r);
        peak = std::max(peak, r.size());
    }
    void scan(std::vector<Node*>& list) {
        std::vector<Node*> haz; haz.reserve(kMaxSlots);
        std::atomic_thread_fence(std::memory_order_seq_cst);
        for (auto& s : slots_) if (Node* h = s.hazard.load(std::memory_order_seq_cst)) haz.push_back(h);
        std::erase_if(list, [&](Node* n) {
            if (std::ranges::find(haz, n) != haz.end()) return false;
            delete n; return true;
        });
    }
    void adopt_orphans(std::vector<Node*>& r) {
        scan(r); if (r.empty()) return;
        std::scoped_lock lk{orphan_mu_};
        orphans_.insert(orphans_.end(), r.begin(), r.end()); r.clear(); scan(orphans_);
    }
    void drain_all() { std::scoped_lock lk{orphan_mu_}; scan(orphans_); assert(orphans_.empty()); }
private:
    std::array<Slot, kMaxSlots> slots_{};
    std::mutex orphan_mu_;
    std::vector<Node*> orphans_;
};

int main() {
    HpDomain hp;
    std::atomic<Node*> current{new Node{0}};
    constexpr int kReaders = 3, kWriters = 2, kChurners = 6;
    std::latch start_gate{kReaders + kWriters + 1}, stalled_pinned{1};
    std::atomic<bool> writers_done{false};
    std::atomic<std::size_t> peak_retired{0};
    std::atomic<long> reads_ok{0};

    std::jthread stalled([&] {
        auto* slot = hp.acquire_slot();
        start_gate.arrive_and_wait();
        Node* p = hp.protect(slot, current);
        stalled_pinned.count_down();
        int init = p->value;
        while (!writers_done.load(std::memory_order_acquire)) std::this_thread::yield();
        assert(p->value == init);
        hp.release_slot(slot);
    });
    std::vector<std::jthread> readers;
    for (int r = 0; r < kReaders; ++r) {
        readers.emplace_back([&] {
            auto* slot = hp.acquire_slot();
            start_gate.arrive_and_wait();
            while (!writers_done.load(std::memory_order_acquire)) {
                Node* p = hp.protect(slot, current);
                if ((reads_ok.load(std::memory_order_relaxed) & 7) == 0) std::this_thread::yield();
                if (p && p->value >= 0) reads_ok.fetch_add(1, std::memory_order_relaxed);
                slot->hazard.store(nullptr, std::memory_order_release);
            }
            hp.release_slot(slot);
        });
    }
    {
        std::vector<std::jthread> writers;
        for (int w = 0; w < kWriters; ++w) {
            writers.emplace_back([&, w] {
                std::vector<Node*> retired; std::size_t local_max = 0;
                start_gate.arrive_and_wait(); stalled_pinned.wait();
                for (int i = 1; i <= 300; ++i) {
                    hp.retire(retired, current.exchange(new Node{w * 1000 + i}, std::memory_order_acq_rel), local_max);
                    if ((i & 15) == 0) std::this_thread::yield();
                }
                hp.adopt_orphans(retired);
                std::size_t prev = peak_retired.load(std::memory_order_relaxed);
                while (local_max > prev && !peak_retired.compare_exchange_weak(prev, local_max, std::memory_order_relaxed)) {}
            });
        }
        for (int c = 0; c < kChurners; ++c) {
            std::jthread([&, c] {
                std::vector<Node*> retired; std::size_t local_max = 0;
                for (int i = 0; i < 25; ++i)
                    hp.retire(retired, current.exchange(new Node{10000 + c * 100 + i}, std::memory_order_acq_rel), local_max);
                hp.adopt_orphans(retired);
            }).join();
        }
    }
    writers_done.store(true, std::memory_order_release);
    stalled.join();
    readers.clear();
    delete current.exchange(nullptr, std::memory_order_acq_rel);
    hp.drain_all();
    long rem = Node::live_nodes.load(std::memory_order_seq_cst);
    std::size_t peak = peak_retired.load(std::memory_order_relaxed);
    std::printf("reads=%ld peak_retired=%zu live_nodes=%ld\n", reads_ok.load(), peak, rem);
    assert(peak <= HpDomain::kScanThreshold + kReaders + 2 && rem == 0);
    return 0;
}
```

## 4. Documenting Weak-Memory Proofs, Model Checkers & End-of-Slice Gate

- **Happens-before annotations (Pöter §4.2):** Number each non-`seq_cst` atomic operation in source comments and state its `sb` (sequenced-before), `sw` (synchronizes-with), `hb` (happens-before), and `mo` (modification-order) chain—specifically proving that every reader access to a node happens-before `guard_ptr` reset, which happens-before `delete`.
- **Stateless model checkers (external; not verified in this workspace):** When testing relaxed memory orderings beyond what TSan's observed schedules cover, evaluate **Relacy Race Detector** (C++ simulation library), **CDSChecker**, or **GenMC** (LLVM-based C11/C++11 stateless model checker).
- **Mandatory workspace handoff:** After running `scripts/run_concurrency_sanitizers.sh` on your concurrency harness, run `./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed` before declaring any slice complete.
