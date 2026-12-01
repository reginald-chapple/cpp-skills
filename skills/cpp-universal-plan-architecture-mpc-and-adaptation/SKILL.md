---
name: cpp-universal-plan-architecture-mpc-and-adaptation
description: >-
  Guides domain-independent mathematical planning, multi-objective trade-off selection,
  continuous execution monitoring, and receding-horizon Model Predictive Control (MPC)
  in C++20/23: the authoritative Plan parent aggregate P=(S,D,A,R,C,O,M,U,H,E) with
  peer SoA subordination, K=1 standalone vs K>=2 comparative task gates, boolean
  hard-constraint feasibility firewalls, 5-stage epistemic/action record separation,
  and C-ABI DomainAdapter vtables; Pareto frontiers, lexicographic concession tiers,
  non-convex Chebyshev L-infinity goal programming, and Keeney-Raiffa utility; plus
  CUSUM/Page-Hinkley drift triggers, immediate-step MPC commitment, and immutable PlanRevision DAGs.
  Use when architecting universal planning engines, multi-objective trade-off selectors, receding-horizon MPC controllers, or versioned replanning loops in C++.
---

# C++20/23 Universal `Plan` Architecture, Multi-Objective Trade-Offs & Adaptive `MPC`

Domain-independent mathematical planning architecture in C++20/23 synthesized from **Rawlings–Mayne–Diehl Model Predictive Control (`MPC`)**, **Miettinen Nonlinear Multi-Objective Optimization (Pareto / Chebyshev $L_\infty$)**, **Keeney & Raiffa (1976) Multi-Attribute Utility**, **Page (1954) CUSUM / Page–Hinkley Change Detection**, and strict **Parent-Aggregate (`Plan`) SoA Ownership**.

> **Scope Distinction:** Use **`cpp-universal-plan-architecture-mpc-and-adaptation`** for top-level `Plan` aggregate ownership, hard-constraint and 5-stage epistemic/action firewalls, `DomainAdapter` boundaries, multi-objective selection without silent scalarization, CUSUM/Page–Hinkley replanning triggers, receding-horizon `MPC`, and append-only `PlanRevision` lineage. See **`cpp-resource-efficiency-frontiers-and-dual-optimization`** for Cobb–Douglas/Translog production functions, SFA technical efficiency, bidirectional SoA resource surrogates, and Brent Lagrangian budget duals; **`cpp-linear-integer-and-stochastic-optimization`** for `HiGHS` LP/MILP, `CP-SAT`, `SAA`/$\text{CVaR}_\alpha$, and `L-BFGS-B`; **`cpp-scheduling-graphs-and-discrete-event-simulation`** for CPM/PERT, RCPSP, and DES; **`cpp-probabilistic-forecasting-choice-and-qmc`** for $p(y \mid x, \theta, \epsilon)$ models and Sobol QMC; and **`cpp-simulation-credibility-scoring-and-realtime-streaming`** for `PredDiagnostics` gates, proper scoring, 3-tier arenas, and lock-free telemetry.

## Core Architectural, Multi-Objective & Adaptive `MPC` Rules

### 1. The `Plan` as Authoritative Parent Aggregate ($P = (S, D, A, R, C, O, M, U, H, E)$)
- **Enforce strict peer subordination across all 13 `Plan` contexts:** `Plan` owns `PlanState`, `PlanDecisions` (`Continuous`, `Integer`, `Binary`, `Categorical`), `PlanAlternatives`, `PlanObjectives`, `PlanConstraints`, `PlanPredictions`, `PlanResources`, `PlanOptimization`, `PlanScheduling`, `PlanRisk`, `PlanExecution`, `PlanEvaluation`, and `PlanHistory`. **Neither `PlanPredictions` nor `PlanResources` ever owns the other**—they exchange 64-byte-aligned SoA buffers (`PredOptionSet::X_soa` indexed $X[jK + i]$) exclusively under `Plan` coordination, keeping **Efficiency Ratio** ($\eta = Y / R$) distinct from **Net Value** ($p_y Y - c^T x$).
- **Distinguish standalone forecasting from comparative ranking & decouple domains:** Gate candidate sets $\{a_1, \dots, a_K\}$ so $K = 1$ runs `StandaloneEvaluation` while comparative ranking/selection strictly requires $K \ge 2$. Isolate Business, Engineering, Project Management, Logistics, or Scientific physics/rules behind `DomainAdapterConcept` / standard-layout `DomainVTable` (`step_state`, `eval_constraints`, `eval_objectives`), verifying universal orchestration against $\ge 2$ distinct domain adapters (`PLANNER` Slice 14) so the cycle ($\text{Generate} \to \text{Predict} \to \text{Evaluate} \to \text{Optimize} \to \text{Compare} \to \text{Execute} \to \text{Monitor} \to \text{Adapt}$) stays domain-agnostic.
- **Route solvers by mathematical structure & preserve epistemic vs. aleatory uncertainty:** Never force smooth `L-BFGS-B` onto discrete/combinatorial decisions—dispatch `LP`/`MILP`/`CP-SAT`/`MPC` according to `DecisionVarKind` and constraint structure, keep epistemic parameter uncertainty $\theta$ distinct from aleatory noise $\epsilon$, and cap sensor/data-acquisition spend via $\text{EVPI} = \mathbb{E}_\xi[\max_x U(x, \xi)] - \max_x \mathbb{E}_\xi[U(x, \xi)]$.

