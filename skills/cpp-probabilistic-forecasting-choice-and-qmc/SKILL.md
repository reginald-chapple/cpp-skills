---
name: cpp-probabilistic-forecasting-choice-and-qmc
description: >-
  Guides probabilistic forecasting, discrete-choice econometrics, causal counterfactuals,
  and Quasi-Monte Carlo (QMC) simulation in C++20/23: Blanchard-Higham-Higham shifted
  log1p Log-Sum-Exp/Softmax and Welford/Chan-Golub-LeVeque parallel covariance;
  Householder-QR IRLS GLMs, exact conjugate Normal-Inverse-Gamma (NIG) Student-t
  forecasts, and Joseph-form/UKF filtering; Hunter MM Plackett-Luce/Bradley-Terry
  with MAP priors, Nested/Mixed Logit (IIA trap), Keeney-Raiffa MAUT + EVPI/EVPPI,
  and Pearl Rung-1/2/3 SCM counterfactuals; plus xoshiro256** jump() CRN streams,
  scrambled Joe-Kuo Sobol QMC + Acklam/Wichura normsinv, symplectic Leapfrog HMC,
  and Saltelli-Jansen Sobol global sensitivity indices.
  Use when building probabilistic forecasters, ranking/choice models, or QMC/HMC engines in C++.
---

# C++20/23 Probabilistic Forecasting, Discrete Choice, Causal SCMs & Sobol QMC

Production C++20/23 probabilistic modeling and stochastic integration synthesized from **Train (2009)** discrete-choice econometrics, **Nelder–Wedderburn GLMs**, **Blanchard–Higham–Higham (2021)** IEEE 754 primitives, **Hunter (2004) / Newman (2023)** ranking algorithms, **Pearl (2009)** structural causal models, **Joe–Kuo (2008)** scrambled Sobol QMC, **Neal (2011)** HMC, and **Saltelli–Jansen** global sensitivity analysis.

> **Scope Distinction:** Use **`cpp-probabilistic-forecasting-choice-and-qmc`** for $K=1$ probabilistic regression/filtering, $K \ge 2$ choice/ranking/MAUT/EVPI/counterfactuals, PRNG streams, Sobol QMC, HMC, and Sobol sensitivity indices. See **`cpp-simulation-credibility-scoring-and-realtime-streaming`** for split-$\hat{R}$/ESS/PSIS gates, proper scoring (`CRPS`), V&V, and lock-free telemetry, **`cpp-simd-and-linear-algebra`** for raw BLAS/LAPACK/`Eigen`, **`cpp-numerical-calculus-odes-and-quadrature`** for deterministic quadrature/ODEs, and **`cpp-scheduling-graphs-and-discrete-event-simulation`** for discrete-event queues.

## Core Probabilistic Modeling & Sampling Rules

### 1. Unified Cardinality Routing ($K=1, K=2, K \ge 2$) & Numerical Primitives
- **Exhaust closed-form & quadrature before stochastic sampling:** Evaluate conjugate NIG, GLMs, Bradley–Terry/Plackett–Luce, MNL/Nested Logit, and Kalman/UKF updates analytically; use Gauss–Hermite or Smolyak sparse grids for smooth latent integrals ($d \le 15$); invoke scrambled Sobol QMC ($O((\log N)^d / N)$) or HMC only when closed forms cease to exist.
- **Shifted `log1p` Log-Sum-Exp & Softmax (Blanchard–Higham–Higham Algorithm 4.1):** Naive $\ln \sum \exp(x_j)$ overflows `double` above $709.78$ and underflows below $-745.13$. Locate $m = x_{k^*}$, accumulate $s = \sum_{j \neq k^*} \exp(x_j - m)$ with Neumaier compensation, and evaluate **`m + std::log1p(s)`** and $p_j = w_j / (1 + s)$ so tiny gaps ($s < 10^{-17}$) never cancel to zero in `1.0 + s`.
- **Shift-invariant streaming & parallel covariance:** Ban textbook $\frac{1}{n}\sum x_i x_i^T - \bar{x}\bar{x}^T$ (catastrophic cancellation proportional to $\|\mu\|_2^2 \varepsilon_{\text{mach}}$). Accumulate per-thread Welford cross-products and combine across threads via **Chan–Golub–LeVeque** exact pairwise merges.

### 2. $K=1$ Standalone Forecasting: QR-IRLS GLMs, Conjugate NIG & Joseph-Form Kalman
- **Solve GLM IRLS via Householder QR, never normal equations:** Forming $X^T W X$ squares the design condition number ($\kappa(X^T W X) = \kappa(W^{1/2}X)^2$). Solve $\sqrt{W} X \beta^{(t+1)} = \sqrt{W} z^{(t)}$ via LAPACK `dgels` (`HouseholderQR`) across Gaussian, Poisson ($\ln \mu = \eta$, demand counts), Gamma ($-1/\mu = \eta$, positive lead-times), and Bernoulli ($\operatorname{logit}\mu = \eta$), clamping $\eta$ with step-halving near boundary links.
- **Exact Conjugate Normal-Inverse-Gamma (NIG) regression:** Update $\Lambda_n = \Lambda_0 + X^T X$ via Cholesky (`dpotrf`) to obtain exact analytical **Student-$t_{2a_n}$** predictive quantiles in microseconds—cleanly separating irreducible aleatory noise ($\frac{b_n}{a_n - 1}$) from epistemic out-of-sample leverage ($\frac{b_n}{a_n - 1} x_*^T \Lambda_n^{-1} x_*$).
- **Stabilized state-space covariance updates:** Never use short-form $P = (I - KH)P^-$, which loses symmetry and positive-definiteness under finite rounding! Enforce **Joseph form** $P = (I - KH)P^-(I - KH)^T + K R K^T$ plus $\frac{1}{2}(P + P^T)$ symmetrization (or Square-Root / Scaled $2L+1$ **UKF** for nonlinear transitions without brittle EKF Jacobians).

