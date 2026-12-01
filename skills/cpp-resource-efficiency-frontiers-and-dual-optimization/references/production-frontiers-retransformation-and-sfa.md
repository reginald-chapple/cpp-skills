# Production Frontiers, Log-Space Retransformation & Stochastic Frontier Analysis

## 1. Efficiency Ratio ($\eta_k$) vs. Net Value Separation & Analytical Translog Frontiers

Under the universal `Plan` architecture, resource efficiency is an independent capability owned by the `Plan`, never owned by `PredModel`. Across $K$ candidate setpoints in 64-byte-aligned SoA layout `X_soa[j * K + k]`, **never confuse the unit efficiency ratio with the optimization objective**:
- **Economic Efficiency Ratio:** $\eta_k = \frac{p_y \mathbb{E}[Y_k]}{p_x^T x_k}$ (useful output value per dollar of input).
- **Expected Net Value:** $\text{NV}_k = p_y \mathbb{E}[Y_k] - p_x^T x_k$ (total economic surplus generated).

A pilot micro-batch spending \$100 to produce \$250 achieves $\eta_A = 2.50$ with $\text{NV}_A = \$150$, whereas a full shift spending \$10,000 to produce \$18,000 has lower unit efficiency $\eta_B = 1.80$ yet generates $\text{NV}_B = \$8,000$. Retain **both** metrics and guard divisions with `!(total_cost > DBL_MIN) || !std::isfinite(rev_k)` (`!(x > DBL_MIN)` catches `0.0`, negatives, subnormals, **and** `NaN`).

### Overflow-Safe Log-Space Cobb–Douglas & Translog (`APP`, `MPP`, `MVP` Gap)
Evaluating $\prod_{j=1}^p X_{jk}^{\beta_j}$ directly overflows/underflows `binary64` when $p$ grows or units span $10^{-6}\text{–}10^6$. Evaluate Christensen–Jorgenson–Lau's (1973) **Translog** frontier ($\Gamma = 0 \implies$ **Cobb–Douglas**):

$$\ln Y_k = \beta_0 + \sum_{j=1}^p \beta_j \ln X_{jk} + \frac{1}{2}\sum_{j=1}^p \sum_{m=1}^p \gamma_{jm} \ln X_{jk} \ln X_{mk}, \qquad \gamma_{jm} = \gamma_{mj}$$

Assert $|\gamma_{jm} - \gamma_{mj}| \le 10^{-12}$ so analytical elasticities $\varepsilon_{jk} = \beta_j + \sum_{m=1}^p \gamma_{jm}\ln X_{mk}$, $\text{APP}_{jk} = Y_k / X_{jk}$, $\text{MPP}_{jk} = \varepsilon_{jk} \text{APP}_{jk}$, and KKT Marginal Value Product gaps $\text{MVP}_{jk} - (p_{x_j} + \lambda^* c_j) = p_y \text{MPP}_{jk} - (p_{x_j} + \lambda^* c_j)$ have zero truncation error:

