# Penalty-Free Lagrangian Duals, Bidirectional SoA Coupling & `SAA` Optimality Gaps

## 1. Penalty-Free Shared-Budget Lagrangian Duals (`optimize_resource_dual`)

Enforcing a shared linear budget $c^T x \le B$ alongside physical actuator bounds $l \le x \le u$ via a quadratic penalty $f(x) - \frac{\rho}{2}\max(0, c^T x - B)^2$ triggers non-smooth Hessian jumps at $c^T x = B$ and drives $\kappa_2(\nabla^2 \mathcal{L}_\rho) \propto \rho \|c\|_2^2 \to \infty$, corrupting quasi-Newton curvature. Instead, dualize **only** the scalar coupling constraint with shadow price $\lambda \ge 0$:

$$\mathcal{L}(x, \lambda) = f(x) - \lambda(c^T x - B), \qquad r(\lambda) = c^T x^*(\lambda) - B$$

1. **Box-Lower Feasibility Gate:** Verify $\sum_{j=1}^p c_j l_j \le B$ ($c_j > 0$) before solving; otherwise return `InfeasibleBudget`.
2. **Slack-Budget Trial ($\lambda = 0$):** Solve $x^*(0) = \arg\max_{l \le x \le u} f(x)$ via an inner box-constrained solver (`L-BFGS-B` or alternating BB1/BB2 Spectral Projected Gradient in `ScratchArena`). If $r(0) \le \text{tol}$, the budget is slack ($\lambda^* = 0$).
3. **Monotonic Bracket + Superlinear `TOMS 748` / Brent:** Double $\lambda_{\text{hi}} = 1, 2, 4, \dots$, verifying concave dual monotonicity $r(\lambda_{\text{next}}) \le r(\lambda_{\text{prev}})$ until $r(\lambda_{\text{hi}}) \le 0$, solve $r(\lambda^*) = 0$ via `boost::math::tools::toms748_solve`, and verify KKT complementary slackness ($\lambda^* \ge 0,\; c^T x^* - B \le \text{tol},\; |\lambda^*(c^T x^* - B)| \le \text{tol}$).

## 2. Reverse SoA Coupling (`Resources -> Predictions`) & Mak–Morton–Wood `SAA` Gaps

