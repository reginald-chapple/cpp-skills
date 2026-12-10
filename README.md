# cpp-skills

A curated collection of **50 progressive-disclosure C++20 / C++23 & `.NET` interop engineering skills** for AI coding agents, spanning modern ISO C++23 language & library idioms, RAII & ownership, generic programming & Concepts, concurrency, coroutines, lock-free algorithms, Safe Memory Reclamation (`SMR`, `xenium`, C++26 `<hazard_pointer>`/`<rcu>` & Clang Thread Safety Analysis / Rust concurrency parity), Modern CMake (`3.28+`) & C++20 modules, GCC/Clang/MSVC (`v180`) portability, two-track `.NET 8/10+` (`[LibraryImport]` / `SafeHandle` / `NativeAOT`) & Windows `C++/CLI` (`/clr`) interop, OpenSSF & SEI CERT C++ binary hardening, LLVM Clang `Sema`/Static Analyzer/Sanitizer + end-of-slice leak verification, embedded/SIMD/async-networking systems, a complete **Universal Mathematical Planning Engine** stack (parent `Plan` aggregate, bidirectional Prediction ↔ Resource Efficiency, production frontiers & SFA, Lagrangian/LP/MILP/SAA/CVaR optimization, CPM/PERT/DES scheduling, spatial geometry, receding-horizon MPC, and mandatory statistical credibility gates), a production **Digital Video Media, Codecs, FFmpeg (`libav*`) & GPU Hardware Streaming Engine** stack (`ISOBMFF`/`CMAF`/`EBML`/`MPEG-TS` + `libFuzzer`, `BT.601`/`709`/`2020`/`HDR PQ`/`HLG` + `VBV`/`ABR`, zero-leak `libav*` & `AVFilterGraph`, Apple `VideoToolbox` & NVIDIA `NVENC`/`NVDEC 13.1`, and bounded `.NET` Hourglass media pipelines), and a clean-room, OS-agnostic **Native Audio Engineering, Digital Signal Processing & Classical Non-AI Speech Recognition** stack (`PCM`/`WAV`/`std::mdspan` + portable device streams, wait-free `[[clang::nonblocking]]` SPSC streaming & jitter buffers, `r2c` FFT/WOLA COLA/RBJ biquads/polyphase FIR resampling, two-path PBFDAF AEC, SPP Wiener/MMSE-LSA noise suppression, multi-band GMM VAD & pre-roll endpointing, MFCC/CMN/LPC/YIN features, ARPAbet/triphone `dict2pid`/G2P, Bakis HMM/SoA GMM/PTM/MLLR, JSGF/FSG/DFA/KWS, Viterbi beam/lattice/OOG decoding, and deterministic SNR/ERLE/WER/RTSan metrology).

## Architecture & Design Principles

Each skill under [`skills/`](./skills/) is structured for **progressive disclosure** so agents maintain a minimal context footprint until deep domain reference material is needed:

```text
skills/
└── cpp-<skill-name>/
    ├── SKILL.md            # ~55–70 lines: high-signal rules, traps, Scope Distinction, CLI checks
    ├── scripts/            # Optional executable verification/automation helpers
    └── references/
        └── *.md            # ~120–230 lines: comparison tables, compile-verified C++20/23 code & shims
```

- **Modern C++20 / C++23 + C-ABI Clean:** Supports zero-allocation SoA kernels (`alignas(64)`, pass-by-value `ScratchArena`, standard-layout `extern "C"` structs) paired with modern C++23 `std::mdspan`, `<concepts>`, `constexpr` / `consteval` / `constinit`, `std::expected`, `std::jthread`, and target-centric Modern CMake (`3.28+`).
- **Compile- & Sanitizer-Verified:** Standalone code blocks across all 109 reference guides were compiled under strict warnings (`-std=c++23 -Wall -Wextra -Wpedantic -Werror`) and validated with AddressSanitizer, UndefinedBehaviorSanitizer, LeakSanitizer, and ThreadSanitizer (plus `[[clang::nonblocking]]` / `-Wunsafe-buffer-usage` / RealtimeSanitizer checks and `.NET 10` `[LibraryImport]` interop harnesses).
- **Empirically Verified Toolchain Portability:** Explicitly documents compiler vs. standard-library splits across **LLVM Clang / Apple Clang (`libc++`)**, **GCC (`libstdc++`)**, and **Microsoft Visual C++ (`MSVC v180` STL & `.NET` / `C++/CLI`)** with `<version>` SD-6 feature-test guards and portable fallbacks.

---

## Skill Catalog (50 Skills Across 9 Tiers)

### Tier 1 — Core Language, Ownership & Object Model

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-types-expressions-and-control-flow`](./skills/cpp-types-expressions-and-control-flow/SKILL.md) | Fixed-width integers & `<stdfloat>`, `{}` vs. `()` `initializer_list` hijack traps, `std::cmp_less`/`in_range`, `enum class` + `std::to_underlying`, evaluation order, structured bindings, `P2718` range-`for` lifetime, and `<compare>` `<=>` | `initialization-types-and-narrowing.md`, `expressions-enums-and-spaceship.md` |
| [`cpp-functions-interfaces-and-lambdas`](./skills/cpp-functions-interfaces-and-lambdas/SKILL.md) | Core Guidelines parameter-passing matrix (`F.15–F.21`), `string_view`/`span` boundaries, `[[nodiscard]]`, lambda capture lifetime safety (`F.53`), recursive `this auto` lambdas, and `move_only_function` vs. `std::function` | `parameter-passing-and-api-boundaries.md`, `lambdas-callables-and-attributes.md` |
| [`cpp-raii-move-semantics-and-smart-pointers`](./skills/cpp-raii-move-semantics-and-smart-pointers/SKILL.md) | Deterministic RAII, Rule of Zero vs. Rule of Five, `noexcept` move constructors, NRVO (`-Wpessimizing-move`), `unique_ptr` custom deleters & `std::out_ptr`, `shared_ptr`/`weak_ptr`, and spatial (`span`) vs. temporal safety | `rule-of-zero-five-and-move-semantics.md`, `smart-pointers-views-and-c-interop.md` |
| [`cpp-classes-oop-and-design-patterns`](./skills/cpp-classes-oop-and-design-patterns/SKILL.md) | `struct` vs. `class` invariants (`C.2`), `explicit` ctors, `-Wreorder`, hidden `friend` operators, polymorphic base destructor & slicing rules (`C.35`, `C.67`), and `virtual` vs. `std::variant` vs. Concepts vs. Type Erasure | `class-invariants-and-operator-overloading.md`, `polymorphism-variants-and-modern-patterns.md` |

### Tier 2 — Generic Programming, Compile-Time & ISO C++23

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-templates-concepts-and-metaprogramming`](./skills/cpp-templates-concepts-and-metaprogramming/SKILL.md) | Forwarding references (`T&&` + `std::forward`), constrained greedy ctors, CTAD, fold expressions, `<type_traits>` + `if constexpr` (`P2593`), C++20 `concept` / `requires` subsumption, and CRTP vs. `deducing this` | `templates-forwarding-and-variadics.md`, `concepts-type-traits-and-if-constexpr.md` |
| [`cpp-constexpr-and-compile-time-programming`](./skills/cpp-constexpr-and-compile-time-programming/SKILL.md) | `constexpr` vs. `consteval` vs. `constinit` (eliminating SIOF), C++23 `if consteval` vs. `is_constant_evaluated()` trap, transient `constexpr` `vector`/`string` baked into `.rodata` `std::array` LUTs | `constexpr-consteval-constinit-rules.md`, `compile-time-containers-and-lookup-tables.md` |
| [`cpp-iso-cpp23`](./skills/cpp-iso-cpp23/SKILL.md) | ISO/IEC 14882:2024 reference: `deducing this` + `forward_like`, `operator[i, j]`, `0uz`, `auto(x)`, `[[assume]]`, `<expected>` monadic ops, `<print>`, `<mdspan>`, `<flat_map>`, `ranges::to`, `out_ptr` trap, and `libc++`/`libstdc++`/`MSVC` shims | `cpp23-core-language-and-deducing-this.md`, `cpp23-stdlib-expected-mdspan-and-ranges.md`, `cpp23-toolchain-support-and-shims.md` |

