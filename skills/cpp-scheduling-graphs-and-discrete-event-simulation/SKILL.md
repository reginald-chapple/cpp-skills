---
name: cpp-scheduling-graphs-and-discrete-event-simulation
description: >-
  Guides high-performance project scheduling, graph network flows, combinatorial
  routing, and discrete-event simulation (DES) in C++20/23: cache-local CSR
  precedence DAGs, Kahn cycle detection, Critical Path Method (CPM floats), and
  stochastic QMC-PERT merge-bias / Criticality Index quantiles; Johnson-potential
  Successive Shortest Path Min-Cost Max-Flow, RCPSP Serial/Parallel SGS, and
  VRPTW 2-opt/Or-opt time-window slack; plus 4-ary flat-heap vs Calendar/Ladder
  Queue Future Event Lists, deterministic 3-tuple tie-breaking, MTBF/MTTR, (s, S)
  inventory, and Little's Law conservation.
  Use when implementing project/crew/vehicle schedulers, graph/network-flow solvers, or discrete-event simulations in C++.
---

# C++20/23 Scheduling Graphs, Network Flows & Discrete-Event Simulation

Production Operations Research scheduling and discrete-event simulation in C++20/23 synthesized from **Kelley–Walker CPM**, **Stochastic QMC-PERT**, **Tomizawa–Johnson Min-Cost Flow**, **Kolisch RCPSP**, **Savelsbergh–Solomon VRPTW**, and **Law / Brown (1988) Discrete-Event Simulation (`DES`)**.

> **Scope Distinction:** Use **`cpp-scheduling-graphs-and-discrete-event-simulation`** for CSR precedence DAGs, CPM/PERT, Min-Cost Max-Flow, RCPSP/VRPTW local search, and discrete-event simulation (`DES`) engines. See **`cpp-linear-integer-and-stochastic-optimization`** for exact `HiGHS` LP/MILP, `OR-Tools CP-SAT`, and two-stage stochastic recourse; **`cpp-computational-geometry-and-spatial-planning`** for continuous A\*/RRT\* spatial pathfinding; **`cpp-probabilistic-forecasting-choice-and-qmc`** for Sobol QMC direction numbers; and **`cpp-simulation-credibility-scoring-and-realtime-streaming`** for batch-means stopping, CRN variance reduction, and VVUQ gates.

## Core Graph, Scheduling & Simulation Rules

### 1. Cache-Local CSR Precedence DAGs, `CPM` & Stochastic `QMC-PERT` Merge Bias
- **Store precedence graphs in flat CSR, never `Node*` pointer webs:** Pack edges into contiguous `row_ptr`, `col_idx`, and `edge_lag` vectors (`uint32_t` indices) so topological forward/backward sweeps stream linearly through L1/L2 cache across $10^4+$ QMC scenarios.
- **Validate acyclicity & float invariants upfront:** Run Kahn's $O(V + E)$ topological pass (`order.size() < V` isolates cyclic tasks with residual `in_degree > 0`) before computing `ES`, `EF`, `LS`, `LF`, `TotalFloat = LS - ES`, and `FreeFloat`.
- **Defeat deterministic CPM merge bias with `QMC-PERT`:** Evaluating CPM once on mean durations $\mathbb{E}[d]$ **systematically underestimates** project completion! At every parallel merge milestone, Jensen's inequality forces $\mathbb{E}[\max(T_A, T_B)] > \max(\mathbb{E}[T_A], \mathbb{E}[T_B])$ (**merge bias**). Sweep Sobol QMC scenarios via smooth inverse CDFs to report each task's **Criticality Index** ($\Pr[\text{TotalFloat}_i = 0]$) and **P50 / P80 / P95** completion quantiles.

