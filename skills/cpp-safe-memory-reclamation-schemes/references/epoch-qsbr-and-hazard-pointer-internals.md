# Epoch, QSBR, Hazard Pointer & Stamp-it Internals

Distilled from **Manuel Pöter, *Effective Memory Reclamation for Lock-Free Data Structures in C++* (TU Wien, 2018), Ch. 2 (§2.1, §2.4, §2.7–§2.9, §2.15, §2.17) and Ch. 4 (§4.2–§4.4)**, plus **`refs/xenium/xenium/reclamation/detail/orphan.hpp`** and **`impl/hazard_pointer.hpp`**.

## 1. Epoch-Based, NEBR & QSBR Internals (Thesis §2.7–§2.9, §4.4.3–§4.4.5)

- **Global epoch & 3 limbo lists (Fraser EBR, §2.8, §4.4.3):** A monotonic `global_epoch` advances only when every active thread in a critical region has announced `local_epoch == global_epoch`. Because an active thread can lag by at most one epoch, nodes retired in epoch $g-2$ are guaranteed unreachable once `global_epoch` reaches $g$. Hence **3 limbo lists** (`limbo[g % 3]`) suffice: when `g` advances, `limbo[(g + 1) % 3]` is drained and recycled.
- **Why `seq_cst` (or full fence) is mandatory on region entry (§2.9, §4.4.3):** Entering a critical region stores the thread's active flag/epoch and then reads shared container pointers. Without a store-load barrier (`memory_order_seq_cst`), the epoch-advancer can miss the thread's active announcement while the reader loads a pointer that is simultaneously retired and freed two epochs later.
- **NEBR (`region_guard`, §2.9, §4.4.4):** Extends one critical region across a batch of operations using a nesting counter, amortizing the entry `seq_cst` fence. **Trap:** Overly long regions delay epoch advancement and increase failed advance scans at high core counts (§5.6).
- **QSBR (§2.7, §4.4.5):** Omits explicit enter/exit guards on every operation; instead, threads periodically report a **quiescent state** (holding zero shared references) via a fuzzy barrier. Once all registered threads pass a quiescent state, a grace period completes and prior retire lists drain.
- **DEBRA (§2.15):** Replaces EBR's $O(p)$ scan-all-threads check with an incremental $O(1)$ scan of one peer per region entry.

## 2. Hazard Pointers, Hazard Eras, Stamp-it & LFRC Internals (Thesis §4.4)

- **Hazard Pointers (`load -> publish -> revalidate`, §2.4, §4.4.2):**
  1. Load candidate pointer `p = src.load()`.
  2. Publish `hp[slot].store(p, seq_cst)` (or `release` + `atomic_thread_fence(seq_cst)`).
  3. Re-read `q = src.load(seq_cst)`: if `q == p`, `p` was still reachable *after* publication, so any later `scan()` (which also executes a `seq_cst` fence before reading `hp[]`) MUST observe `p`. Otherwise loop with `p = q`.
  - **Scan amortization:** Scan only when `retired.size() >= R` where $R = H + \Omega(H)$ ($H = pK$), sorting active hazards in $O(H \log H)$ and binary-searching retired nodes for $O(1)$ amortized cost per node.
- **Hazard Eras (`hazard_eras.hpp`):** Combines HP and EBR: every node stores `(birth_era, retire_era)`. Threads announce a single current era instead of a pointer address; a retired node is safe to free if no thread announces an era in `[birth_era, retire_era]`. Reuses the same announced era across multiple hops when the global era has not changed.
- **Stamp-it (§2.17, §4.4.6):** Avoids scanning all threads by maintaining active threads in a lock-free Sundell-Tsigas doubly-linked list ordered by strictly increasing entry stamps (`fetch_add`). Nodes are stamped on `retire()` and appended in sorted order to a local retire list. On region exit, if the thread was NOT the tail (lowest stamp) and its list exceeds a threshold, it pushes the sorted chunk to a global retire list; the **lagging tail thread** drains both its local list and the global list upon exit in $O(n + m)$ time.
- **LFRC (§2.1, §4.4.1):** Embeds a reference count + LSB claim bit inside each node. Because a thread may increment the refcount of a concurrently unlinked node before re-reading the link, memory must stay type-stable in an internal free-list (never `delete`d to the OS).

