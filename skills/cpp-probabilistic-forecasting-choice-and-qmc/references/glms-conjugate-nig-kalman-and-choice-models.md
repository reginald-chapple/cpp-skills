# GLMs, Exact Conjugate NIG, Joseph-Form Kalman, Choice/Ranking & Pearl SCMs

## 1. Option Cardinality & Tractability Dispatch Matrix

| Cardinality & Task | Canonical Model Families | Estimator / Update | Predictive Output & Safeguard |
| :--- | :--- | :--- | :--- |
| **$K = 1$ Tabular GLM** | Gaussian, Poisson ($\ln\mu$), Gamma ($-1/\mu$), Bernoulli ($\operatorname{logit}\mu$) | Householder-QR IRLS (`dgels_`) + step-halving | Concave canonical log-likelihood; avoids $\kappa(X^T W X) = \kappa(X)^2$ blowup |
| **$K = 1$ Conjugate Linear** | Normal-Inverse-Gamma ($\beta,\sigma^2 \mid \mathcal{D}$) | Cholesky precision $\Lambda_n = \Lambda_0 + X^T X$ | Exact analytical **Student-$t_{2a_n}$** separating noise $1$ from leverage $x_*^T \Lambda_n^{-1} x_*$ |
| **$K = 1$ State-Space** | Linear Kalman, Scaled UKF ($2L+1$ sigma pts) | **Joseph-form** $P$ + $\frac{1}{2}(P+P^T)$ / $UDU^T$ | Preserves SPD covariance (short-form $(I-KH)P^-$ goes negative!) |
| **$K = 2$ / $K \ge 2$ Ranking** | Bradley–Terry, Rao–Kupper ties, Plackett–Luce | Hunter (2004) MM / Newman MAP fixed-point | Weak MAP prior ($a > 0$) prevents $\hat{\pi}_i \to \infty$ on unbeaten/disconnected graphs |
| **$K \ge 2$ Discrete Choice** | MNL, Nested Logit ($I_\ell$), QMC Mixed Logit | Strong-Wolfe L-BFGS + `log1p` Softmax | Nested inclusive value $\lambda_\ell \in (0, 1]$ cures MNL Red-Bus/Blue-Bus IIA |
| **$K \ge 2$ Causal SCM** | Pearl Structural Causal DAG $V_j = f_j(\operatorname{pa}_j, U_j)$ | Rung-2 $\operatorname{do}(A=a_k)$ vs Rung-3 Abduction | Unit counterfactuals require abducting $U \mid e_{\text{obs}}$ before graph surgery! |

---

## 2. Stabilized Primitives, Exact Conjugate NIG & Householder-QR IRLS

