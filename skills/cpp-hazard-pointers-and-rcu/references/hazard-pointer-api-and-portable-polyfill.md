# C++26 `<hazard_pointer>` API, Library Mappings & Portable Polyfill

Distilled from **P2530R3 (`[saferecl.hp]`)**, **Advanced Memory Management in Modern C++ 3e (Ch. 15.4, 18.1–18.2)**, **Facebook Folly (`folly/synchronization/Hazptr.h`)**, and **`xenium::reclamation::hazard_pointer`**.

## P2530R3 `<hazard_pointer>` Surface & Omissions

- **Feature-test macro:** `__cpp_lib_hazard_pointer` (`<version>`, P2530R3 §1.1). Verified **undefined** on Apple Clang 21 and Homebrew LLVM 23 `libc++` (`<hazard_pointer>` not found at `-std=c++2c`).
- **`hazard_pointer_obj_base<T, D = std::default_delete<T>>` (`[saferecl.hp.base]`):** Public, non-virtual CRTP base (at most one `hazard_pointer_obj_base` base per class). `D` must be `Cpp17DefaultConstructible` and `Cpp17MoveAssignable`. `void retire(D d = D()) noexcept` retires `*this` (at most once; throwing deleter = **UB**, `[saferecl.hp.general]` p4–p5).
- **`hazard_pointer` (`[saferecl.hp.holder]`):** Move-only owner of at most one hazard pointer slot. Default ctor creates an `empty()` holder (**not** an unassociated slot — calling `protect`/`try_protect`/`reset_protection` on an empty holder is **UB**). Acquire a slot via `hazard_pointer make_hazard_pointer()` (may throw `std::bad_alloc`).
- **Protection operations:** `protect(src)` loops `try_protect(ptr, src)` until validated; `try_protect(ptr, src)` writes `ptr` to the hazard slot, re-reads `src.load(acquire)`, and clears protection if changed (needed for hand-over-hand list traversal, P2530R3 §3.3); `reset_protection(ptr)` / `reset_protection(nullptr)` ends the current protection epoch; `swap(a, b)` swaps ownership **without** ending protection epochs.
- **Intentionally omitted from C++26 vs. `folly::hazptr` (P2530R3 §1.4–§1.5):** Custom domains, `hazard_pointer_clean_up()` (TS2 N4895 global synchronous cleanup), cohort-based synchronous reclamation, and integrated commutative counting. Retired objects are guaranteed reclaimed only by program exit; Annex B `[implimits]` recommends at least 256 possibly-reclaimable objects.

| C++26 `<hazard_pointer>` (P2530R3) | `folly::hazptr` | `xenium::reclamation::hazard_pointer` |
|---|---|---|
| `std::hazard_pointer_obj_base<T, D>` | `folly::hazptr_obj_base<T, Atom, D>` | `enable_concurrent_ptr<T, N, D>` |
| `obj->retire(d)` | `obj->retire(d)` (or `hazptr_cohort`) | `guard.reclaim(d)` (via `guard_ptr`) |
| `make_hazard_pointer()` | `folly::make_hazard_pointer()` / `hazptr_holder` | `concurrent_ptr<T>::guard_ptr` |
| `h.protect(src)` / `h.try_protect(p, src)` | `h.protect(src)` / `h.try_protect(p, src)` | `g.acquire(cp)` / `g.acquire_if_equal(cp, m)` |
| `h.reset_protection()` | `h.reset_protection()` | `g.reset()` |
| *(omitted in C++26)* | `hazptr_cleanup()` / `hazptr_obj_cohort` | Thread-exit orphan handoff + scan |

## Compile-Verified Portable `hp::` Polyfill & Config-Swap Test

Verified clean under Apple Clang 21 (`-fsanitize=address,undefined`, `leaks --atExit`, `-fsanitize=thread`) and Homebrew LLVM 23 (`detect_leaks=1`, `-fsanitize=thread`, `verify_cpp.sh --mode sema`):

