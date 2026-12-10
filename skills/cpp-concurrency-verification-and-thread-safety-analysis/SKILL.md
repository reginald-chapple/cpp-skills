---
name: cpp-concurrency-verification-and-thread-safety-analysis
description: >-
  Guides compile-time and dynamic verification of concurrent and lock-free
  C++20/23 code for "Rust parity": mapping Send/Sync, Mutex<T> -> Guarded<T>,
  borrow-checked guards -> non-movable RAII + [[clang::lifetimebound]],
  crossbeam-epoch Guard<'g>, Arc, loom (Relacy/CDSChecker/GenMC), and Miri to
  C++ tools plus honest limits C++ cannot enforce; Clang Thread Safety Analysis
  (-Wthread-safety, -Wthread-safety-negative, CAPABILITY, SCOPED_CAPABILITY,
  GUARDED_BY, REQUIRES, ACQUIRED_BEFORE, _LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS)
  with -Xclang -verify negative tests; and TSan/ASan stress harnesses (std::latch,
  stalled readers, thread churn, retire-list bounds, standalone atomic_thread_fence
  blind spots, __tsan_acquire/__tsan_release, quarantine_size_mb, and leaks).
  Use when proving concurrent or lock-free C++ data-race and UAF freedom.
---

# C++20/23 Concurrency Verification, Rust Parity & Thread Safety Analysis

Verification and static/dynamic proof guide distilled from **Clang Thread Safety Analysis (`clang.llvm.org/docs/ThreadSafetyAnalysis`)**, **Clang ThreadSanitizer & AddressSanitizer docs**, **IREE Sanitizer Guide**, **ISO C++ Core Guidelines (`CP.9`, `CP.20`–`CP.26`, `CP.100`–`CP.111`)**, **Pöter's *Effective Memory Reclamation for Lock-Free Data Structures in C++* (§4.2)**, and **Advanced Memory Management 3e**.

> **Scope Distinction:** Use **`cpp-concurrency-verification-and-thread-safety-analysis`** to *prove* concurrent and lock-free C++ safe via Clang TSA, `[[clang::lifetimebound]]`, negative `-Xclang -verify` proofs, and TSan/ASan stress harnesses. Use **`cpp-lock-free-algorithms-and-aba-prevention`** for lock-free algorithm design, **`cpp-safe-memory-reclamation-schemes`** for reclamation internals, **`cpp-hazard-pointers-and-rcu`** for C++26 `<hazard_pointer>`/`<rcu>` usage, **`cpp-concurrency-atomics-and-coroutines`** for `<thread>`/`<mutex>`/`<atomic>` basics, and **`cpp-verification-and-static-analysis`** for general 6-layer Sema/analyzer/`check_slice_memory.sh` gates.

## High-Priority Concurrency Verification Rules

### 1. Honest Rust Parity — Encode What C++ Can, Test What It Cannot
- **Bind data *inside* the lock (`Guarded<T>`):** Replace loose `mutex + field` pairs with a `Guarded<T>` wrapper whose non-copyable, non-movable `Locked` guard (or `with_lock(fn)` closure) is the sole path to `T`. Annotate `operator*`/`operator->` with `[[clang::lifetimebound]]` to catch direct temporary-guard escapes (`S& r = *g.lock()`).
- **Treat `Send`/`Sync` concepts as opt-in documentation, not auto-traits:** C++ cannot auto-derive `Send`/`Sync` from every transitive member or prevent a lambda from capturing a raw pointer `[&]`. Combine opt-in `Send<T>` concepts on `spawn()` with `ThreadConfined<T>` owner-thread assertions.
- **Accept C++'s borrow-checker gap explicitly:** `[[clang::lifetimebound]]` + `-Wdangling` catches local/return escapes, but **cannot** stop a guard-derived pointer from escaping into a global, `std::vector`, or captured lambda. Close that gap with ASan + stress harnesses.

