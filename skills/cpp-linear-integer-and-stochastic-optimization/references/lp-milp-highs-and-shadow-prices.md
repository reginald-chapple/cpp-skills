# `HiGHS` Sparse CSC Assembly, Big-$M$ Pathology, Duality & `CP-SAT` Routing

## 1. Optimization Paradigm & C++ Solver Selection Matrix

| Problem Structure | Canonical C++ Solver | Primary Algorithm | When It Wins / Why Others Fail |
| :--- | :--- | :--- | :--- |
| Continuous Linear Program (`LP`) | **`HiGHS`** (`Highs`) | Dual Revised Simplex / Interior Point (`ipx`) | $10^5\text{–}10^7$ sparse rows/cols; provides exact basis shadow prices $\pi_i$ and reduced costs $r_j$. |
| Mixed-Integer Linear (`MILP`) | **`HiGHS`** (`HighsVarType::kInteger`) | LP-relaxation Branch-and-Cut + presolve/cuts | Best when continuous flows, blending ratios, inventory balances, or $\text{CVaR}_\alpha$ costs couple binary choices. |
| Disjunctive / Interval / Permutation | **`Google OR-Tools CP-SAT`** (`CpModelBuilder`) | Lazy Clause Generation + CDCL SAT nogoods | Dominates time-indexed Big-$M$ MILPs on `AddNoOverlap`, `AddCumulative`, `AddCircuit`, and `AddAllDifferent`. |
| Smooth Box-Constrained NLP ($d > 20$) | **`L-BFGS-B`** / **`NLopt`** (`LD_LBFGS`) | Nocedal two-loop quasi-Newton + active-set box | $O(md)$ memory/step with analytical/autodiff $\nabla f$; converges superlinearly without $O(d^2)$ Hessian storage. |
| Derivative-Free Black-Box ($d \le 30$) | **`NLopt`** (`LN_BOBYQA` / `LN_SBPLX`) | Quadratic trust-region interpolation / Subplex | Handles noisy simulation-based objectives where finite-difference gradients blow up. |

> **`MILP` vs. `CP-SAT` architectural rule:** If the objective depends heavily on continuous resource flows or dual shadow prices, formulate a tight **`MILP`** in `HiGHS`. If variables are predominantly discrete assignments, sequences, or non-overlapping intervals with weak LP relaxations, quantize coefficients to `int64_t` and dispatch to **`OR-Tools CP-SAT`**.

---

## 2. Why Arbitrary Big-$M$ ($M = 10^9$) Breaks MILP Solvers ("Trickle Flow")

Suppose binary variable $z_j \in \{0, 1\}$ opens facility $j$ at fixed cost \$50,000 and continuous flow $x_j \ge 0$ is linked via $x_j - M z_j \le 0$. Choosing a "safe" lazy constant $M = 10^9$ triggers **two severe failures**:
1. **Phantom Trickle-Flow Bug:** Solvers enforce integrality up to `mip_feasibility_tolerance` ($\varepsilon_{\text{int}} = 10^{-6}$ by default). Setting $z_j = 10^{-7} < \varepsilon_{\text{int}}$ is accepted as **integer `0`** (paying \$0 opening cost!), yet $x_j \le 10^9 \cdot 10^{-7} = 100$ units of free phantom capacity leak through the closed facility!
2. **Destroyed LP Relaxation & Conditioning:** At fractional LP nodes, fulfilling $x_j = 250$ only requires $z_j = 2.5 \times 10^{-7}$, paying \$0.0125 of the \$50,000 fixed cost. The root LP lower bound collapses, branching trees explode exponentially, and basis matrix condition numbers $\kappa_2(B)$ exceed $10^{11}$.

