# `DES` Event Queues, Little's Law, `MTBF`/`(s, S)` & `RCPSP`/`VRPTW` Heuristics

## 1. Future Event List (`FEL`) Data Structures & Deterministic Tie-Breaking

| `FEL` Structure | Hold Complexity | Cache & Skew Behavior | Production Routing Guidance |
| :--- | :--- | :--- | :--- |
| **Contiguous 4-Ary Flat Heap** | $O(\log_4 N)$ worst-case | 4 child keys fit in one 64B cache line; halves sift-down height vs. binary heap | **Default choice** for $N \le 5 \times 10^4$ and any multi-scale or bursty industrial/network DES! |
| **Brown (1988) Calendar Queue** | $O(1)$ amortized (stationary) | Direct-mapped time buckets of width $\delta \approx \overline{\Delta t}$ | Use for $N > 10^4$ stationary arrival streams; **degrades to $O(N)$** on bimodal timestamps! |
| **Multi-Rung Ladder Queue** | $O(1)$ amortized (skewed) | Splits dense buckets recursively across top/middle/bottom rungs | Upgrade from Calendar Queue when microsecond bursts mix with multi-day breakdown horizons. |
| `std::set` / Pointer Splay Tree | $O(\log N)$ | Pointer chasing + per-event allocator churn (**3–5x slower** than flat 4-ary heap) | **Avoid** in hot DES loops unless O(1) arbitrary handle cancellation without lazy tombstones is required. |

> **Why `(timestamp)`-only comparison is a simulation bug:** Heap sift-up/sift-down is **not stable**. If a machine finishes a job at `t = 480.0` and a new customer arrives at `t = 480.0`, comparing `time` alone lets heap geometry flip whether the server looks busy or idle across platforms or compiler flags! Always compare `(time, priority, seq_id)` so resource-releasing events (`RepairComplete`, `Departure`) execute strictly before resource-acquiring events (`Arrival`).

### Compile-Verified 4-Ary `FEL` Heap, Warmup Little's Law & `(s, S)` Inventory Tracker

```cpp
#include <algorithm>
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <tuple>
#include <vector>

enum class EventPriority : std::uint8_t {
    RepairComplete = 0, // Release repaired machine BEFORE simultaneous arrivals test availability
    Departure = 1,      // Complete finishing job BEFORE simultaneous arrivals balk/queue
    Breakdown = 2,
    InventoryDelivery = 3,
    Arrival = 4
};

struct DesEvent {
    double time = 0.0;
    EventPriority priority = EventPriority::Arrival;
    std::uint64_t seq_id = 0; // Monotonic tie-breaker guarantees 100% bit-reproducible order
    std::uint32_t entity_id = 0;

    [[nodiscard]] constexpr bool operator<(const DesEvent& o) const noexcept {
        return std::tie(time, priority, seq_id) < std::tie(o.time, o.priority, o.seq_id);
    }
};

class QuaternaryEventHeap {
public:
    void reserve(std::size_t cap) { buf_.reserve(cap); }
    [[nodiscard]] bool empty() const noexcept { return buf_.empty(); }
    [[nodiscard]] std::size_t size() const noexcept { return buf_.size(); }

    void push(DesEvent ev) {
        std::size_t idx = buf_.size();
        buf_.push_back(ev);
        while (idx > 0u) {
            const std::size_t parent = (idx - 1u) >> 2u;
            if (!(ev < buf_[parent])) break;
            buf_[idx] = buf_[parent];
            idx = parent;
        }
        buf_[idx] = ev;
    }

    [[nodiscard]] DesEvent pop() noexcept {
        assert(!buf_.empty());
        const DesEvent top = buf_.front();
        const DesEvent last = buf_.back();
        buf_.pop_back();
        if (buf_.empty()) return top;

        std::size_t idx = 0u;
        const std::size_t n = buf_.size();
        while (true) {
            const std::size_t first_child = (idx << 2u) + 1u;
            if (first_child >= n) break;
            const std::size_t end_child = std::min(first_child + 4u, n);
            std::size_t min_child = first_child;
            for (std::size_t c = first_child + 1u; c < end_child; ++c) {
                if (buf_[c] < buf_[min_child]) min_child = c;
            }
            if (!(buf_[min_child] < last)) break;
            buf_[idx] = buf_[min_child];
            idx = min_child;
        }
        buf_[idx] = last;
        return top;
    }

private:
    std::vector<DesEvent> buf_;
};

// Tracks post-warmup time-weighted Little's Law (L == lambda_eff * W) and (s, S) Inventory Position
struct QueueConservationTracker {
    double last_t = 0.0;
    double warmup_t = 0.0;
    double area_in_system = 0.0; // Integral_{warmup_t}^{T} N(t) dt
    double total_sojourn = 0.0;
    std::size_t completions = 0;
    std::size_t n_in_system = 0;

    void advance_to(double t_now) noexcept {
        if (t_now > warmup_t) {
            const double t0 = std::max(last_t, warmup_t);
            if (t_now > t0) area_in_system += static_cast<double>(n_in_system) * (t_now - t0);
        }
        last_t = t_now;
    }

    // MANDATORY (s, S) rule: trigger on Inventory Position (on_hand + on_order - backorders)!
    // Triggering on `on_hand <= s` alone fires duplicate replenishment orders every tick during lead time.
    [[nodiscard]] static constexpr std::int64_t reorder_qty_sS(
        std::int64_t on_hand, std::int64_t on_order, std::int64_t backorders,
        std::int64_t s_reorder, std::int64_t S_up_to) noexcept {
        const std::int64_t inv_pos = on_hand + on_order - backorders;
        return (inv_pos <= s_reorder) ? (S_up_to - inv_pos) : 0;
    }
};
```
*MTBF / MTTR breakdown modeling note:* Distinguish **preemptive-resume** breakdowns (suspend active job at `t_fail`, push remaining processing time `rem = t_dep - t_fail`, invalidate stale `Departure` via lazy generation counter, reschedule `t_repair + rem`) from **non-preemptive** end-of-cycle maintenance (finish current job before taking server offline). Assert $|L - \lambda_{\text{eff}} W| / L < 10^{-2}$ in unit tests to catch lost or double-counted entities immediately!