### 2. Hard-Constraint Feasibility Firewall & 5-Stage Epistemic/Action Separation
- **Hard constraints are boolean gates, never soft penalties:** Enforce $g_j(x) \le \text{tol}$, $|h_k(x)| \le \text{tol}$, $l_i \le x_i \le u_i$, discrete/categorical domain membership, and IEEE 754 `std::isfinite(x_i)` inside `FeasibilityReport::is_feasible` (`-fno-fast-math`). Never allow a high utility or objective score (e.g., \$1M projected return) to mark a hard-constraint-violating candidate `Feasible`.
- **Separate epistemic estimates from physical execution by static type:** Encode five distinct records—`PredictedOutcome`, `OptimizationRecommendation`, `ApprovedDecision`, `ExecutedAction`, and `ObservedOutcome`. Construct `ExecutedAction` **exclusively** from `ApprovedDecision` (which rejects `!rec.feasibility.is_feasible`), making it a compile-time error for a solver recommendation or forecast to directly mutate execution state.

### 3. Explicit Multi-Objective Trade-Offs Without Silent Scalarization
- **Preserve raw objective vectors & support non-convex Pareto frontiers:** Store raw $[J_1(x), \dots, J_m(x)]^T$ (`Maximize`/`Minimize`) on every `AlternativeEvaluationRecord`. Never silently assume $\sum_{i=1}^m w_i J_i(x)$—positive linear weights trace only the upper convex hull and **provably miss non-convex Pareto points**! Expose four explicit modes:
  1. **Pareto Dominance & Frontier Extraction:** Sign-normalize $\tilde{J}_i = \pm J_i$ and guard comparisons with $\varepsilon$ so numerical ties never cause false self- or mutual dominance.
  2. **Lexicographic Priority Optimization:** Filter tier-by-tier within explicit allowable concession bands $\tilde{J}_r(a) \ge J_r^* - \delta_r$.
  3. **Augmented Chebyshev ($L_\infty$) Goal Programming:** Minimize $\max_i w_i \max(0, \tilde{\tau}_i - \tilde{J}_i(x)) + \rho \sum_i d_i(x)$ to recover **non-convex Pareto points** while eliminating weakly dominated ties.
  4. **Explicit Weighted / Keeney–Raiffa Utility:** Evaluate additive $\sum_i w_i u_i(x)$ or multiplicative $\bigl[\prod_i (1 + k k_i u_i(x)) - 1\bigr] / k$ utility with explicit risk-interaction constant $k$.

### 4. Continuous Drift Triggers, Receding-Horizon `MPC` & Immutable `PlanRevision` DAG
- **Pair instant variance gates with sequential CUSUM / Page–Hinkley detectors:** Track multi-channel residuals $e_t = y_t - \hat{y}_t$ across output, cost/budget variance, resource efficiency, critical-path schedule slip, and newly binding constraints (`min_slack <= tol`), using **Tabular Two-Sided CUSUM** and **Page–Hinkley** to catch sustained $0.5\sigma\text{–}1.5\sigma$ drift missed by $3\sigma$ spike gates.
- **Commit only $x_t^*$ in receding-horizon `MPC` & append to `PlanRevisionDag`:** Optimize $\mathbb{E}[\sum_{\tau=t}^{t+H-1} \gamma^{\tau-t} U(s_\tau, x_\tau)]$ over $s_{\tau+1} = f(s_\tau, x_\tau, w_\tau)$, **committing ONLY immediate decision $x_t^*$** while shifting $x_{t+1:t+H-1}^*$ as a contingent warm-start. Log every replan $P_{t+1} = \mathcal{R}(P_t, y_t, \hat{y}_t, \Delta_t)$ into an append-only `PlanRevisionDag` (`parent_revision_id`, `trigger_reasons`, FNV-1a `assumptions_hash`, prior vs. revised $x_t^*$, observed outcomes)—never overwriting prior `Plan` versions!

## Build & Verification Commands

```sh
# 1. Compile C++23 Plan aggregate, DomainAdapter & multi-objective engine with strict IEEE 754 semantics
clang++ -std=c++23 -O3 -ffp-contract=fast -fno-fast-math \
  -Wall -Wextra -Wpedantic -Werror plan_engine.cpp -o plan_engine

# 2. Mandatory ASan + UBSan verification for hard-constraint firewalls, Chebyshev frontiers & MPC DAGs
clang++ -std=c++23 -O1 -g -fno-fast-math -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=address,undefined plan_mpc_verification.cpp -o plan_mpc_verification
```

## References
- [Authoritative `Plan` Aggregate, Hard-Constraint Firewall, `DomainAdapter` & Multi-Objective Engine](./references/plan-aggregate-feasibility-and-multi-objective.md) — Peer SoA subordination matrix, boolean feasibility firewall, 5-stage epistemic/action types, standard-layout `DomainVTable`, and Pareto, lexicographic, Chebyshev $L_\infty$, and Keeney–Raiffa selectors.
- [Continuous Evaluation, CUSUM/Page–Hinkley Triggers, Receding-Horizon `MPC` & `PlanRevision` Lineage](./references/receding-horizon-mpc-triggers-and-versioning.md) — Multi-channel $e_t = y_t - \hat{y}_t$ monitor, tabular CUSUM + Page–Hinkley drift detectors, immediate-action stochastic `MPC`, warm-start shifting, and append-only FNV-1a `PlanRevisionDag`.
