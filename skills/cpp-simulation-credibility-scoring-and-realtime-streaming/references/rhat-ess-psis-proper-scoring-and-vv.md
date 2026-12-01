# Split-$\hat{R}$, Bulk/Tail ESS, PSIS $\hat{k}$, Strictly Proper Scoring (`CRPS`) & Formal V&V

## 1. Automated Credibility Gate & Scoring Rule Reference Matrix

| Diagnostic / Metric | Pass Threshold / Formula | Failure Mode Caught |
| :--- | :--- | :--- |
| **Folded Split-$\hat{R}$** (Vehtari 2021) | $\max(\hat{R}_{\text{bulk}}, \hat{R}_{\text{folded}}) \le 1.01$ | Intra-chain non-stationarity, multimodality, and zero-mean heavy-tail scale mismatch |
| **Bulk-ESS & Tail-ESS** | Both $> 100 \times M_{\text{orig}}$ ($> 400$ for 4 chains) | High autocorrelation in posterior center ($z_{\text{bulk}}$) or 5%/95% quantile tails |
| **PSIS Pareto $\hat{k}$** (Vehtari 2024) | $\hat{k} \le 0.5$ ideal; $\le 0.7$ ok; **$> 0.70$ HARD GATE** | Infinite importance-weight variance ($\hat{k} > 0.5$ loses $O(S^{-1/2})$ CLT; $> 0.7$ unstable) |
| **Glynn–Whitt Sequential Gate** | $t_{\alpha/2,b-1}\hat{\sigma}_{\text{BM}}/\sqrt{n} + n^{-0.6} < \varepsilon$ | Premature early stopping in ergodic steady-state batch-means simulations |
| **PWM / Fair `CRPS`** | $O(M \log M)$ sorted-draw integral | Eliminates point-metric bias (MAE/RMSE/MAPE punish calibrated dispersion!) |
| **MMS + Roache `GCI` + `SBC`** | $\hat{p} \approx p_{\text{theory}}$; $r_n \sim \operatorname{Unif}\{0..L\}$ | Discretization coding bugs (`MMS`), coarse grids (`GCI`), and biased MCMC kernels (`SBC`) |

---

## 2. Vehtari Split-$\hat{R}$, Bulk/Tail ESS & PSIS Pareto $\hat{k}$ Gate