### Tier 3 — Standard Library, Text/I/O, Error Handling & Concurrency

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-containers-iterators-and-ranges`](./skills/cpp-containers-iterators-and-ranges/SKILL.md) | Container selection (`vector` default, transparent heterogeneous `unordered_map` lookup, `flat_map`), iterator invalidation rules, `std::erase_if`, `<ranges>` projections, lazy `views::*` & `dangling` traps | `container-selection-lookup-and-invalidation.md`, `stl-algorithms-projections-and-ranges.md` |
| [`cpp-strings-io-and-filesystem`](./skills/cpp-strings-io-and-filesystem/SKILL.md) | `string` vs. non-null-terminated `string_view`, `resize_and_overwrite`, locale-free `<charconv>`, `<format>` & `<print>` custom formatters, `<fstream>`, `<filesystem>` UTF-8/non-throwing `error_code`, `<chrono>`, and `<random>` | `strings-string-view-and-charconv.md`, `format-print-filesystem-and-chrono.md` |
| [`cpp-error-handling-and-contracts`](./skills/cpp-error-handling-and-contracts/SKILL.md) | Exceptions vs. `std::expected` vs. `std::error_code` vs. `std::optional`, Abrahams Basic/Strong/Nothrow guarantees, `noexcept` rules, `ScopeExit`/`ScopeFail`, `extern "C"` exception firewalls, and `CERT FIO51-CPP` | `exception-safety-and-noexcept-boundaries.md`, `expected-error-code-and-contracts.md` |
| [`cpp-concurrency-atomics-and-coroutines`](./skills/cpp-concurrency-atomics-and-coroutines/SKILL.md) | `std::jthread` + `stop_token`, `scoped_lock`, `condition_variable` predicates, `latch`/`barrier`/`semaphore`, `atomic`/`atomic_ref` acquire-release ordering, `alignas(64)` false sharing, and C++20/23 coroutine frame lifetime traps | `jthread-locks-and-synchronization.md`, `atomics-memory-order-and-false-sharing.md`, `coroutines-frame-lifetimes-and-generators.md` |
| [`cpp-lock-free-algorithms-and-aba-prevention`](./skills/cpp-lock-free-algorithms-and-aba-prevention/SKILL.md) | Non-blocking progress guarantees, linearizability, `CP.100`–`CP.111`, CAS loops & backoff, ABA defenses (low-bit `MarkedPtr`, 16-byte DWCAS Treiber stack), Michael-Scott/Vyukov/Harris-Michael/Chase-Lev, race-free atomic-word seqlocks, Left-Right, and `CP.110`/`CP.111` init patterns | `progress-guarantees-cas-loops-and-aba.md`, `lock-free-queues-lists-and-bounded-buffers.md`, `seqlocks-left-right-and-double-checked-init.md` |
| [`cpp-safe-memory-reclamation-schemes`](./skills/cpp-safe-memory-reclamation-schemes/SKILL.md) | Library-author SMR taxonomy & selection (QSBR/EBR/NEBR/DEBRA/Stamp-it, HPBR/Hazard Eras, LFRC, hybrids), stalled-thread memory bounds, orphan adoption, Pöter thesis benchmarks, and `xenium` Robison-style integration | `reclamation-taxonomy-and-selection-matrix.md`, `epoch-qsbr-and-hazard-pointer-internals.md`, `xenium-reclaimer-interface-and-integration.md` |
| [`cpp-hazard-pointers-and-rcu`](./skills/cpp-hazard-pointers-and-rcu/SKILL.md) | C++26 `<hazard_pointer>` (P2530R3) & `<rcu>` (P2545R4), feature-test gating, portable polyfills, `folly::hazptr`/`liburcu`/`xenium` mappings, and `atomic<shared_ptr>` fallbacks with off-reader destruction | `hazard-pointer-api-and-portable-polyfill.md`, `rcu-api-grace-periods-and-snapshot-patterns.md`, `snapshot-publication-and-atomic-shared-ptr-fallbacks.md` |

### Tier 4 — Build Systems, Compilers, Portability & Performance

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-cmake-modules-and-project-architecture`](./skills/cpp-cmake-modules-and-project-architecture/SKILL.md) | Target-centric Modern CMake (`3.28+`), `CMakePresets.json`, pinned `vcpkg.json` manifests, header/ODR hygiene (`SF`), out-of-line `unique_ptr<Impl>` Pimpl, C++20/23 `FILE_SET CXX_MODULES` (`clang-scan-deps`), and `CTest`/GoogleTest | `modern-cmake-presets-and-vcpkg.md`, `cpp20-modules-headers-and-odr.md`, `project-layout-pimpl-and-googletest.md` |
| [`cpp-compilers-portability-and-msvc`](./skills/cpp-compilers-portability-and-msvc/SKILL.md) | GCC / Clang / MSVC (`v180`) flag translation (`/W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /utf-8`), `NOMINMAX`, SD-6 `<version>` macros, `-fvisibility=hidden` vs. `__declspec`, C-ABI Hourglass DLLs, SAL `/analyze`, SEH, and sanitizers/LLDB/GDB | `gcc-clang-msvc-flags-and-conformance.md`, `dll-visibility-abi-and-sal-analysis.md`, `sanitizers-lldb-gdb-and-diagnostics.md` |
| [`cpp-dotnet-interop-and-cli`](./skills/cpp-dotnet-interop-and-cli/SKILL.md) | Two-track `.NET 8/10+` (`CoreCLR`/`NativeAOT`/`MAUI`) & Windows `MSVC v180` `C++/CLI` (`/clr:netcore`) interop: `extern "C"` Hourglass ABIs, `[LibraryImport]`, `SafeHandle`, `NativeMemory.AlignedAlloc(64)` SIMD buffers, `[UnmanagedCallersOnly]`, `~T`/`!T` `pin_ptr`/`auto_gcroot`, and atomic native-leak telemetry + `dotnet-counters`/`dotnet-gcdump` | `dotnet-libraryimport-safehandle-and-simd-abi.md`, `msvc-cpp-cli-clr-seh-and-hybrid-diagnostics.md` |
| [`cpp-performance-and-low-level-memory`](./skills/cpp-performance-and-low-level-memory/SKILL.md) | Data-Oriented Design (SoA, hot/cold splitting), SBO, `<memory_resource>` (`pmr::monotonic_buffer_resource`, pool allocators), `std::bit_cast` strict-aliasing safety, and `construct_at`/`launder`/`start_lifetime_as` | `cache-locality-pmr-and-arenas.md`, `bit-cast-aliasing-and-object-lifetime.md` |