### Three Mandatory Big-$M$ Remedies
- **Data-driven $M_j$:** Set $M_j = \min(\text{physical\_cap}_j, \sum_i \text{demand}_i)$—never exceed true physical throughput.
- **Disaggregated linking constraints:** Replace $\sum_{i=1}^m x_{ij} \le (\sum_{i=1}^m d_i) z_j$ with $m$ tight rows $x_{ij} \le d_i z_j$. Both encode the exact same integer set, but the disaggregated polytope dominates the aggregated LP relaxation!
- **SOS1 / Indicator constraints:** When tight upper bounds are unknown a priori, express $z_j = 0 \implies x_j = 0$ via SOS1 pairs or presolve-detected indicator rows rather than $M \ge 10^8$.

---

## 3. Two-Pass $O(\text{nnz})$ CSC Builder, Status Gates & Fixed-Integer Shadow Prices

Calling `addRow` / `addCol` inside nested loops causes repeated vector reallocations or $O(\text{nnz}^2)$ shifts. Assemble triplets once and compress into `MatrixFormat::kColwise` (`start_`, `index_`, `value_`), coalescing duplicate `(row, col)` entries and stripping explicit zeros:

```cpp
#include <Highs.h>

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <limits>
#include <optional>
#include <utility>
#include <vector>

struct CscTriplet {
    HighsInt row;
    HighsInt col;
    double val;
};

class SparseCscBuilder {
public:
    void reserve(std::size_t nnz_est) { triplets_.reserve(nnz_est); }

    void add(HighsInt row, HighsInt col, double val, double zero_tol = 1e-15) {
        if (std::abs(val) > zero_tol) triplets_.push_back(CscTriplet{row, col, val});
    }

    [[nodiscard]] HighsSparseMatrix build(HighsInt num_rows, HighsInt num_cols) const {
        (void)num_rows;
        const auto cols_sz = static_cast<std::size_t>(num_cols);
        std::vector<HighsInt> counts(cols_sz + 1u, 0);
        for (const auto& t : triplets_) {
            assert(t.row >= 0 && t.row < num_rows && t.col >= 0 && t.col < num_cols);
            ++counts[static_cast<std::size_t>(t.col) + 1u];
        }
        for (std::size_t c = 0; c < cols_sz; ++c) counts[c + 1u] += counts[c];

        std::vector<HighsInt> cursor = counts;
        std::vector<std::pair<HighsInt, double>> grouped(triplets_.size());
        for (const auto& t : triplets_) {
            grouped[static_cast<std::size_t>(cursor[static_cast<std::size_t>(t.col)]++)] = {t.row, t.val};
        }

        HighsSparseMatrix csc;
        csc.format_ = MatrixFormat::kColwise;
        csc.start_.assign(cols_sz + 1u, 0);
        csc.index_.reserve(triplets_.size());
        csc.value_.reserve(triplets_.size());

        for (std::size_t c = 0; c < cols_sz; ++c) {
            csc.start_[c] = static_cast<HighsInt>(csc.index_.size());
            const auto beg = static_cast<std::size_t>(counts[c]);
            const auto end = static_cast<std::size_t>(counts[c + 1u]);
            if (beg == end) continue;

            std::sort(grouped.begin() + static_cast<std::ptrdiff_t>(beg),
                      grouped.begin() + static_cast<std::ptrdiff_t>(end),
                      [](const auto& a, const auto& b) { return a.first < b.first; });

            HighsInt cur_row = grouped[beg].first;
            double cur_sum = grouped[beg].second;
            for (std::size_t k = beg + 1u; k < end; ++k) {
                if (grouped[k].first == cur_row) {
                    cur_sum += grouped[k].second; // Coalesce duplicate (row, col) terms!
                } else {
                    if (std::abs(cur_sum) > 1e-15) {
                        csc.index_.push_back(cur_row);
                        csc.value_.push_back(cur_sum);
                    }
                    cur_row = grouped[k].first;
                    cur_sum = grouped[k].second;
                }
            }
            if (std::abs(cur_sum) > 1e-15) {
                csc.index_.push_back(cur_row);
                csc.value_.push_back(cur_sum);
            }
        }
        csc.start_[cols_sz] = static_cast<HighsInt>(csc.index_.size());
        return csc;
    }

private:
    std::vector<CscTriplet> triplets_;
};

struct MilpSolveDiagnostics {
    double objective = 0.0;
    double mip_gap = 0.0;
    std::vector<double> primal;
    std::vector<double> fixed_lp_shadow_prices; // d(z*)/d(b_i) with integer decisions fixed
    std::vector<double> fixed_lp_reduced_costs;
};

[[nodiscard]] inline std::optional<MilpSolveDiagnostics> solve_milp_with_fixed_duals(HighsLp lp) {
    Highs highs;
    highs.setOptionValue("output_flag", false);
    highs.setOptionValue("mip_rel_gap", 1e-6);
    if (highs.passModel(lp) != HighsStatus::kOk || highs.run() != HighsStatus::kOk) {
        return std::nullopt;
    }

    // MANDATORY STATUS GATE: never read col_value/row_dual on kInfeasible or kUnbounded!
    const HighsModelStatus status = highs.getModelStatus();
    const HighsSolution& mip_sol = highs.getSolution();
    if (status != HighsModelStatus::kOptimal &&
        !(status == HighsModelStatus::kTimeLimit && mip_sol.value_valid)) {
        return std::nullopt;
    }

    MilpSolveDiagnostics out{highs.getInfo().objective_function_value,
                             highs.getInfo().mip_gap, mip_sol.col_value, {}, {}};

    // Raw MILP runs have no continuous duals: clamp integers to round(x_j*) and solve LP!
    HighsLp fixed_lp = std::move(lp);
    for (std::size_t j = 0; j < fixed_lp.integrality_.size(); ++j) {
        if (fixed_lp.integrality_[j] != HighsVarType::kContinuous) {
            const double x_int = std::round(out.primal[j]);
            fixed_lp.col_lower_[j] = x_int;
            fixed_lp.col_upper_[j] = x_int;
        }
    }
    fixed_lp.integrality_.clear();

    Highs lp_solver;
    lp_solver.setOptionValue("output_flag", false);
    if (lp_solver.passModel(std::move(fixed_lp)) == HighsStatus::kOk &&
        lp_solver.run() == HighsStatus::kOk &&
        lp_solver.getModelStatus() == HighsModelStatus::kOptimal &&
        lp_solver.getSolution().dual_valid) {
        out.fixed_lp_shadow_prices = lp_solver.getSolution().row_dual;
        out.fixed_lp_reduced_costs = lp_solver.getSolution().col_dual;
    }
    return out;
}
```

