# VAD/ASR Accuracy Benchmarks, OOG Confusion Matrices, RTF & Real-Time Sanitizer Gating

Clean-room, OS-agnostic ISO C++23 speech recognition benchmarking and real-time safety gating distilled from **ITSP (*Evaluation* & *Other Performance Measures*)**, **PocketSphinx (`test/unit/`, BSD-2-Clause)**, **WebRTC APM unit tests (BSD-3-Clause)**, and **LLVM Clang 23 (`[[clang::nonblocking]]`, `-fsanitize=realtime`, `verify_cpp.sh`)**.

---

## 1. VAD, Classical ASR & Real-Time Sanitizer Gate Matrix

| Verification Domain | Metric / Gate | Formula / Tool | Production Target / Pass Condition |
| :--- | :--- | :--- | :--- |
| **Voice Activity Detection (VAD)** | Frame **FAR / FRR** + **Onset / Offset Latency (ms)** | $\text{FAR} = \frac{\text{FP}}{\text{FP}+\text{TN}},\; \text{FRR} = \frac{\text{FN}}{\text{TP}+\text{FN}}$ | Low FAR on pink/babble noise (`< 5%`); onset latency `<= 50 ms` (or negative with pre-roll); no stop-consonant mid-word clipping |
| **Continuous / Phrase ASR** | **WER** & **CER** (Levenshtein DP) | $\text{WER} = \frac{S + D + I}{N_{\text{ref}}}$ | Track exact $(S, D, I)$ breakdown separately across clean (`+20 dB`) and noisy (`+10 / +5 dB`) fixtures |
| **Command Grammar & KWS** | **Exact-Match Accuracy**, **OOG FAR**, **F1** | Explicit `TP / FP / TN / FN` confusion matrix | High in-grammar recall (`1 - FRR`) paired with strict OOG rejection (`FAR < 2%` on out-of-grammar speech & impulse noise) |
| **Real-Time Compute Budget** | **Real-Time Factor (RTF)** | $\text{RTF} = \frac{t_{\text{compute}}}{t_{\text{audio}}}$ via `std::chrono::steady_clock` | $\text{RTF} \ll 1.0$ (typically `< 0.10` for front-end DSP and `< 0.30` for full FSG classical decoding on single core) |
| **Memory & Thread Safety** | `ASan + UBSan + leak` & `TSan` | `./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run` & `--tsan` | **0** sanitizer findings, **0** unsafe buffer warnings, **0** leaked bytes across multi-utterance streaming loops |
| **Real-Time Allocation & Lock Safety** | Static + Dynamic + Allocator Count | `[[clang::nonblocking]]` + `-fsanitize=realtime` (RTSan) + `CountingMemoryResource` | **0** heap allocs, **0** mutex locks, **0** syscalls inside audio callback or 10 ms frame loop; `live_bytes() == 0` at teardown |

---

## 2. Benchmark Math, Latency Pitfalls & 3-Layer Real-Time Allocation Safety

### 2.1 Separating WER, Command Accuracy, and OOG Rejection
Never collapse in-grammar command accuracy and out-of-grammar (OOG) rejection into a single scalar percentage:
- **Levenshtein Backtrace (`S`, `D`, `I`):** Maintain both the cost matrix `dp` and an explicit operation table `op` (`0 = match`, `1 = sub`, `2 = del`, `3 = ins`) so regressions distinguish insertion explosions (too permissive word insertion penalty / silence loop) from deletion explosions (beam pruning too tight or VAD clipping initial plosives). Note that WER can exceed `1.0` when `I > N_ref`; always handle `N_ref == 0` explicitly (`0.0` if `I == 0`, else `1.0`).
- **OOG Confusion Matrix:** Every grammar/KWS regression suite must include **negative OOG utterances** (conversational speech outside the grammar, coughs, clicks, ambient noise). Record:
  - `TP`: in-grammar utterance accepted with the exact expected command.
  - `FN`: in-grammar utterance falsely rejected or misrecognized as another command.
  - `FP`: out-of-grammar utterance falsely accepted (drives **FAR**).
  - `TN`: out-of-grammar utterance correctly rejected.
- **VAD Onset/Offset Latency:** Compare the first and last detected speech frame index against ground-truth boundaries multiplied by `frame_ms` (e.g., `10.0 ms`). Positive onset latency means late trigger (verify pre-speech lookback ring buffer covers it); excessive positive offset latency delays downstream command execution.

