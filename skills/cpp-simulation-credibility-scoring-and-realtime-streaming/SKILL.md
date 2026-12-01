---
name: cpp-simulation-credibility-scoring-and-realtime-streaming
description: >-
  Guides statistical convergence diagnostics, strictly proper probabilistic scoring,
  formal V&V (NASA-HDBK-7009B / ASME V&V 20), arena lifetimes, and lock-free real-time
  telemetry streaming in C++20/23: Vehtari rank-normalized folded split-R-hat (<= 1.01),
  Bulk/Tail ESS (> 100 * num_chains), PSIS Generalized Pareto k-hat (> 0.70 infinite-variance
  gate), and Glynn-Whitt stopping; Gneiting-Raftery Log, Brier, O(M log M) PWM/Fair CRPS,
  Energy Score, PIT/SBC rank calibration, expanding-window CV, MMS, and Roache GCI;
  plus 3-tier arenas (Perm, Epoch, pass-by-value Scratch), TSan-clean lock-free atomic
  triple buffers + SPSC command rings, and binary WebSocket/C-ABI WebGL streaming.
  Use when gating MCMC/MC credibility, scoring distributional forecasts, or streaming live solver telemetry in C++.
---

# C++20/23 Simulation Credibility Gates, Proper Scoring, V&V & Real-Time Streaming

Production C++20/23 statistical verification and real-time telemetry architecture synthesized from **Vehtari et al. (2021, 2024)** MCMC/PSIS diagnostics, **Gneiting & Raftery (2007) / Ferro (2014)** proper scoring rules, **Talts et al. (2020)** SBC, **NASA-HDBK-7009B / ASME V&V 20** verification standards, **Fleury/Hanson** 3-tier linear arenas, and **TSan-verified lock-free atomic triple-buffering**.

> **Scope Distinction:** Use **`cpp-simulation-credibility-scoring-and-realtime-streaming`** for `PredDiagnostics` convergence/tail gates, proper scoring rules (`CRPS`, Energy, Brier), V&V (`MMS`, `GCI`, `SBC`), 3-tier simulation arenas, lock-free triple-buffer telemetry, and binary WebSocket/C-ABI streaming. See **`cpp-probabilistic-forecasting-choice-and-qmc`** for forecasting/choice models and Sobol QMC/HMC samplers, **`cpp-concurrency-atomics-and-coroutines`** for general C++20 atomics, **`cpp-performance-and-low-level-memory`** for general CPU/cache profiling, and **`cpp-networking-and-async-io`** for general `Boost.Asio`/`Beast` servers.

## Core Credibility, Scoring, V&V & Streaming Rules

### 1. Non-Negotiable Statistical Convergence & Tail Gates (`PredDiagnostics`)
- **Gate every stochastic output before publishing decisions:** Never emit MCMC, importance-sampling, or steady-state estimates without setting `PredDiagnostics::converged` across four automated checks:
  - **Vehtari et al. (2021) Rank-Normalized Folded Split-$\hat{R} \le 1.01$:** Split each chain in half ($2 M_{\text{orig}}$ half-chains), apply Blom normal-score rank normalization to detect location drift, and repeat on median-folded $|\theta - \operatorname{med}(\theta)|$ to catch heavy-tail/scale mismatches that classic Gelman–Rubin $\hat{R}$ completely misses!
  - **Bulk & Tail Effective Sample Size (`ESS` $> 100 \times \text{num\_chains}$):** Estimate via Geyer's initial positive/monotone paired multi-chain autocorrelations on rank-normalized draws (Bulk-ESS) and 5%/95% quantile indicators (Tail-ESS), reporting `MCSE = SD / sqrt(ESS)`.
  - **PSIS Generalized Pareto $\hat{k}$ Tail Gate:** Fit Zhang–Stephens empirical Bayes GPD to top $M = \lfloor\min(0.2S, 3\sqrt{S})\rfloor$ importance ratios: $\hat{k} \le 0.5$ guarantees finite-variance $O(S^{-1/2})$ CLT; $0.5 < \hat{k} \le 0.7$ converges slowly; **$\hat{k} > 0.70$ indicates infinite variance—trigger a hard gate!**
  - **Glynn–Whitt (1992) sequential stopping:** Halt ergodic batch-means runs ($b = \lfloor n^{1/2}\rfloor$) only when $t_{\alpha/2, b-1} \hat{\sigma}_{\text{BM}} / \sqrt{n} + p(n) < \varepsilon$ with positive diminishing guard $p(n) = o(n^{-1/2})$.

