---
name: cpp-safe-memory-reclamation-schemes
description: >-
  Guides library-author selection, implementation, and integration of safe memory
  reclamation (SMR) for C++20/23 lock-free data structures: logical removal vs
  physical reclamation, QSBR, EBR, NEBR, DEBRA/DEBRA+, Stamp-it, Hazard Pointers
  (HPBR), Hazard Eras, Pass-the-Buck, LFRC, and hybrid schemes (DTA, StackTrack,
  ThreadScan, QSense); stalled-thread robustness, O(p^2 K) memory bounds,
  thread_block_list & orphan adoption, Pöter thesis benchmarks, and xenium's
  Robison-style concurrent_ptr/guard_ptr/region_guard interface. Use when
  choosing, building, or integrating a lock-free memory reclaimer in C++.
---

# C++20/23 Safe Memory Reclamation Schemes

Library-author guide to choosing, implementing, and integrating concurrent safe memory reclamation (SMR) schemes, distilled from **Manuel Pöter's *Effective Memory Reclamation for Lock-Free Data Structures in C++* (TU Wien, 2018, Ch. 2, 4, 5, 6)**, **Michael (2004, Hazard Pointers)**, **Fraser (2004, EBR)**, **Hart et al. (2007, NEBR)**, **Brown (2015, DEBRA/DEBRA+)**, **Robison (N3712)**, and **`xenium` (`refs/xenium`)**.

> **Scope Distinction:** Use **`cpp-safe-memory-reclamation-schemes`** for library-author scheme selection, internals, memory bounds, and `xenium` reclaimer integration. Use **`cpp-lock-free-algorithms-and-aba-prevention`** for lock-free container algorithms and ABA mechanics, **`cpp-hazard-pointers-and-rcu`** for C++26 `<hazard_pointer>` / `<rcu>` application-level APIs and polyfills, **`cpp-concurrency-verification-and-thread-safety-analysis`** for TSan/ASan stress harnesses and Rust-parity proofs, **`cpp-concurrency-atomics-and-coroutines`** for `<atomic>`/`<thread>` fundamentals, **`cpp-raii-move-semantics-and-smart-pointers`** for single-owner RAII, and **`cpp-performance-and-low-level-memory`** for allocators and cache tuning.

## High-Priority Safe Memory Reclamation Rules

### 1. Separate Logical Removal from Physical Reclamation (Thesis §1.2, §4.2)
- **NEVER `delete` a node immediately after unlinking it from a lock-free root:** Concurrent readers may already hold raw pointers to it; freeing it causes instant UAF or ABA corruption. Always **logically unlink first**, then call `retire()` / `guard.reclaim()` to defer destruction until no reader can access it.
- **Require a happens-before edge from every reader's `reset()` to physical `delete` (§4.2):** Under the C++ memory model, reclamation is only data-race-free if every prior read/write on a node happens-before its destructor and deallocation—relying on relaxed stores without a matching fence or `seq_cst` ordering is UB.
- **Ban Optimistic Access in ISO C++ (§2.13):** Reading already-reclaimed memory and validating afterward is a formal C++ data race (UB) even if a custom allocator never unmaps pages.

### 2. Match Scheme Family to Stalled-Thread & Memory-Bound Requirements (Thesis Ch. 2, §5.7)
- **Epoch/Quiescent schemes (EBR, NEBR, DEBRA, QSBR, Stamp-it) have ZERO per-node traversal fences, but ONE stalled reader blocks ALL reclamation:** A thread preempted, blocked on I/O, or stuck in a critical region freezes the global epoch/stamp, causing **unbounded** retired-node memory growth until it exits (unless neutralized via POSIX signals in DEBRA+ or QSense fallback).
- **Pointer/Era reservation schemes (Hazard Pointers, Hazard Eras) bound unreclaimed memory even under thread crashes:** A stalled thread pins at most $K$ protected nodes plus its own retire list ($R$). However, per-node `load -> store -> revalidate` incurs a `seq_cst` store-load barrier on every traversal step, and static-threshold HPBR's worst-case unreclaimed count scales quadratically as $O(p^2 K)$ (§2.4, §5.7).
- **Avoid Lock-Free Reference Counting (LFRC) on read-heavy traversals (§2.1, §5.1, §5.5):** Incrementing/decrementing an embedded counter dirties the node's cache line on every read (catastrophic cache-line ping-pong under 32+ threads), leaks cycles, and cannot return memory to the OS without DCAS.