### 2. Network Flows (`Min-Cost Max-Flow`), `RCPSP` & `VRPTW` Routing
- **Potential-reduced Dijkstra `Min-Cost Max-Flow` with integer scaled costs:** Model multi-period transshipment, convex regular/overtime crew shifts, and machine matching via Successive Shortest Path with Johnson node potentials $\pi_u$. Initialize $\pi_u$ once via DAG DP or Bellman–Ford/SPFA, relax non-negative reduced costs $c_{uv}^\pi = c_{uv} + \pi_u - \pi_v \ge 0$ in $O(F(E + V \log V))$, and quantize unit costs to `int64_t` cents/ticks to eliminate IEEE 754 negative-cycle drift!
- **`RCPSP` Serial vs. Parallel SGS:** Under finite renewable capacities, **Serial SGS** (activity-incrementing) searches *active* schedules—guaranteed to contain the optimal makespan—whereas **Parallel SGS** (time-incrementing) generates *non-delayed* dispatch schedules that run fast online but can exclude the global optimum.
- **`VRPTW` $O(1)$ time-window slack propagation:** In `2-opt*` and `Or-opt` local search, precompute forward `earliest_start` and backward `latest_start` slack along each route in $O(N)$ so infeasible candidate insertions reject in **$O(1)$** instead of $O(N)$ full-route scans.

### 3. Discrete-Event Simulation (`DES`) Engines, `FEL` Queues & Little's Law
- **Enforce total event ordering via `(timestamp, priority, sequence_id)`:** Concurrent timestamps occur constantly (shift boundaries, zero-wait handoffs). Never rely on unstable heap swap order: break ties by domain `priority` (`RepairComplete` and `Departure` releases *before* simultaneous `Arrival` acquisitions!) followed by a monotonic `uint64_t sequence_id`.
- **Contiguous 4-ary flat heap vs. Calendar / Ladder Queues:** Priority-queue churn consumes up to 40% of DES runtime. Default to a flat **4-ary min-heap** (`children 4*i + 1 .. 4*i + 4` share one 64B cache line and halve tree depth $\log_4 N$). Reserve Brown's $O(1)$ **Calendar Queue** for stationary FELs ($N > 10^4$), falling back to a heap or **Ladder Queue** when bimodal timestamps trigger empty-bucket scans.
- **Model preemptive vs. non-preemptive MTBF/MTTR breakdowns:** Explicitly distinguish preemptive-resume failures (canceling stale departures via generation IDs and rescheduling residual work after repair) from non-preemptive end-of-cycle maintenance.
- **Warmup truncation, Little's Law ($L = \lambda_{\text{eff}} W$) & `(s, S)` inventory position:** Reset time-weighted integrals $\int_{t_w}^T N(t)\,dt$ at warmup $t_w$ while retaining live entities, assert $|L - \lambda_{\text{eff}} W| / L < 10^{-2}$ on drained/ergodic runs, and trigger `(s, S)` reorders on **inventory position** (`on_hand + on_order - backorders <= s`)—never `on_hand <= s` alone!

## Build & Verification Commands

```sh
# Compile C++23 CSR CPM/PERT, Min-Cost Max-Flow, and 4-ary heap DES engines
clang++ -std=c++23 -O3 -ffp-contract=fast -fno-fast-math \
  -Wall -Wextra -Wpedantic -Werror des_and_scheduler.cpp -o des_and_scheduler

# Sanitizer + deterministic event-tie replay verification pass (assert |L - lambda*W|/L < 1e-2)
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=address,undefined des_and_scheduler.cpp -o des_and_scheduler_san

# Optional exact OR-Tools CP-SAT comparison for small RCPSP / VRPTW benchmarks:
# cmake -B build -DCMAKE_CXX_STANDARD=23 && cmake --build build
```

## References
- [CSR Precedence DAGs, `CPM` / `QMC-PERT` Merge Bias & `Min-Cost Max-Flow`](./references/csr-graphs-cpm-pert-and-network-flows.md) — Two-pass CSR DAG, Kahn cycle diagnostics, `CPM` floats, `QMC-PERT` Criticality Index & P50/P80/P95 quantiles, and Johnson-potential `Min-Cost Max-Flow`.
- [`DES` Event Queues, Little's Law, `MTBF`/`(s, S)` & `RCPSP`/`VRPTW` Heuristics](./references/des-event-queues-and-rcpsp-routing.md) — 4-ary flat heap vs. Calendar/Ladder Queues, 3-tuple event tie-breaking, warmup + Little's Law + `(s, S)` tracker, `RCPSP` Serial SGS, and `VRPTW` $O(1)$ slack.