### 2. Clang Thread Safety Analysis (`-Wthread-safety`)
- **Wrap `std::shared_mutex` in a thin `CAPABILITY("mutex")` layer:** Even with `-D_LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS`, `libc++` annotates `std::mutex`, `lock_guard`, and `scoped_lock`, but **does NOT annotate `std::unique_lock` or `std::shared_lock`** (verified on Apple Clang 21 and Homebrew LLVM 23), and `std::mutex` lacks `operator!()` for `-Wthread-safety-negative`.
- **Declare lock order and negative capabilities:** Use `ACQUIRED_BEFORE(mu2)` to prove lock-order inversions at compile time, and `REQUIRES(!mu_)` with `-Wthread-safety-negative` to catch self-deadlock on re-entrant paths.
- **Prove rejections with `-Xclang -verify`:** Maintain a `.verify.cpp` negative suite asserting `expected-warning` for unguarded reads/writes, missing unlocks, double locks, lock inversions, escaping references/pointers, and unannotated lambdas under locks.

### 3. TSan & ASan Separation — Never Rely on Only One Build
- **TSan and ASan are mutually exclusive in one binary:** `-fsanitize=address,thread` is rejected at compile time. Always run **two separate binaries**—TSan catches concurrent data races and lock-order inversions (`exitcode=66`), while ASan catches sequential and reclamation **heap-use-after-free** even when a happens-before edge hides the UAF from TSan.
- **Watch TSan's standalone `std::atomic_thread_fence` blind spot:** TSan does **not** track synchronization through standalone `std::atomic_thread_fence(release/acquire)` paired with `relaxed` atomics—it emits false-positive data races (verified on Apple Clang 21 and LLVM 23). Prefer acquire/release atomic ops, or annotate fences with `__tsan_release`/`__tsan_acquire` under `__has_feature(thread_sanitizer)`.
- **Amplify reclamation UAFs under ASan:** Pass `ASAN_OPTIONS=quarantine_size_mb=64:detect_stack_use_after_return=1` so freed nodes stay poisoned longer; on macOS (where Apple Clang omits LSan), pair with `MallocStackLogging=1 /usr/bin/leaks --atExit`.

### 4. Lock-Free Stress Harnesses & Model Checking (`CP.9`, Pöter §4.2)
- **Design harnesses to break reclamation, not just run loops:** Synchronize thread starts with `std::latch`, inject `yield()` perturbations between pointer load and dereference, pin a **stalled reader** for the entire writer burst, and run **short-lived thread churn** to exercise orphan adoption.
- **Assert quantitative invariants on shutdown:** Verify `live_nodes == 0` (exact ctor/dtor balance) and `peak_retired <= bound` (proving bounded memory under a stalled reader). Document happens-before chains (`sb`, `sw`, `hb`, `mo`) on relaxed atomics per Pöter §4.2.
- **Escalate subtle memory-ordering proofs to stateless model checkers:** TSan only inspects schedules that occur at runtime; for weak-memory (`acquire`/`release`/`relaxed`) interleaving proofs, evaluate Relacy, CDSChecker, or GenMC (external tools; not bundled/verified in this workspace).

## Build & Verification Commands

```sh
# 1. All-in-one concurrency sanitizer runner (Clang TSA + ASan/UBSan + TSan + optional macOS leaks)
./skills/cpp-concurrency-verification-and-thread-safety-analysis/scripts/run_concurrency_sanitizers.sh test.cpp

# 2. Negative Clang TSA proof (-Xclang -verify)
clang++ -std=c++23 -fsyntax-only -Xclang -verify -Wthread-safety -Wthread-safety-beta \
  -Wthread-safety-negative -Wthread-safety-pointer tsa_negative.verify.cpp

# 3. End-of-slice workspace memory & safety gate (required before declaring a slice complete)
./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed
```

## References
- [Rust Concurrency Parity & Clang Thread Safety Annotations](./references/rust-parity-and-clang-thread-safety-annotations.md) — Honest Rust-to-C++ parity table, full Clang TSA attribute reference, `_LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS` empirical findings, `Guarded<T>` + `Send`/`ThreadConfined` code, and `-Xclang -verify` negative tests.
- [TSan, ASan & Stress Harnesses for Lock-Free Code](./references/tsan-asan-stress-harnesses-for-lock-free-code.md) — `TSAN_OPTIONS` / `ASAN_OPTIONS`, TSan fence blind spot + `__tsan_acquire`/`__tsan_release`, deterministic UAF negative demo, fixed hazard-pointer stress harness, model-checking notes, and `check_slice_memory.sh` handoff.
