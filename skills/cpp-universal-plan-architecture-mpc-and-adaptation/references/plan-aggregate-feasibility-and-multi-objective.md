# Authoritative `Plan` Aggregate, Hard-Constraint Firewall, Domain Adapters & Multi-Objective Trade-Offs

## 1. Universal `Plan` Parent Aggregate ($P = (S, D, A, R, C, O, M, U, H, E)$) & Peer Subordination

Every planning operation belongs to an authoritative **`Plan`** aggregate. Subordinate capabilities exchange 64-byte-aligned Structure-of-Arrays (`SoA`) views—such as `PredOptionSet::X_soa` indexed $X[jK + i]$ for feature $j \in [0, p)$ across $K$ alternatives—exclusively under `Plan` coordination; **neither `PlanPredictions` nor `PlanResources` ever owns the other**.

| `Plan` Context | Tuple | Ownership Contract & Non-Negotiable Mathematical Invariant |
| :--- | :---: | :--- |
| **`PlanState` / `PlanHistory`** | $S, H, E$ | Holds state $s_t \in \mathcal{S}$, horizon $H$, and append-only execution/revision lineage $E$. |
| **`PlanDecisions` / `PlanAlternatives`** | $D, A$ | Typed $x_t$ (`Continuous`/`Integer`/`Binary`/`Categorical`); **$K = 1$ standalone vs. $K \ge 2$ comparative ranking**. |
| **`PlanConstraints`** | $C$ | Hard boolean gate ($g_j(x) \le \text{tol}$, $|h_k(x)| \le \text{tol}$, bounds/domains); never bypassed by utility! |
| **`PlanObjectives`** | $O$ | Explicit vector $[J_1(x), \dots, J_m(x)]^T$ (`Maximize`/`Minimize`); bans silent linear scalarization. |
| **`PlanPredictions` / `PlanRisk`** | $M, U$ | Evaluates $p(y \mid x, \theta, \epsilon)$ separating epistemic $\theta$ from aleatory $\epsilon$, plus $\text{EVPI}$ and $\text{CVaR}_\alpha$. |
| **`PlanResources` / `PlanOptimization` / `PlanScheduling`** | $R$ | Tracks budgets $c^T x \le B$, keeps **Efficiency** ($\eta = Y/R$) distinct from **Net Value** ($p_y Y - c^T x$), and emits solver recommendations—**never** executed actions. |

## 2. Explicit Multi-Objective Trade-Off Modes (Why Silent Linear Scalarization Fails)

Retain `raw_objectives` $[J_1(x), \dots, J_m(x)]^T$ on every `AlternativeEvaluationRecord`. Positive linear sums $\sum_{i=1}^m w_i \tilde{J}_i(x)$ support **only the upper convex hull** and **provably miss non-convex Pareto-optimal alternatives**!

| Selection Mode | Mathematical Rule (Canonical Gain $\tilde{J}_i = \pm J_i$) | Primary Use Case & Guarantee |
| :--- | :--- | :--- |
| **Pareto Frontier** | $\forall i, \tilde{J}_i(a) \ge \tilde{J}_i(b) - \varepsilon$ and $\exists k, \tilde{J}_k(a) > \tilde{J}_k(b) + \varepsilon$ | Extracts all non-dominated feasible options; $\varepsilon$ prevents false self/tie-dominance. |
| **Lexicographic** | Tier-by-tier filter $\tilde{J}_r(a) \ge J_r^* - \delta_r$ | Enforces non-compensatory priority tiers with explicit allowable concession band $\delta_r \ge 0$. |
| **Chebyshev ($L_\infty$) Goal** | $\min_x \left[\max_i w_i \max(0, \tilde{\tau}_i - \tilde{J}_i(x)) + \rho \sum_i d_i(x)\right]$ | Recovers **non-convex Pareto points** missed by linear sums; $\rho > 0$ breaks weak-Pareto ties. |
| **Keeney–Raiffa Utility** | $\sum w_i u_i(x)$ or $\bigl[\prod_i (1 + k k_i u_i(x)) - 1\bigr] / k$ | Models risk-attitude substitutability ($k < 0$) or complementarity ($k > 0$) over $u_i \in [0, 1]$. |

## 3. Hard-Constraint Firewall, 5-Stage Action Types, `DomainAdapter` & Multi-Objective Engine