### 3. $K \ge 2$ Choice, Plackett–Luce Ranking, MAUT/EVPI & Pearl Counterfactuals
- **Hunter (2004) MM / Newman MAP ranking:** Fit Bradley–Terry ($K=2$) and Plackett–Luce ($K \ge 2$) worths via tuning-free Minorization–Maximization updates with a weak Gamma/Logistic **MAP prior**—pure MLE diverges ($\hat{\pi}_i \to \infty$ or $0$) whenever an item is unbeaten or disconnected!
- **Defend against the MNL IIA (Red-Bus/Blue-Bus) trap:** Multinomial Logit forces $P_j / P_k = \exp(V_j - V_k)$ independent of competing options, over-predicting split clones. Group correlated substitutes into **Nested Logit** inclusive-value nests ($I_\ell = \ln \sum_{m \in B_\ell} \exp(V_m / \lambda_\ell)$) or integrate taste covariance via QMC **Mixed Logit**.
- **Keeney–Raiffa Multiplicative MAUT, EVPI & Pearl's 3-Rung Ladder:** Solve $1 + \kappa = \prod_{r=1}^p (1 + \kappa k_r)$ for attribute interaction $\kappa$, cap research spend via **EVPI** ($\mathbb{E}_\theta[\max_a V(a,\theta)] - \max_a \mathbb{E}_\theta[V(a,\theta)]$), and never confuse Rung-1 regression $P(Y \mid A, X)$ with Rung-2 graph surgery $P(Y \mid \operatorname{do}(A=a_k))$ or Rung-3 unit counterfactuals (**Abduction** $P(u \mid e_{\text{obs}}) \to$ **Action** $\operatorname{do}(A=a') \to$ **Prediction**).

### 4. `xoshiro256**` CRN, Scrambled Sobol QMC, Symplectic HMC & Sobol Sensitivity
- **Deterministic multi-stream PRNGs & Common Random Numbers (`CRN`):** Seed `xoshiro256**` via `SplitMix64`, partition shock channels with $2^{128}$-step `jump()`, and **clone identical RNG state across all $K$ options** to maximize positive covariance $\operatorname{Cov}(Y_j, Y_k) > 0$ when comparing policies.
- **Sobol QMC + `normsinv` golden rule:** Advance Joe–Kuo Sobol points in $O(1)$ via Gray-code `std::countr_zero(~index)` with Owen scrambling over exact **$N = 2^m$** budgets (skipping origin $0$). **NEVER feed QMC points into Box–Muller or Marsaglia polar accept-reject**—variable consumption per draw shifts dimension coordinates and destroys $O((\log N)^d / N)$ Koksma–Hlawka convergence! Always invert 1-to-1 via Wichura AS 241 / Acklam rational **`normsinv(u)`**.
- **Symplectic Leapfrog HMC & Saltelli–Jansen sensitivity:** Sample non-conjugate posteriors via reversible volume-preserving half-kick/drift/half-kick Leapfrog steps, and rank parameter risk in $N(d+2)$ QMC evaluations via **Saltelli–Jansen** $S_i$ (main effect) and $S_{Ti}$ (total interaction effect, catching $S_i = 0, S_{Ti} \gg 0$ traps).

## Build & Verification Commands

```sh
# macOS Apple Silicon (Accelerate NEW_LAPACK + Boost.Math Student-t/Normal + ASan/UBSan)
clang++ -std=c++23 -O2 -fno-fast-math -ffp-contract=fast -DACCELERATE_NEW_LAPACK \
  -I/opt/homebrew/include -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=address,undefined forecast_qmc.cpp -framework Accelerate -o forecast_qmc

# Linux x86_64 (OpenBLAS + LAPACK + Boost.Math, preserving strict IEEE 754 NaN/associativity)
# clang++ -std=c++23 -O3 -mavx2 -mfma -fno-fast-math -ffp-contract=fast \
#   -Wall -Wextra -Wpedantic forecast_qmc.cpp -lopenblas -llapack -o forecast_qmc
```

## References
- [GLMs, Exact Conjugate NIG, Joseph-Form Kalman, Choice/Ranking & Pearl SCMs](./references/glms-conjugate-nig-kalman-and-choice-models.md) — Cardinality dispatch matrix, `log1p` Log-Sum-Exp, Welford/CGL merge, QR-IRLS GLMs, conjugate NIG Student-$t$, Joseph-form Kalman, Hunter MM Plackett–Luce, Nested Logit, and Rung-3 counterfactuals.
- [Scrambled Joe–Kuo Sobol QMC, `normsinv`, `xoshiro256**` CRN, HMC & Sobol/EVPI](./references/sobol-qmc-hmc-sensitivity-and-evpi.md) — Integration routing rules, `xoshiro256**` `jump()` CRN, Gray-code Owen-scrambled Sobol + Acklam/Halley `normsinv`, symplectic Leapfrog HMC, Saltelli–Jansen $S_i/S_{Ti}$ on Ishigami, and Keeney–Raiffa MAUT + EVPI.