### Tier 5 — Security, Modernization, Code Review & Verification

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-secure-coding-and-hardening`](./skills/cpp-secure-coding-and-hardening/SKILL.md) | `_LIBCPP_HARDENING_MODE_FAST` / `_GLIBCXX_ASSERTIONS` / MSVC `/sdl`, OpenSSF (2026) flags (`_FORTIFY_SOURCE=3`, `-fstrict-flex-arrays=3`, `-fzero-call-used-regs`, CET/PAC+BTI, RELRO/PIE), SEI CERT C++ rules, `SecretBuffer`, `libFuzzer`, and SHA-pinned SBOMs | `openssf-compiler-stdlib-and-linker-hardening.md`, `cert-cpp-memory-lifetime-and-oop-rules.md`, `fuzzing-sanitizers-and-supply-chain-sbom.md` |
| [`cpp-core-guidelines-and-modernization`](./skills/cpp-core-guidelines-and-modernization/SKILL.md) | Core Guidelines philosophy (`P.1–P.13`), naming/layout (`NL`), debunking C++ myths (`NR`), GSL (`not_null`, `narrow`), and legacy C / C++98 -> C++20/23 refactoring playbooks (`CPL`, `App. B`) | `core-guidelines-philosophy-naming-and-myths.md`, `legacy-cpp98-and-c-style-modernization.md` |
| [`cpp-code-review`](./skills/cpp-code-review/SKILL.md) | Severity-tiered C++ PR & snippet audit workflow: mechanical gate + line-by-line Handle-to-Owner provenance tracing (`std::mdspan`, `Eigen`, `ScratchArena`, async lambdas/coroutines, and `.NET` P/Invoke/`/clr`) | `cpp-review-checklist-and-clang-tidy.md`, `memory-safety-audit.md` |
| [`cpp-verification-and-static-analysis`](./skills/cpp-verification-and-static-analysis/SKILL.md) | 6-layer compiler/analyzer/runtime verification + `scripts/verify_cpp.sh` & `scripts/check_slice_memory.sh`: Clang Lifetime Safety (`-flifetime-safety`), Safe Buffers (`-Wunsafe-buffer-usage`), Thread Safety, Function Effects, `--analyze`, `clang-tidy`, `constexpr` `ByteCode` UB/leak oracles, `-Xclang -verify`, `ASan`/`UBSan`/`LSan`/`leaks`, and `.NET` zero-leak slice gates | `clang-sema-lifetime-buffers-and-effects.md`, `static-analyzer-clang-tidy-and-nolint-audit.md`, `constexpr-oracles-negative-tests-and-sanitizers.md` |
| [`cpp-concurrency-verification-and-thread-safety-analysis`](./skills/cpp-concurrency-verification-and-thread-safety-analysis/SKILL.md) | Rust concurrency parity (`Send`/`Sync`, `Guarded<T>`, `[[clang::lifetimebound]]`), Clang Thread Safety Analysis (`-Wthread-safety`, `-Xclang -verify`), and TSan/ASan lock-free stress harnesses + `scripts/run_concurrency_sanitizers.sh` | `rust-parity-and-clang-thread-safety-annotations.md`, `tsan-asan-stress-harnesses-for-lock-free-code.md` |

### Tier 6 — Embedded, SIMD / Linear Algebra & Async Networking

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-embedded-and-realtime`](./skills/cpp-embedded-and-realtime/SKILL.md) | Freestanding & `-fno-exceptions -fno-rtti -fno-threadsafe-statics` C++, `P1152`-clean policy-typed `MmioReg` (`W1C` safety), link-time `operator new` poisoning, `StaticVector`, `consteval` Flash `.rodata` tables, and ISR-safe `SpscRing` | `mmio-volatile-isr-and-freestanding-cpp.md`, `deterministic-memory-no-rtti-and-rom-tables.md` |
| [`cpp-simd-and-linear-algebra`](./skills/cpp-simd-and-linear-algebra/SKILL.md) | LU/Cholesky/QR/SVD solver selection, C++23 `std::mdspan` (`layout_right`/`layout_left`) zero-copy CBLAS/LAPACK/Accelerate/OpenBLAS interop, `Eigen` `auto` lazy-proxy trap & `EIGEN_RUNTIME_NO_MALLOC`, SoA + `<arm_neon.h>`/`AVX2` FMA, and IEEE 754 Neumaier summation | `mdspan-eigen-and-blas-lapack-interop.md`, `simd-intrinsics-soa-and-ieee754-stability.md` |
| [`cpp-networking-and-async-io`](./skills/cpp-networking-and-async-io/SKILL.md) | `Boost.Asio` / standalone `Asio` C++20 `awaitable<T>` coroutines, per-session `strand` + single-writer channel pumps, `cancel_after` & `parallel_group`, `Boost.Beast` HTTP/1.1 & WebSocket smuggling/DoS defenses, TLS SNI, and POSIX `UniqueFd` `kqueue`/`epoll` | `asio-coroutines-strands-and-lifetimes.md`, `beast-http-websocket-and-posix-io.md` |

