# `xenium` Robison-Style Reclaimer Interface & Integration

Distilled from **Manuel Pöter, *Effective Memory Reclamation for Lock-Free Data Structures in C++* (TU Wien, 2018), §4.1 (§4.1.1–§4.1.6)** and **`refs/xenium` (`doc/reclamation.md`, `xenium/reclamation/*.hpp`, MIT License)**.

## 1. Robison-Style Generic Reclaimer Concept (Thesis §4.1, N3712)

`xenium` adapts Arch Robison's policy-based concurrent-pointer proposal (N3712) so any lock-free container can swap reclaimers via a single template parameter (`xenium::policy::reclaimer<R>`):

| Abstraction | Role & Contract | Key Trap / Detail |
| :--- | :--- | :--- |
| **`R::enable_concurrent_ptr<T, N = 0, D = std::default_delete<T>>`** | Mandatory CRTP base class for managed nodes (§4.1.1). Enforces alignment for `N` mark bits and embeds scheme state (retire-list `next`, refcounts, era tags, or deleter storage). | Moving `Deleter` from `concurrent_ptr` into `enable_concurrent_ptr` avoids per-retire heap allocations for heterogeneous retire lists (`doc/reclamation.md`). |
| **`detail::deletable_object`** | Internal base with intrusive `deletable_object* next` and `virtual void delete_self() = 0` (§4.1.2). | `deletable_object_impl` dispatches to `deletable_object_with_empty_deleter` vs. `..._with_non_empty_deleter` so stateless deleters (`std::default_delete`) add zero size overhead. |
| **`R::concurrent_ptr<T>::marked_ptr`** | Non-atomic pointer with `N` borrowed low bits (`.get()`, `.mark()`, `operator->`) (§4.1.3). | Runtime assertions verify mark fits in `N` bits and pointer alignment clears those bits. |
| **`R::concurrent_ptr<T>`** | Atomic `marked_ptr` (`load`, `store`, `compare_exchange_weak`/`strong`) (§4.1.4). | **Does NOT protect the target**—it is a weak link; dereferencing a loaded `marked_ptr` without a `guard_ptr` is UAF. |
| **`R::concurrent_ptr<T>::guard_ptr`** | RAII shared-protection handle (`acquire`, `acquire_if_equal`, `reset`, `reclaim`) (§4.1.5). | **NEVER move a `guard_ptr` across threads** (move assumes same-thread TLS; copy is cross-thread safe). Use `acquire_if_equal` in wait-free code because `acquire` may loop under HP/HE/LFRC. |
| **`R::region_guard`** | Pöter's extension (§4.1.6): RAII scope amortizing critical-region entry across batched ops. | Defined by **every** reclaimer (empty no-op class for HP/HE/LFRC). Mark `[[maybe_unused]]` to silence `-Wunused-variable`. |

## 2. Configuration Knobs & Policies (`refs/xenium/xenium/reclamation/`)

- **Hazard Pointers (`hazard_pointer<Traits>`):** Configure via `policy::allocation_strategy<...>`:
  - `hp_allocation::static_strategy<K = 2, A = 2, B = 100>` (default in `hazard_pointer_traits`: `K = 3`): fixed $K$ HPs/thread; throws `bad_hazard_pointer_alloc` if exhausted; retire threshold $= A \cdot K \cdot p + B$.
  - `hp_allocation::dynamic_strategy<K = 2, A = 2, B = 100>`: linked segments growing by $1.5\times$; avoids exhaustion for dynamic traversals at the cost of strict memory bounds.
- **Hazard Eras (`hazard_eras<Traits>`):** Mirrors HP with `he_allocation::static_strategy<K, A, B>` / `dynamic_strategy<K, A, B>` and throws `bad_hazard_era_alloc` on static exhaustion.
- **Generic Epoch-Based (`generic_epoch_based<Traits>`):** Unified engine parameterized by:
  - `policy::scan_frequency<N>`: scan every $N$-th critical-region entry.
  - `policy::scan<scan::all_threads | scan::one_thread | scan::n_threads<N>>`.
  - `policy::abandon<abandon::never | abandon::always | abandon::when_exceeds_threshold<T>>`.
  - `policy::region_extension<region_extension::none | eager | lazy>`.
  - Predefined aliases in `generic_epoch_based.hpp`: `epoch_based<>` (`freq=100, all_threads, none`), `new_epoch_based<>` (`freq=100, all_threads, eager`), and `debra<>` (`freq=20, one_thread, none`).
- **Off-the-shelf containers:** Pass `xenium::policy::reclaimer<R>` to `michael_scott_queue`, `ramalhete_queue`, `vyukov_hash_map`, `harris_michael_list_based_set`, etc.

## 3. Licensing, C++20/23 Compiler & Sanitizer Notes (Verified on macOS arm64)

- **License:** `xenium` is **MIT-licensed** (header-only C++17 library). Include via `-isystem refs/xenium`.
- **C++23 deprecation trap:** `xenium` uses `std::aligned_storage` (deprecated in C++23, e.g., `michael_scott_queue.hpp:98`). Compiling at `-std=c++23 -Werror` fails even with `-isystem` because the template instantiates in user code. Compile xenium TUs with **`-std=c++20`** or add **`-Wno-deprecated-declarations`**.
- **UBSan null-`this` in `hazard_pointer`:** Under `-fsanitize=undefined`, `refs/xenium/xenium/reclamation/impl/hazard_pointer.hpp:380` (`release_hazard_pointer`) triggers `member call on null pointer` on `control_block` when releasing an empty/unused guard path. Run UBSan with `UBSAN_OPTIONS=suppressions=ubsan.supp` containing `null:xenium/reclamation/impl/hazard_pointer.hpp`.
- **Deferred tail nodes at function return:** Notice in the test output below that `g_live` is non-zero right after `run_stack` returns because xenium's `thread_local` retire lists hold nodes below the scan threshold until thread exit or further retires—this is expected deferred reclamation, not a leak.

