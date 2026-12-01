# Continuous Evaluation, CUSUM/Page–Hinkley Drift Triggers, Receding-Horizon `MPC` & `PlanRevision` Lineage

## 1. Closed-Loop Feedback Channels ($e_t = y_t - \hat{y}_t$) & Sequential Drift Gates

A `Plan` does not freeze upon initial execution. At each step $t$, compare realized execution telemetry against `Plan` predictions ($e_t = y_t - \hat{y}_t$) across **all operational channels**, combining instant safety thresholds with sequential **Tabular CUSUM** and **Page–Hinkley** change-point detectors that catch persistent $0.5\sigma\text{–}1.5\sigma$ model bias long before single-step $3\sigma$ spike gates fire:

| Feedback Channel | Monitored Quantity | `TriggerReason` Bit & Adaptation Action |
| :--- | :--- | :--- |
| **Output Spike vs. Drift** | $z_t = (y_t - \hat{y}_t) / \sigma_y$, $S_t^\pm$, $m_t - M_t$ | `kTriggerOutputResidualSpike` ($|z_t| > 3$); `kTriggerCusumModelDrift` / `kTriggerPageHinkleyShift` (refit $M$ + replan). |
| **Cost & Budget Variance** | $c_t^{\text{actual}} - \hat{c}_t$ and $c^T x_t - B$ | `kTriggerCostOrBudgetVariance`: recompute Lagrangian shadow price $\lambda$ and feasible resource cap. |
| **Resource Efficiency** | $\eta_t^{\text{actual}} = Y_t / R_t$ vs. $\hat{\eta}_t$ | `kTriggerEfficiencyDegradation`: audit SFA technical inefficiency $u_t \ge 0$ and re-optimize setpoints. |
| **Schedule & Slack** | $\Delta t_{\text{crit}}$ and $\min_j (-g_j(x_t)) \le \varepsilon_{\text{bind}}$ | `kTriggerScheduleSlip` / `kTriggerNewlyBindingConstraint`: resolve CPM/RCPSP or active-set bottleneck. |
| **External Regime ($\Delta_t$)** | Resource availability, unit cost, or demand shock | `kTriggerExternalRegimeShock`: hash new assumptions and spawn child `PlanRevision` $P_{t+1} = \mathcal{R}(P_t, y_t, \hat{y}_t, \Delta_t)$. |

## 2. Multi-Channel Residual Monitor, Tabular CUSUM & Page–Hinkley Detectors

```cpp
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

enum TriggerReason : std::uint32_t {
    kTriggerNone = 0U,                      kTriggerOutputResidualSpike    = 1U << 0,
    kTriggerCostOrBudgetVariance = 1U << 1, kTriggerEfficiencyDegradation  = 1U << 2,
    kTriggerScheduleSlip         = 1U << 3, kTriggerNewlyBindingConstraint = 1U << 4,
    kTriggerCusumModelDrift      = 1U << 5, kTriggerPageHinkleyShift       = 1U << 6,
    kTriggerExternalRegimeShock  = 1U << 7,
};

// Two-Sided Tabular CUSUM on standardized prediction error z_t = (y_t - y_hat_t) / sigma_y
struct TabularCusumDetector {
    double k_allowance{0.5}; // Half target shift in sigma units (0.5 targets 1-sigma mean drift)
    double h_threshold{4.5}; // Decision threshold (in-control ARL_0 > 400 under N(0, 1))
    double s_pos{0.0}, s_neg{0.0};

    constexpr void reset() noexcept { s_pos = s_neg = 0.0; }
    [[nodiscard]] bool update(double residual, double sigma_y) noexcept {
        if (!std::isfinite(residual) || !(sigma_y > 1e-12)) return true;
        const double z = residual / sigma_y;
        s_pos = std::max(0.0, s_pos + z - k_allowance);
        s_neg = std::max(0.0, s_neg - z - k_allowance);
        return (s_pos > h_threshold) || (s_neg > h_threshold);
    }
};

// Bidirectional Page-Hinkley Sequential Detector with Welford streaming residual mean
struct PageHinkleyDetector {
    double delta_mag{0.05}, lambda_thresh{1.5};
    std::size_t n_seen{0};
    double mean_e{0.0}, cum_up{0.0}, min_up{0.0}, cum_dn{0.0}, max_dn{0.0};

    constexpr void reset() noexcept { n_seen = 0; mean_e = cum_up = min_up = cum_dn = max_dn = 0.0; }
    [[nodiscard]] bool update(double e_t) noexcept {
        if (!std::isfinite(e_t)) return true;
        ++n_seen;
        mean_e += (e_t - mean_e) / static_cast<double>(n_seen);
        cum_up += (e_t - mean_e - delta_mag); min_up = std::min(min_up, cum_up);
        cum_dn += (e_t - mean_e + delta_mag); max_dn = std::max(max_dn, cum_dn);
        return ((cum_up - min_up) > lambda_thresh) || ((max_dn - cum_dn) > lambda_thresh);
    }
};

struct StepTelemetry {
    double predicted_output{0.0}, actual_output{0.0}, output_sigma{1.0};
    double predicted_cost{0.0}, actual_cost{0.0}, budget_cap{1.0};
    double predicted_eff{0.0}, actual_eff{0.0}, schedule_slip_steps{0.0};
    double min_constraint_slack{1.0}; // min_j (-g_j(x_t)); <= bind_slack_tol indicates active boundary
    bool was_constraint_binding{false}, external_shock{false};
};

struct PlanFeedbackMonitor {
    TabularCusumDetector cusum{};
    PageHinkleyDetector  page_hinkley{};
    double spike_z_gate{3.0}, budget_rel_tol{0.05}, eff_rel_drop_tol{0.10};
    double schedule_slip_tol{0.5}, bind_slack_tol{1e-4};

    [[nodiscard]] std::uint32_t evaluate(const StepTelemetry& t, double& out_e_y) noexcept {
        out_e_y = t.actual_output - t.predicted_output; // e_t = y_t - y_hat_t
        std::uint32_t mask = kTriggerNone;
        if (std::abs(out_e_y) > spike_z_gate * std::max(t.output_sigma, 1e-12)) mask |= kTriggerOutputResidualSpike;
        if ((t.actual_cost - t.predicted_cost) > budget_rel_tol * std::max(t.budget_cap, 1e-12) || t.actual_cost > t.budget_cap)
            mask |= kTriggerCostOrBudgetVariance;
        if (t.predicted_eff > 1e-12 && (t.predicted_eff - t.actual_eff) > eff_rel_drop_tol * t.predicted_eff)
            mask |= kTriggerEfficiencyDegradation;
        if (t.schedule_slip_steps > schedule_slip_tol) mask |= kTriggerScheduleSlip;
        if (!t.was_constraint_binding && t.min_constraint_slack <= bind_slack_tol) mask |= kTriggerNewlyBindingConstraint;
        if (cusum.update(out_e_y, t.output_sigma)) mask |= kTriggerCusumModelDrift;
        if (page_hinkley.update(out_e_y)) mask |= kTriggerPageHinkleyShift;
        if (t.external_shock) mask |= kTriggerExternalRegimeShock;
        return mask;
    }
};
```

