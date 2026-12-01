# Scrambled Joe–Kuo Sobol QMC, `normsinv`, `xoshiro256**` CRN, HMC & Sobol/EVPI

## 1. Numerical Integration & Stochastic Sampling Routing Matrix

| Latent Dimension & Smoothness | Recommended Method | Error Decay Rate | Critical C++20/23 Implementation Rule |
| :--- | :--- | :--- | :--- |
| **$d = 0$ or Conjugate** | Exact closed-form (NIG, MNL, Nested Logit, KF) | Machine $\varepsilon$ | Never invoke simulation when exact analytical CDF/moments exist! |
| **Smooth $1 \le d \le 5$** | Tensor Gauss–Hermite / Clenshaw–Curtis | Exponential | Precompute weights/abscissas in `PermArena` |
| **Smooth $6 \le d \le 15$** | Heiss–Winschel Smolyak Sparse Grids | Polynomial in $N$ | Nested Genz–Keister / Gauss–Patterson nodes avoid $q^d$ blowup |
| **Smooth $d > 5$ / Low Eff. Dim.** | **Owen-Scrambled Joe–Kuo Sobol QMC** | $O((\log N)^d / N)$ | **$N = 2^m$**, skip origin $0$, invert via 1-to-1 `normsinv(u)` (NEVER accept-reject!) |
| **Non-conjugate Posterior $\theta \mid \mathcal{D}$** | **Symplectic Leapfrog HMC / NUTS** | $O(\text{ESS}^{-1/2})$ | Volume-preserving half-kick / drift / half-kick; adapt diagonal/dense mass $M_{\text{mass}}$ |
| **Comparing $K \ge 2$ Simulated Options** | **Common Random Numbers (`CRN`)** | Compresses $\operatorname{Var}(Y_j - Y_k)$ | Clone identical `xoshiro256**` state per option; isolate channels via $2^{128}$ `jump()` |

> **Why QMC + Box–Muller / Accept-Reject Is Catastrophic:** Under the Koksma–Hlawka bound $|\hat{I}_N - I| \le V_{\text{HK}}(f) D_N^*$, low-discrepancy Sobol sequences assign coordinate $j$ of point $i$ to latent variable $j$. Feeding QMC uniforms into Marsaglia polar or Gamma accept-reject consumes a *random* number of uniforms per variate, scrambling coordinate alignment across dimensions and collapsing $O((\log N)^d/N)$ convergence back to noisy $O(N^{-1/2})$ (or biased) Monte Carlo! Even non-rejected 2-input Box–Muller introduces severe polar boundary stretching ($r = \sqrt{-2\ln u_1}$). Always map QMC uniforms 1-to-1 through smooth monotone **`normsinv(u)`**.

---

## 2. `xoshiro256**` CRN Streams, Gray-Code Scrambled Sobol QMC & `normsinv`

