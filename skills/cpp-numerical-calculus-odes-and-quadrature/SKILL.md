---
name: cpp-numerical-calculus-odes-and-quadrature
description: >-
  Guides machine-precision differentiation, deterministic numerical quadrature, bracketed
  root-finding, adaptive ODE/SDE integration, and nonlinear dynamical stability in C++20/23:
  forward-mode Dual<double> autodiff and complex-step Im f(x+ih)/h vs finite-difference
  cancellation; Boost.Math Gauss-Kronrod, Tanh-Sinh endpoint-singularity quadrature,
  rescaled Gauss-Hermite, nested Clenshaw-Curtis Heiss-Winschel Smolyak sparse grids (d<=15),
  and TOMS 748 root-finding; Dormand-Prince RK45 PI control, SUNDIALS CVODE BDF stiffness
  escalation, symplectic Verlet, Milstein and Lord-Koekkoek-Van Dijk Full-Truncation CIR SDEs,
  and Benettin QR Lyapunov exponents.
  Use when writing C++ derivatives, integrals, root solvers, ODE/SDE simulators, or chaos analyses.
---

# C++20/23 Numerical Calculus, Quadrature, ODE/SDEs & Dynamical Stability

Production continuous mathematics in C++20/23 synthesized from **Boost.Math (`quadrature` / `roots`)**, **SUNDIALS `CVODE`**, **Heiss & Winschel (2008) Smolyak Sparse Grids**, **Hairer–Nørsett–Wanner (`DOPRI5` & Stiff ODEs)**, **Lord–Koekkoek–Van Dijk (2010) Positivity-Preserving SDEs**, and **Benettin QR Lyapunov Spectrum Estimation**.

> **Scope Distinction:** Use **`cpp-numerical-calculus-odes-and-quadrature`** for autodiff/complex-step derivatives, deterministic quadrature ($d \le 15$), root-finding, ODE/SDE solvers, and dynamical stability. See **`cpp-probabilistic-forecasting-choice-and-qmc`** for $d > 15$ scrambled Sobol RQMC, GHK probit, and HMC/NUTS sampling; **`cpp-linear-integer-and-stochastic-optimization`** for L-BFGS/constrained optimization; and **`cpp-simd-and-linear-algebra`** for `Eigen`/LAPACK solvers and `-fno-fast-math` IEEE 754 rules.

## Core Differentiation, Quadrature, ODE/SDE & Stability Rules

### 1. Machine-Precision Differentiation (`Dual<double>` & Complex-Step)
- **Avoid finite-difference subtractive cancellation:** Forward differences $(f(x+h)-f(x))/h$ stall at $\sim 10^{-8}$ accuracy ($h^* \approx \sqrt{\varepsilon_{\text{mach}}}$) and central differences at $\sim 10^{-11}$ ($h^* \approx \varepsilon_{\text{mach}}^{1/3}$) because smaller $h$ subtracts nearly identical `binary64` floats!
- **Complex-step & forward-mode `Dual<T>`:** For holomorphic functions without non-analytic `abs`/`max`/comparison branches, **`Im(f(x + i*h)) / h` at $h = 10^{-20}$** delivers full $\sim 10^{-16}$ accuracy with zero cancellation. For general real C++23 code (gradients and Jacobians $J \in \mathbb{R}^{m \times n}$ with small $n$), propagate **forward-mode `Dual<double>` (`{val, dot}`)** across overloaded `+`, `-`, `*`, `/`, `exp`, `log`, `sin`, `cos`, `pow` at zero heap overhead.

### 2. Dimension-Aware Quadrature Router ($d \le 15$) & Bracketed `TOMS 748` Roots
- **Route deterministic quadrature by dimension $d$ and smoothness:**
  - **$d = 1$ smooth intervals:** Adaptive **Gauss–Kronrod** (`boost::math::quadrature::gauss_kronrod<double, 15>`).
  - **$d = 1$ algebraic/logarithmic endpoint singularities:** Double-exponential **Tanh-Sinh** (`tanh_sinh<double>`).
  - **$d = 1\text{--}4$ Gaussian latent expectations $\mathbb{E}_{X \sim \mathcal{N}(\mu,\sigma^2)}[g(X)]$:** **Gauss–Hermite**—always transform physicists' Hermite nodes as **`mu + sqrt(2) * sigma * x_i`** and divide weighted sums by **`sqrt(pi)`**!
  - **$3 < d \le 15$ smooth bounded-derivative integrals:** **Heiss–Winschel Smolyak sparse grids** over nested 1D Clenshaw–Curtis / Genz–Keister rules, replacing $N^d$ tensor blowup with polynomial node growth (above $d \approx 15$, switch to scrambled Sobol RQMC).