### 3. Enforce Store-Load Ordering, Scan Amortization & Orphan Adoption (Thesis §4.3–§4.4)
- **Hazard Pointers require a `seq_cst` store-load order between hazard publication and source revalidation (§4.4.2):** On x86-TSO and ARM64, a `release` store followed by an `acquire` load CAN reorder—allowing a reclaimer to miss the hazard and free the node mid-read! Use `memory_order_seq_cst` (or `atomic_thread_fence(seq_cst)`) on both `protect()` and `scan()`.
- **Amortize HP scans with $R = H + \Omega(H)$ (§2.4):** Scanning all $H = pK$ hazard slots on every `retire()` is $O(H)$ per node; batching until a thread's retire list reaches $R \ge 2H$ yields $O(1)$ amortized reclamation time.
- **Adopt orphans BEFORE gathering hazards and NEVER free `thread_block_list` nodes (§4.3.1):** When a thread exits with un-reclaimable nodes, hand them to a global orphan list (`xenium/reclamation/detail/orphan.hpp`) and mark its control block reusable—never `delete` control-block nodes while other threads traverse `thread_block_list`.
- **Beware static-destruction order with `thread_local` reclaimers:** Ensure worker threads join and global/container roots destroy **before** reclaimer domains or `thread_local` control blocks tear down, or orphan reclamation will touch destroyed globals.

### 4. Decouple Containers via Robison's Generic Reclaimer Interface (`xenium`, Thesis §4.1)
- **Parameterize lock-free containers on a `Reclaimer` policy (`xenium::policy::reclaimer<R>`):** Derive nodes from `R::enable_concurrent_ptr<Node, MarkBits, Deleter>` (embeds `deletable_object` intrusive links and zero-size empty deleters), store shared links in `R::concurrent_ptr<Node>`, protect reads with `R::guard_ptr`, and hoist `R::region_guard` around batched operations to amortize EBR/NEBR/Stamp-it region entry.
- **NEVER move a `guard_ptr` across threads (`doc/reclamation.md`):** Move operations assume same-thread thread-local state; use `acquire_if_equal()` instead of `acquire()` in wait-free loops where unbounded retries are forbidden.

## Build & Verification Commands

```sh
# 1. Verify standalone EBR / HP implementations (ASan+UBSan and TSan; Apple Clang 21 / LLVM 23)
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror -fno-omit-frame-pointer -fsanitize=address,undefined ebr.cpp -o ebr_asan && ./ebr_asan
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror -fsanitize=thread ebr.cpp -o ebr_tsan && ./ebr_tsan

# 2. Verify xenium integration (-std=c++20 avoids C++23 std::aligned_storage deprecation; UBSan needs HP null-this supp)
clang++ -std=c++20 -O1 -g -Wall -Wextra -Wpedantic -Werror -fsanitize=thread -isystem refs/xenium xen_stack.cpp -o xs_tsan && ./xs_tsan
UBSAN_OPTIONS=suppressions=ubsan.supp ./xs_asan   # ubsan.supp: null:xenium/reclamation/impl/hazard_pointer.hpp
```

## References
- [Reclamation Taxonomy, Selection Matrix & Pöter Thesis Empirical Findings](./references/reclamation-taxonomy-and-selection-matrix.md) — Logical vs. physical deletion, 15+ scheme taxonomy, full comparison matrix, Ch. 5–6 multi-architecture benchmark takeaways, and selection decision tree.
- [Epoch, QSBR, Hazard Pointer & Stamp-it Internals](./references/epoch-qsbr-and-hazard-pointer-internals.md) — Global epochs & 3 limbo lists, load-publish-revalidate fences, Hazard Eras, Stamp-it, LFRC, `thread_block_list` / `orphan.hpp`, static-destruction traps, and compile-verified EBR & HP implementations.
- [`xenium` Robison-Style Reclaimer Interface & Integration](./references/xenium-reclaimer-interface-and-integration.md) — `enable_concurrent_ptr`, `deletable_object`, `marked_ptr`, `concurrent_ptr`, `guard_ptr`, `region_guard`, `xenium::policy` knobs, compiler/UBSan notes, and a compile-verified multi-reclaimer container.