```cpp
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <numbers>
#include <span>
#include <vector>

// 1. Blackman & Vigna xoshiro256** 1.0 with SplitMix64 Seed & 2^128 jump() for CRN / Parallelism
struct alignas(32) Xoshiro256StarStar {
    std::array<std::uint64_t, 4> s{};
    explicit constexpr Xoshiro256StarStar(std::uint64_t seed = 1ULL) noexcept {
        for (auto& word : s) {
            std::uint64_t z = (seed += 0x9e3779b97f4a7c15ULL);
            z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
            z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
            word = z ^ (z >> 31);
        }
    }
    [[nodiscard]] constexpr std::uint64_t next_u64() noexcept {
        const std::uint64_t res = std::rotl(s[1] * 5ULL, 7) * 9ULL, t = s[1] << 17;
        s[2] ^= s[0]; s[3] ^= s[1]; s[1] ^= s[2]; s[0] ^= s[3]; s[2] ^= t; s[3] = std::rotl(s[3], 45);
        return res;
    }
    [[nodiscard]] constexpr double next_f64() noexcept { return static_cast<double>(next_u64() >> 11) * 0x1.0p-53; }

    constexpr void jump() noexcept { // Advances by 2^128 draws: isolate channels & clone across K options!
        constexpr std::array<std::uint64_t, 4> kJump = {
            0x180ec6d33cfd0abaULL, 0xd5a61266f0c9392cULL, 0xa9582618e03fc9aaULL, 0x39abdc4529b1661cULL};
        std::array<std::uint64_t, 4> acc{};
        for (std::uint64_t mask : kJump)
            for (int b = 0; b < 64; ++b) {
                if (mask & (1ULL << b)) for (std::size_t j = 0; j < 4; ++j) acc[j] ^= s[j];
                (void)next_u64();
            }
        s = acc;
    }
};

// 2. Acklam Rational Inverse Normal CDF + Tail-Symmetric Halley Polish (~53-bit IEEE 754 accuracy)
[[nodiscard]] inline double normsinv(double u) noexcept {
    u = std::clamp(u, 0x1.0p-1022, 1.0 - 0x1.0p-53);
    constexpr double a1 = -3.969683028665376e+01, a2 =  2.209460984245205e+02, a3 = -2.759285104469687e+02,
                     a4 =  1.383577518672690e+02, a5 = -3.066479806614716e+01, a6 =  2.506628277459239e+00;
    constexpr double b1 = -5.447609879822406e+01, b2 =  1.615858368580409e+02, b3 = -1.556989798598866e+02,
                     b4 =  6.680131188771972e+01, b5 = -1.328068155288572e+01;
    constexpr double c1 = -7.784894002430293e-03, c2 = -3.223964580411365e-01, c3 = -2.400758277161838e+00,
                     c4 = -2.549732539343734e+00, c5 =  4.374664141464968e+00, c6 =  2.938163982698783e+00;
    constexpr double d1 =  7.784695709041462e-03, d2 =  3.224671290700398e-01, d3 =  2.445134137142996e+00,
                     d4 =  3.754408661907416e+00, p_low = 0.02425, p_high = 1.0 - p_low;
    double x = 0.0;
    if (u < p_low || u > p_high) {
        const double q = std::sqrt(-2.0 * std::log((u < p_low) ? u : (1.0 - u)));
        x = (((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6) /
            ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0);
        if (u > p_high) x = -x;
    } else {
        const double q = u - 0.5, r = q * q;
        x = (((((a1 * r + a2) * r + a3) * r + a4) * r + a5) * r + a6) * q /
            (((((b1 * r + b2) * r + b3) * r + b4) * r + b5) * r + 1.0);
    }
    const double err = (x <= 0.0) ? (0.5 * std::erfc(-x / std::numbers::sqrt2) - u)
                                  : ((1.0 - u) - 0.5 * std::erfc(x / std::numbers::sqrt2));
    const double ratio = err / ((1.0 / std::sqrt(2.0 * std::numbers::pi)) * std::exp(-0.5 * x * x));
    return x - ratio / (1.0 + 0.5 * x * ratio);
}

// 3. O(1) Gray-Code Joe-Kuo Sobol QMC with Laine-Karras Owen Nested Scrambling
struct SobolJoeKuo6D {
    static constexpr std::size_t kMaxDim = 6;
    std::array<std::array<std::uint32_t, 32>, kMaxDim> V{};
    std::array<std::uint32_t, kMaxDim> state{}, scramble_seed{};
    std::uint32_t index{0}; // First next() advances from 0 -> 1, skipping boundary origin 0!

    explicit SobolJoeKuo6D(std::uint64_t seed = 0x50B01ULL) noexcept {
        Xoshiro256StarStar rng(seed);
        for (auto& sc : scramble_seed) sc = static_cast<std::uint32_t>(rng.next_u64() >> 32);
        for (int b = 0; b < 32; ++b) V[0][static_cast<std::size_t>(b)] = 1U << (31 - b);
        struct Poly { int s; std::uint32_t a; std::array<std::uint32_t, 4> m; };
        constexpr std::array<Poly, 5> kTable = {{{1, 0U, {1, 0, 0, 0}}, {2, 1U, {1, 3, 0, 0}},
            {3, 1U, {1, 3, 1, 0}}, {3, 2U, {1, 1, 1, 0}}, {4, 1U, {1, 1, 3, 3}}}};
        for (std::size_t d = 1; d < kMaxDim; ++d) {
            const auto& p = kTable[d - 1];
            for (int i = 0; i < p.s; ++i) V[d][static_cast<std::size_t>(i)] = p.m[static_cast<std::size_t>(i)] << (31 - i);
            for (int i = p.s; i < 32; ++i) {
                std::uint32_t v = V[d][static_cast<std::size_t>(i - p.s)] ^ (V[d][static_cast<std::size_t>(i - p.s)] >> p.s);
                for (int k = 1; k < p.s; ++k) if ((p.a >> (p.s - 1 - k)) & 1U) v ^= V[d][static_cast<std::size_t>(i - k)];
                V[d][static_cast<std::size_t>(i)] = v;
            }
        }
    }

    [[nodiscard]] static constexpr std::uint32_t owen_scramble(std::uint32_t x, std::uint32_t seed) noexcept {
        auto rev = [](std::uint32_t v) constexpr noexcept {
            v = ((v & 0x55555555U) << 1) | ((v >> 1) & 0x55555555U);
            v = ((v & 0x33333333U) << 2) | ((v >> 2) & 0x33333333U);
            v = ((v & 0x0f0f0f0fU) << 4) | ((v >> 4) & 0x0f0f0f0fU);
            return std::byteswap(v);
        };
        x = rev(x); x ^= x * 0x3d20adeaU; x += seed; x *= (seed >> 16) | 1U;
        x ^= x * 0x05526c56U; x ^= x * 0x53a22864U;
        return rev(x);
    }

    void next(std::span<double> u_out) noexcept {
        const int c = std::countr_zero(~index++); // Single-XOR Gray-code bit via hardware CTZ
        for (std::size_t d = 0; d < u_out.size(); ++d) {
            state[d] ^= V[d][static_cast<std::size_t>(c)];
            u_out[d] = (static_cast<double>(owen_scramble(state[d], scramble_seed[d])) + 0.5) * 0x1.0p-32;
        }
    }
};
```

