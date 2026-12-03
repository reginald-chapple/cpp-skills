# Deterministic Synthetic Fixtures, Calibrated SNR Mixing & Objective DSP Metrology

Clean-room, OS-agnostic ISO C++23 audio fixture synthesis and objective DSP metrology distilled from **ITSP (*Evaluation*)**, **libsamplerate (`tests/calc_snr.c`, `snr_bw_test.c`, BSD-2-Clause)**, **SpeexDSP (`testecho.c`, `testdenoise.c`, BSD-3-Clause)**, and **WebRTC APM unit tests (BSD-3-Clause)**.

> **License Note:** All metrology formulas and fixture generators below are clean-room ISO C++23 inspired by permissive BSD/MIT ecosystems (`libsamplerate`, `SpeexDSP`, `WebRTC`). Avoid linking GPL-licensed test/DSP harnesses (such as `FFTW3` or `aubio`) or academic-restricted packages (`HTK`) into permissive commercial CI pipelines; use standalone radix-2 FFTs or BSD-licensed references instead.

---

## 1. Stage-to-Metric Objective Pass-Gate Matrix

Every audio/DSP pipeline stage must be gated by a deterministic, hardware-free numerical assertion in CI rather than subjective listening checks.

| Pipeline Stage | Deterministic Fixture(s) | Objective Metric(s) | Reference Pass Gate | Common Regression Caught |
| :--- | :--- | :--- | :--- | :--- |
| **PCM Conversion & Dithering** | Coherent-bin full-scale & `-60 dBFS` sines | Coherent **THD+N (dB)**, DC offset, peak clamp | 16-bit TPDF dither THD+N $\le -93\text{ dB}$; float32 round-trip $\le -120\text{ dB}$ | Asymmetric `int16` scaling (`32767` vs `32768`), NaN/overflow wrap, quantization distortion |
| **Polyphase Resampling & IIR Biquads** | Multi-tone coherent sines, log-chirp sweep (`200 Hz -> Nyquist`) | **THD+N (dB)**, stopband alias rejection (dB), passband ripple | Passband ripple `< 0.1 dB`, alias stopband `>= 60 dB` (speech) / `>= 96 dB` (studio) | Missing anti-aliasing LPF before decimation, unstable biquad poles, phase/gain drift |
| **STFT / ISTFT Windowing** | Unit impulse + pink noise + steady-state window sum | **COLA max interior error** & round-trip MSE | $\max_n \left|\sum_m w[n - mH] - C\right| < 10^{-6}$ | Symmetric (`N-1`) instead of periodic (`N`) Hann window causing periodic amplitude ripple |
| **Acoustic Echo Cancellation (AEC)** | Seeded far-end pink/speech + synthetic exponential RIR + bulk delay + near-end vowel | **ERLE (dB)** (single-talk) + **SDI** / **SegSNR** (double-talk) | Linear + RES single-talk $\text{ERLE} \ge 20\text{ dB}$; double-talk near-end distortion `< 2 dB` | Filter divergence on double-talk, wrong overlap-save cyclic constraint, bulk delay mismatch |
| **Single-Channel Noise Suppression** | Active-frame calibrated formant vowel + stationary/pink noise (`+20, +10, +5, 0 dB`) | Clipped active-frame **$\Delta\text{SegSNR}$ (dB)** + **LSD (dB)** | $\Delta\text{SegSNR} > 0\text{ dB}$ across `+5..+10 dB` with **LSD** `< 3–4 dB` (ASR-safe) | Over-aggressive subtraction causing musical noise or speech attenuation that hurts ASR WER |

---

## 2. Core Metrology Formulas & Subtle Measurement Traps