### Tier 7 — Universal Mathematical Planning, Resource Frontiers, OR, Spatial & Simulation

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-universal-plan-architecture-mpc-and-adaptation`](./skills/cpp-universal-plan-architecture-mpc-and-adaptation/SKILL.md) | Authoritative parent `Plan` aggregate ($P=(S,D,A,R,C,O,M,U,H,E)$), peer subordination, hard-constraint firewall, 5-stage epistemic/action separation, `DomainAdapter`, Pareto/lexicographic/Chebyshev goal programming, CUSUM/Page–Hinkley triggers, receding-horizon `MPC`, and append-only `PlanRevisionDag` | `plan-aggregate-feasibility-and-multi-objective.md`, `receding-horizon-mpc-triggers-and-versioning.md` |
| [`cpp-resource-efficiency-frontiers-and-dual-optimization`](./skills/cpp-resource-efficiency-frontiers-and-dual-optimization/SKILL.md) | Bidirectional Prediction ↔ Resource SoA coupling, $\eta$ vs. Net Value separation, log-space Cobb–Douglas/Translog + Duan smearing, Battese–Coelli `SFA` technical efficiency, Brent Lagrangian budget duals, water-filling box+budget projection, Welford control variates, and Mak–Morton–Wood `SAA` optimality gaps | `production-frontiers-retransformation-and-sfa.md`, `bidirectional-soa-lagrangian-duals-and-saa-gaps.md` |
| [`cpp-linear-integer-and-stochastic-optimization`](./skills/cpp-linear-integer-and-stochastic-optimization/SKILL.md) | Kantorovich `LP`/`MILP` (`HiGHS` sparse CSC, Big-$M$ trickle-flow remedies, shadow prices & reduced costs), `CP-SAT` vs. `MILP`, Two-Stage Stochastic `SAA` + Rockafellar–Uryasev linearized $\text{CVaR}_\alpha$, and Strong-Wolfe `L-BFGS-B` | `lp-milp-highs-and-shadow-prices.md`, `stochastic-saa-cvar-and-lbfgsb.md` |
| [`cpp-scheduling-graphs-and-discrete-event-simulation`](./skills/cpp-scheduling-graphs-and-discrete-event-simulation/SKILL.md) | Contiguous `CSR` DAGs, `CPM` + stochastic `QMC-PERT` merge bias & Criticality Index, Johnson-potential `MinCostMaxFlow`, `RCPSP` & `VRPTW` slack, and 4-ary heap / Calendar `DES` engines with Little's Law & `(s, S)` inventory | `csr-graphs-cpm-pert-and-network-flows.md`, `des-event-queues-and-rcpsp-routing.md` |
| [`cpp-computational-geometry-and-spatial-planning`](./skills/cpp-computational-geometry-and-spatial-planning/SKILL.md) | ENU metric projection, Shewchuk orientation filters, `Boost.Geometry` setback buffering & boolean clipping, STR bulk-packed `bgi::rtree`, `int32_t` exact `Voronoi` catchments, origin-shifted `FAR` / solar shadow envelopes, and 2D `BSSF` packing | `boost-geometry-polygons-rtrees-and-voronoi.md`, `spatial-capacity-solar-envelopes-and-2d-packing.md` |
| [`cpp-numerical-calculus-odes-and-quadrature`](./skills/cpp-numerical-calculus-odes-and-quadrature/SKILL.md) | Complex-step & forward-mode `Dual<double>` autodiff, `gauss_kronrod` / `tanh_sinh` / Gauss–Hermite / Smolyak sparse-grid quadrature, `toms748_solve`, FSAL `RK45` (`DOPRI5`) + stiffness detection, Full-Truncation CIR SDEs, and QR Lyapunov exponents | `dual-autodiff-brent-and-quadrature-grids.md`, `rk45-sundials-sdes-and-dynamical-stability.md` |
| [`cpp-probabilistic-forecasting-choice-and-qmc`](./skills/cpp-probabilistic-forecasting-choice-and-qmc/SKILL.md) | Unified $K=1\dots K\ge 2$ prediction: shifted `log1p` LSE, Welford/Chan covariance, Conjugate NIG Student-$t$, Householder-QR IRLS GLMs, Joseph Kalman/UKF, Hunter MM Plackett–Luce, Nested/Mixed Logit, Pearl `do`-counterfactuals, Owen-scrambled Sobol QMC (`normsinv`), Leapfrog HMC, Sobol $S_i/S_{Ti}$, and MAUT/EVPI | `glms-conjugate-nig-kalman-and-choice-models.md`, `sobol-qmc-hmc-sensitivity-and-evpi.md` |
| [`cpp-simulation-credibility-scoring-and-realtime-streaming`](./skills/cpp-simulation-credibility-scoring-and-realtime-streaming/SKILL.md) | Mandatory convergence/tail gates (Vehtari folded split-$\hat{R}\le 1.01$, Bulk/Tail `ESS`, PSIS Pareto $\hat{k}\le 0.70$), strictly proper scoring (`CRPS`, Log, Brier, Energy), `MMS`/`GCI`/`SBC` (`NASA-HDBK-7009B`), 3-tier `Perm`/`Epoch`/by-value `Scratch` arenas, `AtomicTripleBuffer` + `SpscCommandRing`, and binary WebSocket SoA WebGL framing | `rhat-ess-psis-proper-scoring-and-vv.md`, `three-tier-arenas-triple-buffer-and-ws-streaming.md` |

### Tier 8 — Digital Video Media, Codecs, FFmpeg (`libav*`) & Hardware Streaming Engines

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-media-containers-and-bitstream-parsing`](./skills/cpp-media-containers-and-bitstream-parsing/SKILL.md) | Zero-pointer-arithmetic `SpanReader`, iterative `ISOBMFF` / `MP4` / `CMAF` (`ftyp`/`moov`/`stsd` 86-byte `VisualSampleEntry`/`moof`/`tfdt`/`trun`), `EBML` VINTs, `MPEG-TS` 188-byte `PAT`/`PMT`/`PES` 33-bit 90 kHz timestamps, Annex B ↔ `avcC`/`hvcC`, zero-alloc RBSP `0x000003` stripping, Exp-Golomb `ue`/`se` H.264 `SPS` crop math, `AV1` OBU `LEB128`, and `libFuzzer` + `ASan`/`UBSan` harnesses | `isobmff-mp4-cmaf-ebml-and-ts-containers.md`, `nal-bitstreams-exp-golomb-sps-and-libfuzzer.md` |
| [`cpp-video-compression-color-and-abr`](./skills/cpp-video-compression-color-and-abr/SKILL.md) | 64-byte strided `YUV420P`/`NV12`/`P010LE` (`[15:6]`) `std::mdspan` planes, `BT.601`/`BT.709`/`BT.2020` studio vs. full-range transforms, `SMPTE ST 2084` (`PQ`) & `BT.2100` (`HLG`) HDR math, `PSNR`/`SSIM` gates, 128-bit overflow-free `PTS`/`DTS` rescaling & 33-bit `MPEG-TS` wrap unwrapping, `VBV`/`HRD` leaky-bucket verification, closed-GOP `IDR` lockstep, RFC 6381 `CODECS`, and `HLS`/`DASH`/`CMAF` `.m4s` ladders | `pixel-layouts-color-spaces-and-hdr-math.md`, `rational-timebases-gop-rate-control-and-cmaf-abr.md` |
| [`cpp-ffmpeg-libav-and-filtergraphs`](./skills/cpp-ffmpeg-libav-and-filtergraphs/SKILL.md) | Stateless `unique_ptr` `libav*` RAII deleters, `CustomAvioReader` (freeing reallocatable `ctx->buffer` without `void**` aliasing UB), `AVIOInterruptCB` cooperative abort, `AVBufferRef` COW lifetimes, 4-state `send`/`receive` + two-stage `nullptr` EOF draining, `AV_CODEC_FLAG_GLOBAL_HEADER` & post-`write_header` `time_base` rescaling, multi-rendition `AVFilterGraph` (`split`/`scale`/`ebur128`/trick-play sprites), and FFmpeg 6/7+ `AVChannelLayout` + `AVAudioFifo` AAC framing | `libav-raii-send-receive-and-cmaf-remuxing.md`, `avfiltergraph-multi-rendition-audio-and-sprites.md` |
| [`cpp-hardware-video-acceleration-and-pipelines`](./skills/cpp-hardware-video-acceleration-and-pipelines/SKILL.md) | Apple `VideoToolbox` (`VT*SessionInvalidate` before `CFRelease`, `CVPixelBufferPool` `IOSurface` zero-copy, `VTMultiPassStorage`), NVIDIA Video Codec SDK `13.1` (`nvEncodeAPI.h`/`cuviddec.h` UB-free struct-versioning, RAII bitstream locks, DPB surface pools), FFmpeg `AVHWFramesContext` zero-copy rules, TSan-clean `BoundedMediaQueue<T>`, SBO value-based `AnyMediaStage` Type Erasure, and versioned `extern "C"` Hourglass ABIs with `.NET 8/10` `[LibraryImport]` `SafeHandle` stress harnesses | `videotoolbox-nvenc-nvdec-and-zero-copy-gpu.md`, `bounded-media-pipelines-type-erasure-and-hourglass-abi.md` |