---

## 3. Symplectic Leapfrog HMC, Saltelli–Jansen Sobol Indices & MAUT / EVPI

```cpp
// 1. Reversible Volume-Preserving Symplectic Leapfrog HMC Step (Neal 2011)
template <typename PotentialAndGrad>
bool hmc_leapfrog_step(std::span<double> theta, std::span<const double> inv_mass_diag,
                       double eps, int n_steps, Xoshiro256StarStar& rng, PotentialAndGrad&& u_and_grad) {
    const std::size_t d = theta.size();
    std::vector<double> q(theta.begin(), theta.end()), p(d), grad(d);
    for (std::size_t i = 0; i < d; ++i)
        p[i] = normsinv(std::clamp(rng.next_f64(), 1e-15, 1.0 - 1e-15)) / std::sqrt(inv_mass_diag[i]);
    const double u_curr = u_and_grad(q, grad);
    double k_curr = 0.0, k_prop = 0.0;
    for (std::size_t i = 0; i < d; ++i) { k_curr += 0.5 * p[i] * p[i] * inv_mass_diag[i]; p[i] -= 0.5 * eps * grad[i]; }
    for (int step = 0; step < n_steps; ++step) {
        for (std::size_t i = 0; i < d; ++i) q[i] += eps * inv_mass_diag[i] * p[i];
        (void)u_and_grad(q, grad);
        if (step + 1 < n_steps) for (std::size_t i = 0; i < d; ++i) p[i] -= eps * grad[i];
    }
    for (std::size_t i = 0; i < d; ++i) p[i] -= 0.5 * eps * grad[i];
    const double u_prop = u_and_grad(q, grad);
    for (std::size_t i = 0; i < d; ++i) k_prop += 0.5 * p[i] * p[i] * inv_mass_diag[i];
    const double log_accept = (u_curr + k_curr) - (u_prop + k_prop);
    if (std::isfinite(log_accept) && std::log(std::max(rng.next_f64(), 1e-300)) < log_accept) {
        std::ranges::copy(q, theta.begin());
        return true;
    }
    return false;
}

// 2. Saltelli-Jansen (soboljansen) Global Sensitivity Indices S_i & ST_i in N*(d+2) QMC Runs
// Catches pure interaction risk (e.g., Ishigami x_3 has S_3 = 0.0 but ST_3 = 0.244!)
struct SobolIndices { std::vector<double> first_order, total_order; };

template <typename ModelFn>
[[nodiscard]] SobolIndices estimate_sobol_jansen(std::size_t d, std::size_t n_pow2, ModelFn&& model) {
    SobolJoeKuo6D qmc(0xA11CE5ULL);
    std::vector<double> A(n_pow2 * d), B(n_pow2 * d), row(2 * d), yA(n_pow2), yB(n_pow2), x_tmp(d);
    double denom_2var = 0.0;
    for (std::size_t k = 0; k < n_pow2; ++k) {
        qmc.next(row);
        for (std::size_t j = 0; j < d; ++j) { A[k * d + j] = row[j]; B[k * d + j] = row[d + j]; }
        yA[k] = model(std::span<const double>{&A[k * d], d});
        yB[k] = model(std::span<const double>{&B[k * d], d});
        denom_2var += (yA[k] - yB[k]) * (yA[k] - yB[k]);
    }
    SobolIndices out{std::vector<double>(d, 0.0), std::vector<double>(d, 0.0)};
    for (std::size_t j = 0; j < d; ++j) {
        double num_s = 0.0, num_st = 0.0;
        for (std::size_t k = 0; k < n_pow2; ++k) {
            for (std::size_t c = 0; c < d; ++c) x_tmp[c] = (c == j) ? A[k * d + c] : B[k * d + c];
            const double diff = model(x_tmp) - yB[k];
            num_s += 2.0 * yA[k] * diff; num_st += diff * diff;
        }
        out.first_order[j] = num_s / denom_2var; out.total_order[j] = num_st / denom_2var;
    }
    return out;
}

// 3. Keeney-Raiffa Multiplicative MAUT Scaling Constant kappa & EVPI Research-Spend Ceiling
[[nodiscard]] inline double solve_maut_kappa(std::span<const double> k_weights) noexcept {
    double sum_k = 0.0;
    for (double kr : k_weights) sum_k += kr;
    if (std::abs(sum_k - 1.0) < 1e-12) return 0.0;
    auto f = [&](double kappa) noexcept {
        double prod = 1.0;
        for (double kr : k_weights) prod *= (1.0 + kappa * kr);
        return prod - (1.0 + kappa);
    };
    double lo = (sum_k > 1.0) ? (-1.0 + 1e-12) : 1e-12, hi = (sum_k > 1.0) ? -1e-12 : 100.0;
    while (sum_k < 1.0 && f(hi) < 0.0) hi *= 2.0;
    for (int iter = 0; iter < 80; ++iter) {
        const double mid = 0.5 * (lo + hi);
        if ((f(lo) > 0.0) == (f(mid) > 0.0)) lo = mid; else hi = mid;
    }
    return 0.5 * (lo + hi);
}

[[nodiscard]] inline double compute_evpi(std::span<const double> V_draws, std::size_t S, std::size_t K) {
    double mean_perfect = 0.0;
    std::vector<double> mean_by_action(K, 0.0);
    for (std::size_t s = 0; s < S; ++s) {
        double best_s = V_draws[s * K];
        for (std::size_t a = 0; a < K; ++a) {
            best_s = std::max(best_s, V_draws[s * K + a]);
            mean_by_action[a] += V_draws[s * K + a] / static_cast<double>(S);
        }
        mean_perfect += best_s / static_cast<double>(S);
    }
    return mean_perfect - std::ranges::max(mean_by_action);
}
```
