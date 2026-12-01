---
name: cpp-resource-efficiency-frontiers-and-dual-optimization
description: >-
  Guides bidirectional resource efficiency, production frontier econometrics, and
  penalty-free dual setpoint optimization in C++20/23: Plan-owned efficiency ratio
  (eta_k) vs Net Value separation, analytical APP/MPP/MVP KKT gaps, and overflow-safe
  log-space Cobb-Douglas and Christensen-Jorgenson-Lau Translog SoA kernels;
  retransformation bias elimination via Householder-QR Gamma GLM IRLS, exact
  Log-Normal, and Duan log1p smearing; Aigner-Lovell-Schmidt / Battese-Coelli
  Stochastic Frontier Analysis (SFA) with asymptotic log-erfcx guards; Brent/TOMS 748
  Lagrangian budget duals, Welford control variates, water-filling box+budget SoA
  projection, and Mak-Morton-Wood multi-replication SAA optimality gaps.
  Use when modeling resource efficiency, production frontiers, shared-budget duals, or SAA gaps in C++.
---

# C++20/23 Resource Efficiency, Production Frontiers & Lagrangian Dual Optimization

Production C++20/23 resource econometrics and constrained setpoint optimization synthesized from **Christensen–Jorgenson–Lau (1973) Translog Frontiers**, **Manning (1998) / Duan (1983) Retransformation**, **Aigner–Lovell–Schmidt (1977) & Battese–Coelli (1995) SFA**, **Byrd–Lu–Nocedal–Zhu `L-BFGS-B` + Patriksson Lagrangian Duality**, and **Mak–Morton–Wood (1999) `SAA` Bounding**.

> **Scope Distinction:** Use **`cpp-resource-efficiency-frontiers-and-dual-optimization`** for `Plan`-owned efficiency ratios ($\eta_k$) vs. Net Value, Cobb–Douglas/Translog frontiers, log-space retransformation, `SFA` technical efficiency, shared-budget Lagrangian duals, reverse-coupled resource operators, and Mak–Morton–Wood `SAA` optimality gaps. See **`cpp-universal-plan-architecture-mpc-and-adaptation`** for parent `Plan` ownership, `Arena` lifetimes, and receding-horizon MPC; **`cpp-linear-integer-and-stochastic-optimization`** for `HiGHS` sparse CSC LP/MILP, `CP-SAT`, and $\text{CVaR}_\alpha$; **`cpp-probabilistic-forecasting-choice-and-qmc`** for Sobol QMC, Keeney–Raiffa MAUT, and `EVPI`; and **`cpp-numerical-calculus-odes-and-quadrature`** for general `Dual<double>` autodiff and `TOMS 748` roots.

## Core Frontier, Retransformation & Dual Optimization Rules

### 1. `Plan`-Owned Efficiency ($\eta_k$) vs. Net Value & Overflow-Safe Translog Frontiers
- **Never conflate unit efficiency $\eta_k$ with Net Value:** Resource efficiency belongs to the parent `Plan`, not to the predictive model. A micro-operation spending \$100 to yield \$250 achieves higher efficiency $\eta_k = (p_y \mathbb{E}[Y_k]) / (p_x^T x_k) = 2.50$ than a full campaign spending \$10,000 to yield \$18,000 ($\eta_k = 1.80$), yet forfeits \$7,850 in **Net Value** $p_y \mathbb{E}[Y_k] - p_x^T x_k$! Always retain both metrics and guard denominators with `!(total_cost > DBL_MIN) || !std::isfinite(yield)` (catching `0.0`, subnormals, negatives, and `NaN`s).
- **Evaluate Cobb–Douglas & Translog in log-space over `alignas(64)` SoA:** Direct power laws $\prod_j X_{jk}^{\beta_j}$ overflow/underflow `binary64`. Accumulate $\ln Y_k = \beta_0 + \sum_j \beta_j \ln X_{jk} + \frac{1}{2}\sum_{j,m}\gamma_{jm}\ln X_{jk}\ln X_{mk}$ (asserting symmetry $\gamma_{jm} = \gamma_{mj}$!) using a pass-by-value `ScratchArena` for `ln_x` over `X_soa[j * K + k]`. Compute analytical elasticities $\varepsilon_{jk} = \beta_j + \sum_m \gamma_{jm}\ln X_{mk}$, $\text{APP}_{jk} = Y_k / X_{jk}$, $\text{MPP}_{jk} = \varepsilon_{jk}(Y_k / X_{jk})$, and shadow-price-adjusted KKT Marginal Value Product gaps $\text{MVP}_{jk} - (p_{x_j} + \lambda^* c_j)$ without finite-difference truncation error.

