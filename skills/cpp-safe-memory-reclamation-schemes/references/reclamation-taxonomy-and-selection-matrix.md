# Reclamation Taxonomy, Selection Matrix & Pöter Thesis Empirical Findings

Distilled from **Manuel Pöter, *Effective Memory Reclamation for Lock-Free Data Structures in C++* (TU Wien, 2018), Ch. 1.2, Ch. 2 (§2.1–§2.17), Ch. 5 (§5.1–§5.7), and Ch. 6**, plus **Michael (2004)**, **Fraser (2004)**, **Hart et al. (2007)**, **Brown (2015)**, and **Balmau et al. (2016)**.

## 1. Logical Removal vs. Physical Reclamation (Thesis §1.2, §4.2)

In a lock-free container, removing a node is a **two-phase lifecycle**:
1. **Logical removal (unlinking):** An atomic CAS detaches the node from every shared root (or marks its `next` pointer in a Harris-Michael list so traversals skip it). After this linearization point, **no new reader** can discover the node, but readers that already loaded its address may still dereference it.
2. **Physical reclamation (destruction + deallocation):** The node's destructor runs and its memory returns to the allocator **only after** the reclamation scheme proves that no concurrent thread can still hold a reference—and establishes a C++ `happens-before` edge from every reader's last access to the destructor (§4.2).

**Why automatic GC is not a drop-in substitute (§1.3):** Tracing collectors in managed runtimes do not provide lock-free collector progress over the entire heap; in native C++ without a stop-the-world runtime, SMR schemes provide explicit, deterministic deferral.

## 2. Scheme Taxonomy (Thesis Ch. 2)

| Family | Schemes | Core Mechanism | Primary Weakness |
| :--- | :--- | :--- | :--- |
| **Quiescent / Epoch** | **QSBR** (§2.7), **EBR** (§2.8), **NEBR** (§2.9), **DEBRA** (§2.15), **Stamp-it** (§2.17) | Grace periods: reclaim nodes retired before every active thread passed a quiescent state, observed a newer global epoch, or exited an older stamped critical region. | **Not robust to stalled threads:** one preempted/blocked reader freezes reclamation indefinitely (unbounded memory). DEBRA+ (§2.15) adds POSIX-signal neutralization ($O(mn^2)$ bound) at the cost of OS coupling and non-local `siglongjmp` recovery. |
| **Pointer / Era Reservation** | **Hazard Pointers / HPBR** (§2.4), **Hazard Eras (HE)** (xenium), **Pass-the-Buck (PTB)** (§2.5) | Threads explicitly announce either the exact node address (HPBR/PTB) or the current global era (HE) in single-writer multi-reader slots before dereferencing. | **Per-node store-load barrier** on every protected step; static HPBR requires knowing max simultaneous hazards $K$ per op and has $O(p^2 K)$ worst-case unreclaimed nodes (§2.4, §5.7). Dynamic HP breaks $O(1)$ amortized time and strict bounds. |
| **Reference Counting** | **LFRC** (§2.1), **WFRC** (§2.2), **Generic LFRC** (§2.3), **Beware & Cleanup** (§2.6) | Embed an atomic reference count per node; reclaim immediately when count drops to 0. | **Severe cache-line ping-pong** on read-only traversals; leaks cycles; Valois LFRC requires a type-specific internal free-list (cannot return memory to OS); Detlefs Generic LFRC requires hardware **DCAS** (unavailable on mainstream CPUs). |
| **Hybrid / OS / HTM** | **Drop-the-Anchor (DTA)** (§2.10), **StackTrack** (§2.11), **ThreadScan** (§2.12), **Optimistic Access / AOA** (§2.13–§2.14), **QSense** (§2.16) | Combine fast paths with fallback/OS/HTM: DTA places HPs every $c$ nodes + wait-free freezing; StackTrack uses HTM with HP fallback; ThreadScan uses POSIX signals to scan thread stacks; QSense uses QSBR fast path + Cadence HP fallback via rooster context switches. | High complexity, data-structure coupling (DTA/AOA), hardware/OS dependencies (HTM/POSIX signals), or **ISO C++ UB** (Optimistic Access reads freed memory -> formal data race, §2.13). |