---

## 4. Economic Duality & Shadow-Price Sign Conventions (`ObjSense::kMinimize`)

| Dual Quantity | `HiGHS` Field | Mathematical Meaning | Sign & Validity Pitfalls |
| :--- | :--- | :--- | :--- |
| **Row Shadow Price** $\pi_i$ | `sol.row_dual[i]` | $\partial z^* / \partial b_i$: marginal objective change per $+1$ unit of RHS bound | Binding capacity $a_i^T x \le b_i$ has $\pi_i \le 0$ (extra capacity **lowers** cost!); binding demand $a_i^T x \ge d_i$ has $\pi_i \ge 0$. |
| **Column Reduced Cost** $r_j$ | `sol.col_dual[j]` | $c_j - A_{\cdot, j}^T \pi$: cost penalty of forcing non-basic $x_j$ away from its bound | At lower bound $x_j = l_j$, $r_j \ge 0$; at upper bound $x_j = u_j$, $r_j \le 0$; basic interior variables satisfy $|r_j| \le 10^{-9}$. |
| **Basis Range** $[b_i^-, b_i^+]$ | `HighsRanging` | Interval where $\pi_i$ stays constant before a basis pivot occurs | Under primal **degeneracy**, $b_i^+ = b_i$ or $b_i^- = b_i$: left and right directional derivatives differ! |
