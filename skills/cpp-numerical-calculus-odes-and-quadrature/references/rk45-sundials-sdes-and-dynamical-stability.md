# Adaptive `RK45` / `CVODE`, Non-Negative SDEs & Benettin Lyapunov Stability

## 1. ODE Integrator Selection, `DOPRI5` PI Control & Stiffness Escalation

| Dynamical Regime | Recommended Integrator | Why Alternatives Fail |
| :--- | :--- | :--- |
| **Non-stiff smooth IVPs** ($\dot{y} = f(t, y)$) | **Dormand–Prince `RK45` (`DOPRI5`)** with FSAL + PI step control | Fixed-step `RK4` wastes evaluations on flat regions and misses sharp transients |
| **Stiff ODEs / DAEs** ($|\lambda_{\max}| / |\lambda_{\min}| \gg 10^3$) | **Implicit BDF (`SUNDIALS CVODE` `CV_BDF`)** or **Rosenbrock (`Rodas`)** | Explicit `RK45` stability region forces $\Delta t \lesssim 2 / |\lambda_{\max}|$, stalling in millions of micro-steps |
| **Conservative Hamiltonians** ($H(q, p) = T(p) + V(q)$) | **Symplectic Störmer–Verlet** (Velocity Verlet / Ruth–Forest 4th order) | Standard `RK4`/`RK45` introduces artificial numerical damping/excitation (secular energy drift!) |

### Critical Adaptive `RK45` Engineering Invariants
1. **Hybrid componentwise error norm:** Normalize 5th-vs-4th stage difference $e_i$ by $\text{sc}_i = \text{atol} + \text{rtol}\cdot\max(|y_i|, |y_{5,i}|)$ and compute $\text{err} = \sqrt{\frac{1}{N}\sum (e_i/\text{sc}_i)^2}$.
2. **Reject without mutating state:** When $\text{err} > 1$, **leave `t`, `y`, and FSAL `k1` untouched**, shrink `dt` by $\max(0.2,\, 0.9\,\text{err}^{-0.2})$, and retry! Use a **PI controller** ($0.9\,\text{err}^{-0.14}\,\text{err}_{\text{prev}}^{0.08}$) on accepted steps to prevent step-size ringing near the stability boundary.
3. **Stiffness detection:** Flag stiffness when `dt` underflows `1e-14 * max(1, |t|)` or step rejections exceed accepted steps after warmup, escalating to `SUNDIALS CVODE` (`CVodeCreate(CV_BDF)` + dense/band/GMRES linear solver).

---

## 2. Continuous-Time SDE Solvers & Positivity Preservation (`CIR` / `GBM`)

For Itô SDEs $dX_t = f(X_t)\,dt + g(X_t)\,dW_t$ with $\Delta W_n = \sqrt{\Delta t}\,Z_n$ ($Z_n \sim \mathcal{N}(0, 1)$):
- **Euler–Maruyama:** $X_{n+1} = X_n + f(X_n)\Delta t + g(X_n)\Delta W_n$ — **weak order $O(\Delta t)$**, **strong order $O(\Delta t^{1/2})$** (coincides with Milstein only when $g$ is constant/additive).
- **Milstein scheme:** Adds $+\frac{1}{2}g(X_n)g'(X_n)\big(\Delta W_n^2 - \Delta t\big)$ to achieve **strong order $O(\Delta t)$** for pathwise trajectories, barrier hitting times, and coupled volatility!
- **Positivity traps (`CIR` & `GBM`):** On Cox–Ingersoll–Ross variance $dv_t = \kappa(\theta - v_t)\,dt + \xi\sqrt{v_t}\,dW_t$, discrete steps cross $v_n < 0$ (especially under Feller violation $2\kappa\theta < \xi^2$), causing `std::sqrt(v_n)` to return **`NaN`**! Use **Lord–Koekkoek–Van Dijk (2010) Full-Truncation** ($v^+ = \max(v_n, 0)$ inside both drift and diffusion: $v_{n+1} = v_n + \kappa(\theta - v^+)\Delta t + \xi\sqrt{v^+}\,\Delta W_n$), and use **Log-Euler** ($S_{n+1} = S_n \exp((\mu - \frac{1}{2}\sigma^2)\Delta t + \sigma\Delta W_n)$) for strictly positive geometric processes.