### Tier 9 — Native Audio Engineering, Digital Signal Processing & Classical Non-AI Speech Recognition

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`cpp-audio-engineering`](./skills/cpp-audio-engineering/SKILL.md) | Normalized `float32` (`[-1, +1]`) DSP pipelines, asymmetric `int16`/`int24`/`int32`/`uint8` scaling & NaN-safe clamping, 2-LSB high-pass TPDF dithering, planar ↔ interleaved `std::mdspan` views, `AudioStreamFormat` & monotonic `int64_t` sample clocks, bounds-safe little-endian RIFF/WAV parsing (`JUNK`/odd-byte pad, `fact`, `WAVE_FORMAT_EXTENSIBLE`), RAII PortAudio/WebRTC device lifecycles with headless mock parity, and downmix-before-resample boundaries | `pcm-formats-wav-and-sample-conversion.md`, `portable-audio-devices-callbacks-and-resampling.md` |
| [`cpp-real-time-audio-streaming`](./skills/cpp-real-time-audio-streaming/SKILL.md) | `[[clang::nonblocking]]` / `[[clang::nonallocating]]` audio callback proofs, cache-line-isolated `alignas(64)` power-of-two acquire/release SPSC rings, zero-heap `FixedFrameBridge` variable-to-fixed `10 ms` frame bridging, exact sample latency budgets, rate-normalized CPU-load & XRUN telemetry, wrap-safe RFC 1982 jitter buffers with smooth PLC fade-out, and `std::jthread`/`stop_token` teardown | `lock-free-ring-buffers-wait-free-callbacks-and-nonblocking.md`, `frame-bridging-jitter-buffers-latency-and-thread-topology.md` |
| [`cpp-digital-signal-processing`](./skills/cpp-digital-signal-processing/SKILL.md) | Pre-allocated radix-2 `r2c`/`c2r` FFT exploiting Hermitian symmetry ($N/2+1$ bins) & Parseval conservation, periodic vs. symmetric windowing, WOLA STFT->ISTFT COLA (`< 1e-6` error), `double`-state RBJ Audio EQ Cookbook TDF-II biquads with Jury stability & subnormal flushing, Kaiser-windowed polyphase FIR anti-aliasing decimation (`> 60 dB` stopband), 3-band subband filter banks, and DC-blocker vs. speech pre-emphasis hygiene | `fft-stft-windowing-and-cola-reconstruction.md`, `iir-biquads-fir-filters-and-polyphase-resampling.md` |
| [`cpp-acoustic-echo-cancellation`](./skills/cpp-acoustic-echo-cancellation/SKILL.md) | Partitioned-Block Frequency-Domain Adaptive Filtering (`PBFDAF`/`MDF`) with overlap-save linear convolution & cyclic time-domain gradient constraints, per-bin regularized step-size control, downsampled matched-correlation / GCC-PHAT render-to-capture bulk delay tracking, two-path (Main + Shadow) double-talk protection & ADC saturation freezing, and coherence/ERLE-gated nonlinear Residual Echo Suppression (`RES`) preserving near-end barge-in | `nlms-pbfdaf-adaptive-filters-and-step-control.md`, `delay-estimation-double-talk-and-residual-echo.md` |
| [`cpp-acoustic-noise-processing`](./skills/cpp-acoustic-noise-processing/SKILL.md) | Continuous Bayes SPP-gated / Doblinger minimum-envelope noise PSD tracking without silent-preamble lock-in, Berouti SNR-adaptive oversubtraction with spectral floors, Ephraim–Malah Decision-Directed a priori SNR estimation, phase-preserving real-valued Wiener & `MMSE-LSA` ($E_1$) spectral gains, sub-`80 Hz` rumble high-pass filtering, and ASR-safe gentle `6–12 dB` suppression floors paired with CMN | `noise-psd-estimation-and-spectral-subtraction.md`, `wiener-mmse-lsa-gain-and-asr-front-end-hygiene.md` |
| [`cpp-voice-activity-detection`](./skills/cpp-voice-activity-detection/SKILL.md) | Scale-invariant 6-subband WebRTC-style GMM Log-Likelihood Ratio + Wiener Spectral Flatness discriminators, asymmetric noise-floor adaptation preventing sustained-speech self-deafening, 4-state hysteresis utterance endpointing (`Silence -> Triggering -> Speech -> TrailingHangover`) bridging `50–120 ms` stop-consonant closures, circular pre-speech lookback ring buffers (`150–300 ms`), click rejection, and `max_utterance_ms` forced splitting | `energy-spectral-and-gmm-vad-algorithms.md`, `adaptive-thresholds-hangover-and-endpointing.md` |
| [`cpp-speech-feature-extraction`](./skills/cpp-speech-feature-extraction/SKILL.md) | Bit-exact acoustic-model front-end contracts, sparse CSR Mel filterbanks (HTK vs. Slaney, unit-peak vs. unit-area, power vs. magnitude), DCT-II scaling & sinusoidal liftering, scale-aware log-energy floors & $C_0$ separation, streaming HTK regression $\Delta/\Delta\Delta$ lookahead rings with edge replication, causal `CMN_LIVE` with decay windows, Schur–Cohn-stable biased-autocorrelation Levinson–Durbin LPC/LPCC, spectral descriptors, deadband ZCR, and `float32` YIN $F_0$ pitch | `mfcc-mel-filterbanks-deltas-and-cmvn.md`, `lpc-spectral-descriptors-pitch-and-zcr.md` |
| [`cpp-phonetic-modeling`](./skills/cpp-phonetic-modeling/SKILL.md) | 39-phone stress-stripped ARPAbet + `SIL`/filler inventories, CMUdict parsing with numbered variants (`WORD(2)`), flat CSR/arena-packed integer-interned lexicons with transparent `string_view` lookup, cross-word triphones (`L-C+R` with `b`/`i`/`e`/`s` word-position tags), compressed `dict2pid` (`xwdssid`/`cimap`) & `mdef` backoff cascades, deterministic rule/LTS OOV G2P + digit/acronym expansion, and fail-fast `std::expected` validation | `phoneme-inventories-lexicons-and-g2p-rules.md`, `context-dependent-triphones-and-dict-to-pid-mapping.md` |
| [`cpp-classical-speech-recognition`](./skills/cpp-classical-speech-recognition/SKILL.md) | Left-to-right Bakis 3/5-state HMM topologies with upper-triangular/1-skip invariants, strict log-domain Forward–Backward & shifted `log1p` log-sum-exp scoring, precomputed Gaussian log-constants & $\frac{1}{2\sigma^2}$ inverse variances in `alignas(64)` SoA layout, Phonetically Tied Mixtures (`PTM`) with active-senone bitsets, Top-$N$ shortlisting & frame-level caching, `LW`/`WIP` scaling, and closed-form ridge-regularized diagonal `MLLR` adaptation | `hmm-topology-log-domain-scoring-and-gmm-senones.md`, `acoustic-model-layouts-tied-mixtures-and-mllr.md` |
| [`cpp-grammar-constrained-recognition`](./skills/cpp-grammar-constrained-recognition/SKILL.md) | Recursive-descent JSGF/EBNF parsing (sequences, alternations, optionals, Kleene `*/+`, `/weight/`, sub-rules), weighted Thompson NFA to $\epsilon$-free CSR FSG compilation with $\epsilon$-cycle rejection, subset DFA determinization & Hopcroft partition minimization, flat prefix-shared lexical trees (`fsg_lextree`) with weight pushing, $O(1)$ atomic utterance-boundary grammar hot-swapping, and parallel phone-loop KWS with overlap/refractory peak merging | `jsgf-fsg-compilation-determinization-and-minimization.md`, `command-grammars-dynamic-hot-swap-and-keyword-spotting.md` |
| [`cpp-speech-decoding`](./skills/cpp-speech-decoding/SKILL.md) | Time-synchronous Viterbi token passing with pre-allocated double-buffered token pools (zero heap allocations per `10 ms` frame), 3-tier beam pruning (`beam`, `pbeam`, `wbeam`) + deterministic histogram top-$K$ active-token caps, deduplicated word-history backpointer arenas (`fsg_history`), parallel all-phone-loop out-of-grammar (`OOG`) likelihood-ratio rejection, word-lattice Forward–Backward posterior confidence (`ascale`), and structured `DecodeResult` spans | `viterbi-token-passing-beam-pruning-and-token-pools.md`, `word-lattices-confidence-scoring-and-oog-rejection.md` |
| [`cpp-audio-verification`](./skills/cpp-audio-verification/SKILL.md) | Mic-free seeded synthetic audio fixtures (sines, log chirps, white/pink noise, formant vowels, RIRs), active-frame calibrated SNR mixing, objective DSP gates (`THD+N`, `COLA`, `ERLE`, clipped `SegSNR`, `LSD`), VAD `FAR`/`FRR` & onset/offset latency, Levenshtein `WER`/`CER`, `OOG` confusion matrices, `steady_clock` `RTF` timers, and multi-layer real-time allocation safety (`[[clang::nonblocking]]`, `-fsanitize=realtime`, `CountingMemoryResource`, `ASan`/`UBSan`/`TSan`) | `synthetic-fixtures-snr-erle-thd-and-cola-measurements.md`, `vad-asr-benchmarks-oog-testing-and-realtime-sanitizers.md` |

