---
name: cpp-lock-free-algorithms-and-aba-prevention
description: >-
  Guides C++20/23 lock-free algorithm design and ABA prevention: blocking vs.
  obstruction-/lock-/wait-free progress, linearizability, CP.100-CP.111,
  compare_exchange_weak CAS loops with exponential backoff, ABA interleavings,
  low-bit marked pointers (vs. ARM TBI/MTE & x86 LA57 hazards), 16-byte tagged
  DWCAS (CASP/CMPXCHG16B), Treiber stack, Michael-Scott queue, Harris-Michael
  list logical deletion, Vyukov bounded MPMC queue, Chase-Lev deque, race-free
  atomic-word seqlocks, Left-Right wait-free readers, and DCLP -> static /
  std::call_once. Use when writing or auditing lock-free C++.
---

# C++20/23 Lock-Free Algorithms & ABA Prevention

Definitive non-blocking algorithm design and ABA-prevention guide distilled from **Manuel Pöter's TU Wien thesis *Effective Memory Reclamation for Lock-Free Data Structures in C++* (§1.1, §2.1, §4.1.3, §4.5)**, **xenium**, **ISO C++ Core Guidelines (`CP.100`–`CP.111`)**, **Herlihy & Shavit's *The Art of Multiprocessor Programming***, **Boehm (MSPC 2012)**, and **Vyukov / Chase-Lev / Michael-Scott / Harris-Michael** literature.

> **Scope Distinction:** Use **`cpp-lock-free-algorithms-and-aba-prevention`** to design and verify lock-free algorithms, CAS loops, ABA defenses, bounded queues, seqlocks, Left-Right, and `CP.110`/`CP.111` init patterns (treating node reclamation as a pluggable dependency). Use **`cpp-concurrency-atomics-and-coroutines`** for `<atomic>`/`memory_order` basics, locks, and coroutines; **`cpp-safe-memory-reclamation-schemes`** for choosing/implementing SMR (HP, EBR, QSBR, Stamp-it); **`cpp-hazard-pointers-and-rcu`** for C++26 `<hazard_pointer>`/`<rcu>` application APIs; **`cpp-concurrency-verification-and-thread-safety-analysis`** for Clang TSA and stress verification; and **`cpp-real-time-audio-streaming`** for wait-free SPSC rings.

## High-Priority Lock-Free & ABA Prevention Rules

### 1. Progress Guarantees, Linearizability & Core Guidelines Discipline (`CP.100`–`CP.102`)
- **Do not hand-roll lock-free code unless profiling proves lock contention or real-time progress demands it (`CP.100`–`CP.102`):** Prefer a vetted library or a bounded array structure (e.g., Vyukov MPMC) that eliminates dynamic node reclamation entirely.
- **Name the exact progress guarantee per operation:** *Lock-free* guarantees system-wide progress (some thread finishes in finite steps; individual threads may starve); *wait-free* guarantees every thread finishes in bounded steps; *obstruction-free* guarantees progress only in isolation. A single spinning loop or `std::mutex` makes an operation **blocking** even if it uses atomics.
- **Identify the linearization point of every operation:** Every concurrent execution must appear equivalent to a sequential history where each operation takes effect atomically at one step (typically the winning CAS or release-store) between its invocation and response.

### 2. CAS-Loop Idioms, ABA Prevention & Marked/Tagged Pointers
- **Use `compare_exchange_weak` inside loops with asymmetric memory ordering:** `compare_exchange_weak` avoids redundant LL/SC retry loops on ARM64 and **overwrites `expected` on failure**—never reload `expected` manually on failure unless you also need to re-traverse. Add bounded exponential backoff (`cpu_relax()` → `yield()`) after failed CAS to avoid cache-line ping-pong.
- **Tagging fixes ABA *only*, never Use-After-Free:** Incrementing a 64-bit version counter in a 16-byte `alignas(16)` DWCAS struct (`static_assert(std::atomic<TaggedPtr>::is_always_lock_free)`) stops a recycled address from matching a stale snapshot, but a concurrent reader still dereferences `old.ptr->next` before CAS—which requires a permanent node pool or Safe Memory Reclamation (SMR).
- **Steal low alignment bits, NEVER high virtual-address bits:** Low-bit `MarkedPtr<T, Bits>` (Pöter §4.1.3) relies on `alignof(T) >= (1 << Bits)` and works on 32/64-bit, Intel LA57 (57-bit VA), and ARM64 TBI/MTE/PAC. Check `alignof(T)` inside a member body—not at class scope—so incomplete node types can embed `std::atomic<MarkedPtr<Node, 1>>`.