### 2. Strictly Proper Scoring Rules & Out-of-Sample Temporal Hygiene
- **Never evaluate probabilistic distributions with MAE, RMSE, or MAPE:** Point metrics reward degenerate point guesses (MAE rewards the median; RMSE rewards the mean; MAPE systematically under-forecasts skewed counts) and penalize honest uncertainty! Score full distributions via **Gneiting & Raftery (2007)** strictly proper rules:
  - **Categorical / Pairwise:** **Log Score** ($-\ln p_{y}$) and **Brier Score** ($\sum_{k=1}^K (p_k - \mathbb{I}\{y=k\})^2$, decomposed into Reliability $-$ Resolution $+$ Uncertainty).
  - **Continuous Scalar (`CRPS`):** Sort $M$ draws in $O(M \log M)$ and evaluate the PWM/quantile-weighted **CRPS** $\frac{2}{M^2}\sum_{i=1}^M (x_{(i)} - y)(M \cdot \mathbb{I}\{y < x_{(i)}\} - i + \frac{1}{2})$ alongside **Ferro's (2014) Fair CRPS** (removing $+O(1/M)$ finite-ensemble bias on exchangeable draws), or use exact closed-form Gaussian CRPS.
  - **Multivariate & Calibration:** Pair **Energy Score** ($\mathbb{E}\|X - y\|_2 - \frac{1}{2}\mathbb{E}\|X - X'\|_2$) with **Variogram Score** ($p = 0.5$, sensitive to correlation misspecification), check **PIT** rank uniformity, and validate time series strictly via **Expanding-Window Rolling-Origin CV** (zero future lookahead leakage!).

### 3. Formal Lifecycle VVUQ (`NASA-HDBK-7009B` / `ASME V&V 20`)
- **Separate code verification, sampler calibration & discretization error:**
  1. **Method of Manufactured Solutions (`MMS`):** Inject exact forcing $f = \mathcal{L}(\phi_m)$ for smooth $\phi_m(x,t)$ across $\ge 3$ refined grids and assert observed order $\hat{p} = \ln(\|e_{2h}\| / \|e_h\|) / \ln(2)$ matches theory.
  2. **Roache Grid Convergence Index (`GCI`):** Bound live discretization error via $U_{\text{GCI}} = F_s |\phi_h - \phi_{2h}| / (r^{\hat{p}} - 1)$ ($F_s \ge 1.25$).
  3. **Talts–Betancourt Simulation-Based Calibration (`SBC`):** Draw $\tilde{\theta} \sim p(\theta), \tilde{y} \sim p(y \mid \tilde{\theta})$ and verify posterior rank statistics $r_n \in \{0, \dots, L\}$ (with random tie-breaking) are discrete uniform.

### 4. 3-Tier Arenas, Lock-Free Atomic Triple-Buffer & Binary WebSocket Telemetry
- **Zero-malloc 3-tier arena triad:** Bind session constants/Cholesky/Sobol tables to `PermArena`, per-request chains/trajectories to $O(1)$-reset `EpochArena`, and transient kernel workspaces to a **pass-by-value `ScratchArena`** whose copied stack offset unwinds in zero instructions upon function return!
- **TSan-clean Lock-Free Atomic Triple-Buffer + SPSC Command Ring:** Isolate `back_`, `std::atomic<uint8_t> middle_` (`[dirty_bit | idx]`, swapped via `memory_order_acq_rel`), and `front_` on `alignas(64)` cache lines—zero solver stalls and zero torn reads—paired with an `alignas(64)` SPSC ring for live $\operatorname{do}(X=x)$ / cancellation events.
- **Zero-JSON binary SoA WebSocket / C-ABI frames:** Stream 64-byte little-endian `TelemetryWireHeader` + `PredDiagnostics` + contiguous `double` quantile bands and Sobol $S_i/S_{Ti}$ bars via `ws.binary(true)` scatter-gather buffers straight into Browser `Float64Array` WebGL views at 60 fps.

## Build & Verification Commands

```sh
# 1. Verify diagnostics, CRPS/V&V & Boost.Beast binary WebSocket streaming under ASan + UBSan
clang++ -std=c++23 -O2 -I/opt/homebrew/include -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=address,undefined streaming_diag.cpp -pthread -o streaming_diag

# 2. Mandatory ThreadSanitizer (TSan) race verification for Lock-Free Triple-Buffer & SPSC Ring
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Werror \
  -fsanitize=thread triple_buffer_test.cpp -pthread -o triple_buffer_tsan
```

## References
- [Split-$\hat{R}$, Bulk/Tail ESS, PSIS $\hat{k}$, Strictly Proper Scoring (`CRPS`) & Formal V&V](./references/rhat-ess-psis-proper-scoring-and-vv.md) — Vehtari rank-normalized folded split-$\hat{R}$ + Geyer ESS, Zhang–Stephens PSIS $\hat{k}$ gate, Glynn–Whitt stopping, $O(M\log M)$ PWM/Fair CRPS, Energy Score, expanding-window CV, Roache GCI, and SBC.
- [3-Tier Linear Arenas, TSan-Clean Lock-Free Triple-Buffer & Binary WebSocket Streaming](./references/three-tier-arenas-triple-buffer-and-ws-streaming.md) — `Perm`/`Epoch`/pass-by-value `Scratch` arenas, `alignas(64)` `AtomicTripleBuffer` + `SpscCommandRing`, and zero-copy little-endian SoA `Boost.Beast` WebSocket / `extern "C"` WebGL framing.