```cpp
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <memory>
#include <span>

struct ScratchArena {
    std::byte* base = nullptr; std::size_t capacity = 0, offset = 0;
    [[nodiscard]] double* alloc_aligned64(std::size_t count) noexcept {
        const std::size_t pad = (64u - (reinterpret_cast<std::uintptr_t>(base + offset) & 63u)) & 63u, bytes = count * sizeof(double);
        if (offset + pad + bytes > capacity) return nullptr;
        auto* ptr = reinterpret_cast<double*>(base + offset + pad); offset += pad + bytes; return ptr;
    }
};

struct ResourceSpec {
    std::span<const double> unit_costs, budget_weights; // [p] p_x and optional c_j
    double output_price = 1.0, budget_cap = std::numeric_limits<double>::infinity(), shadow_price = 0.0;
};

[[nodiscard]] inline bool eval_translog_and_efficiency_soa(
    const double* __restrict X_soa, std::size_t p, std::size_t K, double beta0,
    std::span<const double> beta, std::span<const double> gamma_sym, double retransform_mult,
    const ResourceSpec& spec, double* __restrict yield_out, double* __restrict net_value_out,
    double* __restrict efficiency_out, double* __restrict mpp_out_soa, double* __restrict mvp_gap_out_soa, ScratchArena scratch) noexcept {
    if (!X_soa || !yield_out || !net_value_out || !efficiency_out || beta.size() != p || spec.unit_costs.size() != p || !(retransform_mult > 0.0)) return false;
    if (!gamma_sym.empty()) {
        if (gamma_sym.size() != p * p) return false;
        for (std::size_t j = 0; j < p; ++j)
            for (std::size_t m = j + 1u; m < p; ++m) if (std::abs(gamma_sym[j * p + m] - gamma_sym[m * p + j]) > 1e-12) return false;
    }
    double* __restrict ln_x = scratch.alloc_aligned64(p * K); double* __restrict total_cost = scratch.alloc_aligned64(K);
    if (!ln_x || !total_cost) return false;

    const double* X = std::assume_aligned<64>(X_soa);
    std::fill_n(yield_out, K, beta0); std::fill_n(total_cost, K, 0.0);
    for (std::size_t j = 0; j < p; ++j)
        for (std::size_t k = 0; k < K; ++k) {
            const double x = X[j * K + k];
            if (!(x > DBL_MIN) || !std::isfinite(x)) return false;
            ln_x[j * K + k] = std::log(x); total_cost[k] = std::fma(spec.unit_costs[j], x, total_cost[k]);
        }
    for (std::size_t j = 0; j < p; ++j) {
        for (std::size_t k = 0; k < K; ++k) yield_out[k] = std::fma(beta[j], ln_x[j * K + k], yield_out[k]);
        if (!gamma_sym.empty())
            for (std::size_t m = 0; m < p; ++m)
                for (std::size_t k = 0; k < K; ++k)
                    yield_out[k] = std::fma(0.5 * gamma_sym[j * p + m] * ln_x[j * K + k], ln_x[m * K + k], yield_out[k]);
    }
    for (std::size_t k = 0; k < K; ++k) {
        if (yield_out[k] > 709.0) return false;
        const double y_k = std::exp(yield_out[k]) * retransform_mult, rev_k = spec.output_price * y_k;
        yield_out[k] = y_k; net_value_out[k] = rev_k - total_cost[k];
        efficiency_out[k] = (!(total_cost[k] > DBL_MIN) || !std::isfinite(rev_k))
                          ? std::numeric_limits<double>::quiet_NaN() : (rev_k / total_cost[k]);
    }
    if (mpp_out_soa && mvp_gap_out_soa) {
        const double lam = (std::isfinite(spec.budget_cap) && spec.shadow_price > 0.0) ? spec.shadow_price : 0.0;
        for (std::size_t j = 0; j < p; ++j) {
            const double eff_cost_j = spec.unit_costs[j] + lam * (spec.budget_weights.empty() ? spec.unit_costs[j] : spec.budget_weights[j]);
            for (std::size_t k = 0; k < K; ++k) {
                double elast = beta[j];
                if (!gamma_sym.empty())
                    for (std::size_t m = 0; m < p; ++m) elast = std::fma(gamma_sym[j * p + m], ln_x[m * K + k], elast);
                const double mpp = elast * (yield_out[k] / X[j * K + k]);
                mpp_out_soa[j * K + k] = mpp; mvp_gap_out_soa[j * K + k] = std::fma(spec.output_price, mpp, -eff_cost_j);
            }
        }
    }
    return true;
}
```

---

## 2. Eliminating Log-Space Retransformation Bias & `SFA` Tail Underflow

Fitting $\ln Y_i = x_i^T \beta + \varepsilon_i$ ($\mathbb{E}[\varepsilon_i \mid x_i] = 0$) implies $\mathbb{E}[Y_i \mid x_i] = \exp(x_i^T \beta)\mathbb{E}[\exp(\varepsilon_i \mid x_i)] > \exp(x_i^T \beta)$ by Jensen's inequality (Manning 1998; at $\sigma = 0.45$, $\exp(\frac{1}{2}\sigma^2) = 1.1066$, a **~10% bias**!):

| Estimator | Natural-Scale Mapping $\widehat{\mathbb{E}}[Y \mid x]$ | Distributional Requirement & Numerical Guard |
| :--- | :--- | :--- |
| **Log-Link Gamma GLM** | $\exp(x^T \hat{\beta}_{\text{GLM}})$ (`retransform_mult = 1.0`) | $\operatorname{Var}(Y \mid x) \propto \mu^2$; handles $x$-dependent heteroscedasticity; solve IRLS via **Householder QR** ($\kappa_2$ unsquared!). |
| **Homoscedastic Log-Normal** | $\exp(x^T \hat{\beta}_{\text{OLS}}) \cdot \exp(\frac{1}{2}s^2)$ | Gaussian homoscedastic $\varepsilon_i \sim \mathcal{N}(0, \sigma^2)$, $s^2 = \text{RSS}/(n - p)$; biased if $\sigma_i^2(x_i)$ varies! |
| **Duan (1983) Smearing** | $\exp(x^T \hat{\beta}_{\text{OLS}}) \cdot \frac{1}{n}\sum_{i=1}^n \exp(e_i)$ | Nonparametric i.i.d. skewed/heavy-tailed $e_i$; evaluate $\exp(\operatorname{lse}(e) - \ln n)$ via shifted `log1p` LSE. |

