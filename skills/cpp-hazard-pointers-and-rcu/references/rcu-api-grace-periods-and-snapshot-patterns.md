# C++26 `<rcu>` API, Grace Periods & Snapshot Patterns

Distilled from **P2545R4 (`[saferecl.rcu]`)**, **Advanced Memory Management in Modern C++ 3e (Ch. 18.3–18.4)**, **Folly RCU**, **`liburcu`**, and **`xenium`** (`epoch_based` / `quiescent_state_based`).

## P2545R4 `<rcu>` Surface, Reader Rules & Library Mappings

- **Feature-test macro:** `__cpp_lib_rcu` (`<version>`, P2545R4 §1.2). Verified **undefined** on Apple Clang 21 and Homebrew LLVM 23 `libc++` (`<rcu>` not found at `-std=c++2c`).
- **`rcu_domain` (`[saferecl.rcu.domain]`):** Private constructor (access via `rcu_default_domain()`). Meets **`Cpp17Lockable`**: `lock() noexcept`, `try_lock() noexcept` (always returns `true`), `unlock() noexcept`. Nested regions are allowed (`[saferecl.rcu.general]` p3) and multi-lock `std::scoped_lock(mu, rcu_default_domain())` is deadlock-free.
- **Three reclamation styles (P2545R4 §1.3 Tables 2–4):** (1) **Intrusive:** derive publicly, non-virtually from `rcu_obj_base<T, D>` and call `old->retire(d, dom)` (`noexcept`, zero allocation); (2) **Non-intrusive:** `rcu_retire(p, d, dom)` (no base class, may allocate/throw `std::bad_alloc` — if it throws, no evaluation is scheduled); (3) **Synchronous:** `rcu_synchronize(dom)` then `delete old`. Throwing deleters are **UB**.
- **Critical-section & deadlock traps:** **NEVER** call `rcu_synchronize()` or `rcu_barrier()` inside an RCU reader region (self-deadlock). Keep reader regions short and non-blocking (a stalled reader blocks grace periods and lets unreclaimed objects grow unboundedly, P2545R4 Table 1). Because `.retire()`, `rcu_retire()`, and `unlock()` may invoke scheduled deleters inline (`[saferecl.rcu.base]`, `[saferecl.rcu.domain.members]`), never hold a lock across them that a deleter might acquire. **Neither `rcu_synchronize()` nor `rcu_barrier()` implies the other** (`[saferecl.rcu.domain.func]`): clean shutdown = stop retiring, then call `rcu_barrier()` (P2545R4 §1.1 #11).
- **When RCU beats HP & `shared_mutex`:** Linked/multi-hop read-mostly structures (zero traversal retries unlike HP, zero reader-side shared cache-line writes unlike `shared_mutex`). Choose HP instead when readers may block indefinitely or memory must stay strictly bounded.

| C++26 `<rcu>` (P2545R4) | `liburcu` (`urcu-memb` / `urcu-qsbr`) | `xenium` (`epoch_based` / `quiescent_state_based`) |
|---|---|---|
| `std::scoped_lock l(rcu_default_domain())` | `rcu_read_lock()` / `rcu_read_unlock()` | `R::region_guard` (or `qsbr::region_guard`) |
| `rcu_obj_base<T, D>::retire()` | `call_rcu(&node->head, cb)` | `guard.reclaim()` (`enable_concurrent_ptr`) |
| `rcu_retire(p, d)` | `call_rcu` with wrapper struct | *(intrusive `enable_concurrent_ptr` only)* |
| `rcu_synchronize()` / `rcu_barrier()` | `synchronize_rcu()` / `rcu_barrier()` | Automatic epoch advance on `region_guard` exit |

## Compile-Verified Portable `rcu::` Polyfill & Routing-Table Snapshot

Verified clean under Apple Clang 21 (`-fsanitize=address,undefined`, `leaks --atExit`, `-fsanitize=thread`) and Homebrew LLVM 23 (`detect_leaks=1`, `-fsanitize=thread`):

```cpp
#include <version>
#include <atomic>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

// Portable P2545R4 mirror: 64-bit grace-period counter + per-thread reader records (urcu-memb
// style). Simple & correct, NOT tuned: one domain, seq_cst fence per outermost lock(), yield-spin
// grace periods, callbacks batched and run by retire()/rcu_barrier() callers (never by readers).
namespace rcu {
namespace detail {
struct cb_node { cb_node* next = nullptr; void* ctx = nullptr; void (*invoke)(cb_node*) noexcept = nullptr; };
struct reader_rec { std::atomic<std::uint64_t> ctr{0}; std::atomic<bool> in_use{false}; reader_rec* next = nullptr; };
struct tls_state {
  reader_rec* rec = nullptr; unsigned nesting = 0; bool reclaiming = false;
  ~tls_state() { if (rec) { rec->ctr.store(0, std::memory_order_release); rec->in_use.store(false, std::memory_order_release); } }
};
inline tls_state& tls() noexcept { thread_local tls_state t; return t; }
}  // namespace detail

class rcu_domain;
rcu_domain& rcu_default_domain() noexcept;

class rcu_domain {                                   // meets Cpp17Lockable
  std::atomic<std::uint64_t> gp_{1};
  std::atomic<detail::reader_rec*> readers_{nullptr};
  std::mutex cb_mu_, reclaim_mu_;
  detail::cb_node* pending_ = nullptr;
  std::size_t npending_ = 0;
  static constexpr std::size_t kBatch = 64;

  rcu_domain() = default;                            // private, like std (P2545R2 change)
  friend rcu_domain& rcu_default_domain() noexcept;
  detail::reader_rec* register_reader() {            // allocation failure in noexcept lock() -> terminate
    for (auto* r = readers_.load(std::memory_order_acquire); r; r = r->next) {
      bool idle = false;
      if (r->in_use.compare_exchange_strong(idle, true, std::memory_order_acquire)) return r;
    }
    auto* r = new detail::reader_rec;
    r->in_use.store(true, std::memory_order_relaxed);
    r->next = readers_.load(std::memory_order_relaxed);
    while (!readers_.compare_exchange_weak(r->next, r, std::memory_order_release, std::memory_order_relaxed)) {}
    return r;
  }
  void process(bool wait) noexcept {                 // one grace period per batch
    std::unique_lock rl(reclaim_mu_, std::defer_lock);
    if (wait) rl.lock(); else if (!rl.try_lock()) return;
    detail::tls().reclaiming = true;
    detail::cb_node* batch;
    { std::scoped_lock lk(cb_mu_); batch = std::exchange(pending_, nullptr); npending_ = 0; }
    if (batch) synchronize();
    while (batch) { auto* n = std::exchange(batch, batch->next); n->invoke(n); } // deleters: noexcept
    detail::tls().reclaiming = false;
  }
 public:
  rcu_domain(const rcu_domain&) = delete;
  rcu_domain& operator=(const rcu_domain&) = delete;
  void lock() noexcept {
    auto& t = detail::tls();
    if (t.nesting++ != 0) return;                    // nested regions are free
    if (!t.rec) t.rec = register_reader();
    t.rec->ctr.store(gp_.load(std::memory_order_acquire), std::memory_order_release);
    std::atomic_thread_fence(std::memory_order_seq_cst); // announce BEFORE loading protected pointers
  }
  bool try_lock() noexcept { lock(); return true; }  // [saferecl.rcu.domain.members]: always true
  void unlock() noexcept {
    auto& t = detail::tls();
    if (--t.nesting == 0) t.rec->ctr.store(0, std::memory_order_release);
  }
  void synchronize() noexcept {
    if (detail::tls().nesting != 0) std::terminate(); // grace period inside own reader = self-deadlock
    const std::uint64_t target = gp_.fetch_add(1, std::memory_order_acq_rel) + 1;
    std::atomic_thread_fence(std::memory_order_seq_cst); // pairs with the fence in lock()
    for (auto* r = readers_.load(std::memory_order_acquire); r; r = r->next)
      for (std::uint64_t v; (v = r->ctr.load(std::memory_order_acquire)) != 0 && v < target;)
        std::this_thread::yield();                   // pre-existing reader: wait for its unlock
  }
  void barrier() noexcept {
    if (detail::tls().nesting != 0 || detail::tls().reclaiming) std::terminate();
    process(true);
  }
  void enqueue(detail::cb_node* n) noexcept {
    bool full;
    { std::scoped_lock lk(cb_mu_); n->next = pending_; pending_ = n; full = ++npending_ >= kBatch; }
    auto& t = detail::tls();
    if (full && t.nesting == 0 && !t.reclaiming) process(false); // never block inside a reader
  }
  ~rcu_domain() {                                    // static teardown: no readers remain
    while (detail::cb_node* b = std::exchange(pending_, nullptr))
      while (b) { auto* n = std::exchange(b, b->next); n->invoke(n); }
    for (auto* r = readers_.load(); r;) delete std::exchange(r, r->next);
  }
};
inline rcu_domain& rcu_default_domain() noexcept { static rcu_domain d; return d; }
inline void rcu_synchronize(rcu_domain& dom = rcu_default_domain()) noexcept { dom.synchronize(); }
inline void rcu_barrier(rcu_domain& dom = rcu_default_domain()) noexcept { dom.barrier(); }

template <class T, class D = std::default_delete<T>>
class rcu_obj_base {
 public:
  void retire(D d = D(), rcu_domain& dom = rcu_default_domain()) noexcept {
    deleter_ = std::move(d);
    node_.ctx = static_cast<T*>(this);
    node_.invoke = [](detail::cb_node* n) noexcept {
      T* x = static_cast<T*>(n->ctx);
      D del = std::move(static_cast<rcu_obj_base*>(x)->deleter_);
      del(x);
    };
    dom.enqueue(&node_);                             // intrusive: never allocates
  }
 protected:
  rcu_obj_base() = default;
  rcu_obj_base(const rcu_obj_base&) = default;
  rcu_obj_base(rcu_obj_base&&) = default;
  rcu_obj_base& operator=(const rcu_obj_base&) = default;
  rcu_obj_base& operator=(rcu_obj_base&&) = default;
  ~rcu_obj_base() = default;
 private:
  detail::cb_node node_{};
  [[no_unique_address]] D deleter_{};
};

template <class T, class D = std::default_delete<T>>
void rcu_retire(T* p, D d = D(), rcu_domain& dom = rcu_default_domain()) { // may throw bad_alloc
  struct holder : detail::cb_node { T* p; D d; };
  auto* h = new holder{{}, p, std::move(d)};
  h->invoke = [](detail::cb_node* n) noexcept {
    std::unique_ptr<holder> self(static_cast<holder*>(n));
    self->d(self->p);
  };
  dom.enqueue(h);
}
}  // namespace rcu

#if defined(__cpp_lib_rcu) && __has_include(<rcu>)
#include <rcu>
namespace rcup = std;
#else
namespace rcup = rcu;
#endif

// ---- Read-mostly routing table: readers never block writers; writers never block readers ----
struct RouteTable : rcup::rcu_obj_base<RouteTable> {
  static inline std::atomic<int> live{0};
  std::uint32_t gen;
  std::vector<std::uint32_t> next_hop;
  explicit RouteTable(std::uint32_t g) : gen(g), next_hop(256, g) { live.fetch_add(1, std::memory_order_relaxed); }
  ~RouteTable() { live.fetch_sub(1, std::memory_order_relaxed); }
};
struct Stats { std::uint64_t publishes; };          // NOT derived: uses non-intrusive rcu_retire
std::atomic<RouteTable*> g_routes{new RouteTable(0)};
std::atomic<Stats*> g_stats{new Stats{0}};
std::mutex g_audit_mu;

std::uint32_t lookup(std::uint32_t dst) {
  std::scoped_lock rl(rcup::rcu_default_domain());  // region of RCU protection: short, non-blocking
  const RouteTable* t = g_routes.load(std::memory_order_acquire);
  { std::scoped_lock nested(rcup::rcu_default_domain()); assert(g_stats.load()->publishes + 1 > 0); }
  assert(t->next_hop[dst % 256] == t->gen);          // snapshot is internally consistent
  return t->next_hop[dst % 256];
}

int main() {
  {
    std::vector<std::jthread> readers;
    for (std::uint32_t r = 0; r < 4; ++r)
      readers.emplace_back([r] { for (std::uint32_t i = 0; i < 30000; ++i) (void)lookup(i * 7u + r); });
    readers.emplace_back([] {                        // Cpp17Lockable: deadlock-free multi-lock
      for (int i = 0; i < 1000; ++i) { std::scoped_lock both(g_audit_mu, rcup::rcu_default_domain()); (void)g_routes.load()->gen; }
    });
    std::jthread writer([] {
      for (std::uint32_t g = 1; g <= 600; ++g) {
        RouteTable* old = g_routes.exchange(new RouteTable(g), std::memory_order_acq_rel);
        if (g % 3 == 0) { rcup::rcu_synchronize(); delete old; } // synchronous style (Table 4)
        else old->retire();                                       // intrusive style (Table 2)
        rcup::rcu_retire(g_stats.exchange(new Stats{g}));         // non-intrusive style (Table 3)
      }
    });
  }                                                  // all threads joined
  g_routes.exchange(nullptr)->retire();
  rcup::rcu_retire(g_stats.exchange(nullptr));
  rcup::rcu_barrier();                               // clean shutdown: stop retiring, then barrier
  assert(RouteTable::live.load() == 0);
  std::printf("rcu OK, live=%d\n", RouteTable::live.load());
}
```
