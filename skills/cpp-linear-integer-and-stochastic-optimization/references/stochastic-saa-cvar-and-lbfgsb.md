# Two-Stage Stochastic `SAA`, Linearized $\text{CVaR}_\alpha$ & Standalone `L-BFGS-B`

## 1. Two-Stage Stochastic Recourse (`SAA`), `VSS` & Rockafellar–Uryasev $\text{CVaR}_\alpha$

### Why Optimizing on Mean Demand $\mathbb{E}[\xi]$ Fails (Jensen's Inequality)
In two-stage capacity planning, here-and-now capacity $x \ge 0$ is committed before uncertain demand $\xi$ arrives, and wait-and-see recourse $y_s \ge 0$ (overtime, subcontracting, shortage penalty) absorbs realized imbalances across $S$ Sobol QMC scenarios. Because recourse $Q(x, \xi) = \min_{y \ge 0}\{q^T y : W y \ge h(\xi) - T x\}$ is convex in $\xi$, Jensen's inequality guarantees $\mathbb{E}_\xi[Q(x, \xi)] \ge Q(x, \mathbb{E}[\xi])$—deterministic mean-demand plans strip out protective slack (e.g., sizing to mean `100` when emergency shortage costs \$45/unit vs. \$10/unit base capacity!). Always report:
- **Value of the Stochastic Solution ($\text{VSS} = \text{EEV} - z_{\text{RP}}^* \ge 0$):** Dollar savings of stochastic recourse over evaluating the naive mean-value decision $x(\bar{\xi})$ on the scenario tree ($\text{EEV}$).
- **Expected Value of Perfect Information ($\text{EVPI} = z_{\text{RP}}^* - z_{\text{WS}}^* \ge 0$):** Upper bound on budget justifiable for better demand forecasting before hitting irreducible uncertainty.

### Mean–$\text{CVaR}_\alpha$ Linearization & $\varepsilon$-Constraint Pareto Sweeps
Following Rockafellar & Uryasev (2000), minimize convex combinations of expected cost and $(1-\alpha)$-tail **Conditional Value-at-Risk ($\text{CVaR}_\alpha$)** linearly via one free threshold $\eta \in \mathbb{R}$ ($\text{VaR}_\alpha$ at optimum) and scenario excess variables $u_s \ge \ell(x, y_s, \xi_s) - \eta,\; u_s \ge 0$:

```cpp
#include <Highs.h>
#include <cassert>
#include <cstddef>
#include <limits>
#include <span>
#include <vector>

// O(S) column-wise CSC for Two-Stage Capacity + Rockafellar-Uryasev CVaR_alpha LP:
//   min  (1 - lambda) * E[c_cap*x + q_short*y_s] + lambda * (eta + 1/((1-alpha)*S) * sum_s u_s)
//   s.t. x + y_s >= demand[s],   u_s + eta - c_cap*x - q_short*y_s >= 0,   x, y_s, u_s >= 0
[[nodiscard]] inline HighsLp build_two_stage_cvar_lp(std::span<const double> demands,
                                                     double c_cap, double q_short,
                                                     double alpha = 0.95, double risk_lambda = 0.5) {
    const std::size_t S = demands.size();
    assert(S > 0 && alpha > 0.0 && alpha < 1.0 && risk_lambda >= 0.0 && risk_lambda <= 1.0);
    constexpr double kInf = std::numeric_limits<double>::infinity();
    const double inv_s = 1.0 / static_cast<double>(S), tail_w = risk_lambda * inv_s / (1.0 - alpha);

    HighsLp lp;
    lp.num_col_ = static_cast<HighsInt>(2u + 2u * S); // [x, eta, y_0, u_0, ..., y_{S-1}, u_{S-1}]
    lp.num_row_ = static_cast<HighsInt>(2u * S);
    lp.sense_ = ObjSense::kMinimize;
    lp.col_cost_.assign(static_cast<std::size_t>(lp.num_col_), 0.0);
    lp.col_lower_.assign(static_cast<std::size_t>(lp.num_col_), 0.0);
    lp.col_upper_.assign(static_cast<std::size_t>(lp.num_col_), kInf);
    lp.col_cost_[0] = (1.0 - risk_lambda) * c_cap;
    lp.col_cost_[1] = risk_lambda;
    lp.col_lower_[1] = -kInf; // Critical: VaR threshold `eta` MUST be unbounded below!

    lp.row_lower_.resize(static_cast<std::size_t>(lp.num_row_));
    lp.row_upper_.assign(static_cast<std::size_t>(lp.num_row_), kInf);
    for (std::size_t s = 0; s < S; ++s) {
        lp.col_cost_[2u + 2u * s] = (1.0 - risk_lambda) * inv_s * q_short;
        lp.col_cost_[2u + 2u * s + 1u] = tail_w;
        lp.row_lower_[2u * s] = demands[s];
        lp.row_lower_[2u * s + 1u] = 0.0;
    }

    auto& a = lp.a_matrix_;
    a.format_ = MatrixFormat::kColwise;
    a.start_.reserve(static_cast<std::size_t>(lp.num_col_) + 1u);
    a.index_.reserve(6u * S);
    a.value_.reserve(6u * S);

    auto push_nz = [&](HighsInt r, double v) { a.index_.push_back(r); a.value_.push_back(v); };
    a.start_.push_back(0); // Col 0: first-stage capacity `x`
    for (std::size_t s = 0; s < S; ++s) {
        push_nz(static_cast<HighsInt>(2u * s), 1.0);
        push_nz(static_cast<HighsInt>(2u * s + 1u), -c_cap);
    }
    a.start_.push_back(static_cast<HighsInt>(a.index_.size())); // Col 1: `eta`
    for (std::size_t s = 0; s < S; ++s) push_nz(static_cast<HighsInt>(2u * s + 1u), 1.0);
    for (std::size_t s = 0; s < S; ++s) {
        a.start_.push_back(static_cast<HighsInt>(a.index_.size())); // Col `y_s`
        push_nz(static_cast<HighsInt>(2u * s), 1.0);
        push_nz(static_cast<HighsInt>(2u * s + 1u), -q_short);
        a.start_.push_back(static_cast<HighsInt>(a.index_.size())); // Col `u_s`
        push_nz(static_cast<HighsInt>(2u * s + 1u), 1.0);
    }
    a.start_.push_back(static_cast<HighsInt>(a.index_.size()));
    return lp;
}
```
> **$\varepsilon$-Constraint Pareto Frontiers:** On integer MILPs, $\min w_1 f_1(x) + w_2 f_2(x)$ touches only the convex hull and **skips non-supported Pareto optima**! Always trace Cost vs. Service-Level frontiers via $\min f_1(x)$ subject to $f_2(x) \le \varepsilon_k$ across $\varepsilon_1 > \dots > \varepsilon_K$.