### 2.1 Deterministic Mic-Free Fixtures
Never invoke `std::random_device`, platform audio capture devices, or unseeded PRNGs inside unit or regression tests. Use a self-contained deterministic PRNG (`SplitMix64`) with fixed hex seeds so bit-exact waveforms reproduce identically across x86_64, ARM64, Linux, macOS, and Windows:
- **White Noise:** Uniform bipolar $[-1, +1)$ samples for broadband frequency response and AEC excitation.
- **Pink Noise (`-3 dB/octave`):** Paul Kellet 7-state IIR pinking filter approximating natural acoustic room background spectra.
- **Logarithmic Chirp Sweep:** Instantaneous phase $\phi(t) = 2\pi f_0 T \frac{e^{kt/T} - 1}{k}$ with $k = \ln(f_1 / f_0)$ for wideband filter and resampler sweep tests.
- **Synthetic Formant Vowel:** Periodic glottal impulse train at fundamental $f_0$ driving two cascaded 2-pole resonators at $(F_1, B_1)$ and $(F_2, B_2)$ with poles $a_1 = -2r\cos(2\pi F/f_s)$, $a_2 = r^2$, $r = e^{-\pi B/f_s}$—providing harmonic speech structure for VAD, pitch, MFCC, and double-talk tests without shipping external `.wav` blobs.
- **Synthetic Room Impulse Response (RIR):** Direct-path impulse at `delay_samples` plus exponentially decaying noise tail with decay constant $\alpha = \frac{\ln(1000)}{\text{RT}_{60} \cdot f_s}$ (exact `-60 dB` decay at $\text{RT}_{60}$).

### 2.2 Active-Frame Calibrated SNR Mixing (Silence-Padding Bias Trap)
A pervasive test bug is computing signal power over the **entire** utterance buffer including leading/trailing silence or inter-word pauses. If an utterance has 50% silence padding, whole-file RMS underestimates speech power by `3 dB` (and by `6–10 dB` for short wake-words), causing the mixer to inject far less noise than advertised and artificially inflating downstream VAD/ASR scores.

Always gate signal power over **active frames** whose frame RMS exceeds `active_rms_floor` (e.g., `1e-3`, or `-60 dBFS`), compute noise power over those same active frames, and apply exact linear noise gain:

$$g = \sqrt{\frac{P_{\text{sig,active}}}{P_{\text{noise,active}} \cdot 10^{\text{SNR}_{\text{dB}} / 10}}}, \qquad y[n] = s[n] + g \cdot v[n]$$

Sweep at least four calibrated operating points in CI: **`+20 dB` (clean/office)**, **`+10 dB` (moderate)**, **`+5 dB` (challenging)**, and **`0 dB` (equal power stress)**.

### 2.3 Objective Signal Quality Metrics
- **Echo Return Loss Enhancement (ERLE):** Measured during far-end single-talk after adaptive filter convergence:
  $$\text{ERLE}_{\text{dB}} = 10 \log_{10} \frac{\sum_n d[n]^2}{\sum_n e[n]^2}$$
  where $d[n]$ is the microphone echo signal and $e[n]$ is the AEC output residual. Pair with a double-talk fixture (far-end echo + near-end speech) to verify the near-end Speech Distortion Index $\text{SDI} = \frac{\sum_n (s[n] - \hat{s}[n])^2}{\sum_n s[n]^2}$ stays low.
- **Clipped Active-Frame Segmental SNR (SegSNR):** Averaging per-frame SNR correlates far better with human perception and ASR accuracy than global SNR, provided silent frames are skipped and each frame's SNR is clamped to **`[-10, +35 dB]`** so a single ultra-quiet or near-exact frame cannot blow up the arithmetic mean:
  $$\text{SegSNR}_{\text{dB}} = \frac{1}{|A|} \sum_{m \in A} \operatorname{clamp}\!\left(10 \log_{10} \frac{\sum_{n \in m} s[n]^2}{\sum_{n \in m} (\hat{s}[n] - s[n])^2},\; -10,\; +35\right)$$
- **Log-Spectral Distance (LSD):** Quantifies spectral envelope distortion (dB RMS across frequency bins $k = 0 \dots K-1$):
  $$\text{LSD}_{\text{dB}} = \sqrt{\frac{1}{K} \sum_{k=0}^{K-1} \left(10 \log_{10} \frac{\max(P_k, \epsilon)}{\max(\hat{P}_k, \epsilon)}\right)^2}$$