## 3. Receding-Horizon `MPC` & Append-Only `PlanRevision` Lineage DAG

At decision epoch $t$, solve $\max_{x_{t:t+H-1} \in \mathcal{F}} \mathbb{E}\bigl[\sum_{\tau=t}^{t+H-1} \gamma^{\tau-t} U(s_\tau, x_\tau)\bigr]$ over $s_{\tau+1} = f(s_\tau, x_\tau, w_\tau)$, **committing ONLY the immediate step $x_t^*$** while retaining $x_{t+1:t+H-1}^*$ strictly as a warm-start forecast (`contingent_tail`). Record every replan $P_{t+1} = \mathcal{R}(P_t, y_t, \hat{y}_t, \Delta_t)$ in an **append-only `PlanRevisionDag`** so historical predictions, assumptions, and committed decisions are never overwritten:

```cpp
#include <algorithm>
#include <bit>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <optional>
#include <span>
#include <utility>
#include <vector>

struct MpcStepPlan {
    bool feasible{false};
    double expected_horizon_utility{-std::numeric_limits<double>::infinity()};
    double immediate_x0{0.0};             // ONLY x_t* may enter ApprovedDecision -> ExecutedAction!
    std::vector<double> contingent_tail;  // x_{t+1 : t+H-1}^* retained purely as shifted warm-start
};

[[nodiscard]] inline std::vector<double> shift_mpc_warm_start(
    std::span<const double> prev_tail, std::size_t horizon_h, double terminal_fallback_x) {
    std::vector<double> seed(horizon_h, terminal_fallback_x);
    std::copy_n(prev_tail.begin(), std::min(prev_tail.size(), horizon_h > 0U ? horizon_h - 1U : 0U), seed.begin());
    return seed;
}

template <typename StepFn, typename StageUtilFn, typename HardConstraintFn>
[[nodiscard]] MpcStepPlan solve_receding_horizon_mpc_1d(
    double s_t, std::size_t horizon_h, double gamma, double x_lo, double x_hi,
    std::span<const double> disturbances_q_by_h, std::size_t num_scenarios,
    std::span<const double> warm_start_seq, StepFn&& step_fn, StageUtilFn&& util_fn, HardConstraintFn&& hard_g_fn) {
    assert(horizon_h >= 1U && num_scenarios >= 1U && disturbances_q_by_h.size() == num_scenarios * horizon_h);
    std::vector<double> seq(horizon_h, 0.5 * (x_lo + x_hi));
    for (std::size_t tau = 0; tau < std::min(horizon_h, warm_start_seq.size()); ++tau)
        seq[tau] = std::clamp(warm_start_seq[tau], x_lo, x_hi);

    auto eval_seq = [&](std::span<const double> u_seq) noexcept -> std::pair<bool, double> {
        constexpr double kNegInf = -std::numeric_limits<double>::infinity();
        double total_u = 0.0;
        for (std::size_t q = 0; q < num_scenarios; ++q) {
            double s = s_t, disc = 1.0;
            for (std::size_t tau = 0; tau < horizon_h; ++tau) {
                const double u = u_seq[tau];
                if (u < x_lo - 1e-9 || u > x_hi + 1e-9 || hard_g_fn(s, u) > 1e-7) return {false, kNegInf};
                total_u += disc * util_fn(s, u);
                s = step_fn(s, u, disturbances_q_by_h[q * horizon_h + tau]);
                if (!std::isfinite(s)) return {false, kNegInf};
                disc *= gamma;
            }
        }
        return {true, total_u / static_cast<double>(num_scenarios)};
    };

    auto [best_ok, best_val] = eval_seq(seq);
    for (double step = 0.25 * (x_hi - x_lo); step >= 1e-4; step *= 0.5) {
        for (bool improved = true; improved;) {
            improved = false;
            for (std::size_t tau = 0; tau < horizon_h; ++tau) {
                const double orig = seq[tau];
                for (const double dir : {-1.0, +1.0}) {
                    seq[tau] = std::clamp(orig + dir * step, x_lo, x_hi);
                    if (const auto [ok, val] = eval_seq(seq); ok && (!best_ok || val > best_val + 1e-12)) {
                        best_ok = true; best_val = val; improved = true; break;
                    }
                    seq[tau] = orig;
                }
            }
        }
    }
    if (!best_ok) return MpcStepPlan{};
    return {true, best_val, seq.front(), std::vector<double>(seq.begin() + 1, seq.end())};
}

// FNV-1a 64-bit assumption snapshot fingerprint (bounds, costs, capacities, model hyperparameters)
[[nodiscard]] inline std::uint64_t hash_plan_assumptions(std::span<const double> params) noexcept {
    std::uint64_t h = 14695981039346656037ULL;
    for (const double v : params) {
        std::uint64_t bits = std::bit_cast<std::uint64_t>(v == 0.0 ? 0.0 : v);
        for (int b = 0; b < 8; ++b) { h ^= (bits & 0xFFULL); h *= 1099511628211ULL; bits >>= 8U; }
    }
    return h;
}

struct PlanRevision {
    std::uint64_t revision_id{0}, parent_revision_id{0}, step_index{0}, assumptions_hash{0};
    std::uint32_t trigger_reasons{0};
    double prior_committed_x{0.0}, revised_committed_x{0.0}, predicted_output{0.0}, residual_prev_e{0.0};
    std::optional<double> observed_prev_output{};
    std::vector<double> contingent_tail;
};

class PlanRevisionDag {
    std::vector<PlanRevision> nodes_; // Strictly append-only: historical revisions are immutable!
public:
    const PlanRevision& commit_initial(std::uint64_t assumptions_hash, const MpcStepPlan& mpc, double pred_y0) {
        assert(nodes_.empty() && mpc.feasible);
        nodes_.push_back({0U, 0U, 0U, assumptions_hash, 0U, 0.0, mpc.immediate_x0, pred_y0, 0.0, std::nullopt, mpc.contingent_tail});
        return nodes_.back();
    }
    const PlanRevision& commit_replan(std::uint64_t parent_id, std::uint64_t step_idx, std::uint32_t triggers,
                                      std::uint64_t assumptions_hash, double y_obs, const MpcStepPlan& mpc, double next_pred_y) {
        assert(parent_id < nodes_.size() && mpc.feasible && triggers != 0U);
        const PlanRevision& p = nodes_[parent_id];
        nodes_.push_back({nodes_.size(), parent_id, step_idx, assumptions_hash, triggers, p.revised_committed_x,
                          mpc.immediate_x0, next_pred_y, y_obs - p.predicted_output, y_obs, mpc.contingent_tail});
        return nodes_.back();
    }
    [[nodiscard]] const PlanRevision& at(std::uint64_t id) const { return nodes_.at(id); }
    [[nodiscard]] std::vector<std::uint64_t> trace_lineage(std::uint64_t leaf_id) const {
        assert(leaf_id < nodes_.size());
        std::vector<std::uint64_t> chain;
        for (std::uint64_t cur = leaf_id;;) {
            chain.push_back(cur);
            if (cur == 0U || nodes_[cur].parent_revision_id == cur) break;
            cur = nodes_[cur].parent_revision_id;
        }
        std::reverse(chain.begin(), chain.end());
        return chain;
    }
};
```
