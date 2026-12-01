# CSR Precedence DAGs, `CPM` / `QMC-PERT` Merge Bias & `Min-Cost Max-Flow`

## 1. Contiguous CSR Precedence DAG, `CPM` Floats & Stochastic `QMC-PERT`

### Why Deterministic `CPM` Systematically Underestimates Project Completion
In a precedence DAG, deterministic Critical Path Method (`CPM`) evaluates earliest/latest timestamps (`ES`, `EF`, `LS`, `LF`) once using expected task durations $\bar{d}_i = \mathbb{E}[D_i]$. Whenever two or more uncertain parallel branches $A$ and $B$ converge at a merge milestone, `max` is convex, so Jensen's inequality forces **merge bias**:
$$\mathbb{E}[\max(T_A, T_B)] \ge \max(\mathbb{E}[T_A], \mathbb{E}[T_B])$$
With strict inequality whenever branch completion distributions overlap! Even if two parallel 10-day paths have symmetric $[5, 15]$ triangular uncertainty, deterministic `CPM` predicts **10.0 days** while true expected merge completion is **11.16+ days**, and both paths share critical risk. Always pair `CPM` with a contiguous `CSR` `QMC-PERT` sweep reporting:
- **Criticality Index ($\text{CI}_i = \Pr[\text{TotalFloat}_i \le 10^{-9}]$):** Probability task $i$ lies on the realized critical path (replaces brittle binary critical/non-critical flags!).
- **Completion Quantiles (`P50`, `P80`, `P95`):** Schedule commitments sized to `P80`/`P95` rather than optimistic deterministic `CPM`.

```cpp
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <span>
#include <vector>

struct DagEdge {
    std::uint32_t u, v;
    double lag = 0.0; // Finish-to-Start lag (0.0 for standard FS precedence)
};

struct CsrDag {
    std::uint32_t num_nodes = 0;
    std::vector<std::uint32_t> row_ptr, col_idx, in_degree;
    std::vector<double> edge_lag;

    [[nodiscard]] static CsrDag build(std::uint32_t n, std::span<const DagEdge> edges) {
        CsrDag g{n, std::vector<std::uint32_t>(static_cast<std::size_t>(n) + 1u, 0u), {},
                 std::vector<std::uint32_t>(n, 0u), {}};
        for (const auto& e : edges) {
            assert(e.u < n && e.v < n);
            ++g.row_ptr[static_cast<std::size_t>(e.u) + 1u];
            ++g.in_degree[e.v];
        }
        for (std::uint32_t u = 0; u < n; ++u) g.row_ptr[u + 1u] += g.row_ptr[u];
        g.col_idx.resize(edges.size());
        g.edge_lag.resize(edges.size());
        std::vector<std::uint32_t> cursor = g.row_ptr;
        for (const auto& e : edges) {
            const std::uint32_t pos = cursor[e.u]++;
            g.col_idx[pos] = e.v;
            g.edge_lag[pos] = e.lag;
        }
        return g;
    }
};

// Kahn O(V + E) topological sort; returns std::nullopt iff a precedence cycle exists!
[[nodiscard]] inline std::optional<std::vector<std::uint32_t>> topological_sort_kahn(const CsrDag& g) {
    std::vector<std::uint32_t> indeg = g.in_degree, order;
    order.reserve(g.num_nodes);
    for (std::uint32_t u = 0; u < g.num_nodes; ++u)
        if (indeg[u] == 0u) order.push_back(u);
    for (std::size_t head = 0; head < order.size(); ++head) {
        const std::uint32_t u = order[head];
        for (std::uint32_t idx = g.row_ptr[u]; idx < g.row_ptr[u + 1u]; ++idx)
            if (--indeg[g.col_idx[idx]] == 0u) order.push_back(g.col_idx[idx]);
    }
    return (order.size() == g.num_nodes) ? std::optional{std::move(order)} : std::nullopt;
}

struct CpmSchedule {
    double makespan = 0.0;
    std::vector<double> es, ef, ls, lf, total_float, free_float;
};

[[nodiscard]] inline CpmSchedule compute_cpm(const CsrDag& g, std::span<const std::uint32_t> topo,
                                             std::span<const double> dur) {
    const std::size_t n = g.num_nodes;
    CpmSchedule s{0.0, std::vector<double>(n, 0.0), std::vector<double>(n, 0.0),
                  std::vector<double>(n, 0.0), std::vector<double>(n, 0.0),
                  std::vector<double>(n, 0.0), std::vector<double>(n, 0.0)};

    for (std::uint32_t u : topo) { // Forward pass
        s.ef[u] = s.es[u] + dur[u];
        s.makespan = std::max(s.makespan, s.ef[u]);
        for (std::uint32_t idx = g.row_ptr[u]; idx < g.row_ptr[u + 1u]; ++idx)
            s.es[g.col_idx[idx]] = std::max(s.es[g.col_idx[idx]], s.ef[u] + g.edge_lag[idx]);
    }

    s.lf.assign(n, s.makespan);
    for (std::size_t k = n; k > 0; --k) { // Backward pass
        const std::uint32_t u = topo[k - 1u];
        double min_succ_es = s.makespan;
        for (std::uint32_t idx = g.row_ptr[u]; idx < g.row_ptr[u + 1u]; ++idx) {
            const std::uint32_t v = g.col_idx[idx];
            s.lf[u] = std::min(s.lf[u], s.ls[v] - g.edge_lag[idx]);
            min_succ_es = std::min(min_succ_es, s.es[v] - g.edge_lag[idx]);
        }
        s.ls[u] = s.lf[u] - dur[u];
        s.total_float[u] = s.ls[u] - s.es[u];
        s.free_float[u] = (g.row_ptr[u] == g.row_ptr[u + 1u]) ? (s.makespan - s.ef[u])
                                                               : (min_succ_es - s.ef[u]);
    }
    return s;
}

// Smooth inverse CDF mapping Sobol QMC uniform u in (0, 1) -> 3-point [opt, mode, pes]
[[nodiscard]] inline double inv_triangular_cdf(double u, double opt, double mode, double pes) noexcept {
    if (pes <= opt) return opt;
    const double fc = (mode - opt) / (pes - opt);
    return (u < fc) ? (opt + std::sqrt(u * (pes - opt) * (mode - opt)))
                    : (pes - std::sqrt((1.0 - u) * (pes - opt) * (pes - mode)));
}
```