- **Coherent-Bin THD+N vs. Window Side-Lobe Leakage Trap:** As documented in `libsamplerate/tests/calc_snr.c`, measuring THD+N or SNR via an FFT of an arbitrary non-integer frequency leaks main-lobe energy into adjacent bins, forcing heuristic peak-erasure masks that can hide close-in harmonic distortion. In synthetic tests, choose a **coherent test frequency** such that $f_0 \cdot N / f_s \in \mathbb{Z}$ (e.g., `1000 Hz` in `N = 1024` at `16 kHz` = `64` exact cycles). Remove DC mean, project onto the orthonormal $\cos/\sin$ basis at $\omega = 2\pi f_0 / f_s$ to get exact Parseval fundamental power $P_{\text{fund}} = \frac{2}{N}(R^2 + I^2)$, and compute:
  $$\text{THD+N}_{\text{dB}} = 10 \log_{10} \frac{\max(P_{\text{AC}} - P_{\text{fund}}, \epsilon)}{\max(P_{\text{fund}}, \epsilon)}$$
- **STFT COLA Flatness Gate:** Accumulate shifted copies of the analysis/synthesis window $w[n]$ at hop $H$ over multiple overlapping frames and measure $\max_n |a[n] - a[N]|$ strictly in the **steady-state interior** $[N, L - N)$ so boundary ramp-up/ramp-down frames do not trigger false failures. A periodic (DFT-even) Hann window at 50% overlap achieves `< 1e-6`, whereas a symmetric (`N - 1`) Hann window fails COLA.

---

## 3. Verified ISO C++23 Fixture & Metrology Library

The following self-contained C++23 implementation is verified with Clang 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror -Wconversion -Wsign-conversion -flifetime-safety -Wunsafe-buffer-usage`), Clang Static Analyzer, `clang-tidy`, and hardened `ASan + UBSan + leak check`.

```cpp
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <numbers>
#include <span>
#include <vector>

namespace audio::verify {

// Deterministic SplitMix64-seeded PRNG (zero platform std::random_device nondeterminism)
class DeterministicRng {
public:
    explicit constexpr DeterministicRng(std::uint64_t seed) noexcept : state_(seed) {}

    [[nodiscard]] constexpr std::uint64_t next_u64() noexcept {
        std::uint64_t z = (state_ += 0x9E3779B97F4A7C15ULL);
        z = (z ^ (z >> 30U)) * 0xBF58476D1CE4E5B9ULL;
        z = (z ^ (z >> 27U)) * 0x94D049BB133111EBULL;
        return z ^ (z >> 31U);
    }