### Stochastic Frontier Analysis (`SFA`) & Asymptotic `log-erfcx` Guard
Aigner–Lovell–Schmidt (1977), Jondrow et al. (1982), and Battese–Coelli (1995) decompose $\varepsilon_k = v_k \mp u_k$ ($v_k \sim \mathcal{N}(0, \sigma_v^2),\; u_k \sim \mathcal{N}^+(0, \sigma_u^2),\; \sigma^2 = \sigma_v^2 + \sigma_u^2,\; \mu_{*k} = \mp \varepsilon_k \sigma_u^2 / \sigma^2,\; \sigma_* = \sigma_v \sigma_u / \sigma$). With $x_2 = -\frac{\mu_{*k}}{\sigma_* \sqrt{2}}$ and $x_1 = x_2 + \frac{\sigma_*}{\sqrt{2}}$, $-\mu_{*k} + \frac{1}{2}\sigma_*^2 = x_1^2 - x_2^2$ **identically**. When $x_2 > 24$ ($\mu_{*k}/\sigma_* < -33.9$), $\Phi(\mu_{*k}/\sigma_* - \sigma_*) / \Phi(\mu_{*k}/\sigma_*)$ underflows toward `0.0 / 0.0 -> NaN`; canceling $x_1^2 - x_2^2$ leaves $\ln\operatorname{erfcx}(x_1) - \ln\operatorname{erfcx}(x_2) \to 0^-$ smoothly!