### 3. Classic Lock-Free Queues, Lists, Bounded Buffers & Work-Stealing Deques
- **Prefer bounded sequence-numbered ring buffers when capacity is known:** Vyukov's MPMC queue replaces node pointers with per-cell monotonic `std::atomic<size_t>` sequence counters—requiring **zero reclamation** and suffering **zero ABA**. Note that a stalled producer between ticket claim and `seq.store(pos + 1, release)` blocks consumers on that slot (strictly *blocking*, though practically lock-free without preemption).
- **Use two-phase logical deletion for lock-free linked lists (Harris-Michael, thesis §4.5.1):** Mark `victim->next`'s low bit *before* physically unlinking `victim` from `pred->next`; any concurrent insert after `victim` sees the mark and retries, preventing lost insertions.
- **Help lagging pointers in Michael-Scott queues (§4.5.2) and respect `seq_cst` in Chase-Lev deques:** Both `enqueue` and `try_dequeue` must advance a lagging `tail` (`t->next != nullptr`) to preserve lock-freedom. In Chase-Lev `try_pop`, a `seq_cst` fence/exchange between storing `bottom - 1` and loading `top` is mandatory on weak architectures (ARM64/POWER) to prevent losing the last item to a concurrent thief.

### 4. Seqlocks, Left-Right & Double-Checked Initialization (`CP.110`, `CP.111`)
- **Textbook seqlocks with plain struct payloads are Undefined Behavior (data race):** Even when the reader discards torn copies, racing plain reads against plain writes is a C++ data race (`TSan` flags it). Store the payload as an array of `std::atomic<std::uint64_t>` words (size rounded **up**: `(sizeof(T) + 7) / 8`), copy via `std::memcpy`, and fence with `atomic_thread_fence(acquire/release)` (Boehm, MSPC 2012).
- **Reach for Left-Right when readers must be wait-free over arbitrary containers:** Maintaining two full replicas (e.g., `xenium::left_right<std::map<...>>`) gives population-oblivious wait-free reads; writers serialize and apply every deterministic, side-effect-free mutation **twice**.
- **Never hand-roll DCLP for one-time initialization (`CP.110`):** Use a function-local `static` (thread-safe since C++11) or `std::call_once`. Only when you genuinely need a resettable/custom DCLP (`CP.111`), use `std::atomic<T*>` with `acquire` fast path, `relaxed` re-check under the mutex, and `release` publication—never `volatile`.

## Build & Verification Commands

```sh
# 1. Verify ASan + UBSan (memory safety, alignment, object lifetimes) on Apple Clang / LLVM
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror -fno-omit-frame-pointer -fsanitize=address,undefined prog.cpp -o prog_asan && ./prog_asan

# 2. Verify ThreadSanitizer (data races, memory-order bugs; on x86-64 add -mcx16 for 16-byte DWCAS)
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror -fsanitize=thread prog.cpp -o prog_tsan && ./prog_tsan
```

## References
- [Progress Guarantees, CAS Loops, ABA Prevention & Tagged Treiber Stack](./references/progress-guarantees-cas-loops-and-aba.md) — Progress hierarchy, linearizability, `CP.100`–`CP.102`, ABA mitigation matrix, low-bit `MarkedPtr`, and compile-verified DWCAS Treiber stack.
- [Lock-Free Queues, Lists, Bounded Buffers & Work-Stealing Deques](./references/lock-free-queues-lists-and-bounded-buffers.md) — Michael-Scott queue (§4.5.2), Harris-Michael list (§4.5.1), compile-verified Vyukov bounded MPMC queue, Chase-Lev deque memory ordering, and Ramalhete/Nikolaev queues.
- [Seqlocks, Left-Right & Double-Checked Initialization (`CP.110`–`CP.111`)](./references/seqlocks-left-right-and-double-checked-init.md) — Boehm's race-free atomic-word seqlock (vs. `xenium::seqlock` truncation trap), `xenium::left_right`, and `CP.110`/`CP.111` compile-verified patterns.