### 2. Eliminating Log-Space Retransformation Bias & Stochastic Frontier Analysis (`SFA`)
- **Ban naive $\exp(\widehat{\ln Y})$ natural-scale forecasts:** By Jensen's inequality, $\exp(\mathbb{E}[\ln Y \mid X])$ estimates the conditional median/geometric mean rather than $\mathbb{E}[Y \mid X]$, underpredicting physical yield or cost by **~10% at $\sigma = 0.45$** ($\exp(\frac{1}{2}\sigma^2) \approx 1.107$)! Enforce one of three unbiased estimators:
  1. **Log-link Gamma GLM (`Householder QR` IRLS):** Models $\ln \mathbb{E}[Y \mid X] = X\beta$ directly on the natural scale ($\operatorname{Var}(Y \mid X) \propto \mu^2$) without squaring $\kappa_2(X)$ on collinear sensor inputs.
  2. **Exact Homoscedastic Log-Normal:** Multiply $\exp(\hat{\eta}_k)$ by $\exp(\frac{1}{2} s^2)$ when Gaussian log-residuals have constant variance $s^2 = \text{RSS}/(n - p)$.
  3. **Duan's (1983) Nonparametric Smearing:** Multiply by $\hat{S} = \frac{1}{n}\sum_{i=1}^n \exp(e_i) = \exp(\operatorname{lse}(e) - \ln n)$ via shifted `log1p` Log-Sum-Exp for skewed/heavy-tailed i.i.d. residuals.
- **Separate noise from waste via `SFA` + asymptotic `log-erfcx` guard:** Under composed error $\varepsilon_k = v_k \mp u_k$ ($\sigma^2 = \sigma_v^2 + \sigma_u^2,\; \mu_{*k} = \mp \varepsilon_k \sigma_u^2/\sigma^2,\; \sigma_* = \sigma_v\sigma_u/\sigma$), Battese–Coelli efficiency $\text{TE}_k = \mathbb{E}[\exp(-u_k) \mid \varepsilon_k] = \exp(-\mu_{*k} + \frac{1}{2}\sigma_*^2)\frac{\Phi(\mu_{*k}/\sigma_* - \sigma_*)}{\Phi(\mu_{*k}/\sigma_*)}$ underflows to `0.0 / 0.0 -> NaN` when $\mu_{*k}/\sigma_* < -37.6$. Cancel $x_1^2 - x_2^2 = -\mu_{*k} + \frac{1}{2}\sigma_*^2$ analytically via asymptotic $\ln\operatorname{erfcx}$ in the extreme tail!

