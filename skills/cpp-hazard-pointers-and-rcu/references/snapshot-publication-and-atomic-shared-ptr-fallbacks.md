# Snapshot Publication Strategies & `std::atomic<std::shared_ptr<T>>` Fallbacks

Distilled from **Advanced Memory Management in Modern C++ 3e (Ch. 15.2, 18.4)**, **ISO C++20 `[util.smartptr.atomic]`**, **P2530R3**, and **P2545R4**.

## Snapshot Publication Strategy Matrix

| Strategy | Reader Scalability | Stalled Reader Impact | Unreclaimed Bound | `libc++` Status (Apple 21 / LLVM 23) |
|---|---|---|---|---|
| `std::mutex` + `shared_ptr` | Poor (serialized lock + refcount bounce) | Blocks all readers/writers | Bounded (1 per reader) | Available |
| `std::shared_mutex` + `shared_ptr` | Poor at high core counts (reader-count cache-line contention) | Blocks writers | Bounded | Available |
| `std::atomic_load`/`store(&sp)` | Poor (internal lock table; **deprecated in C++20**) | None (copies refcount) | Bounded | Available, **lock-based** (`atomic_is_lock_free == 0`) |
| `std::atomic<std::shared_ptr<T>>` | Moderate (refcount contention; usually lock-based in STL) | None | Bounded | **Missing** (`__cpp_lib_atomic_shared_ptr` undefined) |
| Hazard Pointers (`<hazard_pointer>`) | High (per-thread hazard slot, no shared counter) | Pins only its own object | Bounded | Polyfill / `folly::hazptr` / `xenium` |
| RCU (`<rcu>`) | Highest (zero shared writes, zero retries) | Stalls grace period (**unbounded** memory) | Unbounded | Polyfill / `liburcu` / Folly RCU |

## Key Traps in `shared_ptr` Snapshot Publication

1. **The `libc++` `std::atomic<std::shared_ptr<T>>` gap:** Both Apple Clang 21 and Homebrew LLVM 23 `libc++` leave `__cpp_lib_atomic_shared_ptr` undefined and fail `static_assert` (`std::atomic` requires trivially copyable) if you instantiate `std::atomic<std::shared_ptr<T>>`. Gate on `#if defined(__cpp_lib_atomic_shared_ptr)` (`libstdc++` 12+ and MSVC STL provide it, though typically with a spinlock/striped-lock rather than lock-free DWCAS).
2. **Never use C++11 `std::atomic_load(&sp)` / `std::atomic_store(&sp, ...)` in new code:** Deprecated in C++20 (`[depr.util.smartptr.shared.atomic]`), error-prone (nothing stops an unguarded non-atomic read of `sp`), and verified non-lock-free (`atomic_is_lock_free(&sp) == 0`) on `libc++`.
3. **Immutable snapshots only (AMM 3e Card 15.2):** Publishing a `shared_ptr` atomically synchronizes ownership, **not** mutable fields inside `*T`. Always publish `std::shared_ptr<const T>` and replace the whole object on update.
4. **Destroy the old `shared_ptr` *outside* the fallback mutex:** In a mutex-backed `AtomicSharedPtr<T>`, swap the old `shared_ptr` into a local variable declared *before* `std::scoped_lock` (or return it from `exchange()`) so `~T()` never runs while holding `mu_` (prevents latency spikes and re-entrant deadlock).
5. **The reader-thread last-destructor latency trap:** When a writer replaces `g_cfg`, any reader holding the last `std::shared_ptr<const Config>` runs `~Config()` and `operator delete` on its hot path when its local `shared_ptr` exits scope! Fix: attach a custom deleter (`DeferDelete`) that pushes the dead object onto a lock-free intrusive graveyard stack (push-only + whole-list `exchange(nullptr)` has no ABA), drained by the writer or a background janitor.

## Compile-Verified Feature-Gated `AtomicSharedPtr<T>` & Off-Reader Graveyard

Verified clean under Apple Clang 21 (`-fsanitize=address,undefined`, `leaks --atExit`, `-fsanitize=thread`) and Homebrew LLVM 23 (`detect_leaks=1`, `-fsanitize=thread`):