---

## Universal Mathematical Planning System — Vertical-Slice Skill Map

Every vertical slice of the Universal Mathematical Planning Engine maps directly onto dedicated skills in this repository:

| Vertical Slice | Primary Skills to Activate |
| :--- | :--- |
| **Slices 1–2:** Plan Core, Ownership, Mixed Decisions & Hard Feasibility | `cpp-universal-plan-architecture-mpc-and-adaptation`, `cpp-raii-move-semantics-and-smart-pointers`, `cpp-simulation-credibility-scoring-and-realtime-streaming` |
| **Slices 3–4:** Universal Prediction Interface, Candidate Generation & $K \ge 2$ Comparison | `cpp-probabilistic-forecasting-choice-and-qmc`, `cpp-numerical-calculus-odes-and-quadrature`, `cpp-universal-plan-architecture-mpc-and-adaptation` |
| **Slices 5–7:** Plan-Owned Resource Efficiency, Bidirectional SoA Coupling & Cobb–Douglas/Translog/SFA Frontiers | `cpp-resource-efficiency-frontiers-and-dual-optimization`, `cpp-simd-and-linear-algebra` |
| **Slices 8–10:** `L-BFGS-B` Setpoints, Shared-Budget Brent Lagrangian Duals & Sobol `SAA` Optimality Gaps | `cpp-resource-efficiency-frontiers-and-dual-optimization`, `cpp-linear-integer-and-stochastic-optimization`, `cpp-simulation-credibility-scoring-and-realtime-streaming` |
| **Slice 11:** `CPM`, `PERT`, `RCPSP` & Temporal/Spatial Constraints | `cpp-scheduling-graphs-and-discrete-event-simulation`, `cpp-computational-geometry-and-spatial-planning` |
| **Slices 12–15:** Multi-Objective Pareto/Lexicographic/Goal Trade-Offs, Receding-Horizon `MPC`, `DomainAdapter` & End-to-End Loop | `cpp-universal-plan-architecture-mpc-and-adaptation`, `cpp-simulation-credibility-scoring-and-realtime-streaming`, `cpp-networking-and-async-io` |