```cpp
#include <version>
#include <array>
#include <atomic>
#include <cassert>
#include <cstddef>
#include <cstdio>
#include <memory>
#include <thread>
#include <type_traits>
#include <utility>
#include <vector>

// Portable P2530R3 mirror. Simple & correct, NOT tuned: one global domain, seq_cst fences on
// protect/scan (folly uses asymmetric membarrier fences), O(R*H) scan, records never shrink.
namespace hp {
namespace detail {
struct obj_tag {};                                    // detects "hazard-protectable" (Mandates)
struct retired_node { retired_node* next = nullptr; void* obj = nullptr; void (*reclaim)(void*) noexcept = nullptr; };
struct hazard_rec { std::atomic<const void*> ptr{nullptr}; std::atomic<bool> active{false}; hazard_rec* next = nullptr; };

class domain {
  std::atomic<hazard_rec*> recs_{nullptr};
  std::atomic<retired_node*> retired_{nullptr};
  std::atomic<std::size_t> count_{0};
  static constexpr std::size_t kThreshold = 64;       // amortization (cf. [implimits] 256)

  void push(retired_node* first, retired_node* last, std::size_t n) noexcept {
    last->next = retired_.load(std::memory_order_relaxed);
    while (!retired_.compare_exchange_weak(last->next, first, std::memory_order_release, std::memory_order_relaxed)) {}
    if (count_.fetch_add(n, std::memory_order_relaxed) + n >= kThreshold) { count_.store(0, std::memory_order_relaxed); scan(); }
  }
  bool is_protected(const void* p) const noexcept {
    for (hazard_rec* r = recs_.load(std::memory_order_acquire); r; r = r->next)
      if (r->ptr.load(std::memory_order_acquire) == p) return true;
    return false;
  }
 public:
  hazard_rec* acquire_rec() {                         // may throw bad_alloc, like make_hazard_pointer
    for (hazard_rec* r = recs_.load(std::memory_order_acquire); r; r = r->next) {
      bool idle = false;
      if (r->active.compare_exchange_strong(idle, true, std::memory_order_acquire)) return r;
    }
    auto* r = new hazard_rec;
    r->active.store(true, std::memory_order_relaxed);
    r->next = recs_.load(std::memory_order_relaxed);
    while (!recs_.compare_exchange_weak(r->next, r, std::memory_order_release, std::memory_order_relaxed)) {}
    return r;
  }
  static void release_rec(hazard_rec* r) noexcept {
    r->ptr.store(nullptr, std::memory_order_release); // ends the protection epoch
    r->active.store(false, std::memory_order_release);
  }
  void retire(retired_node* n) noexcept { push(n, n, 1); }
  void scan() noexcept {                              // reclaims every retired, unprotected object
    retired_node* list = retired_.exchange(nullptr, std::memory_order_acquire);
    std::atomic_thread_fence(std::memory_order_seq_cst); // pairs with the fence in try_protect
    retired_node *keep = nullptr, *tail = nullptr; std::size_t kept = 0;
    while (list) {
      retired_node* n = std::exchange(list, list->next); // read next BEFORE the deleter frees n
      if (is_protected(n->obj)) { n->next = keep; keep = n; if (!tail) tail = n; ++kept; }
      else n->reclaim(n->obj);
    }
    if (keep) push(keep, tail, kept);
  }
  ~domain() {                                         // at exit: no readers remain -> reclaim all
    while (retired_node* list = retired_.exchange(nullptr))
      while (list) { retired_node* n = std::exchange(list, list->next); n->reclaim(n->obj); }
    for (hazard_rec* r = recs_.load(); r;) delete std::exchange(r, r->next);
  }
};
inline domain& default_domain() { static domain d; return d; }
}  // namespace detail

template <class T, class D = std::default_delete<T>>
class hazard_pointer_obj_base : public detail::obj_tag {
 public:
  void retire(D d = D()) noexcept {
    static_assert(std::is_base_of_v<hazard_pointer_obj_base, T>, "T must be hazard-protectable");
    deleter_ = std::move(d);
    node_.obj = static_cast<T*>(this);                // the address readers protect
    node_.reclaim = [](void* p) noexcept {            // deleter exceptions -> std::terminate
      T* x = static_cast<T*>(p);
      D del = std::move(static_cast<hazard_pointer_obj_base*>(x)->deleter_);
      del(x);
    };
    detail::default_domain().retire(&node_);
  }
 protected:
  hazard_pointer_obj_base() = default;
  hazard_pointer_obj_base(const hazard_pointer_obj_base&) = default;
  hazard_pointer_obj_base(hazard_pointer_obj_base&&) = default;
  hazard_pointer_obj_base& operator=(const hazard_pointer_obj_base&) = default;
  hazard_pointer_obj_base& operator=(hazard_pointer_obj_base&&) = default;
  ~hazard_pointer_obj_base() = default;
 private:
  detail::retired_node node_{};                       // intrusive: retire() never allocates
  [[no_unique_address]] D deleter_{};
};

class hazard_pointer {
  detail::hazard_rec* rec_ = nullptr;
  explicit hazard_pointer(detail::hazard_rec* r) noexcept : rec_(r) {}
  friend hazard_pointer make_hazard_pointer();
 public:
  hazard_pointer() noexcept = default;                // empty: owns no hazard pointer
  hazard_pointer(hazard_pointer&& o) noexcept : rec_(std::exchange(o.rec_, nullptr)) {}
  hazard_pointer& operator=(hazard_pointer&& o) noexcept {
    if (this != &o) { if (rec_) detail::domain::release_rec(rec_); rec_ = std::exchange(o.rec_, nullptr); }
    return *this;
  }
  ~hazard_pointer() { if (rec_) detail::domain::release_rec(rec_); }
  [[nodiscard]] bool empty() const noexcept { return rec_ == nullptr; }
  template <class T> T* protect(const std::atomic<T*>& src) noexcept {
    T* ptr = src.load(std::memory_order_relaxed);
    while (!try_protect(ptr, src)) {}
    return ptr;
  }
  template <class T> bool try_protect(T*& ptr, const std::atomic<T*>& src) noexcept {
    static_assert(std::is_base_of_v<detail::obj_tag, T>, "T must be hazard-protectable");
    T* old = ptr;
    reset_protection(old);
    std::atomic_thread_fence(std::memory_order_seq_cst); // publish hazard BEFORE re-validating src
    ptr = src.load(std::memory_order_acquire);
    if (old != ptr) reset_protection();
    return old == ptr;
  }
  template <class T> void reset_protection(const T* ptr) noexcept {
    if (ptr == nullptr) reset_protection(); else rec_->ptr.store(ptr, std::memory_order_release);
  }
  void reset_protection(std::nullptr_t = nullptr) noexcept { rec_->ptr.store(nullptr, std::memory_order_release); }
  void swap(hazard_pointer& o) noexcept { std::swap(rec_, o.rec_); }
};
inline hazard_pointer make_hazard_pointer() { return hazard_pointer(detail::default_domain().acquire_rec()); }
inline void swap(hazard_pointer& a, hazard_pointer& b) noexcept { a.swap(b); }
// TS2 (N4895) hazard_pointer_clean_up() analogue; NOT in C++26 (P2530R3 sec. 1.4 omits it).
inline void hazard_pointer_clean_up() noexcept { detail::default_domain().scan(); }
}  // namespace hp

#if defined(__cpp_lib_hazard_pointer) && __has_include(<hazard_pointer>)
#include <hazard_pointer>
namespace hzp = std;   // C++26 standard library
#else
namespace hzp = hp;    // libc++ (Apple clang 21, LLVM 23): polyfill
#endif

// ---- TSan/ASan test: readers protect a std::atomic<Config*>, a writer swaps & retires ----
struct Config : hzp::hazard_pointer_obj_base<Config> {
  static inline std::atomic<int> live{0};
  int version;
  std::array<int, 16> payload;
  explicit Config(int v) : version(v) { payload.fill(v); live.fetch_add(1, std::memory_order_relaxed); }
  ~Config() { live.fetch_sub(1, std::memory_order_relaxed); }
};
std::atomic<Config*> g_cfg{new Config(0)};

int main() {
  std::vector<std::jthread> readers;
  for (int t = 0; t < 4; ++t)
    readers.emplace_back([] {
      hzp::hazard_pointer h = hzp::make_hazard_pointer(); // reuse one hazard pointer per thread
      for (int i = 0; i < 20000; ++i) {
        const Config* c = h.protect(g_cfg);               // protection epoch starts
        for (int x : c->payload) assert(x == c->version); // safe: *c cannot be reclaimed
        h.reset_protection();                             // epoch ends
      }
    });
  {
    std::jthread writer([] {
      for (int v = 1; v <= 2000; ++v) g_cfg.exchange(new Config(v))->retire(); // retire, never delete
    });
  }
  readers.clear();                                        // join readers
  g_cfg.exchange(nullptr)->retire();
#if !defined(__cpp_lib_hazard_pointer)
  hp::hazard_pointer_clean_up();                          // synchronous reclamation (polyfill only)
  assert(Config::live.load() == 0);
#endif
  std::printf("hazard pointers OK, live=%d\n", Config::live.load());
}
```