---

## 2. Johnson-Potential Successive Shortest Path `Min-Cost Max-Flow`

| Operations Research Problem | Network Flow Modeling Pattern | Why Exact `int64_t` Costs Matter |
| :--- | :--- | :--- |
| **Tiered Crew / Shift Assignment** | Parallel arcs `(source -> crew_i)` with cap `1` at regular rate \$0 and cap `K` at overtime penalty +\$50 | Convex piecewise-linear costs force Dijkstra to exhaust regular capacity before overtime automatically! |
| **Multi-Period Transshipment** | Time-expanded nodes `(plant, t)`: production arcs, shipping arcs, and inventory carryover `(t -> t+1)` at holding cost $h$ | Captures dynamic lot sizing and seasonal warehousing without MILP branching when unimodular. |
| **Machine / Task Bipartite Matching** | Unit-capacity arcs `(job_i -> machine_j)` weighted by setup + run cost $c_{ij}$ | Integrality theorem guarantees 100% integer assignments in $O(V E \log V)$ polynomial time. |

> **Floating-point residual cycle hazard:** In residual graphs, forward arc $+c$ and reverse arc $-c$ sum to `0`. With IEEE `double` potentials, $c + \pi_u - \pi_v$ can evaluate to $-10^{-16}$, causing negative reduced-cost cycles or Dijkstra infinite loops! Scale currency/time costs to **`std::int64_t` cents/microseconds** so reduced costs $c_{uv}^\pi \ge 0$ remain exact.

```cpp
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <queue>
#include <utility>
#include <vector>

class MinCostMaxFlow {
public:
    struct ResidualArc {
        std::size_t to, rev;
        std::int64_t cap, cost;
    };

    explicit MinCostMaxFlow(std::size_t n) : adj_(n), pi_(n, 0) {}

    void add_arc(std::size_t u, std::size_t v, std::int64_t cap, std::int64_t unit_cost) {
        const std::size_t fwd = adj_[u].size(), rev = adj_[v].size();
        adj_[u].push_back({v, rev, cap, unit_cost});
        adj_[v].push_back({u, fwd, 0, -unit_cost});
    }

    [[nodiscard]] std::pair<std::int64_t, std::int64_t> solve(
        std::size_t source, std::size_t sink,
        std::int64_t max_flow_limit = std::numeric_limits<std::int64_t>::max()) {
        const std::size_t n = adj_.size();
        constexpr std::int64_t kInf = std::numeric_limits<std::int64_t>::max() / 4;

        // 1. One-shot SPFA potential initialization (handles initial negative-cost profit arcs)
        pi_.assign(n, kInf);
        std::vector<std::uint8_t> in_q(n, 0u);
        std::queue<std::size_t> q;
        pi_[source] = 0;
        q.push(source);
        while (!q.empty()) {
            const std::size_t u = q.front();
            q.pop();
            in_q[u] = 0u;
            for (const auto& e : adj_[u]) {
                if (e.cap > 0 && pi_[u] + e.cost < pi_[e.to]) {
                    pi_[e.to] = pi_[u] + e.cost;
                    if (!in_q[e.to]) { in_q[e.to] = 1u; q.push(e.to); }
                }
            }
        }

        // 2. Successive Shortest Path via non-negative Johnson reduced-cost Dijkstra
        std::int64_t flow = 0, cost = 0;
        std::vector<std::int64_t> dist(n);
        std::vector<std::size_t> pv(n, 0), pe(n, 0);
        using State = std::pair<std::int64_t, std::size_t>;
        std::priority_queue<State, std::vector<State>, std::greater<State>> pq;

        while (flow < max_flow_limit) {
            dist.assign(n, kInf);
            dist[source] = 0;
            pq.emplace(0, source);
            while (!pq.empty()) {
                const auto [d, u] = pq.top();
                pq.pop();
                if (d > dist[u]) continue;
                for (std::size_t i = 0; i < adj_[u].size(); ++i) {
                    const auto& e = adj_[u][i];
                    if (e.cap <= 0) continue;
                    const std::int64_t rc = e.cost + pi_[u] - pi_[e.to];
                    if (d + rc < dist[e.to]) {
                        dist[e.to] = d + rc;
                        pv[e.to] = u;
                        pe[e.to] = i;
                        pq.emplace(dist[e.to], e.to);
                    }
                }
            }
            if (dist[sink] == kInf) break;
            for (std::size_t v = 0; v < n; ++v)
                if (dist[v] < kInf) pi_[v] += dist[v];

            std::int64_t push = max_flow_limit - flow;
            for (std::size_t v = sink; v != source; v = pv[v])
                push = std::min(push, adj_[pv[v]][pe[v]].cap);
            for (std::size_t v = sink; v != source; v = pv[v]) {
                auto& e = adj_[pv[v]][pe[v]];
                e.cap -= push;
                adj_[v][e.rev].cap += push;
            }
            flow += push;
            cost += push * pi_[sink];
        }
        return {flow, cost};
    }

private:
    std::vector<std::vector<ResidualArc>> adj_;
    std::vector<std::int64_t> pi_;
};
```