### 2.2 Steady-Clock RTF vs. Platform-Independent Operation Complexity
- **Always use `std::chrono::steady_clock`**, never `system_clock` (NTP clock jumps can produce negative or huge RTF values). Measure over a sustained multi-second stream (e.g., `>= 100` frames = `1.0 s` audio) after warm-up so timer granularity and cold instruction caches do not skew results.
- For hardware-independent cross-architecture comparison (as noted in **ITSP *Other Performance Measures***), pair wall-clock RTF with analytical Big-O per-frame work and fixed-budget token/Gaussian counts (analogous to ITU-T G.191 WMOPS).

### 2.3 Three-Layer Real-Time Zero-Allocation & Zero-Lock Proof
A single check is not enough to prove real-time audio safety across toolchains and third-party routines. Stack three complementary layers:

1. **Layer 1 — Static Compile-Time Proof (`[[clang::nonblocking]]` + `-Wfunction-effects`):**
   - Annotate audio callbacks and per-frame DSP/decoder hot paths with `[[clang::nonblocking]]` (guarded by `__has_cpp_attribute(clang::nonblocking)` for GCC/MSVC portability).
   - Clang 23's `-Wfunction-effects` statically rejects transitive heap allocations (`new`/`delete`), blocking locks (`std::mutex`), throwing calls (such as `std::string_view::substr` or `std::vector::at`), and calls to unannotated functions at compile time.
2. **Layer 2 — Dynamic Interception via Clang RealtimeSanitizer (`-fsanitize=realtime`):**
   - Compile and run the benchmark binary with `clang++ -std=c++23 -fsanitize=realtime`.
   - At runtime, RTSan automatically instruments every `[[clang::nonblocking]]` entry point and aborts immediately if **any** code path (including C libraries or indirect function pointers) invokes `malloc`, `free`, `pthread_mutex_lock`, or blocking OS syscalls inside a real-time context.
3. **Layer 3 — Deterministic Allocator Accounting (`std::pmr::memory_resource`) & ASan Interaction:**
   - **ASan Trap:** Overriding global `operator new` / `operator delete` to count allocations **conflicts with AddressSanitizer** (ASan intercepts global `operator new` and either refuses to link or bypasses custom counters). Always guard global `operator new` test traps with `#if !defined(__SANITIZE_ADDRESS__) && !__has_feature(address_sanitizer)` and run them in a non-ASan test target.
   - **ASan/TSan/RTSan-Compatible Alternative:** Inject a `CountingMemoryResource` (derived from `std::pmr::memory_resource`) into pre-allocated `std::pmr` buffers. After initialization completes, call `reset_call_counters()`—**never zero `live_bytes_` while buffers remain live**, or teardown `do_deallocate` will underflow `live_bytes_`! Assert `alloc_calls() == 0 && dealloc_calls() == 0` across the hot audio loop, and assert `live_bytes() == 0` after the engine scope destroys for byte-exact leak verification.

---

## 3. Verified ISO C++23 Benchmark & Real-Time Sanitizer Harness

The following self-contained C++23 implementation is verified with Clang 23 (`verify_cpp.sh --std c++23 --safe-buffers --run`) **and** dynamically verified under Clang RealtimeSanitizer (`-fsanitize=realtime`).