### Notable Trade-Offs Inside Each Family (Thesis §2.2–§2.16)
- **Pass-the-Buck (§2.5) vs. HPBR (§2.4):** PTB solves Herlihy's Repeat Offender Problem with value progress via hand-offs, but requires CAS (vs. HPBR's atomic loads/stores) and lacks HPBR's $O(1)$ amortized reclamation bound.
- **Beware & Cleanup (§2.6) vs. WFRC (§2.2):** Beware & Cleanup combines HPs for local links with refcounts for internal links to bound memory, but requires a data-structure-specific cleanup function. Sundell's WFRC achieves wait-freedom via announcement pools and round-robin helping, but fixes the thread count upfront.
- **Drop-the-Anchor (§2.10) & StackTrack (§2.11):** DTA reduces HP frequency by $1/c$ on singly-linked lists using wait-free node freezing on suspected thread crashes; StackTrack wraps traversals in Intel Haswell HTM transactions and falls back to HPs on aborts.
- **ThreadScan (§2.12) & QSense (§2.16):** ThreadScan distributes stack/register scanning via POSIX signal handlers (forbids pointer hiding/XOR-lists); QSense runs QSBR on the fast path and falls back to Cadence (rooster background threads forcing context-switch memory barriers within bounded period $T$) when a stalled thread inflates the retire buffer.
- **Dynamic Hazard Pointers trap (§2.4):** Removing the compile-time $K$ cap by growing hazard segments dynamically destroys **both** HPBR's $O(1)$ amortized scan time and its strict upper bound on unreclaimed nodes.

## 3. Production Selection Matrix

| Dimension | QSBR | EBR / NEBR | DEBRA | Stamp-it | Hazard Pointers (HPBR) | Hazard Eras (HE) | LFRC |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Read/traversal overhead** | Near-zero | Low (1 fence / region) | Low ($O(1)$ inc. scan) | Low w/ `region_guard`; high per-guard | High (1 `seq_cst` fence / node) | Med–High (fence on era change) | Very High (RMW per node) |
| **Stalled-thread robust?** | No | No | No (Yes in DEBRA+) | No | **Yes** | **Yes** | **Yes** (acyclic) |
| **Unreclaimed memory bound** | Unbounded | Unbounded | Unbounded (DEBRA+: $O(mn^2)$) | Unbounded | **$O(p^2 K)$** static; $p(R+K)$ | **$O(p^2 K)$** static | Immediate (0 delay, no OS return) |
| **Tail latency / pauses** | Low (fuzzy barrier) | $O(p)$ scan spikes | **$O(1)$ per enter** | **$O(1)$ uncontended**; $O(n+m)$ reclaim | $O(H \log H)$ scan every $R$ retires | $O(H)$ scan every $R$ retires | Immediate free-list push |
| **Requires quiescent points?** | **Yes** (app loop) | Scoped region | Scoped region | Scoped region | **No** | **No** | **No** |
| **Long-traversal sensitivity** | Insensitive | Insensitive | Insensitive | Insensitive | **Degrades linearly** | Moderate (reuses era) | **Collapses** (§5.5) |
| **Thread churn handling** | Orphan adopt | Orphan adopt | Orphan adopt | Global retire list | Orphan adopt | Orphan adopt | None needed |
| **Standard / Library** | C++26 `<rcu>`, `liburcu`, `xenium` | `xenium`, `crossbeam-epoch` | `xenium` | `xenium` | C++26 `<hazard_pointer>`, `folly`, `xenium` | `xenium` | `xenium` |

## 4. Pöter Thesis Ch. 5–6 Empirical Takeaways (48–512 Hardware Threads)

Pöter evaluated LFRC, HPBR, EBR, NEBR, QSBR, and Stamp-it across four architectures—**AMD (48T)**, **Intel (160T)**, **Xeon Phi (244T)**, and **SPARC (512T)**—on Queue, List, and HashMap workloads (§5.1–§5.7, §6.1):

- **LFRC collapses on read-heavy lists (§5.1, §5.5):** Updating an embedded refcount on every visited node causes severe cache-line contention under 32+ threads. Padding the refcount away from payload and adding a 20-entry thread-local free-list helps on Intel/Xeon Phi, but LFRC remains uncompetitive on traversals (though it can win on Queue on SPARC/Xeon Phi where internal free-list reuse avoids allocator contention, §5.6).
- **HPBR's per-node cost and $O(p^2 K)$ backlog hurt at scale (§5.5, §5.7):** On read-only lists with 32 threads, HPBR's per-node fence overhead is significant on AMD/Intel. Worse, because $R = H + \Omega(H)$ implies up to $pH = p^2 K$ unreclaimed nodes, HPBR accumulated millions of unreclaimed nodes at 512 SPARC threads—driving memory pressure and degrading HashMap throughput.
- **QSBR fails on update-heavy HashMap workloads (§5.6, §5.7):** Without frequent quiescent states across all threads, QSBR's unreclaimed node count grew monotonically on all four architectures, causing severe performance degradation.
- **NEBR can underperform EBR at >128 threads (§5.6):** Extending critical regions reduces fence frequency, but on SPARC (>128 threads) longer regions caused more failed global-epoch advance attempts than EBR.
- **Reclamation efficiency directly drives throughput—and exposes allocator bottlenecks (§5.6, §5.7, §6.1):** On 512-thread SPARC HashMap, Stamp-it and LFRC outperformed HPBR/EBR/NEBR by up to ~4000× because Stamp-it hands un-reclaimed chunks to a global list drained by the lagging thread, keeping memory pressure low. However, Stamp-it's 5–30× higher cross-thread reclamation rate triggered 20–250× sporadic stalls in Solaris `libumem` and `Hoard` (>200 threads); switching to **`jemalloc`** eliminated the stalls (§5.6).

