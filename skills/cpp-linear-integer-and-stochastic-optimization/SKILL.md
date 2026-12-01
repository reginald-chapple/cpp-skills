---
name: cpp-linear-integer-and-stochastic-optimization
description: >-
  Guides production linear, mixed-integer, stochastic, and smooth nonlinear
  optimization in C++20/23: Kantorovich LP/MILP formulation in HiGHS via O(nnz)
  Compressed Sparse Column (CSC) matrices, data-driven Big-M tightening against
  trickle-flow bugs, and HighsModelStatus gates; economic shadow prices, reduced
  costs, and fixed-integer MILP dual extraction; Two-Stage Stochastic Programming
  (SAA over Sobol QMC scenarios), Value of the Stochastic Solution (VSS),
  Rockafellar-Uryasev linearized CVaR, and epsilon-constraint Pareto frontiers;
  plus Strong-Wolfe L-BFGS-B, NLopt, and OR-Tools CP-SAT vs MILP routing.
  Use when building LP/MILP/CP-SAT solvers, stochastic recourse/CVaR models, or L-BFGS-B optimizers in C++.
---

# C++20/23 Linear, Mixed-Integer, Stochastic & Nonlinear Optimization

Production mathematical programming in C++20/23 synthesized from **Kantorovich LP Duality**, **HiGHS 1.7+**, **Google OR-Tools (`CP-SAT`)**, **Rockafellar–Uryasev (2000) $\text{CVaR}_\alpha$**, **Shapiro–Dentcheva–Ruszczyński Stochastic Programming**, **Nocedal & Wright (`L-BFGS` / `L-BFGS-B`)**, and **NLopt**.

> **Scope Distinction:** Use **`cpp-linear-integer-and-stochastic-optimization`** for `HiGHS` LP/MILP, `CP-SAT` vs. MILP selection, shadow-price duality, two-stage stochastic recourse/`CVaR`, and `L-BFGS-B`/`NLopt` optimizers. See **`cpp-scheduling-graphs-and-discrete-event-simulation`** for CSR CPM/PERT, network flows, RCPSP/VRPTW, and discrete-event simulation; **`cpp-simd-and-linear-algebra`** for dense BLAS/LAPACK/`Eigen` solvers; **`cpp-probabilistic-forecasting-choice-and-qmc`** for Sobol QMC sequences; and **`cpp-numerical-calculus-odes-and-quadrature`** for differentiation and root-finding.

## Core Formulation, Duality & Numerical Rules

### 1. Kantorovich LP & MILP Discipline (`HiGHS` Sparse CSC, Big-$M$ & Status Gates)
- **Assemble sparse CSC in $O(\text{nnz})$, never dense or row-by-row:** Populate `HighsSparseMatrix` (`MatrixFormat::kColwise`: `start_`, `index_`, `value_` — conceptually `a_start`, `a_index`, `a_value`) via a two-pass column-count prefix sum that coalesces duplicate `(row, col)` triplets and strips $|v| \le 10^{-15}$ zeros instead of $O(\text{nnz}^2)$ incremental insertions.
- **Ban arbitrary Big-$M$ ($M = 10^9$) constants:** Under default MIP integer feasibility tolerance $\varepsilon_{\text{int}} = 10^{-6}$, a linking constraint $x_j \le M z_j$ with $M = 10^9$ lets the solver set $z_j = 10^{-7}$ (legally rounded to integer `0` at \$0 fixed cost!) while leaking $M \cdot 10^{-7} = 100$ units of phantom **trickle flow** capacity and collapsing LP relaxation bounds. Always compute the tightest data-driven $M_j = \min(\text{demand}, \text{cap}_j)$, disaggregate $x_{ij} \le d_i z_j$, or use indicator/SOS1 constraints.
- **Gate every solution read on `HighsModelStatus`:** Never inspect `col_value`, `row_dual`, or `col_dual` without verifying `getModelStatus() == HighsModelStatus::kOptimal` (or `kTimeLimit` paired with `getSolution().value_valid` for feasible MIP incumbents)—reading vectors after `kInfeasible` or `kUnbounded` ingests garbage or uninitialized solver buffers.

### 2. Economic Duality, Shadow Prices ($\pi_i$) & Reduced Costs ($r_j$)
- **Price bottlenecks via row duals & sensitivity intervals:** For an optimal continuous LP, `row_dual[i]` ($\pi_i = \partial z^* / \partial b_i$) gives the exact marginal value (e.g., \$420/hr for +1 hour of bottleneck machine capacity), valid **only** within the optimal basis RHS sensitivity interval $[b_i^-, b_i^+]$ (`HighsRanging`). Column `col_dual[j]` ($r_j$) gives the unit cost improvement required before an inactive variable $x_j$ enters the basis.
- **Never treat raw MILP relaxation duals as integer shadow prices:** Branch-and-bound trees destroy continuous duality. To extract marginal resource prices at an integer optimum $x^*$, clamp integer columns ($l_j = u_j = \text{round}(x_j^*)$), clear `integrality_`, re-solve the continuous LP, and inspect `dual_valid` row duals (or evaluate finite RHS perturbations $\Delta b_i$).