### 3. Penalty-Free Shared-Budget Lagrangian Duals (`TOMS 748` / Brent + `L-BFGS-B`)
- **Dualize $c^T x \le B$ instead of adding quadratic penalties:** Penalty terms $-\frac{\rho}{2}\max(0, c^T x - B)^2$ introduce kinked gradients and $\kappa_2(\nabla^2 \mathcal{L}_\rho) \propto \rho \|c\|_2^2 \to \infty$. Solve $\max_{l \le x \le u}\{f(x) - \lambda(c^T x - B)\}$ via `ScratchArena` Strong-Wolfe `L-BFGS-B` ($c_1 = 10^{-4},\; c_2 = 0.9$): check $\sum_j c_j l_j \le B$, test $\lambda = 0$ first ($c^T x^*(0) \le B \implies \lambda^* = 0$), verify monotonic concavity as $\lambda_{\text{hi}}$ doubles until $r(\lambda_{\text{hi}}) = c^T x^*(\lambda_{\text{hi}}) - B \le 0$, solve $r(\lambda^*) = 0$ via **`toms748_solve` / Brent**, and gate on KKT complementary slackness ($\lambda^* \ge 0,\; c^T x^* - B \le \text{tol},\; |\lambda^*(c^T x^* - B)| \le \text{tol}$).
- **Respect KKT active bounds & discrete decision routing:** At $x^*$, interior resources ($l_j < x_j^* < u_j$) satisfy $\text{MVP}_j = p_{x_j} + \lambda^* c_j$, whereas lower-clamped inputs have $\text{MVP}_j \le p_{x_j} + \lambda^* c_j$. Route discrete machine/shift choices to `HiGHS` MILP or `CP-SAT` while scoring candidates through the same `Plan` efficiency interface.

### 4. Zero-Allocation Reverse Coupling & Mak–Morton–Wood `SAA` Optimality Gaps
- **Feed resource structure back into simulation & MPC (`Resources -> Predictions`):** (1) Compress nonlinear Monte Carlo variance via single-pass Welford **Cobb–Douglas control variates** $\hat{\mu}_{\text{CV}} = \bar{Y} - \hat{\beta}_{\text{CV}}(\bar{C} - \mathbb{E}[C])$; (2) clamp UKF sigma points, particle proposals, SDE states, and `do(X=x)` counterfactuals onto $\{l \le x \le u,\; c^T x \le B\}$ via **piecewise-linear water-filling projection**; and (3) append `[total_cost, budget_utilization, efficiency]` SoA columns in `EpochArena` for closed-loop MPC.
- **Certify `SAA` setpoints against finite-sample maximization bias:** Because $\mathbb{E}[\max_x \hat{f}_N(x)] \ge v^*$, bound true suboptimality via **Mak–Morton–Wood (1999)** $\hat{G}_N(\hat{x}) = \frac{1}{M}\sum_{m=1}^M \hat{v}_N^{(m)} - \hat{f}_{N'}(\hat{x})$ + 95% Student-$t$ CI across $M$ independent $N$-scenario Sobol replications vs. an independent $N' \gg N$ out-of-sample stream, alongside `EVPI` sensor caps and `sobol_total` bottleneck indices.

## Build & Verification Commands

```sh
# Compile C++23 frontier, dual & SAA kernels with strict IEEE 754 semantics + ASan/UBSan
clang++ -std=c++23 -O2 -fno-fast-math -ffp-contract=fast -I/opt/homebrew/include \
  -Wall -Wextra -Wpedantic -Werror -fsanitize=address,undefined \
  resource_dual_saa.cpp -o resource_dual_saa && ./resource_dual_saa

# Verify SoA auto-vectorization on Translog, efficiency & water-filling kernels
clang++ -std=c++23 -O3 -fno-fast-math -ffp-contract=fast -Rpass=loop-vectorize \
  -I/opt/homebrew/include -Wall -Wextra -Wpedantic -Werror resource_dual_saa.cpp -c
```

## References
- [Production Frontiers, Log-Space Retransformation & Stochastic Frontier Analysis](./references/production-frontiers-retransformation-and-sfa.md) — $\eta_k$ vs. Net Value separation, `alignas(64)` SoA Translog + `APP`/`MPP`/`MVP` KKT kernel, Householder-QR Gamma GLM IRLS, Log-Normal & Duan `log1p` smearing, and Battese–Coelli `SFA` with `log-erfcx` tail guard.
- [Penalty-Free Lagrangian Duals, Bidirectional SoA Coupling & `SAA` Optimality Gaps](./references/bidirectional-soa-lagrangian-duals-and-saa-gaps.md) — `ScratchArena` Strong-Wolfe `L-BFGS-B` + `TOMS 748` shared-budget dual solver, Welford Cobb–Douglas control variate, exact water-filling box+budget SoA projection, `EpochArena` feature enrichment, and Mak–Morton–Wood `SAA` CI estimator.