---

## 3. Jacobian Equilibrium Stability & Benettin QR Lyapunov Spectrum

- **Local fixed-point stability:** At $f(x^*) = 0$, compute eigenvalues of Jacobian $J = Df(x^*)$: asymptotically stable sink iff $\max_k \operatorname{Re}\lambda_k < 0$; unstable saddle if signs mix; center/Hopf candidate if $\max_k \operatorname{Re}\lambda_k = 0$ (for discrete maps $x_{n+1} = F(x_n)$, require spectral radius $\rho(DF(x^*)) < 1$).
- **Benettin's QR algorithm:** Integrating variational equation $\dot{M} = J(x(t)) M$ directly overflows `double` ($e^{\lambda_1 T}$) and aligns every column with the fastest-growing chaotic direction! Reorthonormalize $M = Q R$ (enforcing $R_{kk} > 0$) via Modified Gram–Schmidt / Householder QR at each step and accumulate $\lambda_k = \frac{1}{T}\sum \ln R_{kk}$ (verifying Liouville trace conservation $\sum_k \lambda_k = \langle \operatorname{tr} J(x) \rangle$).

---

## 4. Compile-Verified C++23 Reference Implementation

```cpp
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <random>
#include <stdexcept>

// 1. Embedded Dormand-Prince RK45 Adaptive Solver with PI Step Control & Stiffness Detection
struct OdeStats { std::size_t accepted = 0, rejected = 0; bool stiff_suspected = false; };

template <std::size_t N, typename RhsFn>
[[nodiscard]] OdeStats integrate_dopri5(RhsFn&& f, double t0, double t_end, std::array<double, N>& y,
                                        double rtol = 1e-8, double atol = 1e-10, double dt_init = 1e-2) {
    double t = t0, dt = std::min(dt_init, t_end - t0), err_prev = 1e-4;
    OdeStats stats{};
    std::array<double, N> k1 = f(t, y), k2{}, k3{}, k4{}, k5{}, k6{}, k7{}, yt{}, y5{};
    auto stage = [&](auto... terms) {
        std::array<double, N> out = y;
        for (std::size_t i = 0; i < N; ++i) out[i] += dt * (terms(i) + ...);
        return out;
    };

    while (t < t_end) {
        if (t + dt > t_end) dt = t_end - t;
        if (dt < 1e-14 * std::max(1.0, std::abs(t))) {
            stats.stiff_suspected = true; // Escalate to implicit BDF (SUNDIALS CVODE)!
            throw std::runtime_error("Step underflow: stiff ODE detected; switch to CVODE BDF");
        }
        yt = stage([&](std::size_t i) { return 0.2 * k1[i]; });
        k2 = f(t + 0.2 * dt, yt);
        yt = stage([&](std::size_t i) { return (3.0 / 40.0) * k1[i] + (9.0 / 40.0) * k2[i]; });
        k3 = f(t + 0.3 * dt, yt);
        yt = stage([&](std::size_t i) { return (44.0 / 45.0) * k1[i] - (56.0 / 15.0) * k2[i] + (32.0 / 9.0) * k3[i]; });
        k4 = f(t + 0.8 * dt, yt);
        yt = stage([&](std::size_t i) {
            return (19372.0 / 6561.0) * k1[i] - (25360.0 / 2187.0) * k2[i] +
                   (64448.0 / 6561.0) * k3[i] - (212.0 / 729.0) * k4[i];
        });
        k5 = f(t + (8.0 / 9.0) * dt, yt);
        yt = stage([&](std::size_t i) {
            return (9017.0 / 3168.0) * k1[i] - (355.0 / 33.0) * k2[i] + (46732.0 / 5247.0) * k3[i] +
                   (49.0 / 176.0) * k4[i] - (5103.0 / 18656.0) * k5[i];
        });
        k6 = f(t + dt, yt);
        y5 = stage([&](std::size_t i) {
            return (35.0 / 384.0) * k1[i] + (500.0 / 1113.0) * k3[i] + (125.0 / 192.0) * k4[i] -
                   (2187.0 / 6784.0) * k5[i] + (11.0 / 84.0) * k6[i];
        });
        k7 = f(t + dt, y5); // FSAL stage reused as next step's k1

        double err_sq = 0.0;
        for (std::size_t i = 0; i < N; ++i) {
            const double e_i = dt * ((71.0 / 57600.0) * k1[i] - (71.0 / 16695.0) * k3[i] + (71.0 / 1920.0) * k4[i] -
                                     (17253.0 / 339200.0) * k5[i] + (22.0 / 525.0) * k6[i] - (1.0 / 40.0) * k7[i]);
            const double sc  = atol + rtol * std::max(std::abs(y[i]), std::abs(y5[i]));
            err_sq += (e_i / sc) * (e_i / sc);
        }
        const double err = std::sqrt(err_sq / static_cast<double>(N));
        if (err <= 1.0) {
            t += dt; y = y5; k1 = k7; ++stats.accepted; // Commit state ONLY on accepted step!
            const double fac = (err == 0.0) ? 5.0 : 0.9 * std::pow(err, -0.14) * std::pow(err_prev, 0.08);
            err_prev = std::max(err, 1e-4);
            dt *= std::clamp(fac, 0.2, 5.0);
        } else {
            ++stats.rejected;
            if (stats.rejected > 50 && stats.rejected > stats.accepted) stats.stiff_suspected = true;
            dt *= std::max(0.2, 0.9 * std::pow(err, -0.2));
        }
    }
    return stats;
}

// 2. Symplectic Velocity Verlet (bounded Hamiltonian energy error without secular drift)
template <typename AccelFn>
void step_velocity_verlet(double& q, double& v, double dt, AccelFn&& accel) {
    const double a0 = accel(q);
    q += v * dt + 0.5 * a0 * dt * dt;
    v += 0.5 * (a0 + accel(q)) * dt;
}

// 3. SDE Solvers: Strong O(dt) Milstein, Log-Euler & Lord-Koekkoek-Van Dijk Full-Truncation CIR
[[nodiscard]] double step_gbm_milstein(double s, double mu, double sig, double dt, double dW) noexcept {
    return s + mu * s * dt + sig * s * dW + 0.5 * (sig * sig * s) * (dW * dW - dt);
}
[[nodiscard]] double step_gbm_log_euler(double s, double mu, double sig, double dt, double dW) noexcept {
    return s * std::exp((mu - 0.5 * sig * sig) * dt + sig * dW);
}
[[nodiscard]] double step_cir_full_truncation(double v, double kappa, double theta,
                                              double xi, double dt, double dW) noexcept {
    const double v_pos = std::max(v, 0.0); // Prevents sqrt(negative) NaNs under Feller violation!
    return v + kappa * (theta - v_pos) * dt + xi * std::sqrt(v_pos) * dW;
}

// 4. Benettin QR-Reorthonormalized Lyapunov Exponents (Lorenz-63 chaotic attractor)
[[nodiscard]] std::array<double, 3> lorenz_lyapunov_spectrum(int steps = 25'000, double dt = 0.01) {
    constexpr double sig = 10.0, rho = 28.0, beta = 8.0 / 3.0;
    std::array<double, 3> x = {1.0, 1.0, 1.0}, log_r = {0.0, 0.0, 0.0};
    std::array<std::array<double, 3>, 3> Q = {{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}};

    auto step_variational_rk4 = [&](bool accum) {
        auto rhs = [&](const auto& s, const auto& M) {
            std::array<double, 3> ds = {sig * (s[1] - s[0]), s[0] * (rho - s[2]) - s[1], s[0] * s[1] - beta * s[2]};
            std::array<std::array<double, 3>, 3> dM{};
            for (std::size_t c = 0; c < 3; ++c) {
                dM[c] = {sig * (M[c][1] - M[c][0]),
                         (rho - s[2]) * M[c][0] - M[c][1] - s[0] * M[c][2],
                         s[1] * M[c][0] + s[0] * M[c][1] - beta * M[c][2]};
            }
            return std::pair{ds, dM};
        };
        auto axpy3 = [](const auto& a, const auto& b, double h) {
            return std::array<double, 3>{a[0] + h * b[0], a[1] + h * b[1], a[2] + h * b[2]};
        };
        auto axpyM = [&](const auto& A, const auto& B, double h) {
            return std::array<std::array<double, 3>, 3>{axpy3(A[0], B[0], h), axpy3(A[1], B[1], h), axpy3(A[2], B[2], h)};
        };

        auto [dx1, dQ1] = rhs(x, Q);
        auto [dx2, dQ2] = rhs(axpy3(x, dx1, 0.5 * dt), axpyM(Q, dQ1, 0.5 * dt));
        auto [dx3, dQ3] = rhs(axpy3(x, dx2, 0.5 * dt), axpyM(Q, dQ2, 0.5 * dt));
        auto [dx4, dQ4] = rhs(axpy3(x, dx3, dt),       axpyM(Q, dQ3, dt));
        for (std::size_t i = 0; i < 3; ++i) {
            x[i] += (dt / 6.0) * (dx1[i] + 2.0 * dx2[i] + 2.0 * dx3[i] + dx4[i]);
            for (std::size_t c = 0; c < 3; ++c)
                Q[c][i] += (dt / 6.0) * (dQ1[c][i] + 2.0 * dQ2[c][i] + 2.0 * dQ3[c][i] + dQ4[c][i]);
        }
        // Modified Gram-Schmidt QR reorthonormalization enforcing R_kk > 0
        for (std::size_t k = 0; k < 3; ++k) {
            for (std::size_t j = 0; j < k; ++j) {
                const double dot = Q[k][0] * Q[j][0] + Q[k][1] * Q[j][1] + Q[k][2] * Q[j][2];
                for (std::size_t i = 0; i < 3; ++i) Q[k][i] -= dot * Q[j][i];
            }
            const double r_kk = std::sqrt(Q[k][0] * Q[k][0] + Q[k][1] * Q[k][1] + Q[k][2] * Q[k][2]);
            for (std::size_t i = 0; i < 3; ++i) Q[k][i] /= r_kk;
            if (accum) log_r[k] += std::log(r_kk);
        }
    };
    for (int b = 0; b < 2'000; ++b) step_variational_rk4(false);
    for (int s = 0; s < steps; ++s) step_variational_rk4(true);
    const double inv_T = 1.0 / (steps * dt);
    return {log_r[0] * inv_T, log_r[1] * inv_T, log_r[2] * inv_T};
}

int main() {
    std::array<double, 2> y = {1.0, 0.0};
    auto st = integrate_dopri5<2>([](double, const auto& s) { return std::array<double, 2>{s[1], -s[0]}; }, 0.0, 10.0, y, 1e-10, 1e-12);
    assert(st.accepted > 0 && std::abs(y[0] - std::cos(10.0)) < 1e-9);

    double q = 1.0, v = 0.0;
    for (int i = 0; i < 10'000; ++i) step_velocity_verlet(q, v, 0.01, [](double pos) { return -pos; });
    assert(std::abs(0.5 * (q * q + v * v) - 0.5) < 1e-4);

    std::mt19937_64 rng(42);
    std::normal_distribution<double> zdist(0.0, 1.0);
    double v_cir = 0.04, s_gbm = 100.0;
    for (int i = 0; i < 5'000; ++i) {
        const double dW = std::sqrt(0.01) * zdist(rng);
        v_cir = step_cir_full_truncation(v_cir, 1.5, 0.04, 0.85, 0.01, dW);
        s_gbm = step_gbm_milstein(s_gbm, 0.05, 0.20, 0.01, dW);
        assert(!std::isnan(v_cir) && std::isfinite(s_gbm) && step_gbm_log_euler(100.0, 0.05, 0.20, 0.01, dW) > 0.0);
    }
    const auto lyap = lorenz_lyapunov_spectrum();
    assert(lyap[0] > 0.80 && std::abs((lyap[0] + lyap[1] + lyap[2]) + 13.6666667) < 0.05);
    return 0;
}
```