### 3. Defeating the "Flaw of Averages": Two-Stage `SAA`, `VSS` & Linearized $\text{CVaR}_\alpha$
- **Two-stage recourse over Sobol QMC scenarios:** For convex recourse $Q(x, \xi)$, Jensen's inequality guarantees $\mathbb{E}[\min_y Q(x, \xi)] \ge \min_y Q(x, \mathbb{E}[\xi])$—optimizing against mean demand $\mathbb{E}[\xi]$ strips out protective slack and suffers severe shortage spikes. Couple first-stage capacity $x$ with scenario recourse $y_s$ ($s = 1 \dots S$) and report the **Value of the Stochastic Solution** ($\text{VSS} = \text{EEV} - z_{\text{RP}}^* \ge 0$).
- **Rockafellar–Uryasev LP linearization of $\text{CVaR}_\alpha$ & $\varepsilon$-constraint Pareto sweeps:** Embed tail risk at confidence $\alpha \in (0, 1)$ linearly via scalar threshold $\eta \in \mathbb{R}$ ($\text{VaR}_\alpha$ at optimum) and excess variables $u_s \ge \ell(x, \xi_s) - \eta,\; u_s \ge 0$, minimizing $\eta + \frac{1}{(1-\alpha)S}\sum_{s=1}^S u_s$. Trace multi-objective Cost vs. Service-Level frontiers by sweeping RHS caps $\text{Shortage}(x) \le \varepsilon_k$ rather than weighted sums, which skip non-supported integer Pareto points.

### 4. Smooth Box-Constrained Optimization (`Strong-Wolfe L-BFGS-B`, `NLopt` & `CP-SAT`)
- **Two-loop `L-BFGS-B` with Strong Wolfe & curvature skip guard:** Maintain $m = 5 \dots 20$ pairs $(s_k, y_k)$ in $O(mn)$ time with Barzilai–Borwein seed $\gamma_k = (s_{k-1}^T y_{k-1})/(y_{k-1}^T y_{k-1})$. Enforce Strong Wolfe curvature $|\nabla f(x+\alpha d)^T d| \le c_2 |\nabla f(x)^T d|$ (Armijo-only stalls on curved valleys!), test KKT convergence via projected gradient $\|x - \text{clamp}(x - g, l, u)\|_\infty \le \text{tol}$, and **skip** history updates whenever $s_k^T y_k \le 10^{-10}\|s_k\|_2 \|y_k\|_2$ so active box clamps never corrupt positive-definiteness.
- **Route `NLopt` & `OR-Tools CP-SAT` by derivative and combinatorial structure:** Use `NLopt` `LD_LBFGS` / `LD_SLSQP` when exact/autodiff gradients exist and `LN_BOBYQA` ($d \le 30$) for noisy derivative-free simulation objectives. Dispatch pure disjunctive sequencing (`AddNoOverlap`, `AddCumulative`, `AddCircuit`) with quantized `int64_t` domains to **`OR-Tools CP-SAT`** rather than weak time-indexed Big-$M$ MILPs.

## Build & Verification Commands

```sh
# Compile C++23 HiGHS + NLopt optimization targets with strict IEEE 754 semantics
clang++ -std=c++23 -O3 -ffp-contract=fast -fno-fast-math \
  -Wall -Wextra -Wpedantic -Werror $(pkg-config --cflags --libs highs nlopt) \
  opt_solver.cpp -o opt_solver

# CMake integration: find_package(highs CONFIG REQUIRED) -> target_link_libraries(app PRIVATE highs::highs)
# Sanitizer verification pass for custom CSC builders, SAA CVaR matrices, and L-BFGS-B loops
clang++ -std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=address,undefined lbfgsb_and_csc_test.cpp -o lbfgsb_and_csc_test
```

## References
- [`HiGHS` Sparse CSC Assembly, Big-$M$ Pathology, Duality & `CP-SAT` Routing](./references/lp-milp-highs-and-shadow-prices.md) — `LP`/`MILP`/`CP-SAT`/`NLopt` decision matrix, two-pass $O(\text{nnz})$ CSC builder, Big-$M$ trickle-flow proof, status gates, and fixed-integer MILP shadow prices.
- [Two-Stage Stochastic `SAA`, Linearized $\text{CVaR}_\alpha$ & Standalone `L-BFGS-B`](./references/stochastic-saa-cvar-and-lbfgsb.md) — Block-angular recourse + Rockafellar–Uryasev $\text{CVaR}_\alpha$ CSC builder, `VSS`/`EVPI`, $\varepsilon$-constraint Pareto sweeps, and zero-allocation-loop C++23 Strong-Wolfe `L-BFGS-B`.