```cpp
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstddef>
#include <limits>
#include <numbers>
#include <span>
#include <vector>

[[nodiscard]] inline bool solve_householder_qr(
    std::vector<double> A, std::vector<double> b, std::size_t m, std::size_t n, std::span<double> x_out) {
    if (m < n || A.size() != m * n || b.size() != m || x_out.size() != n) return false;
    std::vector<double> r_diag(n, 0.0);
    for (std::size_t k = 0; k < n; ++k) {
        double norm_sq = 0.0;
        for (std::size_t i = k; i < m; ++i) norm_sq = std::fma(A[i * n + k], A[i * n + k], norm_sq);
        const double norm = std::sqrt(norm_sq);
        if (!(norm > 1e-14)) return false;
        const double akk = A[k * n + k], alpha = (akk >= 0.0) ? -norm : norm;
        const double inv_v = 1.0 / std::sqrt(std::max(DBL_MIN, 2.0 * (norm_sq - akk * alpha)));
        A[k * n + k] -= alpha; r_diag[k] = alpha;
        for (std::size_t i = k; i < m; ++i) A[i * n + k] *= inv_v;
        for (std::size_t j = k + 1u; j < n; ++j) {
            double dot = 0.0;
            for (std::size_t i = k; i < m; ++i) dot = std::fma(A[i * n + k], A[i * n + j], dot);
            for (std::size_t i = k; i < m; ++i) A[i * n + j] = std::fma(-2.0 * dot, A[i * n + k], A[i * n + j]);
        }
        double dot_b = 0.0;
        for (std::size_t i = k; i < m; ++i) dot_b = std::fma(A[i * n + k], b[i], dot_b);
        for (std::size_t i = k; i < m; ++i) b[i] = std::fma(-2.0 * dot_b, A[i * n + k], b[i]);
    }
    for (std::size_t k = n; k-- > 0;) {
        double s = b[k];
        for (std::size_t j = k + 1u; j < n; ++j) s = std::fma(-A[k * n + j], x_out[j], s);
        x_out[k] = s / r_diag[k];
    }
    return true;
}

[[nodiscard]] inline bool fit_gamma_log_glm_qr(
    std::span<const double> X_row, std::span<const double> y, std::size_t n, std::size_t p, std::span<double> beta_out, int max_iters = 50) {
    if (X_row.size() != n * p || y.size() != n || beta_out.size() != p || n <= p) return false;
    std::vector<double> z(n), b_cand(p), b_try(p);
    for (std::size_t i = 0; i < n; ++i) { if (!(y[i] > DBL_MIN)) return false; z[i] = std::log(y[i]); }
    if (!solve_householder_qr({X_row.begin(), X_row.end()}, z, n, p, beta_out)) return false;
    auto eval_eta = [&](std::size_t i, std::span<const double> b) noexcept {
        double eta = 0.0;
        for (std::size_t j = 0; j < p; ++j) eta = std::fma(X_row[i * p + j], b[j], eta);
        return std::clamp(eta, -500.0, 500.0);
    };
    auto deviance = [&](std::span<const double> b) noexcept {
        double dev = 0.0;
        for (std::size_t i = 0; i < n; ++i) { const double r = y[i] * std::exp(-eval_eta(i, b)); dev += 2.0 * (-std::log(r) + r - 1.0); }
        return dev;
    };
    double cur_dev = deviance(beta_out);
    for (int it = 0; it < max_iters; ++it) {
        for (std::size_t i = 0; i < n; ++i) { const double e = eval_eta(i, beta_out); z[i] = e + y[i] * std::exp(-e) - 1.0; }
        if (!solve_householder_qr({X_row.begin(), X_row.end()}, z, n, p, b_cand)) return false;
        double step = 1.0, next_dev = cur_dev;
        for (int ls = 0; ls < 20; ++ls) {
            for (std::size_t j = 0; j < p; ++j) b_try[j] = beta_out[j] + step * (b_cand[j] - beta_out[j]);
            next_dev = deviance(b_try);
            if (std::isfinite(next_dev) && next_dev <= cur_dev + 1e-12 * (1.0 + cur_dev)) break;
            step *= 0.5;
        }
        double dx = 0.0;
        for (std::size_t j = 0; j < p; ++j) { dx = std::max(dx, std::abs(b_try[j] - beta_out[j])); beta_out[j] = b_try[j]; }
        cur_dev = next_dev; if (dx < 1e-10) return true;
    }
    return true;
}

[[nodiscard]] inline double lognormal_retransform_mult(std::span<const double> log_resid, std::size_t dof_p) noexcept {
    if (log_resid.size() <= dof_p) return std::numeric_limits<double>::quiet_NaN();
    double rss = 0.0;
    for (double e : log_resid) rss = std::fma(e, e, rss);
    return std::exp(0.5 * rss / static_cast<double>(log_resid.size() - dof_p));
}

[[nodiscard]] inline double duan_smearing_factor(std::span<const double> log_resid) noexcept {
    if (log_resid.empty()) return std::numeric_limits<double>::quiet_NaN();
    const auto it_max = std::max_element(log_resid.begin(), log_resid.end());
    const auto k_max = static_cast<std::size_t>(it_max - log_resid.begin());
    double s = 0.0, c = 0.0;
    for (std::size_t i = 0; i < log_resid.size(); ++i) {
        if (i == k_max) continue;
        const double w = std::exp(log_resid[i] - *it_max), t = s + w;
        c += (std::abs(s) >= std::abs(w)) ? ((s - t) + w) : ((w - t) + s); s = t;
    }
    return std::exp((*it_max + std::log1p(std::max(0.0, s + c))) - std::log(static_cast<double>(log_resid.size())));
}

[[nodiscard]] inline double log_erfcx_asymp(double x) noexcept {
    const double u = 0.5 / (x * x);
    return -std::log(x) - 0.5 * std::log(std::numbers::pi) + std::log(1.0 + u * (-1.0 + u * (3.0 + u * (-15.0 + u * (105.0 - 945.0 * u)))));
}

[[nodiscard]] inline bool eval_sfa_technical_efficiency_soa(
    std::span<const double> log_residuals, double sigma_v, double sigma_u, std::span<double> te_out, bool is_cost_frontier = false) noexcept {
    if (log_residuals.size() != te_out.size() || !(sigma_v > 0.0) || !(sigma_u >= 0.0)) return false;
    if (sigma_u <= DBL_MIN) { std::fill(te_out.begin(), te_out.end(), 1.0); return true; }
    const double sig2 = sigma_v * sigma_v + sigma_u * sigma_u, sig_star = (sigma_v * sigma_u) / std::sqrt(sig2), sign = is_cost_frontier ? 1.0 : -1.0;
    for (std::size_t k = 0; k < log_residuals.size(); ++k) {
        if (!std::isfinite(log_residuals[k])) { te_out[k] = std::numeric_limits<double>::quiet_NaN(); continue; }
        const double mu_star = sign * log_residuals[k] * (sigma_u * sigma_u) / sig2;
        const double x2 = -(mu_star / sig_star) * (std::numbers::sqrt2 * 0.5), x1 = x2 + sig_star * (std::numbers::sqrt2 * 0.5);
        const double log_te = (x2 > 24.0) ? (log_erfcx_asymp(x1) - log_erfcx_asymp(x2))
                            : (x1 > 24.0) ? ((-mu_star + 0.5 * sig_star * sig_star) - x1 * x1 + log_erfcx_asymp(x1) - std::log(std::erfc(x2)))
                                          : ((-mu_star + 0.5 * sig_star * sig_star) + std::log(std::erfc(x1)) - std::log(std::erfc(x2)));
        te_out[k] = std::clamp(std::exp(log_te), 0.0, 1.0);
    }
    return true;
}
```