```cpp
#include <boost/math/distributions/normal.hpp>
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <numeric>
#include <numbers>
#include <span>
#include <utility>
#include <vector>

struct alignas(64) PredDiagnostics {
    double split_rhat_max{99.0}; // Gate: <= 1.01
    double ess_bulk_min{0.0};    // Gate: > 100.0 * num_chains
    double ess_tail_min{0.0};    // Gate: > 100.0 * num_chains
    double pareto_k_max{0.0};    // Gate: <= 0.70 (ideal <= 0.50; > 0.70 infinite-variance gate!)
    double mcse_mean{0.0};       // SD / sqrt(ess_bulk)
    bool   converged{false};
};

namespace detail {
[[nodiscard]] inline std::vector<double> blom_rank_normalize(std::span<const double> pooled) {
    const std::size_t S = pooled.size();
    std::vector<std::size_t> ord(S); std::iota(ord.begin(), ord.end(), 0);
    std::ranges::sort(ord, [&](std::size_t a, std::size_t b) { return pooled[a] < pooled[b]; });
    boost::math::normal_distribution<double> std_norm(0.0, 1.0);
    std::vector<double> z(S);
    for (std::size_t i = 0, j = 0; i < S; i = j) {
        for (j = i + 1; j < S && pooled[ord[j]] == pooled[ord[i]]; ++j) {}
        const double z_val = boost::math::quantile(std_norm, (0.5 * static_cast<double>(i + 1 + j) - 0.375) / (static_cast<double>(S) + 0.25));
        for (std::size_t k = i; k < j; ++k) z[ord[k]] = z_val;
    }
    return z;
}

[[nodiscard]] inline std::pair<double, double> split_rhat_and_ess(std::span<const double> z_split, std::size_t m, std::size_t n) {
    std::vector<double> c_mean(m, 0.0), c_var(m, 0.0);
    double grand = 0.0, W = 0.0, B = 0.0;
    for (std::size_t j = 0; j < m; ++j) {
        for (std::size_t t = 0; t < n; ++t) c_mean[j] += z_split[j * n + t] / static_cast<double>(n);
        grand += c_mean[j] / static_cast<double>(m);
        for (std::size_t t = 0; t < n; ++t) { const double d = z_split[j * n + t] - c_mean[j]; c_var[j] += (d * d) / static_cast<double>(n - 1); }
        W += c_var[j] / static_cast<double>(m);
    }
    for (std::size_t j = 0; j < m; ++j) B += (c_mean[j] - grand) * (c_mean[j] - grand);
    B *= static_cast<double>(n) / static_cast<double>(m - 1);
    if (W <= 0.0) return {1.0, static_cast<double>(m * n)};

    const double var_plus = (static_cast<double>(n - 1) * W + B) / static_cast<double>(n);
    auto rho_at = [&](std::size_t lag) {
        double gamma_m = 0.0;
        for (std::size_t j = 0; j < m; ++j) {
            double c = 0.0;
            for (std::size_t t = 0; t + lag < n; ++t) c += (z_split[j * n + t] - c_mean[j]) * (z_split[j * n + t + lag] - c_mean[j]);
            gamma_m += c / static_cast<double>(n * m);
        }
        return 1.0 - (W - gamma_m) / var_plus;
    };
    double tau = -1.0, prev_pair = 1e30;
    for (std::size_t t2 = 0; 2 * t2 + 1 < n; ++t2) {
        double p_t = rho_at(2 * t2) + rho_at(2 * t2 + 1);
        if (p_t <= 0.0) break;          // Geyer initial positive truncation
        p_t = std::min(p_t, prev_pair); // Geyer initial monotone truncation
        prev_pair = p_t; tau += 2.0 * p_t;
    }
    return {std::sqrt(var_plus / W), static_cast<double>(m * n) / std::max(1.0, tau)};
}
} // namespace detail

[[nodiscard]] inline PredDiagnostics evaluate_mcmc_diagnostics(
    std::span<const double> chains_row_major, std::size_t num_chains, std::size_t draws_per_chain, double pareto_k = 0.0) {
    const std::size_t n_half = draws_per_chain / 2, m_split = 2 * num_chains, S = m_split * n_half;
    std::vector<double> split_raw(S);
    for (std::size_t c = 0; c < num_chains; ++c)
        for (std::size_t h = 0; h < 2; ++h)
            for (std::size_t t = 0; t < n_half; ++t)
                split_raw[(2 * c + h) * n_half + t] = chains_row_major[c * draws_per_chain + h * n_half + t];

    const auto [rhat_bulk, ess_bulk] = detail::split_rhat_and_ess(detail::blom_rank_normalize(split_raw), m_split, n_half);
    std::vector<double> sorted_all = split_raw, folded(S), ind05(S), ind95(S);
    std::ranges::sort(sorted_all);
    const double med = 0.5 * (sorted_all[(S - 1) / 2] + sorted_all[S / 2]);
    const double q05 = sorted_all[static_cast<std::size_t>(0.05 * static_cast<double>(S - 1))];
    const double q95 = sorted_all[static_cast<std::size_t>(0.95 * static_cast<double>(S - 1))];
    double mean_all = 0.0, var_all = 0.0;
    for (std::size_t i = 0; i < S; ++i) {
        folded[i] = std::abs(split_raw[i] - med);
        ind05[i] = (split_raw[i] <= q05) ? 1.0 : 0.0; ind95[i] = (split_raw[i] <= q95) ? 1.0 : 0.0;
        mean_all += split_raw[i] / static_cast<double>(S);
    }
    for (double x : split_raw) var_all += (x - mean_all) * (x - mean_all);

    const double rhat_fold = detail::split_rhat_and_ess(detail::blom_rank_normalize(folded), m_split, n_half).first;
    const double ess_tail  = std::min(detail::split_rhat_and_ess(ind05, m_split, n_half).second,
                                      detail::split_rhat_and_ess(ind95, m_split, n_half).second);
    PredDiagnostics d{std::max(rhat_bulk, rhat_fold), ess_bulk, ess_tail, pareto_k,
                      std::sqrt(var_all / static_cast<double>(S - 1)) / std::sqrt(ess_bulk), false};
    const double gate = 100.0 * static_cast<double>(num_chains);
    d.converged = (d.split_rhat_max <= 1.01) && (d.ess_bulk_min > gate) && (d.ess_tail_min > gate) && (d.pareto_k_max <= 0.70);
    return d;
}

// Zhang & Stephens (2009) Empirical Bayes PSIS Generalized Pareto k_hat (Pickands sign: k > 0 heavy tail)
[[nodiscard]] inline double psis_pareto_k_hat(std::span<const double> raw_weights) {
    std::vector<double> r(raw_weights.begin(), raw_weights.end()); std::ranges::sort(r);
    const std::size_t S = r.size();
    const std::size_t M = std::max<std::size_t>(5, static_cast<std::size_t>(std::min(0.2 * static_cast<double>(S), 3.0 * std::sqrt(static_cast<double>(S)))));
    const double u_cut = r[S - M - 1];
    std::vector<double> exc;
    for (std::size_t i = S - M; i < S; ++i) if (r[i] > u_cut) exc.push_back(r[i] - u_cut);
    if (exc.size() < 5) return 0.0;

    const std::size_t n = exc.size(), m_grid = 20 + static_cast<std::size_t>(std::sqrt(static_cast<double>(n)));
    const double x_max = exc.back(), x_q25 = exc[n / 4], nd = static_cast<double>(n);
    std::vector<double> theta(m_grid), log_lik(m_grid);
    for (std::size_t j = 0; j < m_grid; ++j) {
        theta[j] = (1.0 / x_max) + (1.0 - std::sqrt(static_cast<double>(m_grid) / (static_cast<double>(j) + 0.5))) / (3.0 * x_q25);
        double k_j = 0.0;
        for (double x : exc) k_j += std::log1p(-theta[j] * x) / nd;
        log_lik[j] = nd * (std::log(-theta[j] / k_j) - k_j - 1.0);
    }
    double theta_hat = 0.0, k_hat = 0.0;
    for (std::size_t j = 0; j < m_grid; ++j) {
        double denom = 0.0;
        for (std::size_t l = 0; l < m_grid; ++l) denom += std::exp(log_lik[l] - log_lik[j]);
        theta_hat += theta[j] / denom;
    }
    for (double x : exc) k_hat += std::log1p(-theta_hat * x) / nd;
    return (nd * k_hat + 2.5) / (nd + 5.0);
}
```

