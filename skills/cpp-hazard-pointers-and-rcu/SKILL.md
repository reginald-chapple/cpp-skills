---
name: cpp-hazard-pointers-and-rcu
description: >-
  Guides application-level C++26 deferred memory reclamation and read-mostly
  snapshot publication: P2530R3 <hazard_pointer> (hazard_pointer_obj_base,
  hazard_pointer, make_hazard_pointer, protect, try_protect, reset_protection,
  retire, __cpp_lib_hazard_pointer), P2545R4 <rcu> (rcu_obj_base, rcu_domain
  Lockable, rcu_default_domain, rcu_synchronize, rcu_barrier, rcu_retire,
  __cpp_lib_rcu), portable compile-verified polyfills, folly::hazptr / liburcu /
  xenium mappings, and std::atomic<std::shared_ptr<T>> libc++ fallbacks with
  off-reader destruction. Use when adopting C++26 hazard pointers, RCU, or
  lock-free config/routing snapshot publication in C++20/23/26 applications.
---

# C++26 Hazard Pointers, Read-Copy Update (RCU) & Snapshot Publication

Application-developer guide to standard deferred memory reclamation and read-mostly snapshot publication distilled from **ISO C++26 P2530R3 (`<hazard_pointer>`)**, **P2545R4 (`<rcu>`)**, **ISO C++20 `[util.smartptr.atomic]`**, and **Advanced Memory Management in Modern C++ 3e (Ch. 15, Ch. 18)**.

> **Scope Distinction:** Use **`cpp-hazard-pointers-and-rcu`** to adopt C++26 `<hazard_pointer>` and `<rcu>` (or portable polyfills, `folly::hazptr`, `liburcu`, and `std::atomic<std::shared_ptr<T>>` fallbacks) in application code. Use **`cpp-safe-memory-reclamation-schemes`** to compare or implement reclamation engines (EBR/QSBR/HP/DEBRA/xenium), **`cpp-lock-free-algorithms-and-aba-prevention`** to build lock-free containers, **`cpp-concurrency-verification-and-thread-safety-analysis`** for TSan/TSA/stalled-reader proofs, and **`cpp-concurrency-atomics-and-coroutines`** for general `<atomic>`/`<mutex>`/`<thread>` fundamentals.

## High-Priority Deferred Reclamation & Snapshot Rules

### 1. Feature-Test Gate `<hazard_pointer>`, `<rcu>` & `atomic<shared_ptr>`
- **Never assume C++26 reclamation headers or `std::atomic<std::shared_ptr<T>>` exist on `libc++`:** Both Apple Clang 21 and Homebrew LLVM 23 `libc++` omit `<hazard_pointer>`, `<rcu>`, and `std::atomic<std::shared_ptr<T>>` (`__cpp_lib_hazard_pointer`, `__cpp_lib_rcu`, and `__cpp_lib_atomic_shared_ptr` are all undefined).
- **Gate on both the feature-test macro and `__has_include`:** Use `#if defined(__cpp_lib_hazard_pointer) && __has_include(<hazard_pointer>)` and `#if defined(__cpp_lib_rcu) && __has_include(<rcu>)`, aliasing a namespace (`hzp` / `rcup`) to `std` or your portable polyfill so call sites stay unchanged when stdlibs catch up.

### 2. Hazard Pointers (`<hazard_pointer>`, P2530R3)
- **Inherit publicly and non-virtually from `hazard_pointer_obj_base<T, D>` once:** Retiring an object more than once or letting its deleter exit via an exception is **Undefined Behavior** (`[saferecl.hp.general]`).
- **Separate unlink from `retire()`, and reuse `hazard_pointer` objects:** Unlink with `exchange`/`CAS`, then call `old->retire()`—**never** `delete old` directly (AMM 3e Card 18.2). Acquire `make_hazard_pointer()` outside hot loops and call `protect()`/`reset_protection()`; calling `protect`/`try_protect`/`reset_protection` on a default-constructed `empty()` `hazard_pointer` is UB.
- **Know what C++26 omitted vs. `folly::hazptr` (P2530R3 §1.4):** C++26 omits custom domains and synchronous global/cohort cleanup (`hazard_pointer_clean_up`); retired objects are only guaranteed to be reclaimed by program exit, while possibly-reclaimable objects have an unspecified bound (Annex B `[implimits]` recommends at least 256).