## 3. `thread_block_list`, Orphan Adoption & Static-Destruction Traps (§4.3.1)

- **Why `thread_block_list` nodes are NEVER freed (§4.3.1):** The list of per-thread control blocks is *part of* the reclaimer and cannot use the reclaimer to free itself. Terminating threads set `in_use = false` so future threads reuse the slot; total control blocks are bounded by peak concurrent threads.
- **Orphan handoff on thread exit (`detail/orphan.hpp`):** A thread exiting with non-empty retire lists wraps them in an `orphan<Epochs>` (`deletable_object_impl`) tagged with its target epoch (or pushes retired nodes to the global abandoned list). Active threads **adopt orphans BEFORE gathering hazards/epochs** (`impl/hazard_pointer.hpp:395`) so a node adopted mid-scan cannot slip past a hazard check.
- **Static-destruction order trap:** Never let a global/static lock-free container or detached thread outlive `thread_local` reclaimer control blocks or domain singletons. Join all worker threads (`std::jthread`) and drain/destroy containers *before* the reclamation domain tears down.

## 4. Compile-Verified Minimal EBR Implementation

Verified on Apple Clang 21 and Homebrew LLVM 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror`, ASan+UBSan, TSan, and `verify_cpp.sh --mode sema`):

```cpp
// Minimal teaching EBR (Fraser 2004, thesis §2.8 & §4.4.3): 3 limbo lists, seq_cst announcements,
// orphan adoption on thread exit, and stalled-reader backlog proof. Use xenium/liburcu in production.
#include <array>
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

class EpochDomain {
public:
  static constexpr unsigned kMaxT = 16;
  static constexpr std::uint64_t kIdle = ~std::uint64_t{0};
  struct Retired { void* p; void (*del)(void*) noexcept; };

  class Participant;
  struct Guard {
    explicit Guard(Participant& t) noexcept : t_(t) { t_.enter(); }
    ~Guard() { t_.exit(); }
    Guard(const Guard&) = delete;
    Guard& operator=(const Guard&) = delete;
  private: Participant& t_;
  };

  class Participant {
  public:
    explicit Participant(EpochDomain& d) : d_(d) {
      for (unsigned i = 0;; i = (i + 1) % kMaxT) {
        bool f = false;
        if (d_.slots_[i].in_use.compare_exchange_strong(f, true)) { slot_ = i; break; }
      }
    }
    ~Participant() {
      assert(nest_ == 0);
      std::vector<Retired> rest;
      for (auto& l : limbo_) { rest.insert(rest.end(), l.begin(), l.end()); l.clear(); }
      if (!rest.empty()) { std::scoped_lock lk(d_.mu_); d_.orphans_.push_back({d_.global_.load(), std::move(rest)}); }
      d_.slots_[slot_].in_use.store(false);
    }
    Participant(const Participant&) = delete;
    Participant& operator=(const Participant&) = delete;

    template <class T> void retire(T* p) {
      const auto g = d_.global_.load();
      if (g != seen_) {
        seen_ = g;
        auto& l = limbo_[(g + 1) % 3];  // retired in <= g-2: safe to reclaim
        for (auto& r : l) r.del(r.p);
        d_.backlog_.fetch_sub(static_cast<long>(l.size()));
        l.clear();
      }
      limbo_[g % 3].push_back({p, [](void* q) noexcept { delete static_cast<T*>(q); }});
      d_.backlog_.fetch_add(1);
      if (++ops_ >= 64) { ops_ = 0; d_.try_advance(); }
    }
  private:
    friend struct Guard;
    void enter() noexcept { if (nest_++ == 0) d_.slots_[slot_].epoch.store(d_.global_.load()); }
    void exit() noexcept { if (--nest_ == 0) d_.slots_[slot_].epoch.store(kIdle); }
    EpochDomain& d_; unsigned slot_ = 0, nest_ = 0, ops_ = 0; std::uint64_t seen_ = 0;
    std::array<std::vector<Retired>, 3> limbo_;
  };