    // Uniform float in [-1.0, +1.0)
    [[nodiscard]] constexpr float next_uniform_bipolar() noexcept {
        const double u = static_cast<double>(next_u64() >> 11U) * (1.0 / 9007199254740992.0);
        return static_cast<float>(2.0 * u - 1.0);
    }

private:
    std::uint64_t state_{0U};
};

// 1. Deterministic Synthetic Audio Fixtures (zero microphone hardware required)
[[nodiscard]] inline std::vector<float> generate_white_noise(std::size_t n, std::uint64_t seed) {
    DeterministicRng rng(seed);
    std::vector<float> out(n, 0.0f);
    for (float& s : out) {
        s = rng.next_uniform_bipolar();
    }
    return out;
}

// Paul Kellet pinking filter approximation (-3 dB/octave spectral slope)
[[nodiscard]] inline std::vector<float> generate_pink_noise(std::size_t n, std::uint64_t seed) {
    DeterministicRng rng(seed);
    std::vector<float> out(n, 0.0f);
    double b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0;
    for (float& s : out) {
        const double w = static_cast<double>(rng.next_uniform_bipolar());
        b0 = 0.99886 * b0 + w * 0.0555179;
        b1 = 0.99332 * b1 + w * 0.0750759;
        b2 = 0.96900 * b2 + w * 0.1538520;
        b3 = 0.86650 * b3 + w * 0.3104856;
        b4 = 0.55000 * b4 + w * 0.5329522;
        b5 = -0.7616 * b5 - w * 0.0168980;
        const double pink = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362;
        b6 = w * 0.115926;
        s = static_cast<float>(pink * 0.11);
    }
    return out;
}

[[nodiscard]] inline std::vector<float> generate_log_chirp(std::size_t n, double fs, double f0_hz, double f1_hz) {
    std::vector<float> out(n, 0.0f);
    if (n == 0U || !(f0_hz > 0.0) || !(f1_hz > f0_hz)) {
        return out;
    }
    const double T = static_cast<double>(n) / fs;
    const double k = std::log(f1_hz / f0_hz);
    constexpr double kTwoPi = 2.0 * std::numbers::pi_v<double>;
    for (std::size_t i = 0U; i < n; ++i) {
        const double t = static_cast<double>(i) / fs;
        const double phase = kTwoPi * f0_hz * T * (std::exp(k * t / T) - 1.0) / k;
        out[i] = static_cast<float>(std::sin(phase));
    }
    return out;
}

// Synthetic 2-formant speech-like vowel excited by periodic glottal pulse train
[[nodiscard]] inline std::vector<float> generate_formant_vowel(std::size_t n, double fs, double f0_hz,
                                                               double f1_hz, double f2_hz) {
    constexpr double kTwoPi = 2.0 * std::numbers::pi_v<double>;
    auto poles = [&](double f_hz, double bw_hz) {
        const double r = std::exp(-std::numbers::pi_v<double> * bw_hz / fs);
        const double w = kTwoPi * f_hz / fs;
        return std::array<double, 2>{-2.0 * r * std::cos(w), r * r};
    };
    const auto p1 = poles(f1_hz, 60.0);
    const auto p2 = poles(f2_hz, 90.0);
    const std::size_t period = std::max<std::size_t>(1U, static_cast<std::size_t>(std::round(fs / f0_hz)));

    std::vector<float> out(n, 0.0f);
    double y1_1 = 0.0, y1_2 = 0.0, y2_1 = 0.0, y2_2 = 0.0;
    double peak = 1e-9;
    for (std::size_t i = 0U; i < n; ++i) {
        const double exc = (i % period == 0U) ? 1.0 : 0.0;
        const double s1 = exc - p1[0] * y1_1 - p1[1] * y1_2;
        y1_2 = y1_1;
        y1_1 = s1;
        const double s2 = s1 - p2[0] * y2_1 - p2[1] * y2_2;
        y2_2 = y2_1;
        y2_1 = s2;
        out[i] = static_cast<float>(s2);
        peak = std::max(peak, std::abs(s2));
    }
    const float inv = static_cast<float>(0.5 / peak);
    for (float& s : out) {
        s *= inv;
    }
    return out;
}

// Exponential-decay synthetic Room Impulse Response (direct path at delay_samples + late tail)
[[nodiscard]] inline std::vector<float> generate_synthetic_rir(std::size_t len, std::size_t delay_samples,
                                                               double rt60_s, double fs, std::uint64_t seed) {
    std::vector<float> rir(len, 0.0f);
    if (delay_samples >= len || !(rt60_s > 0.0)) {
        return rir;
    }
    DeterministicRng rng(seed);
    const double decay_rate = 6.907755278982137 / (rt60_s * fs); // ln(1000) => -60 dB at rt60
    rir[delay_samples] = 0.8f;
    for (std::size_t n = delay_samples + 1U; n < len; ++n) {
        const double env = std::exp(-decay_rate * static_cast<double>(n - delay_samples));
        rir[n] = static_cast<float>(0.25 * env * static_cast<double>(rng.next_uniform_bipolar()));
    }
    return rir;
}

// 2. Active-Frame Calibrated SNR Mixer: g = sqrt(P_sig_active / (P_noise * 10^(SNR_dB / 10)))
[[nodiscard]] inline double active_signal_power(std::span<const float> sig, std::size_t frame_len,
                                                double active_rms_floor = 1e-3) noexcept {
    double active_sum = 0.0;
    std::size_t active_samples = 0U;
    for (std::size_t off = 0U; off + frame_len <= sig.size(); off += frame_len) {
        double fe = 0.0;
        for (std::size_t i = 0U; i < frame_len; ++i) {
            const double x = static_cast<double>(sig[off + i]);
            fe += x * x;
        }
        const double rms = std::sqrt(fe / static_cast<double>(frame_len));
        if (rms >= active_rms_floor) {
            active_sum += fe;
            active_samples += frame_len;
        }
    }
    return (active_samples > 0U) ? (active_sum / static_cast<double>(active_samples)) : 0.0;
}

struct SnrMixResult {
    std::vector<float> mixed;
    double applied_noise_gain{0.0};
    double measured_active_snr_db{0.0};
};

[[nodiscard]] inline SnrMixResult mix_at_snr_db(std::span<const float> clean, std::span<const float> noise,
                                                double target_snr_db, std::size_t frame_len = 160U,
                                                double active_rms_floor = 1e-3) {
    const std::size_t n = std::min(clean.size(), noise.size());
    SnrMixResult res{};
    res.mixed.resize(n, 0.0f);

    double p_sig_active = 0.0;
    double p_noise_on_active = 0.0;
    std::size_t active_samples = 0U;
    for (std::size_t off = 0U; off + frame_len <= n; off += frame_len) {
        double fe_s = 0.0;
        double fe_n = 0.0;
        for (std::size_t i = 0U; i < frame_len; ++i) {
            const double xs = static_cast<double>(clean[off + i]);
            const double xn = static_cast<double>(noise[off + i]);
            fe_s += xs * xs;
            fe_n += xn * xn;
        }
        if (std::sqrt(fe_s / static_cast<double>(frame_len)) >= active_rms_floor) {
            p_sig_active += fe_s;
            p_noise_on_active += fe_n;
            active_samples += frame_len;
        }
    }
    if (active_samples == 0U || !(p_noise_on_active > 1e-18)) {
        std::copy_n(clean.begin(), n, res.mixed.begin());
        return res;
    }

    const double linear_snr = std::pow(10.0, target_snr_db / 10.0);
    const double gain = std::sqrt(p_sig_active / (p_noise_on_active * linear_snr));
    res.applied_noise_gain = gain;
    for (std::size_t i = 0U; i < n; ++i) {
        res.mixed[i] = static_cast<float>(static_cast<double>(clean[i]) + gain * static_cast<double>(noise[i]));
    }
    const double scaled_noise_e = gain * gain * p_noise_on_active;
    res.measured_active_snr_db = 10.0 * std::log10(p_sig_active / std::max(scaled_noise_e, 1e-24));
    return res;
}

// 3. Objective DSP Metrology: ERLE, Clipped Segmental SNR, LSD, Coherent THD+N & COLA Error
[[nodiscard]] inline double compute_erle_db(std::span<const float> mic_echo,
                                            std::span<const float> residual) noexcept {
    const std::size_t n = std::min(mic_echo.size(), residual.size());
    double p_echo = 0.0;
    double p_res = 0.0;
    for (std::size_t i = 0U; i < n; ++i) {
        const double d = static_cast<double>(mic_echo[i]);
        const double e = static_cast<double>(residual[i]);
        p_echo += d * d;
        p_res += e * e;
    }
    return 10.0 * std::log10(std::max(p_echo, 1e-24) / std::max(p_res, 1e-24));
}

// Clipped active-frame Segmental SNR in [-10, +35 dB]
[[nodiscard]] inline double compute_segsnr_db(std::span<const float> clean, std::span<const float> test,
                                              std::size_t frame_len = 160U, double active_rms_floor = 1e-3) noexcept {
    const std::size_t n = std::min(clean.size(), test.size());
    double snr_sum = 0.0;
    std::size_t active_frames = 0U;
    for (std::size_t off = 0U; off + frame_len <= n; off += frame_len) {
        double p_s = 0.0;
        double p_e = 0.0;
        for (std::size_t i = 0U; i < frame_len; ++i) {
            const double s = static_cast<double>(clean[off + i]);
            const double err = static_cast<double>(test[off + i]) - s;
            p_s += s * s;
            p_e += err * err;
        }
        if (std::sqrt(p_s / static_cast<double>(frame_len)) < active_rms_floor) {
            continue;
        }
        const double frame_snr = 10.0 * std::log10(std::max(p_s, 1e-24) / std::max(p_e, 1e-24));
        snr_sum += std::clamp(frame_snr, -10.0, 35.0);
        ++active_frames;
    }
    return (active_frames > 0U) ? (snr_sum / static_cast<double>(active_frames)) : 0.0;
}

// Log-Spectral Distance (LSD) in dB between clean and processed power spectra
[[nodiscard]] inline double compute_lsd_db(std::span<const float> clean_power, std::span<const float> est_power,
                                           double floor_p = 1e-12) noexcept {
    const std::size_t k = std::min(clean_power.size(), est_power.size());
    if (k == 0U) {
        return 0.0;
    }
    double sq_sum = 0.0;
    for (std::size_t i = 0U; i < k; ++i) {
        const double d = 10.0 * std::log10(std::max(static_cast<double>(clean_power[i]), floor_p) /
                                           std::max(static_cast<double>(est_power[i]), floor_p));
        sq_sum += d * d;
    }
    return std::sqrt(sq_sum / static_cast<double>(k));
}

// Coherent-bin THD+N (dB): requires integer cycles in frame (`f0 * N / fs` integer) for zero leakage
[[nodiscard]] inline double compute_coherent_thdn_db(std::span<const float> sig, double fs, double f0_hz) noexcept {
    const std::size_t n = sig.size();
    if (n == 0U) {
        return 0.0;
    }
    constexpr double kTwoPi = 2.0 * std::numbers::pi_v<double>;
    const double omega = kTwoPi * f0_hz / fs;
    double mean = 0.0;
    for (float s : sig) mean += static_cast<double>(s);
    mean /= static_cast<double>(n);

    double re = 0.0;
    double im = 0.0;
    double total_ac = 0.0;
    for (std::size_t i = 0U; i < n; ++i) {
        const double x = static_cast<double>(sig[i]) - mean;
        total_ac += x * x;
        re += x * std::cos(omega * static_cast<double>(i));
        im += x * std::sin(omega * static_cast<double>(i));
    }
    // Parseval power of fundamental sinusoid projected onto orthonormal cos/sin basis: 2*(re^2 + im^2)/N
    const double fund_power = 2.0 * (re * re + im * im) / static_cast<double>(n);
    const double residual_power = std::max(total_ac - fund_power, 1e-24);
    return 10.0 * std::log10(residual_power / std::max(fund_power, 1e-24));
}

// STFT Constant Overlap-Add (COLA) interior flatness error (expect < 1e-6 for valid periodic Hann)
[[nodiscard]] inline double compute_cola_max_error(std::span<const float> win, std::size_t hop) {
    const std::size_t N = win.size();
    if (N == 0U || hop == 0U || hop > N) {
        return 1.0;
    }
    const std::size_t num_frames = (N / hop) * 4U + 4U;
    const std::size_t total_len = (num_frames - 1U) * hop + N;
    std::vector<double> acc(total_len, 0.0);
    for (std::size_t m = 0U; m < num_frames; ++m) {
        const std::size_t off = m * hop;
        for (std::size_t i = 0U; i < N; ++i) {
            acc[off + i] += static_cast<double>(win[i]);
        }
    }
    // Measure ripple strictly in steady-state interior [N .. total_len - N)
    const double ref = acc[N];
    double max_err = 0.0;
    for (std::size_t i = N; i + N < total_len; ++i) {
        max_err = std::max(max_err, std::abs(acc[i] - ref));
    }
    return max_err;
}

} // namespace audio::verify
```