### 3. Read-Copy Update (`<rcu>`, P2545R4)
- **Enter reader regions with `std::scoped_lock l(std::rcu_default_domain())`:** `rcu_domain` satisfies `Cpp17Lockable` (`try_lock()` always returns `true`), supports nesting, and composes deadlock-free with mutexes in multi-argument `std::scoped_lock`. Keep reader regions short and non-blocking—a stalled reader stalls grace periods and lets unreclaimed memory grow unboundedly (P2545R4 Table 1).
- **NEVER call `rcu_synchronize()` or `rcu_barrier()` inside an RCU reader region:** Waiting for a grace period while holding a read-side lock on the same domain self-deadlocks. Also never hold a mutex across `.retire()`, `rcu_retire()`, or `unlock()` that a scheduled deleter might acquire (`[saferecl.rcu.base]`, `[saferecl.rcu.domain.members]`).
- **Distinguish `rcu_synchronize()` from `rcu_barrier()`:** Neither implies the other (`[saferecl.rcu.domain.func]`). `rcu_synchronize()` waits for pre-existing readers (use for synchronous `delete old`); `rcu_barrier()` waits for previously scheduled deleters to finish (for clean shutdown/leak-checker exit: stop retiring, then call `rcu_barrier()`).

### 4. Read-Mostly Snapshot Publication & `atomic<shared_ptr>` Fallbacks
- **Publish `const` immutable snapshots (AMM 3e Card 15.2):** Atomic pointer or `shared_ptr` publication synchronizes ownership transfer, **not** mutable fields inside `*T`. Always publish `std::shared_ptr<const T>` or `std::atomic<const T*>` and copy-on-write on update.
- **Avoid the reader-thread last-destructor latency trap:** With `shared_ptr` snapshots, when a writer swaps out an old config, the last reader to drop its copy runs `~T()` and `free()` on the hot path. Route destruction to a writer-drained graveyard via a custom deleter, or switch to RCU/HP so readers never run destructors.
- **Replace deprecated `std::atomic_load`/`std::atomic_store` on `shared_ptr`:** Deprecated in C++20 and lock-based on `libc++` (`atomic_is_lock_free == 0`). Gate `std::atomic<std::shared_ptr<T>>` on `__cpp_lib_atomic_shared_ptr` with a mutex-backed `AtomicSharedPtr<T>` fallback that drops the old `shared_ptr` *outside* the lock.

## Build & Verification Commands

```sh
# 1. ASan + UBSan (add ASAN_OPTIONS=detect_leaks=1 on Linux / Homebrew LLVM; use `leaks --atExit` on Apple Clang)
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -Wall -Wextra -Wpedantic -Werror -fsanitize=address,undefined app.cpp -o app_asan && ./app_asan

# 2. ThreadSanitizer (run separately — TSan and ASan cannot share a binary)
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -Wall -Wextra -Wpedantic -Werror -fsanitize=thread app.cpp -o app_tsan && ./app_tsan
```

## References
- [C++26 `<hazard_pointer>` API, `folly::hazptr`/`xenium` Mapping & Portable Polyfill](./references/hazard-pointer-api-and-portable-polyfill.md) — Exact P2530R3 surface, omissions, feature-test gate, and TSan/ASan-verified `hp::` polyfill.
- [C++26 `<rcu>` API, Grace Periods, `liburcu` Mapping & Routing-Table Snapshot](./references/rcu-api-grace-periods-and-snapshot-patterns.md) — Exact P2545R4 surface, 3 retirement styles, deadlock rules, and TSan/ASan-verified `rcu::` polyfill.
- [Snapshot Publication Strategies & `std::atomic<std::shared_ptr<T>>` Fallbacks](./references/snapshot-publication-and-atomic-shared-ptr-fallbacks.md) — Strategy matrix, `libc++` gap, off-reader graveyard deleter, and feature-gated `AtomicSharedPtr<T>`.