---

## Production Video Media Engine — Vertical-Slice & Kata Skill Map

Every stage of a native C++23 / `.NET` video media processing and ABR transcoding engine maps onto dedicated skills in Tier 8 and foundational safety tiers:

| Vertical Slice / Engineering Kata | Primary Skills to Activate |
| :--- | :--- |
| **Slice 1 (Kata #1):** Fuzz-Hardened Binary Container & Bitstream Probe (`ISOBMFF` / `CMAF` / `EBML` / `MPEG-TS` / `SPS` + `libFuzzer`) | `cpp-media-containers-and-bitstream-parsing`, `cpp-secure-coding-and-hardening`, `cpp-verification-and-static-analysis` |
| **Slice 2:** Uncompressed Pixel Planes (`YUV420P`/`NV12`/`P010LE`), `BT.601`/`709`/`2020`, `HDR PQ`/`HLG` & `PSNR`/`SSIM` Quality Gates | `cpp-video-compression-color-and-abr`, `cpp-simd-and-linear-algebra`, `cpp-iso-cpp23` |
| **Slice 3 (Kata #2):** Zero-Leak `libav*` Send/Receive, Multi-Rendition `AVFilterGraph`, `EBU R128` Audio & `CMAF` `.m4s` ABR Packaging | `cpp-ffmpeg-libav-and-filtergraphs`, `cpp-video-compression-color-and-abr`, `cpp-raii-move-semantics-and-smart-pointers` |
| **Slice 4:** Zero-Copy GPU Hardware Decode/Scale/Encode (`VideoToolbox`, `NVENC`/`NVDEC 13.1`, `D3D11VA`, `VAAPI` & `AVHWFramesContext`) | `cpp-hardware-video-acceleration-and-pipelines`, `cpp-ffmpeg-libav-and-filtergraphs` |
| **Slice 5 (Kata #3):** Bounded Backpressure Pipeline, SBO Type-Erased Stages & `.NET 8/10` `SafeHandle` Hourglass Cancel Stress Engine | `cpp-hardware-video-acceleration-and-pipelines`, `cpp-dotnet-interop-and-cli`, `cpp-concurrency-atomics-and-coroutines` |

---

## Non-AI Speech & Audio Pipeline — Stage-to-Skill Activation Map

Every stage of an OS-agnostic, deterministic C++23 audio processing and classical non-AI speech recognition pipeline maps directly onto Tier 9 skills paired with the foundational memory, concurrency, SIMD, real-time, and verification skills (reused from Tiers 1–6 with zero duplication):

| Pipeline Stage | Primary Tier 9 Skills | Reused Foundational Skills (Memory, SIMD, RT & Verification) |
| :--- | :--- | :--- |
| **1. Audio Ingestion, Framing & Device Boundary** (`PCM`, `WAV`, `std::mdspan`, portable RAII stream lifecycle) | `cpp-audio-engineering` | `cpp-raii-move-semantics-and-smart-pointers`, `cpp-performance-and-low-level-memory`, `cpp-simd-and-linear-algebra` |
| **2. Real-Time Audio Thread & Lock-Free Streaming** (Wait-free SPSC rings, `10 ms` frame bridging, jitter & PLC) | `cpp-real-time-audio-streaming` | `cpp-concurrency-atomics-and-coroutines`, `cpp-embedded-and-realtime`, `cpp-verification-and-static-analysis` |
| **3. Core LTI DSP Front-End** (`r2c` FFT, WOLA STFT/COLA, RBJ TDF-II biquads, polyphase FIR resampling, DC/rumble HPF) | `cpp-digital-signal-processing` | `cpp-simd-and-linear-algebra`, `cpp-performance-and-low-level-memory`, `cpp-embedded-and-realtime` |
| **4. Acoustic Enhancement & Speech Segmentation** (Two-path PBFDAF AEC + delay/RES, SPP Wiener/MMSE-LSA NS, multi-band GMM VAD & pre-roll endpointing) | `cpp-acoustic-echo-cancellation`, `cpp-acoustic-noise-processing`, `cpp-voice-activity-detection` | `cpp-embedded-and-realtime`, `cpp-simd-and-linear-algebra`, `cpp-verification-and-static-analysis` |
| **5. Deterministic Feature Extraction & Lexicon/Triphone Compilation** (MFCC + $\Delta/\Delta\Delta$ + `CMN_LIVE`, LPC/YIN, ARPAbet CSR lexicon, `dict2pid`, OOV G2P) | `cpp-speech-feature-extraction`, `cpp-phonetic-modeling` | `cpp-performance-and-low-level-memory`, `cpp-simd-and-linear-algebra`, `cpp-raii-move-semantics-and-smart-pointers` |
| **6. Classical Acoustic Modeling, Grammars & Viterbi Decoding** (Bakis HMM/SoA GMM/PTM/MLLR, JSGF/FSG/DFA/KWS, double-buffered beam search, lattices & phone-loop OOG) | `cpp-classical-speech-recognition`, `cpp-grammar-constrained-recognition`, `cpp-speech-decoding` | `cpp-performance-and-low-level-memory`, `cpp-simd-and-linear-algebra`, `cpp-concurrency-atomics-and-coroutines` |
| **7. Deterministic Audio/ASR Metrology & CI Gating** (Seeded fixtures, SNR/ERLE/COLA/SegSNR/LSD, WER/CER/OOG/RTF, `RTSan`, `ASan`/`UBSan`/`TSan` & PR review) | `cpp-audio-verification` | `cpp-verification-and-static-analysis`, `cpp-code-review`, `cpp-embedded-and-realtime` |

---

## Installation & Automatic End-of-Slice Memory Gate

### Project-Scoped (Skills + Mandatory Slice-Completion `Stop` Hook)
Copy the skills and `.agents/` lifecycle hooks into your C++ or `.NET + C++` repository so the agent automatically runs `check_slice_memory.sh` (static analysis, `ASan`/`UBSan`/`LSan`/`leaks`, and `.NET` `SafeHandle`/zero-leak interop gates) before any vertical slice can be marked complete:

```sh
mkdir -p /path/to/your-project/.agents/skills
cp -R skills/cpp-* /path/to/your-project/.agents/skills/
cp -R .agents/hooks .agents/hooks.json /path/to/your-project/.agents/
cp AGENTS.md /path/to/your-project/
```

### Machine-Global (Available Across All Workspaces)
Symlink into your global agent configuration directory:

```sh
mkdir -p ~/.gemini/config/skills
ln -sfn "$(pwd)"/skills/cpp-* ~/.gemini/config/skills/
```

---

## Primary Sources & Attribution

Guidance across this collection is synthesized and verified against:
- **ISO/IEC 14882:2024 (`C++23`)** & **cppreference C++23** feature specifications
- **LLVM / Clang & `libc++` Primary Documentation & Source** — Clang `Sema` (`CheckExprLifetime`, `AnalysisBasedWarnings`), `AST` (`ByteCode` Constant Interpreter, `ODRHash`), Lifetime Safety, Safe Buffers (`-Wunsafe-buffer-usage`), Thread Safety, Function Effect Analysis (`[[clang::nonblocking]]`), Clang Static Analyzer, `clang-tools-extra/clang-tidy`, Sanitizers (`ASan`/`UBSan`/`TSan`/`MSan`/`TySan`/`RTSan`), and `libc++` Hardening Modes
- **ISO C++ Core Guidelines** — Bjarne Stroustrup & Herb Sutter
- **OpenSSF Best Practices Working Group** — *Compiler Options Hardening Guide for C and C++* (2026)
- **CMU Software Engineering Institute (SEI)** — *SEI CERT C++ Coding Standard*
- **Microsoft Learn** — *Microsoft C++, C, and Assembler Documentation (`MSVC v180`)*
- **NASA-HDBK-7009B (2026)** & **ASME V&V 20 / 40** — Credibility of Computational Modeling, V&V, and UQ
- **Mathematical Planning, Econometric Frontiers & Operations Research** — Kantorovich (`LP`), HiGHS, Byrd–Lu–Nocedal–Zhu (`L-BFGS-B`), Patriksson (Lagrangian Duals), Mak–Morton–Wood (`SAA` Optimality Gaps), Christensen–Jorgenson–Lau (`Translog`), Aigner–Lovell–Schmidt & Battese–Coelli (`SFA`), Duan (Smearing), Rockafellar–Uryasev (`CVaR`), Kenneth Train (*Discrete Choice Methods with Simulation*), Gneiting & Raftery (*Strictly Proper Scoring Rules*), Vehtari et al. (Split-$\hat{R}$, `ESS`, `PSIS`), and Joe–Kuo / Saltelli–Jansen (`Sobol QMC`)
- **Digital Video, Codec & Streaming Standards** — ITU-T Rec. H.264 / ISO/IEC 14496-10 (`AVC`) & H.265 (`HEVC`), ISO/IEC 14496-12 (`ISOBMFF`) & 23000-19 (`CMAF`), IETF RFC 8794 (`EBML`), RFC 8216 (`HLS`), & RFC 6381 (`CODECS`), ITU-R BT.601 / BT.709 / BT.2020 / BT.2100 (`HLG`) & SMPTE ST 2084 (`PQ`), Keith Jack (*Video Demystified, 4th Ed.*), Iain E. Richardson (*The H.264 Advanced Video Compression Standard, 2nd Ed.*), and Thomas Sikora (*MPEG-1 and MPEG-2 Digital Video Coding Standards*)
- **FFmpeg, GPU Video SDKs & Systems ABI Architecture** — FFmpeg `6.x`/`7.x`/`8.x` (`libavformat`, `libavcodec`, `libavfilter`, `libavutil`), Apple WWDC Session 513 (*Direct Access to Video Encoding and Decoding — `VideoToolbox`*), NVIDIA Video Codec SDK `13.1` (`NVENC` / `NVDEC`), Martin Reddy (*API Design for C++*), Klaus Iglberger (*C++ Software Design*), and Anthony Williams (*C++ Concurrency in Action, 2nd Ed.*)
- **Native Audio Engineering, DSP & Classical Non-AI Speech Recognition** — PortAudio (`MIT`), WebRTC Audio Processing (`AEC3`, `NS`, `VAD`, `FineAudioBuffer`, `BSD-3-Clause`), SpeexDSP (`MDF`, `preprocess`, `jitter`, `BSD-3-Clause`), `libsamplerate` (`BSD-2-Clause`), PocketSphinx (`fe`, `cmn_live`, `dict2pid`, `ptm_mgau`, `fsg_search`, `kws_search`, `BSD-2-Clause`), Julius (`dfa_determinize`, `dfa_minimize`, `confnet`, `BSD-3-Clause`), Julius O. Smith (*Spectral Audio Signal Processing*), Robert Bristow-Johnson (*W3C Audio EQ Cookbook*), Lawrence R. Rabiner (*A Tutorial on Hidden Markov Models and Selected Applications in Speech Recognition*, 1989), Ephraim & Malah (1984/1985), Berouti et al. (1979), *Introduction to Speech Processing (ITSP)*, and the HTK Book mathematical specification
- **Lock-Free Algorithms & Safe Memory Reclamation (`SMR`)** — Manuel Pöter (*Effective Memory Reclamation for Lock-Free Data Structures in C++*, TU Wien, 2018) & `xenium` (`MIT`), ISO WG21 `P2530R3` (*Hazard Pointers for C++26*) & `P2545R4` (*Read-Copy Update (RCU)*), Hans-J. Boehm (*Can Seqlocks Get Along with Programming Language Memory Models?*, MSPC 2012), Jeff Preshing (*An Introduction to Lock-Free Programming*), and Ayman Alheraki (*Advanced Memory Management in Modern C++, 3rd Ed.*)
- **Ayman Alheraki** — *Modern C++ From Zero to Professional* (2026)
- **Bruce Eckel** — *Thinking in C++, 2nd Edition*

## License

Released under the [MIT License](./LICENSE).