```cpp
#include <algorithm>
#include <cassert>
#include <cmath>
#include <concepts>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <optional>
#include <span>
#include <type_traits>
#include <vector>

enum class DecisionVarKind : std::uint8_t { Continuous, Integer, Binary, Categorical };
enum class PlanTaskMode : std::uint8_t { StandaloneEvaluation, ComparativeOptimization };
enum class ObjSense : std::uint8_t { Maximize, Minimize };

[[nodiscard]] constexpr PlanTaskMode classify_plan_alternatives(std::size_t k) noexcept {
    return (k >= 2U) ? PlanTaskMode::ComparativeOptimization : PlanTaskMode::StandaloneEvaluation;
}

struct DecisionSpec { DecisionVarKind kind{DecisionVarKind::Continuous}; double lower{0.0}, upper{1.0}; std::uint32_t num_categories{0}; };
struct FeasibilityReport {
    bool is_feasible{false}; double max_violation{0.0};
    std::size_t violated_domains{0}, violated_inequalities{0}, violated_equalities{0};
};

// 1. Hard-Constraint Firewall: neither high utility nor soft penalties can mark violations feasible!
[[nodiscard]] inline FeasibilityReport evaluate_hard_feasibility(
    std::span<const DecisionSpec> specs, std::span<const double> x,
    std::span<const double> g_ineq, std::span<const double> h_eq, double tol = 1e-7, double int_tol = 1e-6) noexcept {
    FeasibilityReport rep{};
    constexpr double kInf = std::numeric_limits<double>::infinity();
    if (specs.size() != x.size() || x.empty()) return rep;
    auto flag = [&](std::size_t& bucket, double v) noexcept {
        ++bucket; rep.max_violation = std::isfinite(v) ? std::max(rep.max_violation, v) : kInf;
    };
    for (std::size_t i = 0; i < x.size(); ++i) {
        const double xi = x[i];
        if (!std::isfinite(xi)) { flag(rep.violated_domains, kInf); return rep; }
        double var_v = std::max({0.0, specs[i].lower - xi, xi - specs[i].upper});
        bool bad_dom = (var_v > tol);
        if (specs[i].kind != DecisionVarKind::Continuous) {
            const double r = std::round(xi), iv = std::abs(xi - r);
            const bool bad_b = (specs[i].kind == DecisionVarKind::Binary) && (r != 0.0 && r != 1.0);
            const bool bad_c = (specs[i].kind == DecisionVarKind::Categorical) && (r < 0.0 || r >= static_cast<double>(specs[i].num_categories));
            if (iv > int_tol || bad_b || bad_c) { bad_dom = true; var_v = std::max({var_v, iv, (bad_b || bad_c) ? 1.0 : 0.0}); }
        }
        if (bad_dom) flag(rep.violated_domains, var_v);
    }
    for (const double g : g_ineq) if (!std::isfinite(g) || g > tol) flag(rep.violated_inequalities, g);
    for (const double h : h_eq) if (const double av = std::abs(h); !std::isfinite(av) || av > tol) flag(rep.violated_equalities, av);
    rep.is_feasible = (rep.violated_domains | rep.violated_inequalities | rep.violated_equalities) == 0U;
    return rep;
}

// 2. 5-Stage Epistemic/Action Firewall: Prediction != Recommendation != Approved != Executed != Observed
struct PredictedOutcome { std::uint64_t rev_id{0}; double mean{0.0}, std_dev{0.0}; };
struct OptimizationRecommendation { std::uint64_t rev_id{0}; std::vector<double> proposed_x; FeasibilityReport feasibility{}; };
class ApprovedDecision {
    std::uint64_t rev_id_{0}, approver_id_{0}; std::vector<double> x_;
    ApprovedDecision(std::uint64_t r, std::uint64_t a, std::vector<double> x) : rev_id_(r), approver_id_(a), x_(std::move(x)) {}
public:
    [[nodiscard]] static std::optional<ApprovedDecision> approve(const OptimizationRecommendation& rec, std::uint64_t approver) {
        return (!rec.feasibility.is_feasible || approver == 0U) ? std::nullopt : std::optional{ApprovedDecision{rec.rev_id, approver, rec.proposed_x}};
    }
    [[nodiscard]] std::uint64_t rev_id() const noexcept { return rev_id_; }
    [[nodiscard]] std::uint64_t approver_id() const noexcept { return approver_id_; }
    [[nodiscard]] std::span<const double> x() const noexcept { return x_; }
};
class ExecutedAction {
    std::uint64_t rev_id_{0}, ts_ns_{0}; std::vector<double> committed_x_;
public:
    explicit ExecutedAction(const ApprovedDecision& dec, std::uint64_t ts_ns)
        : rev_id_(dec.rev_id()), ts_ns_(ts_ns), committed_x_(dec.x().begin(), dec.x().end()) {}
    [[nodiscard]] std::uint64_t rev_id() const noexcept { return rev_id_; }
    [[nodiscard]] std::uint64_t ts_ns() const noexcept { return ts_ns_; }
    [[nodiscard]] std::span<const double> x() const noexcept { return committed_x_; }
};
struct ObservedOutcome { std::uint64_t rev_id{0}; double actual_y{0.0}, actual_cost{0.0}; };

// 3. Domain-Independent Adapter Concept + C-ABI Standard-Layout VTable (`PLANNER.md` §11)
template <typename D>
concept DomainAdapterConcept = requires(const D& d, std::span<const double> s, std::span<const double> x,
                                        std::span<const double> w, std::span<double> out) {
    { d.step_state(s, x, w, out) } noexcept -> std::same_as<void>;
    { d.eval_constraints(s, x, out, out) } noexcept -> std::same_as<void>;
    { d.eval_objectives(s, x, out) } noexcept -> std::same_as<void>;
};
struct DomainVTable {
    const void* ctx{nullptr};
    void (*step_state)(const void*, const double*, const double*, const double*, std::size_t, std::size_t, std::size_t, double*) noexcept;
    void (*eval_constraints)(const void*, const double*, const double*, std::size_t, std::size_t, double*, std::size_t, double*, std::size_t) noexcept;
    void (*eval_objectives)(const void*, const double*, const double*, std::size_t, std::size_t, double*, std::size_t) noexcept;
    template <DomainAdapterConcept D> [[nodiscard]] static constexpr DomainVTable bind(const D& adapter) noexcept {
        return {&adapter,
            [](const void* p, const double* s, const double* x, const double* w, std::size_t ns, std::size_t nx, std::size_t nw, double* sn) noexcept { static_cast<const D*>(p)->step_state({s, ns}, {x, nx}, {w, nw}, {sn, ns}); },
            [](const void* p, const double* s, const double* x, std::size_t ns, std::size_t nx, double* g, std::size_t ng, double* h, std::size_t nh) noexcept { static_cast<const D*>(p)->eval_constraints({s, ns}, {x, nx}, {g, ng}, {h, nh}); },
            [](const void* p, const double* s, const double* x, std::size_t ns, std::size_t nx, double* j, std::size_t nj) noexcept { static_cast<const D*>(p)->eval_objectives({s, ns}, {x, nx}, {j, nj}); }};
    }
};
static_assert(std::is_standard_layout_v<DomainVTable>);

// 4. Multi-Objective Trade-Off Selectors (Pareto, Lexicographic, Chebyshev L_inf, Keeney-Raiffa)
struct ObjectiveSpec { ObjSense sense{ObjSense::Maximize}; double weight{1.0}, target{0.0}, degradation_band{0.0}; std::uint32_t priority_tier{0}; };
struct AlternativeEvaluationRecord {
    std::size_t alt_id{0}; FeasibilityReport feasibility{};
    std::vector<double> raw_objectives; double efficiency_ratio{0.0}, net_value{0.0};
};
[[nodiscard]] constexpr double canonical_gain(double v, ObjSense s) noexcept { return (s == ObjSense::Maximize) ? v : -v; }
[[nodiscard]] inline bool valid_record(const AlternativeEvaluationRecord& r, std::size_t m) noexcept {
    if (!r.feasibility.is_feasible || r.raw_objectives.size() != m) return false;
    for (const double v : r.raw_objectives) if (!std::isfinite(v)) return false;
    return true;
}

[[nodiscard]] inline bool pareto_dominates(const AlternativeEvaluationRecord& a, const AlternativeEvaluationRecord& b,
                                           std::span<const ObjectiveSpec> specs, double eps = 1e-9) noexcept {
    if (!valid_record(a, specs.size()) || !valid_record(b, specs.size())) return false;
    bool strictly_better = false;
    for (std::size_t i = 0; i < specs.size(); ++i) {
        const double d = canonical_gain(a.raw_objectives[i], specs[i].sense) - canonical_gain(b.raw_objectives[i], specs[i].sense);
        if (d < -eps) return false;
        if (d > eps) strictly_better = true;
    }
    return strictly_better;
}

[[nodiscard]] inline std::vector<std::size_t> extract_pareto_frontier(
    std::span<const AlternativeEvaluationRecord> alts, std::span<const ObjectiveSpec> specs, double eps = 1e-9) {
    std::vector<std::size_t> front;
    for (std::size_t i = 0; i < alts.size(); ++i) if (valid_record(alts[i], specs.size())) {
        bool dom = false;
        for (std::size_t j = 0; j < alts.size(); ++j) if (i != j && pareto_dominates(alts[j], alts[i], specs, eps)) { dom = true; break; }
        if (!dom) front.push_back(i);
    }
    return front;
}

[[nodiscard]] inline std::optional<std::size_t> select_lexicographic(
    std::span<const AlternativeEvaluationRecord> alts, std::span<const ObjectiveSpec> specs, double eps = 1e-9) {
    if (classify_plan_alternatives(alts.size()) != PlanTaskMode::ComparativeOptimization) return std::nullopt;
    std::vector<std::size_t> pool;
    for (std::size_t i = 0; i < alts.size(); ++i) if (valid_record(alts[i], specs.size())) pool.push_back(i);
    if (pool.empty()) return std::nullopt;
    constexpr auto kMaxTier = std::numeric_limits<std::uint32_t>::max();
    for (std::uint32_t cur = 0;;) {
        std::uint32_t tier = kMaxTier;
        for (const auto& s : specs) if (s.priority_tier >= cur) tier = std::min(tier, s.priority_tier);
        if (tier == kMaxTier) break;
        for (std::size_t m = 0; m < specs.size(); ++m) if (specs[m].priority_tier == tier) {
            double j_star = -std::numeric_limits<double>::infinity();
            for (const std::size_t i : pool) j_star = std::max(j_star, canonical_gain(alts[i].raw_objectives[m], specs[m].sense));
            const double floor_v = j_star - std::max(0.0, specs[m].degradation_band) - eps;
            std::erase_if(pool, [&](std::size_t i) { return canonical_gain(alts[i].raw_objectives[m], specs[m].sense) < floor_v; });
        }
        if (tier == kMaxTier - 1U) break;
        cur = tier + 1U;
    }
    return pool.front();
}

[[nodiscard]] inline std::optional<std::size_t> select_chebyshev_goal(
    std::span<const AlternativeEvaluationRecord> alts, std::span<const ObjectiveSpec> specs, double rho = 1e-6) noexcept {
    if (classify_plan_alternatives(alts.size()) != PlanTaskMode::ComparativeOptimization) return std::nullopt;
    std::optional<std::size_t> best; double best_loss = std::numeric_limits<double>::infinity();
    for (std::size_t i = 0; i < alts.size(); ++i) if (valid_record(alts[i], specs.size())) {
        double l_inf = 0.0, l_one = 0.0;
        for (std::size_t m = 0; m < specs.size(); ++m) {
            const double dev = specs[m].weight * std::max(0.0,
                canonical_gain(specs[m].target, specs[m].sense) - canonical_gain(alts[i].raw_objectives[m], specs[m].sense));
            l_inf = std::max(l_inf, dev); l_one += dev;
        }
        if (const double loss = l_inf + rho * l_one; loss < best_loss) { best_loss = loss; best = i; }
    }
    return best;
}

[[nodiscard]] inline double eval_keeney_raiffa_utility(
    std::span<const double> u_norm, std::span<const double> k_weights, double interaction_k = 0.0) noexcept {
    assert(u_norm.size() == k_weights.size());
    if (std::abs(interaction_k) <= 1e-9) {
        double acc = 0.0; for (std::size_t i = 0; i < u_norm.size(); ++i) acc += k_weights[i] * u_norm[i]; return acc;
    }
    double prod = 1.0; for (std::size_t i = 0; i < u_norm.size(); ++i) prod *= (1.0 + interaction_k * k_weights[i] * u_norm[i]);
    return (prod - 1.0) / interaction_k;
}
```