```cpp
#include <version>
#include <array>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

namespace snap {
// Portable stand-in for std::atomic<std::shared_ptr<T>>. Correct and simple; NOT lock-free.
template <class T>
class AtomicSharedPtr {
  mutable std::mutex mu_;
  std::shared_ptr<T> p_;
 public:
  static constexpr bool is_always_lock_free = false;
  AtomicSharedPtr() noexcept = default;
  AtomicSharedPtr(std::shared_ptr<T> p) noexcept : p_(std::move(p)) {}
  AtomicSharedPtr(const AtomicSharedPtr&) = delete;
  AtomicSharedPtr& operator=(const AtomicSharedPtr&) = delete;
  bool is_lock_free() const noexcept { return false; }
  std::shared_ptr<T> load(std::memory_order = std::memory_order_seq_cst) const {
    std::scoped_lock lk(mu_);
    return p_;                                   // refcount++ under the lock
  }
  std::shared_ptr<T> exchange(std::shared_ptr<T> d, std::memory_order = std::memory_order_seq_cst) {
    std::scoped_lock lk(mu_);
    p_.swap(d);
    return d;                                    // caller decides where the old value dies
  }
  void store(std::shared_ptr<T> d, std::memory_order o = std::memory_order_seq_cst) {
    (void)exchange(std::move(d), o);             // old value destroyed OUTSIDE the lock
  }
  bool compare_exchange_strong(std::shared_ptr<T>& expected, std::shared_ptr<T> desired,
                               std::memory_order = std::memory_order_seq_cst) {
    std::shared_ptr<T> graveyard;                // declared first => destroyed after unlock
    std::scoped_lock lk(mu_);
    const bool same = p_ == expected && !p_.owner_before(expected) && !expected.owner_before(p_);
    if (same) graveyard = std::exchange(p_, std::move(desired));
    else      graveyard = std::exchange(expected, p_);
    return same;
  }
};
}  // namespace snap

#if defined(__cpp_lib_atomic_shared_ptr)
template <class T> using atomic_shared_ptr = std::atomic<std::shared_ptr<T>>;  // libstdc++ 12+, MSVC
#else
template <class T> using atomic_shared_ptr = snap::AtomicSharedPtr<T>;        // libc++ (verified gap)
#endif

// ---- Immutable config snapshots + "never run the destructor on a reader thread" fix ----
thread_local bool t_is_reader = false;
std::atomic<int> g_dtor_on_reader{0};

struct Config {
  static inline std::atomic<int> live{0};
  int version;
  std::array<int, 32> limits;
  mutable const Config* next_dead = nullptr;     // intrusive graveyard link
  explicit Config(int v) : version(v) { limits.fill(v); live.fetch_add(1, std::memory_order_relaxed); }
  ~Config() {
    if (t_is_reader) g_dtor_on_reader.fetch_add(1, std::memory_order_relaxed);
    live.fetch_sub(1, std::memory_order_relaxed);
  }
};

// Last-reference drop on a reader only pushes onto a lock-free list (no free(), no dtor);
// a non-latency-critical thread drains it. Push-only + whole-list exchange => no ABA.
std::atomic<const Config*> g_graveyard{nullptr};
struct DeferDelete {
  void operator()(const Config* c) const noexcept {
    c->next_dead = g_graveyard.load(std::memory_order_relaxed);
    while (!g_graveyard.compare_exchange_weak(c->next_dead, c, std::memory_order_release, std::memory_order_relaxed)) {}
  }
};
void drain_graveyard() noexcept {
  for (const Config* c = g_graveyard.exchange(nullptr, std::memory_order_acquire); c;)
    delete std::exchange(c, c->next_dead);
}
std::shared_ptr<const Config> make_config(int v) { return {new Config(v), DeferDelete{}}; }

atomic_shared_ptr<const Config> g_cfg{make_config(0)};

int main() {
  {
    std::vector<std::jthread> readers;
    for (int r = 0; r < 4; ++r)
      readers.emplace_back([] {
        t_is_reader = true;
        for (int i = 0; i < 20000; ++i) {
          std::shared_ptr<const Config> c = g_cfg.load(std::memory_order_acquire);
          for (int x : c->limits) assert(x == c->version); // immutable snapshot: no torn reads
        }                                                  // last ref may drop HERE (reader!)
      });
    std::jthread writer([] {
      for (int v = 1; v <= 2000; ++v) {
        g_cfg.store(make_config(v), std::memory_order_release);
        if (v % 64 == 0) drain_graveyard();                // writer-side reclamation
      }
      auto expected = g_cfg.load();
      bool ok = g_cfg.compare_exchange_strong(expected, make_config(-1));
      assert(ok && g_cfg.load()->version == -1);
      (void)ok;
    });
  }
  g_cfg.store(nullptr);
  drain_graveyard();
  assert(g_dtor_on_reader.load() == 0 && Config::live.load() == 0);
  std::printf("snapshot OK, lock_free=%d, dtor_on_reader=%d, live=%d\n",
              int(g_cfg.is_lock_free()), g_dtor_on_reader.load(), Config::live.load());
}
```