```cpp
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <memory_resource>
#include <span>
#include <string_view>
#include <vector>

#if defined(__has_cpp_attribute) && __has_cpp_attribute(clang::nonblocking)
#  define AUDIO_NONBLOCKING [[clang::nonblocking]]
#else
#  define AUDIO_NONBLOCKING
#endif

namespace audio::verify {

// 1. Levenshtein Edit Distance (WER over word spans, CER over character spans)
struct EditMetrics {
    std::size_t substitutions{0U};
    std::size_t deletions{0U};
    std::size_t insertions{0U};
    std::size_t ref_length{0U};

    [[nodiscard]] double error_rate() const noexcept {
        if (ref_length == 0U) {
            return (insertions == 0U) ? 0.0 : 1.0;
        }
        return static_cast<double>(substitutions + deletions + insertions) / static_cast<double>(ref_length);
    }
};

template <typename T>
[[nodiscard]] inline EditMetrics compute_levenshtein(std::span<const T> ref, std::span<const T> hyp) {
    const std::size_t m = ref.size();
    const std::size_t n = hyp.size();
    const std::size_t cols = n + 1U;
    std::vector<std::uint32_t> dp((m + 1U) * cols, 0U);
    std::vector<std::uint8_t> op((m + 1U) * cols, 0U); // 0=match, 1=sub, 2=del, 3=ins

    for (std::size_t i = 1U; i <= m; ++i) {
        dp[i * cols] = static_cast<std::uint32_t>(i);
        op[i * cols] = 2U;
    }
    for (std::size_t j = 1U; j <= n; ++j) {
        dp[j] = static_cast<std::uint32_t>(j);
        op[j] = 3U;
    }

    for (std::size_t i = 1U; i <= m; ++i) {
        for (std::size_t j = 1U; j <= n; ++j) {
            const bool same = (ref[i - 1U] == hyp[j - 1U]);
            const std::uint32_t sub_cost = dp[(i - 1U) * cols + (j - 1U)] + (same ? 0U : 1U);
            const std::uint32_t del_cost = dp[(i - 1U) * cols + j] + 1U;
            const std::uint32_t ins_cost = dp[i * cols + (j - 1U)] + 1U;

            std::uint32_t best = sub_cost;
            std::uint8_t best_op = same ? 0U : 1U;
            if (del_cost < best) {
                best = del_cost;
                best_op = 2U;
            }
            if (ins_cost < best) {
                best = ins_cost;
                best_op = 3U;
            }
            dp[i * cols + j] = best;
            op[i * cols + j] = best_op;
        }
    }

    EditMetrics out{};
    out.ref_length = m;
    std::size_t i = m;
    std::size_t j = n;
    while (i > 0U || j > 0U) {
        const std::uint8_t code = op[i * cols + j];
        if (code == 0U) {
            --i;
            --j;
        } else if (code == 1U) {
            ++out.substitutions;
            --i;
            --j;
        } else if (code == 2U) {
            ++out.deletions;
            --i;
        } else {
            ++out.insertions;
            --j;
        }
    }
    return out;
}

// 2. OOG / Command Confusion Matrix (TP/FP/TN/FN -> FAR, FRR, Precision, Recall, F1)
struct ConfusionMatrix {
    std::size_t tp{0U}; // In-grammar accepted with correct command
    std::size_t fp{0U}; // Out-of-grammar falsely accepted (False Accept)
    std::size_t tn{0U}; // Out-of-grammar correctly rejected
    std::size_t fn{0U}; // In-grammar falsely rejected or misrecognized (False Reject)

    void record(bool is_in_grammar_target, bool accepted_correct) noexcept {
        if (is_in_grammar_target) {
            if (accepted_correct) ++tp; else ++fn;
        } else {
            if (accepted_correct) ++fp; else ++tn;
        }
    }

    [[nodiscard]] double far() const noexcept {
        const std::size_t neg = fp + tn;
        return (neg > 0U) ? (static_cast<double>(fp) / static_cast<double>(neg)) : 0.0;
    }
    [[nodiscard]] double frr() const noexcept {
        const std::size_t pos = tp + fn;
        return (pos > 0U) ? (static_cast<double>(fn) / static_cast<double>(pos)) : 0.0;
    }
    [[nodiscard]] double precision() const noexcept {
        const std::size_t pred_pos = tp + fp;
        return (pred_pos > 0U) ? (static_cast<double>(tp) / static_cast<double>(pred_pos)) : 0.0;
    }
    [[nodiscard]] double recall() const noexcept { return 1.0 - frr(); }
    [[nodiscard]] double f1() const noexcept {
        const double p = precision();
        const double r = recall();
        return (p + r > 0.0) ? (2.0 * p * r / (p + r)) : 0.0;
    }
};

// 3. VAD Frame FAR/FRR + Onset/Offset Latency Benchmark
struct VadBenchmarkResult {
    double far{0.0};
    double frr{0.0};
    double onset_latency_ms{0.0};
    double offset_latency_ms{0.0};
};

[[nodiscard]] inline VadBenchmarkResult compute_vad_metrics(std::span<const std::uint8_t> ref_speech,
                                                            std::span<const std::uint8_t> pred_speech,
                                                            double frame_ms = 10.0) noexcept {
    const std::size_t n = std::min(ref_speech.size(), pred_speech.size());
    std::size_t fp = 0U, tn = 0U, fn = 0U, tp = 0U;
    std::size_t ref_start = n, pred_start = n, ref_end = 0U, pred_end = 0U;
    for (std::size_t i = 0U; i < n; ++i) {
        const bool r = (ref_speech[i] != 0U);
        const bool p = (pred_speech[i] != 0U);
        if (r) {
            if (ref_start == n) ref_start = i;
            ref_end = i;
        }
        if (p) {
            if (pred_start == n) pred_start = i;
            pred_end = i;
        }
        if (r && p) ++tp;
        else if (r && !p) ++fn;
        else if (!r && p) ++fp;
        else ++tn;
    }
    VadBenchmarkResult out{};
    out.far = (fp + tn > 0U) ? (static_cast<double>(fp) / static_cast<double>(fp + tn)) : 0.0;
    out.frr = (tp + fn > 0U) ? (static_cast<double>(fn) / static_cast<double>(tp + fn)) : 0.0;
    if (ref_start < n && pred_start < n) {
        out.onset_latency_ms =
            (static_cast<double>(pred_start) - static_cast<double>(ref_start)) * frame_ms;
        out.offset_latency_ms =
            (static_cast<double>(pred_end) - static_cast<double>(ref_end)) * frame_ms;
    }
    return out;
}

// 4. Steady-Clock Real-Time Factor (RTF = t_compute / t_audio) Timer
class RtfTimer {
public:
    using Clock = std::chrono::steady_clock;

    void start() noexcept { t0_ = Clock::now(); }

    [[nodiscard]] double stop_and_compute_rtf(double audio_duration_sec) const noexcept {
        const auto dt = std::chrono::duration<double>(Clock::now() - t0_).count();
        return (audio_duration_sec > 0.0) ? (dt / audio_duration_sec) : 0.0;
    }

private:
    Clock::time_point t0_{};
};

// 5. ASan/TSan-Safe Counting Memory Resource + [[clang::nonblocking]] / RTSan Hot-Path Proof
class CountingMemoryResource final : public std::pmr::memory_resource {
public:
    explicit CountingMemoryResource(std::pmr::memory_resource* upstream = std::pmr::get_default_resource()) noexcept
        : upstream_(upstream) {}

    // Reset call counters after pre-allocation init without corrupting live_bytes_ leak tracking.
    void reset_call_counters() noexcept {
        alloc_calls_.store(0U, std::memory_order_relaxed);
        dealloc_calls_.store(0U, std::memory_order_relaxed);
    }

    [[nodiscard]] std::size_t alloc_calls() const noexcept { return alloc_calls_.load(std::memory_order_relaxed); }
    [[nodiscard]] std::size_t dealloc_calls() const noexcept { return dealloc_calls_.load(std::memory_order_relaxed); }
    [[nodiscard]] std::size_t live_bytes() const noexcept { return live_bytes_.load(std::memory_order_relaxed); }

private:
    void* do_allocate(std::size_t bytes, std::size_t alignment) override {
        void* p = upstream_->allocate(bytes, alignment);
        alloc_calls_.fetch_add(1U, std::memory_order_relaxed);
        live_bytes_.fetch_add(bytes, std::memory_order_relaxed);
        return p;
    }

    void do_deallocate(void* p, std::size_t bytes, std::size_t alignment) override {
        upstream_->deallocate(p, bytes, alignment);
        dealloc_calls_.fetch_add(1U, std::memory_order_relaxed);
        live_bytes_.fetch_sub(bytes, std::memory_order_relaxed);
    }

    bool do_is_equal(const std::pmr::memory_resource& other) const noexcept override { return this == &other; }

    std::pmr::memory_resource* upstream_{nullptr};
    std::atomic<std::size_t> alloc_calls_{0U};
    std::atomic<std::size_t> dealloc_calls_{0U};
    std::atomic<std::size_t> live_bytes_{0U};
};

// Real-time audio kernel verified statically ([[clang::nonblocking]]) & dynamically (-fsanitize=realtime)
[[nodiscard]] inline float realtime_rms_kernel(std::span<const float> frame,
                                               std::span<float> out_buf,
                                               float gain) noexcept AUDIO_NONBLOCKING {
    const std::size_t n = std::min(frame.size(), out_buf.size());
    float acc = 0.0f;
    for (std::size_t i = 0U; i < n; ++i) {
        const float y = frame[i] * gain;
        out_buf[i] = y;
        acc += y * y;
    }
    return (n > 0U) ? std::sqrt(acc / static_cast<float>(n)) : 0.0f;
}

} // namespace audio::verify
```