- **Prefer bracketed `TOMS 748` / Brent over raw Newton–Raphson:** Unbracketed Newton diverges or cycles near inflection points and flat tails (e.g., $\arctan(x)$). Use **`boost::math::tools::toms748_solve`** whenever a sign-change bracket $f(a)\cdot f(b) \le 0$ exists for guaranteed superlinear convergence.

### 3. Adaptive `RK45` / `CVODE`, Positivity-Preserving SDEs & Lyapunov Stability
- **Immutable-state `RK45` step rejection & stiffness escalation:** Scale Dormand–Prince `DOPRI5` local error componentwise by `tol_i = atol + rtol * max(|y_i|, |y_next_i|)`. **Never mutate `(t, y)` on a rejected step (`err > 1.0`)!** Detect step-size underflow or rejection storms ($|\lambda_{\max}|/|\lambda_{\min}| \gg 10^3$) and escalate to implicit L/A-stable **BDF (`SUNDIALS CVODE`)**. Use symplectic **Störmer–Verlet** for long-horizon Hamiltonian energy conservation.
- **Prevent `sqrt(negative)` SDE `NaN`s:** Use Euler–Maruyama ($O(\Delta t^{1/2})$ strong, $O(\Delta t)$ weak) only for terminal expectations with additive noise; upgrade to **Milstein** ($+\frac{1}{2}g g'(\Delta W^2 - \Delta t)$, strong $O(\Delta t)$) for pathwise/barrier trajectories, **Log-Euler** for geometric positivity, and **Lord–Koekkoek–Van Dijk Full-Truncation** ($v^+ = \max(v_n, 0)$) on Cox–Ingersoll–Ross (`CIR`) / stochastic-variance processes when $2\kappa\theta < \xi^2$!
- **Jacobian equilibria & Benettin QR Lyapunov exponents:** Classify continuous fixed points $f(x^*) = 0$ via $\max_k \operatorname{Re}(\lambda_k(J))$ ($< 0$ stable) and reorthonormalize variational tangent matrices via **QR (`R_kk > 0`)** every step/window so $\lambda_k = \frac{1}{T}\sum \ln R_{kk}$ never overflows or collapses onto $\lambda_1$.

### 4. Numerical Verification & Property-Test Gates
- **Order-of-accuracy regression:** Verify empirical log-error slopes ($p \approx 5$ for `DOPRI5`, strong slope $1.0$ for Milstein vs $0.5$ for Euler–Maruyama) under step-halving before trusting new kernels.
- **Invariant conservation:** Check Hamiltonian energy drift $|\Delta H(t)|$ on symplectic integrators and Liouville trace conservation $\sum_k \lambda_k \approx \langle \operatorname{tr} J(x) \rangle$ on Lyapunov spectra.

## Build & Verification Commands

```sh
# macOS / Linux (Boost.Math header-only quadrature & TOMS 748 roots + strict IEEE 754 + ASan/UBSan)
clang++ -std=c++23 -O2 -fno-fast-math -ffp-contract=fast -I/opt/homebrew/include \
  -Wall -Wextra -Wpedantic -Werror -fsanitize=address,undefined \
  calculus_odes.cpp -o calculus_odes && ./calculus_odes

# Stiff ODE / DAE production build linking SUNDIALS CVODE (CV_BDF + Newton/GMRES)
# clang++ -std=c++23 -O3 -fno-fast-math -ffp-contract=fast $(pkg-config --cflags --libs sundials-cvode) stiff_bdf.cpp -o stiff_bdf
```

## References
- [`Dual<double>` Autodiff, Complex-Step, `TOMS 748` & Smolyak Quadrature](./references/dual-autodiff-brent-and-quadrature-grids.md) — Cancellation proofs, forward-mode `Dual<T>`, `Boost.Math` Gauss–Kronrod / Tanh-Sinh / Gauss–Hermite, 4D Smolyak sparse grid, and `toms748_solve`.
- [Adaptive `RK45` / `CVODE`, Non-Negative SDEs & Benettin Lyapunov Stability](./references/rk45-sundials-sdes-and-dynamical-stability.md) — FSAL `DOPRI5` PI step controller, Velocity Verlet, Milstein & Full-Truncation CIR SDEs, stiffness escalation, and Lorenz QR Lyapunov spectrum.