---

## 2. `RCPSP` Schedule Generation & `VRPTW` $O(1)$ Time-Window Slack

- **`RCPSP` Serial SGS vs. Parallel SGS:** **Serial SGS** iterates a topological priority permutation and places each task at the earliest timestamp $t \ge \max_{p \in \text{pred}(i)} F_p$ where renewable capacity holds across $[t, t + d_i)$—searching the space of **active schedules** (which always contains the optimal makespan!). **Parallel SGS** advances time $t$ and greedily starts ready tasks—generating **non-delayed schedules**, which is fast for real-time shop-floor dispatch but can miss the true optimum when holding a resource briefly unlocks a critical bottleneck.
- **`VRPTW` Local Search (`2-opt*`, `Or-opt`) $O(1)$ Feasibility:** Re-scanning an $N$-stop vehicle route per candidate insertion costs $O(N)$, turning $O(N^2)$ `Or-opt` neighborhoods into $O(N^3)$. Precomputing `earliest_start[i]` (forward pass) and `latest_start[i]` (backward pass) reduces single-stop insertion or segment shift feasibility checks to **$O(1)$**:

```cpp
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

struct RcpspTask {
    double duration = 0.0;
    std::uint32_t req_workers = 0;
    std::vector<std::uint32_t> preds;
};

// Event-epoch RCPSP Serial SGS (avoids O(T_max) discrete-tick arrays on continuous/long horizons!)
[[nodiscard]] inline std::vector<double> rcpsp_serial_sgs(
    std::span<const RcpspTask> tasks,
    std::span<const std::uint32_t> priority_order,
    std::uint32_t cap_workers) {
    const std::size_t n = tasks.size();
    std::vector<double> start(n, 0.0), finish(n, 0.0), epochs = {0.0};
    std::vector<std::uint32_t> scheduled;
    scheduled.reserve(n);

    auto usage_at = [&](double t) noexcept {
        std::uint32_t used = 0;
        for (std::uint32_t j : scheduled) {
            if (start[j] <= t + 1e-12 && t + 1e-12 < finish[j]) used += tasks[j].req_workers;
        }
        return used;
    };

    for (std::uint32_t i : priority_order) {
        double es_i = 0.0;
        for (std::uint32_t p : tasks[i].preds) es_i = std::max(es_i, finish[p]);

        std::sort(epochs.begin(), epochs.end());
        epochs.erase(std::unique(epochs.begin(), epochs.end()), epochs.end());

        double chosen_t = es_i;
        for (double cand : epochs) {
            if (cand + 1e-12 < es_i) continue;
            bool ok = (usage_at(cand) + tasks[i].req_workers <= cap_workers);
            for (std::size_t k = 0; ok && k < epochs.size(); ++k) {
                if (epochs[k] > cand && epochs[k] < cand + tasks[i].duration - 1e-12) {
                    ok = (usage_at(epochs[k]) + tasks[i].req_workers <= cap_workers);
                }
            }
            if (ok) {
                chosen_t = cand;
                break;
            }
        }
        start[i] = chosen_t;
        finish[i] = chosen_t + tasks[i].duration;
        epochs.push_back(finish[i]);
        scheduled.push_back(i);
    }
    return start;
}

struct VrptwStop {
    double tw_open = 0.0, tw_close = 0.0, service = 0.0;
    double earliest_start = 0.0, latest_start = 0.0;
};

// O(N) forward/backward sweep; thereafter, pushing arrival at stop k+1 by `delta` is feasible
// iff `new_arrival_k1 <= route[k + 1].latest_start` in O(1)!
[[nodiscard]] inline bool vrptw_update_route_slack(
    std::span<VrptwStop> route, std::span<const double> travel_to_next) noexcept {
    if (route.empty()) return true;
    route[0].earliest_start = route[0].tw_open;
    for (std::size_t i = 0; i + 1u < route.size(); ++i) {
        const double arr = route[i].earliest_start + route[i].service + travel_to_next[i];
        route[i + 1u].earliest_start = std::max(arr, route[i + 1u].tw_open);
        if (route[i + 1u].earliest_start > route[i + 1u].tw_close + 1e-12) return false;
    }
    route.back().latest_start = route.back().tw_close;
    for (std::size_t i = route.size() - 1u; i > 0; --i) {
        const double dep = route[i].latest_start - travel_to_next[i - 1u] - route[i - 1u].service;
        route[i - 1u].latest_start = std::min(route[i - 1u].tw_close, dep);
        if (route[i - 1u].latest_start + 1e-12 < route[i - 1u].tw_open) return false;
    }
    return true;
}
```