```cpp
#define ACCELERATE_NEW_LAPACK 1
#include <Accelerate/Accelerate.h> // On Linux: <cblas.h> + <lapack.h>
#include <boost/math/distributions/students_t.hpp>
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <limits>
#include <mdspan>
#include <span>
#include <vector>

template <typename T>
using ColMatrix = std::mdspan<T, std::dextents<std::size_t, 2>, std::layout_left>;

// 1. Blanchard-Higham-Higham (2021) Shifted log1p Log-Sum-Exp & Softmax (Neumaier compensated)
[[nodiscard]] inline double logsumexp_softmax(std::span<const double> x,
                                              std::span<double> probs_out = {}) noexcept {
    if (x.empty()) return -std::numeric_limits<double>::infinity();
    std::size_t k_max = 0;
    double m = x[0];
    for (std::size_t i = 1; i < x.size(); ++i) if (x[i] > m) { m = x[i]; k_max = i; }
    if (!std::isfinite(m)) {
        if (!probs_out.empty()) std::ranges::fill(probs_out, std::numeric_limits<double>::quiet_NaN());
        return m;
    }
    double s = 0.0, comp = 0.0;
    for (std::size_t i = 0; i < x.size(); ++i) {
        const double w = (i == k_max) ? 1.0 : std::exp(x[i] - m);
        if (!probs_out.empty()) probs_out[i] = w;
        if (i != k_max) {
            const double t = s + w;
            comp += (std::abs(s) >= std::abs(w)) ? ((s - t) + w) : ((w - t) + s);
            s = t;
        }
    }
    s += comp;
    if (!probs_out.empty()) for (double& p : probs_out) p /= (1.0 + s);
    return m + std::log1p(s); // Preserves tiny s < 1e-17 where std::log(1.0 + s) underflows to 0!
}

// 2. Shift-Invariant Welford + Chan-Golub-LeVeque Parallel Mean & Covariance Merge
struct CovSummary {
    std::size_t n{0};
    std::vector<double> mean, C;
    explicit CovSummary(std::size_t d) : mean(d, 0.0), C(d * d, 0.0) {}

    void update(std::span<const double> x) noexcept {
        const std::size_t d = mean.size();
        const double inv_n = 1.0 / static_cast<double>(++n);
        std::vector<double> delta(d);
        for (std::size_t i = 0; i < d; ++i) { delta[i] = x[i] - mean[i]; mean[i] += delta[i] * inv_n; }
        for (std::size_t j = 0; j < d; ++j)
            for (std::size_t i = 0; i < d; ++i) C[i + j * d] += delta[i] * (x[j] - mean[j]);
    }

    [[nodiscard]] static CovSummary merge(const CovSummary& A, const CovSummary& B) {
        if (A.n == 0) return B;
        if (B.n == 0) return A;
        const std::size_t d = A.mean.size();
        CovSummary out(d); out.n = A.n + B.n;
        const double na = static_cast<double>(A.n), nb = static_cast<double>(B.n), nt = na + nb, sc = (na * nb) / nt;
        for (std::size_t i = 0; i < d; ++i) out.mean[i] = A.mean[i] + (B.mean[i] - A.mean[i]) * (nb / nt);
        for (std::size_t j = 0; j < d; ++j)
            for (std::size_t i = 0; i < d; ++i)
                out.C[i + j * d] = A.C[i + j * d] + B.C[i + j * d] + sc * (B.mean[i] - A.mean[i]) * (B.mean[j] - A.mean[j]);
        return out;
    }
};

// 3. Exact Conjugate Normal-Inverse-Gamma (NIG) Regression -> Analytical Student-t_{2*a_n}
struct NigPosterior {
    std::size_t p{0};
    std::vector<double> L_chol, mu_n;
    double a_n{0.0}, b_n{0.0};
    struct Predictive { double mean, aleatory_var, epistemic_var, q05, q50, q95; };

    [[nodiscard]] static NigPosterior fit(ColMatrix<const double> X, std::span<const double> y,
                                          std::span<const double> mu0, ColMatrix<const double> Lambda0,
                                          double a0, double b0) {
        const int n = static_cast<int>(X.extent(0)), pi = static_cast<int>(X.extent(1)), nrhs = 1;
        const std::size_t p = X.extent(1);
        NigPosterior post{p, std::vector<double>(p * p), std::vector<double>(p), a0 + 0.5 * n, b0};
        std::vector<double> rhs(p, 0.0);
        for (std::size_t j = 0; j < p; ++j)
            for (std::size_t i = 0; i < p; ++i) { post.L_chol[i + j * p] = Lambda0[i, j]; rhs[i] += Lambda0[i, j] * mu0[j]; }
        cblas_dsyrk(CblasColMajor, CblasLower, CblasTrans, pi, n, 1.0, X.data_handle(), static_cast<int>(X.stride(1)), 1.0, post.L_chol.data(), pi);
        cblas_dgemv(CblasColMajor, CblasTrans, n, pi, 1.0, X.data_handle(), static_cast<int>(X.stride(1)), y.data(), 1, 1.0, rhs.data(), 1);
        const char uplo = 'L'; int info = 0;
        dpotrf_(&uplo, &pi, post.L_chol.data(), &pi, &info);
        post.mu_n = rhs;
        dpotrs_(&uplo, &pi, &nrhs, post.L_chol.data(), &pi, post.mu_n.data(), &pi, &info);
        double q0 = 0.0, qn = 0.0;
        for (std::size_t j = 0; j < p; ++j) for (std::size_t i = 0; i < p; ++i) q0 += mu0[i] * Lambda0[i, j] * mu0[j];
        for (std::size_t i = 0; i < p; ++i) qn += post.mu_n[i] * rhs[i];
        post.b_n = b0 + 0.5 * (cblas_ddot(n, y.data(), 1, y.data(), 1) + q0 - qn);
        return post;
    }

    [[nodiscard]] Predictive predict(std::span<const double> x_star) const {
        const int pi = static_cast<int>(p);
        const double mean = cblas_ddot(pi, x_star.data(), 1, mu_n.data(), 1);
        std::vector<double> v(x_star.begin(), x_star.end());
        cblas_dtrsv(CblasColMajor, CblasLower, CblasNoTrans, CblasNonUnit, pi, L_chol.data(), pi, v.data(), 1);
        const double lev = cblas_ddot(pi, v.data(), 1, v.data(), 1), scale = std::sqrt((b_n / a_n) * (1.0 + lev));
        const double aleatory = (a_n > 1.0) ? (b_n / (a_n - 1.0)) : INFINITY;
        const double t95 = boost::math::quantile(boost::math::students_t{2.0 * a_n}, 0.95);
        return {mean, aleatory, aleatory * lev, mean - t95 * scale, mean, mean + t95 * scale};
    }
};

// 4. Householder-QR IRLS for Poisson Demand GLM (solves sqrt(W)*X*beta = sqrt(W)*z via dgels_)
[[nodiscard]] inline std::vector<double> fit_poisson_glm_qr_irls(
    ColMatrix<const double> X, std::span<const double> y, int max_iter = 25) {
    const int n = static_cast<int>(X.extent(0)), p = static_cast<int>(X.extent(1)), nrhs = 1;
    std::vector<double> beta(static_cast<std::size_t>(p), 0.0), A_w(static_cast<std::size_t>(n * p)), z_w(static_cast<std::size_t>(n));
    const char trans = 'N'; int lwork = -1, info = 0; double wk = 0.0;
    dgels_(&trans, &n, &p, &nrhs, A_w.data(), &n, z_w.data(), &n, &wk, &lwork, &info);
    lwork = static_cast<int>(wk); std::vector<double> work(static_cast<std::size_t>(lwork));
    for (int iter = 0; iter < max_iter; ++iter) {
        for (int i = 0; i < n; ++i) {
            double eta = 0.0;
            for (int j = 0; j < p; ++j) eta += X[static_cast<std::size_t>(i), static_cast<std::size_t>(j)] * beta[static_cast<std::size_t>(j)];
            const double mu = std::exp(std::clamp(eta, -20.0, 20.0)), sw = std::sqrt(mu);
            z_w[static_cast<std::size_t>(i)] = sw * (eta + (y[static_cast<std::size_t>(i)] - mu) / mu);
            for (int j = 0; j < p; ++j) A_w[static_cast<std::size_t>(i + j * n)] = sw * X[static_cast<std::size_t>(i), static_cast<std::size_t>(j)];
        }
        dgels_(&trans, &n, &p, &nrhs, A_w.data(), &n, z_w.data(), &n, work.data(), &lwork, &info);
        double step = 0.0;
        for (int j = 0; j < p; ++j) {
            step = std::max(step, std::abs(z_w[static_cast<std::size_t>(j)] - beta[static_cast<std::size_t>(j)]));
            beta[static_cast<std::size_t>(j)] = z_w[static_cast<std::size_t>(j)];
        }
        if (step < 1e-9) break;
    }
    return beta;
}
```