| Operator / Estimator | Arena Lifetime | Mathematical Formulation & Numerical Guarantee |
| :--- | :--- | :--- |
| **`control_variate_mc`** | Zero-alloc registers | Single-pass Welford $\hat{\beta}_{\text{CV}} = \frac{\operatorname{Cov}(Y,C)}{\operatorname{Var}(C)}$, $\hat{\mu}_{\text{CV}} = \bar{Y} - \hat{\beta}_{\text{CV}}(\bar{C} - \mathbb{E}[C])$, `MCSE` $\propto \sqrt{1 - \hat{\rho}_{YC}^2}$. |
| **`project_box_and_budget_soa`** | Pass-by-value `ScratchArena` | Exact $O(p \log p)$ water-filling onto $\{l \le x \le u,\; c^T x \le B\}$ across sorted breakpoints of $\phi(\tau) = \sum_j c_j \operatorname{clamp}(x_j^{(0)} - \tau c_j, l_j, u_j) - B$. |
| **`enrich_resource_features_soa`** | By-ref `EpochArena` | Appends `[total_cost, budget_utilization, efficiency]` SoA columns (`[(p + 3) * K]`) for closed-loop MPC without ownership inversion. |
| **`estimate_mak_morton_wood_saa_gap`** | Zero-alloc registers | Bounds maximization bias ($\mathbb{E}[\hat{v}_N] \ge v^*$) via $\hat{G}_N(\hat{x}) = \frac{1}{M}\sum_{m=1}^M \hat{v}_N^{(m)} - \hat{f}_{N'}(\hat{x})$ + Welch–Satterthwaite Student-$t$ 95% CI. |

```cpp
#include <boost/math/distributions/students_t.hpp>
#include <boost/math/tools/roots.hpp>
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <span>
#include <utility>

struct BumpArena {
    std::byte* base = nullptr; std::size_t capacity = 0, offset = 0;
    [[nodiscard]] double* alloc_aligned64(std::size_t count) noexcept {
        const std::size_t pad = (64u - (reinterpret_cast<std::uintptr_t>(base + offset) & 63u)) & 63u, bytes = count * sizeof(double);
        if (offset + pad + bytes > capacity) return nullptr;
        auto* ptr = reinterpret_cast<double*>(base + offset + pad); offset += pad + bytes; return ptr;
    }
};

enum class DualStatus : std::uint8_t { Optimal = 0, InfeasibleBudget, InnerSolverFailed, NonMonotoneOrUnbracketed, KktSlacknessViolation };
struct DualOptResult { DualStatus status = DualStatus::InnerSolverFailed; double net_value = 0.0, shadow_price = 0.0, budget_residual = 0.0, comp_slackness = 0.0; };

template <typename ConcaveValGrad>
[[nodiscard]] inline bool spg_maximize_box_arena(
    std::span<double> x, std::span<const double> lower, std::span<const double> upper,
    ConcaveValGrad&& eval_fg, double& f_out, BumpArena scratch, double pg_tol = 1e-9, int max_iters = 300) {
    const std::size_t p = x.size();
    double* g = scratch.alloc_aligned64(p); double* g_next = scratch.alloc_aligned64(p); double* x_try = scratch.alloc_aligned64(p);
    if (!x_try) return false;
    for (std::size_t j = 0; j < p; ++j) x[j] = std::clamp(x[j], lower[j], upper[j]);
    double f = eval_fg(std::span<const double>{x}, std::span<double>{g, p}), alpha_bb = 1.0;
    if (!std::isfinite(f)) return false;
    for (int it = 0; it < max_iters; ++it) {
        double pg = 0.0;
        for (std::size_t j = 0; j < p; ++j) pg = std::max(pg, std::abs(std::clamp(x[j] + g[j], lower[j], upper[j]) - x[j]));
        if (pg <= pg_tol) { f_out = f; return true; }
        double step = 1.0, f_try = f;
        for (int ls = 0; ls < 45; ++ls) {
            double gs = 0.0;
            for (std::size_t j = 0; j < p; ++j) {
                const bool act = ((x[j] <= lower[j] + 1e-12) && (g[j] < 0.0)) || ((x[j] >= upper[j] - 1e-12) && (g[j] > 0.0));
                x_try[j] = act ? x[j] : std::clamp(x[j] + step * alpha_bb * g[j], lower[j], upper[j]);
                gs = std::fma(g[j], x_try[j] - x[j], gs);
            }
            f_try = eval_fg(std::span<const double>{x_try, p}, std::span<double>{g_next, p});
            if (std::isfinite(f_try) && f_try >= f + 1e-4 * gs) break;
            step *= 0.5;
        }
        double ss = 0.0, sy = 0.0, yy = 0.0;
        for (std::size_t j = 0; j < p; ++j) {
            const double sj = x_try[j] - x[j], yj = g[j] - g_next[j];
            if (std::abs(sj) > 0.0) { ss = std::fma(sj, sj, ss); sy = std::fma(sj, yj, sy); yy = std::fma(yj, yj, yy); }
            x[j] = x_try[j]; g[j] = g_next[j];
        }
        f = f_try; alpha_bb = (sy > DBL_MIN && yy > DBL_MIN) ? std::clamp((it & 1) ? (sy / yy) : (ss / sy), 1e-10, 1e10) : 1.0;
    }
    f_out = f; return false;
}

template <typename PrimalValGrad>
[[nodiscard]] inline DualOptResult optimize_resource_dual(
    std::span<double> x_opt, std::span<const double> lower, std::span<const double> upper,
    std::span<const double> c_weights, double budget_cap, PrimalValGrad&& eval_primal_fg, BumpArena scratch, double tol = 1e-7) {
    const std::size_t p = x_opt.size();
    if (lower.size() != p || upper.size() != p || c_weights.size() != p) return {};
    double min_spend = 0.0;
    for (std::size_t j = 0; j < p; ++j) {
        if (lower[j] > upper[j] || !(c_weights[j] > DBL_MIN)) return {};
        min_spend = std::fma(c_weights[j], lower[j], min_spend); x_opt[j] = 0.5 * (lower[j] + upper[j]);
    }
    if (std::isfinite(budget_cap) && min_spend > budget_cap + tol) return {DualStatus::InfeasibleBudget, 0.0, 0.0, min_spend - budget_cap, 0.0};
    double* x_work = scratch.alloc_aligned64(p); double* g_prim = scratch.alloc_aligned64(p);
    if (!g_prim) return {};
    bool inner_ok = true;
    auto solve_at_lambda = [&](double lam, std::span<double> x_out, double& f_primal_out) -> double {
        double lag_val = 0.0;
        inner_ok &= spg_maximize_box_arena(x_out, lower, upper, [&](std::span<const double> xc, std::span<double> g_lag) {
            const double fx = eval_primal_fg(xc, std::span<double>{g_prim, p}); double cx = 0.0;
            for (std::size_t j = 0; j < p; ++j) { cx = std::fma(c_weights[j], xc[j], cx); g_lag[j] = std::fma(-lam, c_weights[j], g_prim[j]); }
            return fx - lam * (cx - (std::isfinite(budget_cap) ? budget_cap : 0.0));
        }, lag_val, scratch);
        f_primal_out = eval_primal_fg(std::span<const double>{x_out}, std::span<double>{g_prim, p});
        double spend = 0.0; for (std::size_t j = 0; j < p; ++j) spend = std::fma(c_weights[j], x_out[j], spend);
        return spend - budget_cap;
    };
    double f_zero = 0.0, r_zero = solve_at_lambda(0.0, x_opt, f_zero);
    if (!inner_ok) return {DualStatus::InnerSolverFailed, f_zero, 0.0, r_zero, 0.0};
    if (!std::isfinite(budget_cap) || r_zero <= tol) return {DualStatus::Optimal, f_zero, 0.0, std::isfinite(budget_cap) ? r_zero : 0.0, 0.0};
    double lam_lo = 0.0, r_prev = r_zero, lam_hi = 1.0, f_hi = 0.0; bool bracketed = false;
    for (int step = 0; step < 48; ++step) {
        std::copy_n(x_opt.data(), p, x_work);
        const double r_hi = solve_at_lambda(lam_hi, std::span<double>{x_work, p}, f_hi);
        if (!inner_ok) return {DualStatus::InnerSolverFailed, f_hi, lam_hi, r_hi, 0.0};
        if (r_hi > r_prev + 1e-6) return {DualStatus::NonMonotoneOrUnbracketed, f_hi, lam_hi, r_hi, 0.0};
        if (r_hi <= 0.0) { bracketed = true; break; }
        lam_lo = lam_hi; r_prev = r_hi; lam_hi *= 2.0;
    }
    if (!bracketed) return {DualStatus::NonMonotoneOrUnbracketed, f_hi, lam_hi, r_prev, 0.0};
    std::uintmax_t max_brent = 100;
    auto [b_lo, b_hi] = boost::math::tools::toms748_solve(
        [&](double lam) { std::copy_n(x_opt.data(), p, x_work); double ft = 0.0; return solve_at_lambda(lam, std::span<double>{x_work, p}, ft); },
        lam_lo, lam_hi, [tol](double a, double b) { return std::abs(b - a) <= 0.01 * tol * (1.0 + std::abs(a)); }, max_brent);
    const double lam_star = 0.5 * (b_lo + b_hi); double f_star = 0.0;
    const double r_star = solve_at_lambda(lam_star, x_opt, f_star), cs = std::abs(lam_star * r_star);
    if (!inner_ok) return {DualStatus::InnerSolverFailed, f_star, lam_star, r_star, cs};
    if (lam_star < 0.0 || r_star > tol || cs > tol * (1.0 + budget_cap)) return {DualStatus::KktSlacknessViolation, f_star, lam_star, r_star, cs};
    return {DualStatus::Optimal, f_star, lam_star, r_star, cs};
}
struct CvEstimate { double mean_cv = 0.0, mcse_cv = 0.0, beta_cv = 0.0; };
[[nodiscard]] inline bool control_variate_mc(
    std::span<const double> sim_y, std::span<const double> surrogate_c, double exact_mean_c, CvEstimate& out) noexcept {
    const std::size_t S = sim_y.size();
    if (surrogate_c.size() != S || S < 2u || !std::isfinite(exact_mean_c)) return false;
    double mean_y = 0.0, mean_c = 0.0, m2_y = 0.0, m2_c = 0.0, cov_yc = 0.0;
    for (std::size_t s = 0; s < S; ++s) {
        const double inv_n = 1.0 / static_cast<double>(s + 1u), dy = sim_y[s] - mean_y, dc = surrogate_c[s] - mean_c;
        mean_y += dy * inv_n; mean_c += dc * inv_n;
        m2_y = std::fma(dy, sim_y[s] - mean_y, m2_y); m2_c = std::fma(dc, surrogate_c[s] - mean_c, m2_c); cov_yc = std::fma(dy, surrogate_c[s] - mean_c, cov_yc);
    }
    const double beta = (m2_c > DBL_MIN) ? (cov_yc / m2_c) : 0.0;
    out = {mean_y - beta * (mean_c - exact_mean_c), std::sqrt(std::max(0.0, (m2_y - beta * cov_yc) / static_cast<double>(S - 1u)) / static_cast<double>(S)), beta};
    return true;
}

[[nodiscard]] inline bool project_box_and_budget_soa(
    double* __restrict X_soa, std::size_t p, std::size_t K, std::span<const double> lower,
    std::span<const double> upper, std::span<const double> c_weights, double budget_cap, BumpArena scratch) noexcept {
    if (!X_soa || lower.size() != p || upper.size() != p || c_weights.size() != p) return false;
    double min_spend = 0.0;
    for (std::size_t j = 0; j < p; ++j) {
        if (lower[j] > upper[j] || !(c_weights[j] > DBL_MIN)) return false;
        min_spend = std::fma(c_weights[j], lower[j], min_spend);
    }
    if (std::isfinite(budget_cap) && min_spend > budget_cap + 1e-12) return false;
    double* __restrict x0 = scratch.alloc_aligned64(p); double* __restrict bp = scratch.alloc_aligned64(2u * p + 1u);
    if (!x0 || !bp) return false;
    for (std::size_t k = 0; k < K; ++k) {
        double spend = 0.0;
        for (std::size_t j = 0; j < p; ++j) {
            x0[j] = X_soa[j * K + k]; const double zj = std::clamp(x0[j], lower[j], upper[j]);
            X_soa[j * K + k] = zj; spend = std::fma(c_weights[j], zj, spend);
        }
        if (!std::isfinite(budget_cap) || spend <= budget_cap) continue;
        std::size_t m = 0; bp[m++] = 0.0;
        for (std::size_t j = 0; j < p; ++j) {
            if (x0[j] > upper[j]) bp[m++] = (x0[j] - upper[j]) / c_weights[j];
            if (x0[j] > lower[j]) bp[m++] = (x0[j] - lower[j]) / c_weights[j];
        }
        std::sort(bp, bp + m);
        auto eval_phi = [&](double tau) noexcept {
            double s = -budget_cap;
            for (std::size_t j = 0; j < p; ++j) s = std::fma(c_weights[j], std::clamp(x0[j] - tau * c_weights[j], lower[j], upper[j]), s);
            return s;
        };
        std::size_t lo = 0, hi = m - 1u;
        while (lo + 1u < hi) { const std::size_t mid = lo + (hi - lo) / 2u; if (eval_phi(bp[mid]) > 0.0) lo = mid; else hi = mid; }
        const double phi_lo = eval_phi(bp[lo]), denom = phi_lo - eval_phi(bp[hi]);
        const double tau = (denom > DBL_MIN) ? (bp[lo] + (bp[hi] - bp[lo]) * (phi_lo / denom)) : bp[hi];
        for (std::size_t j = 0; j < p; ++j) X_soa[j * K + k] = std::clamp(x0[j] - tau * c_weights[j], lower[j], upper[j]);
    }
    return true;
}
[[nodiscard]] inline double* enrich_resource_features_soa(
    const double* __restrict base_X_soa, std::size_t p_orig, std::size_t p_res, std::size_t K,
    std::span<const double> unit_costs, std::span<const double> budget_weights, double output_price,
    double budget_cap, std::span<const double> baseline_yield, BumpArena& epoch_arena) noexcept {
    if (!base_X_soa || p_orig < p_res || unit_costs.size() != p_res || (!baseline_yield.empty() && baseline_yield.size() != K)) return nullptr;
    double* __restrict X_ext = epoch_arena.alloc_aligned64((p_orig + 3u) * K);
    if (!X_ext) return nullptr;
    std::copy_n(base_X_soa, p_orig * K, X_ext);
    double* __restrict col_cost = X_ext + p_orig * K; double* __restrict col_util = X_ext + (p_orig + 1u) * K; double* __restrict col_eff = X_ext + (p_orig + 2u) * K;
    std::fill_n(col_cost, K, 0.0); std::fill_n(col_util, K, 0.0);
    for (std::size_t j = 0; j < p_res; ++j) {
        const double cost_j = unit_costs[j], wt_j = budget_weights.empty() ? cost_j : budget_weights[j];
        for (std::size_t k = 0; k < K; ++k) { col_cost[k] = std::fma(cost_j, base_X_soa[j * K + k], col_cost[k]); col_util[k] = std::fma(wt_j, base_X_soa[j * K + k], col_util[k]); }
    }
    const bool has_cap = std::isfinite(budget_cap) && (budget_cap > DBL_MIN);
    for (std::size_t k = 0; k < K; ++k) {
        col_util[k] = has_cap ? (col_util[k] / budget_cap) : 0.0;
        col_eff[k] = (!baseline_yield.empty() && col_cost[k] > DBL_MIN) ? ((output_price * baseline_yield[k]) / col_cost[k]) : 0.0;
    }
    return X_ext;
}
struct SaaGapReport { double upper_bound_mean = 0.0, lower_bound_mean = 0.0, gap_point = 0.0, gap_se = 0.0, ci95_lo = 0.0, ci95_hi = 0.0, upper_95_bound = 0.0; };
[[nodiscard]] inline bool estimate_mak_morton_wood_saa_gap(
    std::span<const double> rep_optima, std::span<const double> oos_utilities, SaaGapReport& out) {
    const std::size_t M = rep_optima.size(), Np = oos_utilities.size();
    if (M < 2u || Np < 2u) return false;
    auto welford = [](std::span<const double> xs) noexcept {
        double mean = 0.0, m2 = 0.0;
        for (std::size_t i = 0; i < xs.size(); ++i) { const double d = xs[i] - mean; mean += d / static_cast<double>(i + 1u); m2 = std::fma(d, xs[i] - mean, m2); }
        return std::pair{mean, m2 / static_cast<double>(xs.size() - 1u)};
    };
    const auto [v_bar, s2_m] = welford(rep_optima); const auto [f_hat, s2_np] = welford(oos_utilities);
    const double vm = s2_m / static_cast<double>(M), vnp = s2_np / static_cast<double>(Np), se = std::sqrt(vm + vnp), raw = v_bar - f_hat;
    double t975 = 1.96, t95 = 1.645;
    if (se > DBL_MIN) {
        const double den = (vm * vm) / static_cast<double>(M - 1u) + (vnp * vnp) / static_cast<double>(Np - 1u);
        boost::math::students_t dist(std::max(1.0, (vm + vnp) * (vm + vnp) / std::max(DBL_MIN, den)));
        t975 = boost::math::quantile(dist, 0.975); t95 = boost::math::quantile(dist, 0.95);
    }
    out = {v_bar, f_hat, std::max(0.0, raw), se, std::max(0.0, raw - t975 * se), std::max(0.0, raw + t975 * se), std::max(0.0, raw + t95 * se)};
    return true;
}
```