  ~EpochDomain() { for (auto& o : orphans_) for (auto& r : o.nodes) { r.del(r.p); backlog_.fetch_sub(1); } }
  long backlog() const noexcept { return backlog_.load(); }
private:
  struct alignas(64) Slot { std::atomic<bool> in_use{false}; std::atomic<std::uint64_t> epoch{kIdle}; };
  struct Orphan { std::uint64_t tag; std::vector<Retired> nodes; };
  void try_advance() {
    auto g = global_.load();
    for (auto& s : slots_) if (s.in_use.load()) { auto a = s.epoch.load(); if (a != kIdle && a != g) return; }
    global_.compare_exchange_strong(g, g + 1);
    if (std::unique_lock lk(mu_, std::try_to_lock); lk) {
      auto safe = [ng = global_.load()](const Orphan& o) { return o.tag + 2 <= ng; };
      for (auto& o : orphans_) if (safe(o)) for (auto& r : o.nodes) { r.del(r.p); backlog_.fetch_sub(1); }
      std::erase_if(orphans_, safe);
    }
  }
  alignas(64) std::atomic<std::uint64_t> global_{0};
  alignas(64) std::atomic<long> backlog_{0};
  std::array<Slot, kMaxT> slots_{};
  std::mutex mu_; std::vector<Orphan> orphans_;
};

inline std::atomic<long> g_ebr_live{0};
struct EbrNode { explicit EbrNode(int v) : v(v) { ++g_ebr_live; } ~EbrNode() { --g_ebr_live; } int v; EbrNode* next = nullptr; };

int main() {
  {
    EpochDomain dom; std::atomic<EbrNode*> head{nullptr};
    auto push = [&](int v) { auto* n = new EbrNode(v); n->next = head.load(); while (!head.compare_exchange_weak(n->next, n)) {} };
    auto pop = [&](EpochDomain::Participant& me, int& out) {
      EbrNode* top = nullptr;
      { EpochDomain::Guard g(me); top = head.load(); while (top && !head.compare_exchange_weak(top, top->next)) {} if (!top) return false; out = top->v; }
      me.retire(top); return true;
    };
    { std::vector<std::jthread> ts; for (int t = 0; t < 4; ++t) ts.emplace_back([&, t] {
        EpochDomain::Participant me(dom); for (int i = 0; i < 3000; ++i) { push(t * 3000 + i); int v; pop(me, v); } }); }
    EpochDomain::Participant me(dom); int v; while (pop(me, v)) {}
    std::atomic<bool> pinned{false}, release{false};
    std::jthread staller([&] { EpochDomain::Participant p(dom); EpochDomain::Guard g(p); pinned = true; while (!release) std::this_thread::yield(); });
    while (!pinned) std::this_thread::yield();
    for (int i = 0; i < 2000; ++i) { push(i); pop(me, v); }
    const long stalled = dom.backlog();
    release = true; staller.join();
    for (int i = 0; i < 2000; ++i) { push(i); pop(me, v); }
    std::printf("EBR stalled backlog=%ld, after release=%ld\n", stalled, dom.backlog());
    assert(stalled >= 2000 && dom.backlog() < 2000);
  }
  assert(g_ebr_live.load() == 0);
}
```

## 5. Compile-Verified Minimal Hazard Pointer Implementation

Verified on Apple Clang 21 and Homebrew LLVM 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror`, ASan+UBSan, TSan, and `verify_cpp.sh --mode sema`):