---

## 3. Joseph-Form Kalman, Hunter MM Plackett–Luce & Pearl Rung-3 Counterfactuals

- **Nested Logit vs MNL IIA Trap:** Adding an identical clone ("Blue Bus" beside "Red Bus") splits MNL share from $(50\%, 50\%)$ to $(50\%, 25\%, 25\%)$—stealing share from Auto instead of Bus! Group correlated options into nest $B_\ell$ with dissimilarity $\lambda_\ell \in (0, 1]$ and inclusive value $I_\ell = \ln \sum_{m \in B_\ell} \exp(V_m / \lambda_\ell)$ (`logsumexp_softmax`), giving $P(j) = P(j \mid B_\ell) P(B_\ell)$.
- **Scaled UKF over EKF:** Propagate $2L + 1$ deterministic Cholesky sigma points $\mathcal{X}_0 = \hat{x}$, $\mathcal{X}_i = \hat{x} \pm \sqrt{L + \lambda}\, L_{\text{chol},*,i}$ ($\alpha = 10^{-3}, \beta = 2, \kappa = 0$) for 2nd-order nonlinear accuracy without brittle Jacobians.

```cpp
// 1. Joseph-Form Stabilized Kalman Covariance: P = (I - K H) P^- (I - K H)^T + K R K^T
inline void kalman_joseph_cov_update(ColMatrix<const double> P_minus, ColMatrix<const double> K,
                                     ColMatrix<const double> H, ColMatrix<const double> R, ColMatrix<double> P_out) {
    const std::size_t d = P_minus.extent(0), m = R.extent(0);
    const int di = static_cast<int>(d), mi = static_cast<int>(m);
    std::vector<double> A(d * d, 0.0), AP(d * d, 0.0), KR(d * m, 0.0);
    for (std::size_t i = 0; i < d; ++i) A[i + i * d] = 1.0;
    cblas_dgemm(CblasColMajor, CblasNoTrans, CblasNoTrans, di, di, mi, -1.0, K.data_handle(), static_cast<int>(K.stride(1)), H.data_handle(), static_cast<int>(H.stride(1)), 1.0, A.data(), di);
    cblas_dgemm(CblasColMajor, CblasNoTrans, CblasNoTrans, di, di, di, 1.0, A.data(), di, P_minus.data_handle(), static_cast<int>(P_minus.stride(1)), 0.0, AP.data(), di);
    cblas_dgemm(CblasColMajor, CblasNoTrans, CblasTrans, di, di, di, 1.0, AP.data(), di, A.data(), di, 0.0, P_out.data_handle(), static_cast<int>(P_out.stride(1)));
    cblas_dgemm(CblasColMajor, CblasNoTrans, CblasNoTrans, di, mi, mi, 1.0, K.data_handle(), static_cast<int>(K.stride(1)), R.data_handle(), static_cast<int>(R.stride(1)), 0.0, KR.data(), di);
    cblas_dgemm(CblasColMajor, CblasNoTrans, CblasTrans, di, di, mi, 1.0, KR.data(), di, K.data_handle(), static_cast<int>(K.stride(1)), 1.0, P_out.data_handle(), static_cast<int>(P_out.stride(1)));
    for (std::size_t j = 0; j < d; ++j)
        for (std::size_t i = j + 1; i < d; ++i) P_out[i, j] = P_out[j, i] = 0.5 * (P_out[i, j] + P_out[j, i]);
}

// 2. Hunter (2004) MM Plackett-Luce / Bradley-Terry Worths with Weak Gamma MAP Prior
[[nodiscard]] inline std::vector<double> fit_plackett_luce_mm(
    std::size_t num_items, const std::vector<std::vector<std::size_t>>& rankings,
    double prior_alpha = 1e-2, int max_iter = 200) {
    std::vector<double> pi(num_items, 1.0 / static_cast<double>(num_items)), wins(num_items, prior_alpha);
    for (const auto& r : rankings) for (std::size_t k = 0; k + 1 < r.size(); ++k) wins[r[k]] += 1.0;
    for (int iter = 0; iter < max_iter; ++iter) {
        std::vector<double> denom(num_items, prior_alpha * static_cast<double>(num_items));
        for (const auto& r : rankings) {
            double stage_sum = 0.0;
            for (std::size_t idx : r) stage_sum += pi[idx];
            for (std::size_t k = 0; k + 1 < r.size(); ++k) {
                for (std::size_t m = k; m < r.size(); ++m) denom[r[m]] += 1.0 / stage_sum;
                stage_sum -= pi[r[k]];
            }
        }
        double max_diff = 0.0, sum_pi = 0.0;
        for (std::size_t i = 0; i < num_items; ++i) {
            const double next = wins[i] / denom[i];
            sum_pi += next; max_diff = std::max(max_diff, std::abs(next - pi[i])); pi[i] = next;
        }
        for (double& v : pi) v /= sum_pi;
        if (max_diff < 1e-10) break;
    }
    return pi;
}

// 3. Pearl Structural Causal Model: Rung-2 do(A = a') vs Rung-3 Unit Abduction-Action-Prediction
struct LinearScm {
    double alpha, tau, gamma; // DAG: X = u_x; A = alpha*X + u_a; Y = tau*A + gamma*X + u_y
    [[nodiscard]] double rung2_intervene(double x_obs, double a_prime) const noexcept { return tau * a_prime + gamma * x_obs; }
    [[nodiscard]] double rung3_counterfactual(double x_obs, double a_obs, double y_obs, double a_prime) const noexcept {
        const double u_y = y_obs - (tau * a_obs + gamma * x_obs); // 1. Abduct persistent unit trait u_y
        return tau * a_prime + gamma * x_obs + u_y;               // 2. Act do(A=a') & 3. Predict
    }
};
```