---

## 2. Standalone C++23 Projected-Gradient / Strong-Wolfe `L-BFGS-B`

Three numerical guards separate production box-constrained `L-BFGS-B` from fragile gradient code:
1. **KKT Projected-Gradient Stopping Test:** At $x_i^* = l_i$, $\partial_i f(x^*) > 0$ is optimal! Test $\|x - \text{clamp}(x - \nabla f(x), l, u)\|_\infty \le \text{tol}$, never unconstrained $\|\nabla f(x)\|_\infty$.
2. **Strong Wolfe Curvature on Free Coordinates:** Armijo-only backtracking violates $s_k^T y_k > 0$ on curved valleys (Rosenbrock). Enforce $|\nabla f(x_{\text{new}})^T d| \le c_2 |\nabla f(x)^T d|$ ($c_1 = 10^{-4},\; c_2 = 0.9$) whenever no new bound is hit.
3. **Cautious Curvature Skip Guard:** Skip pushing $(s_k, y_k)$ whenever $s_k^T y_k \le 10^{-10}\|s_k\|_2 \|y_k\|_2$ so active box clamps never corrupt inverse-Hessian positive-definiteness.

```cpp
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <span>
#include <vector>

struct LbfgsbConfig {
    std::size_t history_m = 10, max_iters = 500;
    double proj_grad_tol = 1e-8, c1_armijo = 1e-4, c2_wolfe = 0.9;
};
struct LbfgsbResult {
    double f_opt = 0.0, proj_grad_inf = 0.0;
    std::size_t iterations = 0, fg_evals = 0;
    bool converged = false;
};

template <typename ObjectiveFG>
[[nodiscard]] LbfgsbResult lbfgsb_minimize(std::span<double> x, std::span<const double> lower,
                                           std::span<const double> upper, ObjectiveFG&& eval_fg,
                                           LbfgsbConfig cfg = {}) {
    const std::size_t n = x.size();
    assert(lower.size() == n && upper.size() == n && cfg.history_m > 0);
    for (std::size_t i = 0; i < n; ++i) x[i] = std::clamp(x[i], lower[i], upper[i]);

    std::vector<double> g(n), g_next(n), x_trial(n), d(n), q(n);
    std::vector<double> s_hist(cfg.history_m * n, 0.0), y_hist(cfg.history_m * n, 0.0);
    std::vector<double> rho_hist(cfg.history_m, 0.0), alpha_loop(cfg.history_m, 0.0);
    std::vector<std::uint8_t> clamped(n, 0u);

    auto dot = [n](const double* a, const double* b) noexcept {
        double s = 0.0;
        for (std::size_t i = 0; i < n; ++i) s = std::fma(a[i], b[i], s);
        return s;
    };
    auto free_dot = [&](const double* a, const double* b) noexcept {
        double s = 0.0;
        for (std::size_t i = 0; i < n; ++i) if (!clamped[i]) s = std::fma(a[i], b[i], s);
        return s;
    };
    auto projected_grad_inf = [&]() noexcept {
        double pg = 0.0;
        for (std::size_t i = 0; i < n; ++i)
            pg = std::max(pg, std::abs(x[i] - std::clamp(x[i] - g[i], lower[i], upper[i])));
        return pg;
    };

    std::size_t hist_count = 0, hist_head = 0, fg_evals = 1;
    double f = eval_fg(std::span<const double>{x}, std::span<double>{g});

    for (std::size_t iter = 0; iter < cfg.max_iters; ++iter) {
        if (const double pg = projected_grad_inf(); pg <= cfg.proj_grad_tol)
            return {f, pg, iter, fg_evals, true};

        for (std::size_t i = 0; i < n; ++i) {
            const bool act = ((x[i] <= lower[i] + 1e-12) && (g[i] > 0.0)) ||
                             ((x[i] >= upper[i] - 1e-12) && (g[i] < 0.0));
            clamped[i] = static_cast<std::uint8_t>(act);
            q[i] = act ? 0.0 : g[i];
        }

        // Nocedal two-loop recursion restricted to free coordinates (zero heap allocations!)
        for (std::size_t k = hist_count; k > 0; --k) {
            const std::size_t slot = (hist_head + k - 1u) % cfg.history_m;
            alpha_loop[slot] = rho_hist[slot] * free_dot(&s_hist[slot * n], q.data());
            for (std::size_t i = 0; i < n; ++i)
                if (!clamped[i]) q[i] = std::fma(-alpha_loop[slot], y_hist[slot * n + i], q[i]);
        }
        double gamma = 1.0;
        if (hist_count > 0) {
            const std::size_t last = (hist_head + hist_count - 1u) % cfg.history_m;
            if (const double yy = dot(&y_hist[last * n], &y_hist[last * n]); yy > 1e-30)
                gamma = dot(&s_hist[last * n], &y_hist[last * n]) / yy;
        }
        for (std::size_t i = 0; i < n; ++i) d[i] = gamma * q[i];
        for (std::size_t k = 0; k < hist_count; ++k) {
            const std::size_t slot = (hist_head + k) % cfg.history_m;
            const double beta = rho_hist[slot] * free_dot(&y_hist[slot * n], d.data());
            for (std::size_t i = 0; i < n; ++i)
                if (!clamped[i]) d[i] = std::fma(alpha_loop[slot] - beta, s_hist[slot * n + i], d[i]);
        }
        for (std::size_t i = 0; i < n; ++i) d[i] = clamped[i] ? 0.0 : -d[i];

        double dg_init = dot(d.data(), g.data());
        if (!(dg_init < 0.0)) {
            hist_count = hist_head = 0;
            for (std::size_t i = 0; i < n; ++i) d[i] = clamped[i] ? 0.0 : -g[i];
            dg_init = dot(d.data(), g.data());
        }

        // Safeguarded Strong-Wolfe (interior) / Projected-Armijo (bound kink) line search
        double lo = 0.0, hi = std::numeric_limits<double>::infinity(), step = 1.0, f_trial = f;
        for (int ls = 0; ls < 40; ++ls) {
            bool hit_bound = false;
            for (std::size_t i = 0; i < n; ++i) {
                const double raw = x[i] + step * d[i];
                x_trial[i] = std::clamp(raw, lower[i], upper[i]);
                hit_bound |= (x_trial[i] != raw);
            }
            f_trial = eval_fg(std::span<const double>{x_trial}, std::span<double>{g_next});
            ++fg_evals;

            double g_dot_s = 0.0;
            for (std::size_t i = 0; i < n; ++i) g_dot_s = std::fma(g[i], x_trial[i] - x[i], g_dot_s);
            const double gnext_d = dot(g_next.data(), d.data());

            if (f_trial > f + cfg.c1_armijo * g_dot_s || std::isnan(f_trial)) {
                hi = step; step = 0.5 * (lo + hi);
            } else if (!hit_bound && gnext_d < cfg.c2_wolfe * dg_init) {
                lo = step; step = std::isinf(hi) ? (2.0 * step) : (0.5 * (lo + hi));
            } else if (!hit_bound && std::abs(gnext_d) > -cfg.c2_wolfe * dg_init && ls < 12) {
                hi = step; step = 0.5 * (lo + hi);
            } else break;
        }

        double sy = 0.0, ss = 0.0, yy = 0.0;
        const std::size_t slot = (hist_count < cfg.history_m) ? ((hist_head + hist_count) % cfg.history_m) : hist_head;
        for (std::size_t i = 0; i < n; ++i) {
            const double si = x_trial[i] - x[i], yi = g_next[i] - g[i];
            s_hist[slot * n + i] = si; y_hist[slot * n + i] = yi;
            sy = std::fma(si, yi, sy); ss = std::fma(si, si, ss); yy = std::fma(yi, yi, yy);
            x[i] = x_trial[i]; g[i] = g_next[i];
        }
        f = f_trial;
        if (sy > 1e-10 * std::sqrt(ss * yy)) {
            rho_hist[slot] = 1.0 / sy;
            if (hist_count < cfg.history_m) ++hist_count; else hist_head = (hist_head + 1u) % cfg.history_m;
        }
    }
    return {f, projected_grad_inf(), cfg.max_iters, fg_evals, false};
}
```