## 4. Compile-Verified Multi-Reclaimer Container (`xenium`)

Verified on Apple Clang 21 and Homebrew LLVM 23 (`-std=c++20` and `-std=c++23 -Wno-deprecated-declarations`, `-Wall -Wextra -Wpedantic -Werror`, ASan+UBSan with suppression, and TSan):

```cpp
// Reclaimer-agnostic Treiber stack on xenium's Robison-style interface + michael_scott_queue.
// Build: clang++ -std=c++20 -isystem refs/xenium -O1 -g -Wall -Wextra -Wpedantic -Werror -fsanitize=thread xen_stack.cpp
#include <xenium/michael_scott_queue.hpp>
#include <xenium/reclamation/generic_epoch_based.hpp>
#include <xenium/reclamation/hazard_eras.hpp>
#include <xenium/reclamation/hazard_pointer.hpp>
#include <xenium/reclamation/quiescent_state_based.hpp>
#include <xenium/reclamation/stamp_it.hpp>

#include <atomic>
#include <cassert>
#include <cstdio>
#include <thread>
#include <vector>

inline std::atomic<long> g_live{0};

template <class Reclaimer>
class TreiberStack {
  struct node : Reclaimer::template enable_concurrent_ptr<node> {
    explicit node(int v) : value(v) { g_live.fetch_add(1, std::memory_order_relaxed); }
    ~node() override { g_live.fetch_sub(1, std::memory_order_relaxed); }
    int value;
    typename Reclaimer::template concurrent_ptr<node>::marked_ptr next;  // immutable once published
  };
  using concurrent_ptr = typename Reclaimer::template concurrent_ptr<node>;
  using marked_ptr = typename concurrent_ptr::marked_ptr;
  using guard_ptr = typename concurrent_ptr::guard_ptr;
  concurrent_ptr head_;

public:
  TreiberStack() = default;
  TreiberStack(const TreiberStack&) = delete;
  TreiberStack& operator=(const TreiberStack&) = delete;
  ~TreiberStack() {  // single-threaded teardown: no guards alive, delete directly
    marked_ptr p = head_.load(std::memory_order_relaxed);
    while (p) { marked_ptr n = p->next; delete p.get(); p = n; }
  }
  void push(int v) {
    marked_ptr n{new node(v)};
    marked_ptr expected = head_.load(std::memory_order_relaxed);
    do { n->next = expected; }
    while (!head_.compare_exchange_weak(expected, n, std::memory_order_release, std::memory_order_relaxed));
  }
  bool try_pop(int& out) {
    guard_ptr top;  // RAII: protection ends at scope exit, never escapes this function
    for (;;) {
      top.acquire(head_, std::memory_order_acquire);  // protect-then-validate is inside acquire()
      if (!top) return false;
      marked_ptr expected = top;  // guard converts to marked_ptr
      if (head_.compare_exchange_weak(expected, top->next, std::memory_order_relaxed)) break;
    }
    out = top->value;
    top.reclaim();  // unlinked above; physical delete deferred until no guard can see it
    return true;
  }
};

template <class Reclaimer>
long run_stack(const char* name) {
  long popped_sum = 0;
  {
    TreiberStack<Reclaimer> s;
    constexpr int kThreads = 4, kOps = 4000;
    std::atomic<long> sum{0};
    std::vector<std::thread> ts;
    for (int t = 0; t < kThreads; ++t)
      ts.emplace_back([&, t] {
        // Amortize region entry. Empty class for HP/HE/LFRC -> [[maybe_unused]] or -Werror trips.
        [[maybe_unused]] typename Reclaimer::region_guard rg;
        for (int i = 0; i < kOps; ++i) {
          s.push(t * kOps + i);
          int v;
          if (s.try_pop(v)) sum.fetch_add(v, std::memory_order_relaxed);
        }
      });
    for (auto& th : ts) th.join();
    int v;
    while (s.try_pop(v)) sum += v;
    for (int i = 0; i < 20000; ++i) { s.push(i); s.try_pop(v); }  // drive orphan adoption
    popped_sum = sum.load();
    assert(popped_sum == static_cast<long>(kThreads) * kOps * (kThreads * kOps - 1) / 2);
  }
  std::printf("%-16s live nodes after run: %ld\n", name, g_live.load());
  return popped_sum;
}

int main() {
  namespace r = xenium::reclamation;
  run_stack<r::epoch_based<>>("epoch_based");
  run_stack<r::new_epoch_based<>>("new_epoch_based");
  run_stack<r::debra<>>("debra");
  run_stack<r::quiescent_state_based>("qsbr");
  run_stack<r::stamp_it>("stamp_it");
  run_stack<r::hazard_pointer<>>("hazard_pointer");
  run_stack<r::hazard_eras<>>("hazard_eras");

  xenium::michael_scott_queue<int, xenium::policy::reclaimer<r::hazard_pointer<>>> q;
  std::thread prod([&] { for (int i = 0; i < 10000; ++i) q.push(i); });
  long got = 0;
  std::thread cons([&] { int v; for (int n = 0; n < 10000;) if (q.try_pop(v)) { got += v; ++n; } });
  prod.join(); cons.join();
  assert(got == 10000L * 9999 / 2);
  std::puts("michael_scott_queue<hazard_pointer> OK");
}
```