```cpp
// Minimal teaching Hazard Pointers (Michael 2004, thesis §2.4 & §4.4.2): load-publish-revalidate,
// R = H + Omega(H) scan amortization, orphan adoption, and bounded backlog under a stalled reader.
#include <algorithm>
#include <array>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

class HazardDomain {
public:
  static constexpr unsigned kMaxT = 16, kK = 2;
  static constexpr std::size_t kH = kMaxT * kK, kR = 2 * kH + 16;  // R = H + Omega(H)
  struct Retired { void* p; void (*del)(void*) noexcept; };

  class Participant {
  public:
    explicit Participant(HazardDomain& d) : d_(d) {
      for (unsigned i = 0;; i = (i + 1) % kMaxT) {
        bool f = false;
        if (d_.rows_[i].in_use.compare_exchange_strong(f, true)) { row_ = i; break; }
      }
    }
    ~Participant() {
      for (auto& h : d_.rows_[row_].hp) h.store(nullptr);
      scan();
      if (!ret_.empty()) { std::scoped_lock lk(d_.mu_); d_.orphans_.insert(d_.orphans_.end(), ret_.begin(), ret_.end()); }
      d_.rows_[row_].in_use.store(false);
    }
    Participant(const Participant&) = delete;
    Participant& operator=(const Participant&) = delete;

    template <class T> T* protect(const std::atomic<T*>& src, unsigned slot) noexcept {
      auto& h = d_.rows_[row_].hp[slot];
      T* p = src.load();
      for (;;) {
        h.store(p);               // seq_cst store (publish hazard)
        T* q = src.load();        // seq_cst load (revalidate: store-load order cannot reorder)
        if (q == p) return p;
        p = q;
      }
    }
    void clear(unsigned slot) noexcept { d_.rows_[row_].hp[slot].store(nullptr); }
    template <class T> void retire(T* p) {
      ret_.push_back({p, [](void* q) noexcept { delete static_cast<T*>(q); }});
      d_.backlog_.fetch_add(1);
      if (ret_.size() >= kR) scan();
    }
  private:
    void scan() {
      std::vector<Retired> adopted;
      if (std::unique_lock lk(d_.mu_, std::try_to_lock); lk) adopted.swap(d_.orphans_);
      ret_.insert(ret_.end(), adopted.begin(), adopted.end());  // adopt BEFORE collecting hazards
      std::vector<void*> hz; hz.reserve(kH);
      for (auto& row : d_.rows_) for (auto& h : row.hp) if (void* p = h.load()) hz.push_back(p);
      std::ranges::sort(hz);
      std::vector<Retired> keep;
      for (auto& r : ret_) {
        if (std::ranges::binary_search(hz, r.p)) keep.push_back(r);
        else { r.del(r.p); d_.backlog_.fetch_sub(1); }
      }
      ret_.swap(keep);
    }
    HazardDomain& d_; unsigned row_ = 0; std::vector<Retired> ret_;
  };

  ~HazardDomain() { for (auto& r : orphans_) { r.del(r.p); backlog_.fetch_sub(1); } }
  long backlog() const noexcept { return backlog_.load(); }
private:
  struct alignas(64) Row { std::atomic<bool> in_use{false}; std::array<std::atomic<void*>, kK> hp{}; };
  std::array<Row, kMaxT> rows_{};
  alignas(64) std::atomic<long> backlog_{0};
  std::mutex mu_; std::vector<Retired> orphans_;
};

inline std::atomic<long> g_hp_live{0};
struct HpNode { explicit HpNode(int v) : v(v) { ++g_hp_live; } ~HpNode() { --g_hp_live; } int v; HpNode* next = nullptr; };

int main() {
  {
    HazardDomain dom; std::atomic<HpNode*> head{nullptr};
    auto push = [&](int v) { auto* n = new HpNode(v); n->next = head.load(); while (!head.compare_exchange_weak(n->next, n)) {} };
    auto pop = [&](HazardDomain::Participant& me, int& out) {
      HpNode* top = nullptr;
      for (;;) {
        top = me.protect(head, 0);
        if (!top) { me.clear(0); return false; }
        if (HpNode* exp = top; head.compare_exchange_weak(exp, top->next)) break;
      }
      out = top->v; me.clear(0); me.retire(top); return true;
    };
    { std::vector<std::jthread> ts; for (int t = 0; t < 4; ++t) ts.emplace_back([&, t] {
        HazardDomain::Participant me(dom); for (int i = 0; i < 3000; ++i) { push(t * 3000 + i); int v; pop(me, v); } }); }
    HazardDomain::Participant me(dom); int v; while (pop(me, v)) {}
    push(42);
    std::atomic<bool> held{false}, release{false};
    std::jthread staller([&] {
      HazardDomain::Participant p(dom); HpNode* n = p.protect(head, 0);
      held = true; while (!release) std::this_thread::yield();
      assert(n->v == 42); p.clear(0);
    });
    while (!held) std::this_thread::yield();
    for (int i = 0; i < 2000; ++i) { pop(me, v); push(i); }
    const long stalled = dom.backlog();
    release = true; staller.join();
    while (pop(me, v)) {}
    std::printf("HP stalled backlog=%ld (bound %zu)\n", stalled, HazardDomain::kR * HazardDomain::kMaxT + HazardDomain::kH);
    assert(stalled <= static_cast<long>(HazardDomain::kR * HazardDomain::kMaxT + HazardDomain::kH));
  }
  assert(g_hp_live.load() == 0);
}
```