## 5. Scheme Selection Decision Tree

- **Do untrusted, preempted, or I/O-blocking threads hold guards indefinitely (or is strict memory bounding mandatory)?**
  - **Yes ->** Do you traverse long linked lists or have dynamic guard counts?
    - **Short fixed-$K$ ops (stacks, queues, config pointers):** **Hazard Pointers** (`xenium::reclamation::hazard_pointer`, `folly::hazptr`, or C++26 `<hazard_pointer>`).
    - **Moderate traversals with bounded $K$:** **Hazard Eras** (`xenium::reclamation::hazard_eras`)—avoids per-node fence when era is unchanged.
  - **No (all participating threads execute bounded non-blocking operations and periodically exit regions):**
    - **Can your application/worker loop explicitly mark quiescent states?**
      - **Yes, read-mostly workloads:** **QSBR / RCU** (`liburcu`, `xenium::reclamation::quiescent_state_based`, C++26 `<rcu>`).
    - **Need library-encapsulated critical regions without caller cooperation?**
      - **Low–moderate thread counts, predictable $O(1)$ enter:** **DEBRA** (`xenium::reclamation::debra`) or **NEBR** (with `region_guard` batching).
      - **High thread counts (100+ threads) with heavy churn & memory pressure:** **Stamp-it** (`xenium::reclamation::stamp_it`) paired with a cross-thread-friendly allocator (`jemalloc` / `mimalloc`) and `region_guard`.

## 6. Compile-Verified Memory-Bound Comparator

Verified on Apple Clang 21 and Homebrew LLVM 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror -fsanitize=address,undefined`):

```cpp
// Compile-verified reclamation memory-bound & amortization calculator (Pöter thesis §2.4, §2.8, §2.15, §5.7).
#include <cassert>
#include <cstddef>
#include <cstdio>

struct SchemeMetrics {
  const char* name;
  std::size_t max_unreclaimed;  // 0 == unbounded under a stalled reader
  bool stalled_reader_safe;
};

constexpr SchemeMetrics hp_bounds(std::size_t threads, std::size_t k_per_thread, std::size_t alpha = 2) noexcept {
  const std::size_t h = threads * k_per_thread;
  const std::size_t r = alpha * h;  // R = H + Omega(H) for O(1) amortized scan (Michael 2004, thesis §2.4)
  return {"HPBR (static K)", threads * r + h, true};  // O(p^2 * K) worst-case unreclaimed nodes
}

constexpr SchemeMetrics ebr_bounds() noexcept {
  return {"EBR / NEBR / QSBR / Stamp-it", 0, false};  // unbounded if a reader stalls in a critical region
}

constexpr SchemeMetrics debra_plus_bounds(std::size_t threads, std::size_t max_removed_per_op) noexcept {
  // Brown 2015 / thesis §2.15: signal neutralization bounds unreclaimed nodes to O(m * n^2).
  return {"DEBRA+ (POSIX signals)", max_removed_per_op * threads * threads, true};
}

int main() {
  constexpr auto hp_16 = hp_bounds(16, 2);
  constexpr auto hp_512 = hp_bounds(512, 2);
  constexpr auto ebr = ebr_bounds();
  constexpr auto dp_512 = debra_plus_bounds(512, 2);

  static_assert(hp_16.stalled_reader_safe && hp_16.max_unreclaimed == 16 * 64 + 32);
  static_assert(hp_512.max_unreclaimed == 512 * 2048 + 1024);  // > 1M nodes at 512 threads!
  static_assert(!ebr.stalled_reader_safe && ebr.max_unreclaimed == 0);
  static_assert(dp_512.stalled_reader_safe && dp_512.max_unreclaimed == 2 * 512 * 512);

  std::printf("HPBR  16T (K=2): <= %zu unreclaimed\n", hp_16.max_unreclaimed);
  std::printf("HPBR 512T (K=2): <= %zu unreclaimed (O(p^2 K) thesis §5.7)\n", hp_512.max_unreclaimed);
  std::printf("DEBRA+ 512T (m=2): <= %zu unreclaimed\n", dp_512.max_unreclaimed);
  assert(hp_512.max_unreclaimed > 1'000'000);
}
```