---

## 3. Strictly Proper Scoring (`CRPS`, Energy), Expanding-Window CV & Formal V&V

- **Expanding-Window Time-Series CV:** Never use random $k$-fold splits on temporal series (future shocks leak into past features/scalers!). Evaluate origin $t_0 + s \cdot \Delta$ strictly on training slice `[0, t_0 + s * Delta)` against horizon `[t_0 + s * Delta, t_0 + s * Delta + H)`.

```cpp
// 1. O(M log M) Sorted-Draw PWM CRPS + Ferro (2014) Unbiased Fair CRPS + Exact Gaussian CRPS
struct CrpsScores { double ecdf_crps, fair_crps; };

[[nodiscard]] inline CrpsScores crps_ensemble_sorted(std::span<double> draws, double y) {
    std::ranges::sort(draws);
    const std::size_t M = draws.size();
    const double md = static_cast<double>(M);
    double pwm_sum = 0.0, l1_sum = 0.0, spread_sum = 0.0;
    for (std::size_t idx = 0; idx < M; ++idx) {
        const double xi = draws[idx], i1 = static_cast<double>(idx + 1);
        pwm_sum += (xi - y) * (((y < xi) ? md : 0.0) - i1 + 0.5);
        l1_sum  += std::abs(xi - y); spread_sum += (2.0 * i1 - md - 1.0) * xi;
    }
    return {(2.0 / (md * md)) * pwm_sum, (l1_sum / md) - spread_sum / (md * (md - 1.0))};
}

[[nodiscard]] inline double crps_gaussian_exact(double mu, double sigma, double y) noexcept {
    const double z = (y - mu) / sigma;
    const double phi = (1.0 / std::sqrt(2.0 * std::numbers::pi)) * std::exp(-0.5 * z * z);
    const double Phi = 0.5 * std::erfc(-z / std::numbers::sqrt2);
    return sigma * (z * (2.0 * Phi - 1.0) + 2.0 * phi - 1.0 / std::sqrt(std::numbers::pi));
}

// 2. Multivariate Unbiased Energy Score: E||X - y||_2 - 0.5 * E||X - X'||_2
[[nodiscard]] inline double energy_score_fair(std::span<const double> X_row_major,
                                              std::size_t M, std::size_t d, std::span<const double> y) noexcept {
    double t1 = 0.0, t2 = 0.0, md = static_cast<double>(M);
    for (std::size_t i = 0; i < M; ++i) {
        double sq_y = 0.0;
        for (std::size_t c = 0; c < d; ++c) sq_y += (X_row_major[i * d + c] - y[c]) * (X_row_major[i * d + c] - y[c]);
        t1 += std::sqrt(sq_y);
        for (std::size_t j = i + 1; j < M; ++j) {
            double sq_ij = 0.0;
            for (std::size_t c = 0; c < d; ++c) { const double df = X_row_major[i * d + c] - X_row_major[j * d + c]; sq_ij += df * df; }
            t2 += 2.0 * std::sqrt(sq_ij);
        }
    }
    return (t1 / md) - 0.5 * t2 / (md * (md - 1.0));
}

// 3. ASME V&V 20 Roache GCI (Observed Order p_hat) & Talts-Betancourt SBC Rank Statistic
struct GciResult { double p_observed, gci_fine; };

[[nodiscard]] inline GciResult roache_gci_h_2h_4h(double phi_h, double phi_2h, double phi_4h, double safety_factor = 1.25) noexcept {
    const double e_2h = std::abs(phi_4h - phi_2h), e_h = std::abs(phi_2h - phi_h);
    const double p_obs = std::log(e_2h / e_h) / std::log(2.0);
    return {p_obs, safety_factor * e_h / (std::pow(2.0, p_obs) - 1.0)};
}

[[nodiscard]] inline std::size_t sbc_rank_stat(std::span<const double> post_draws, double theta_true, double u_tie_01) noexcept {
    std::size_t less = 0, equal = 0;
    for (double x : post_draws) { less += (x < theta_true); equal += (x == theta_true); }
    return less + static_cast<std::size_t>(u_tie_01 * static_cast<double>(equal + 1));
}
```
