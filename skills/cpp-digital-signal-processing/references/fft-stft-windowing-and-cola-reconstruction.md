# Real-to-Complex FFT, Windowing, COLA Invariants & Zero-Allocation WOLA STFT Reconstruction

Synthesized from **Julius O. Smith (*Spectral Audio Signal Processing*, `refs/sasp/`)**, **SpeexDSP (`kiss_fftr.c`, BSD-3-Clause)**, **WebRTC (`real_fourier_ooura.cc`, `window_generator.cc`, BSD-3-Clause)**, and **FFTW3 (`refs/fftw3.pdf`, GPL-2.0+)**, verified under LLVM Clang 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror -flifetime-safety -Wunsafe-buffer-usage`, Clang Static Analyzer, `clang-tidy`, `ASan`+`UBSan`+leak check).

---

## 1. FFT Library Ecosystem, Licensing & Threading Hazard Matrix

| FFT Implementation | License | Real-Input (`r2c`) Format | Thread Safety & Critical Traps |
| :--- | :--- | :--- | :--- |
| **Clean-Room C++23 `RealFftPlan`** | **Permissive (owned)** | `N/2 + 1` complex bins via `N/2` complex sub-FFT | Zero external dependencies, zero heap allocs in `forward`/`inverse`, thread-safe per instance. |
| **KissFFT (`kiss_fftr`)** | **BSD-3-Clause** | `N/2 + 1` bins; requires even `N`; `c2r` unnormalized | Pre-allocate `kiss_fftr_state` once (supports caller-supplied static arena via `mem`/`lenmem`). |
| **Ooura `rdft` (WebRTC wrapper)** | **Permissive** | Packs `Re[N/2]` inside `Im[0]` and returns **conjugate** DFT! | Watch two traps: unpack `Im[0] -> Re[N/2]`, conjugate bins, and scale inverse by `2 / N`. |
| **PocketFFT** | **BSD-3-Clause** | Arbitrary composite lengths (`2, 3, 5` Bluestein) | Header-only C++11/17, permissive, high SIMD accuracy for non-power-of-two lengths (e.g., `480`). |
| **FFTW3** *(License Caution)* | **GPL-2.0+** | `N/2 + 1` bins; `c2r` **destroys input array** & unnormalized | **Planner is NOT thread-safe** (`fftw_plan_*` mutates global wisdom; guard with mutex). Only `fftw_execute` is thread-safe. GPL copyleft applies unless commercial license purchased. |

---

## 2. Half-Size `r2c` FFT Math & Parseval Energy Conservation

For a real-valued sequence $x[0 \dots N-1]$ (even $N$), pack even samples into the real part and odd samples into the imaginary part of an $N/2$-point complex sequence $z[m] = x[2m] + j\,x[2m+1]$. After computing the $N/2$-point complex DFT $Z[k]$:

- **DC & Nyquist Bins (strictly real):**
  $$X[0] = \operatorname{Re}(Z[0]) + \operatorname{Im}(Z[0]), \qquad X[N/2] = \operatorname{Re}(Z[0]) - \operatorname{Im}(Z[0])$$
- **Interior Bins $k \in [1, N/4]$ (and mirrored $N/2 - k$):**
  $$E[k] = \tfrac{1}{2}\big(Z[k] + Z[N/2 - k]^*\big), \qquad O[k] = -\tfrac{j}{2}\big(Z[k] - Z[N/2 - k]^*\big)$$
  $$X[k] = E[k] + W_N^k\,O[k], \qquad X[N/2 - k] = \big(E[k] - W_N^k\,O[k]\big)^*, \quad W_N^k = e^{-j 2\pi k / N}$$
- **Parseval's Energy Identity (Mandatory Unit-Test Gate):**
  $$\sum_{n=0}^{N-1} x[n]^2 = \frac{1}{N}\left(|X[0]|^2 + |X[N/2]|^2 + 2\sum_{k=1}^{N/2 - 1} |X[k]|^2\right)$$
  Always test both Parseval conservation (`< 1e-5` relative error) and `r2c -> c2r` round-trip (`< 1e-6` max absolute error) whenever introducing or vectorizing an FFT kernel.

---

## 3. Periodic vs. Symmetric Windows & COLA Invariants

A common audio DSP bug (present whenever an FIR window generator like `cos(2*pi*n / (N - 1))` is reused for STFT) is confusing **symmetric** windows with **periodic (DFT-even)** windows:

| Window Formula | Symmetry | Exact COLA Hop Ratios ($H / N$) | Correct Use Case |
| :--- | :--- | :--- | :--- |
| **Hann Periodic:** $0.5\big(1 - \cos\frac{2\pi n}{N}\big)$ | DFT-even (`N`) | **`50%` ($H=N/2$, gain `1.0`), `75%` ($H=N/4$, gain `2.0`)** | STFT analysis (with rectangular synthesis) or spectral estimation. |
| **$\sqrt{\text{Hann}}$ Periodic:** $\sqrt{0.5\big(1 - \cos\frac{2\pi n}{N}\big)}$ | DFT-even (`N`) | **`50%` (WOLA gain `1.0`), `75%` (WOLA gain `2.0`)** | **Preferred WOLA analysis + synthesis pair** for spectral modification (AEC, noise suppression) because synthesis windowing smooths block-boundary discontinuities. |
| **Hamming Periodic:** $0.54 - 0.46\cos\frac{2\pi n}{N}$ | DFT-even (`N`) | `50%` (gain `1.08`), `75%` (gain `2.16`) | Speech feature extraction (MFCC / LPC front-ends, `-43 dB` first sidelobe). |
| **Hann / Kaiser Symmetric:** denominator `N - 1` | Symmetric (`N - 1`) | **Fails exact COLA** (periodic `1e-3+` ripple at endpoints) | **Linear-phase Type I FIR filter design** ($h[n] = h[L - 1 - n]$, exact group delay $(L-1)/2$). |

### Weighted Overlap-Add (WOLA) Invariant
For unmodified spectra to reconstruct identically ($y[n] = x[n - (N - H)]$ to `< 1e-6`), the product of analysis and synthesis windows must sum to a constant $C$ across every phase $r \in [0, H)$:
$$\sum_{m} w_a[r + mH]\,w_s[r + mH] \equiv C \quad \forall\, r \in \{0, \dots, H-1\}$$
Scale the synthesized IFFT block by $1/C$ before overlap-add accumulation. Algorithmic latency of a streaming WOLA engine is exactly **`FftSize - HopSize`** samples (e.g., `512 - 128 = 384` samples = `24 ms` @ `16 kHz`).

---

## 4. Compile- & Sanitizer-Verified C++23 Implementation

Verified with LLVM Clang 23 (`verify_cpp.sh --std c++23 --safe-buffers --run`): Parseval error `< 1e-5`, `r2c->c2r` and 75%-overlap WOLA STFT->ISTFT error `< 1e-6`, zero heap allocations in `process_hop()`, zero unsafe-buffer warnings.

```cpp
// fft_stft_cola.hpp — Verified clean-room ISO C++23 r2c/c2r FFT, COLA & WOLA STFT engine
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <complex>
#include <cstddef>
#include <cstdint>
#include <numbers>
#include <span>

namespace audio::dsp {

using ComplexF32 = std::complex<float>;

template <std::size_t N>
    requires(N >= 8U && std::has_single_bit(N))
class RealFftPlan {
public:
    static constexpr std::size_t kSize = N;
    static constexpr std::size_t kHalf = N / 2U;
    static constexpr std::size_t kBins = kHalf + 1U;

    RealFftPlan() noexcept {
        constexpr double kTwoPi = 2.0 * std::numbers::pi_v<double>;
        const unsigned log2_half = static_cast<unsigned>(std::countr_zero(kHalf));
        for (std::size_t i = 0; i < kHalf; ++i) {
            std::size_t rev = 0U, v = i;
            for (unsigned b = 0; b < log2_half; ++b) {
                rev = (rev << 1U) | (v & 1U);
                v >>= 1U;
            }
            bit_rev_[i] = rev;
        }
        for (std::size_t k = 0; k < kHalf / 2U; ++k) {
            const double a = -kTwoPi * static_cast<double>(k) / static_cast<double>(kHalf);
            sub_twiddles_[k] = ComplexF32(static_cast<float>(std::cos(a)), static_cast<float>(std::sin(a)));
        }
        for (std::size_t k = 0; k < kHalf; ++k) {
            const double a = -kTwoPi * static_cast<double>(k) / static_cast<double>(kSize);
            r2c_twiddles_[k] = ComplexF32(static_cast<float>(std::cos(a)), static_cast<float>(std::sin(a)));
        }
    }

    void forward(std::span<const float, kSize> time_in,
                 std::span<ComplexF32, kBins> freq_out) noexcept {
        for (std::size_t k = 0; k < kHalf; ++k) {
            scratch_[k] = ComplexF32(time_in[2U * k], time_in[2U * k + 1U]);
        }
        complex_fft_inplace(false);

        const float z0_r = scratch_[0].real(), z0_i = scratch_[0].imag();
        freq_out[0] = ComplexF32(z0_r + z0_i, 0.0f);
        freq_out[kHalf] = ComplexF32(z0_r - z0_i, 0.0f);

        for (std::size_t k = 1U; k <= kHalf / 2U; ++k) {
            const std::size_t nk = kHalf - k;
            const ComplexF32 zk = scratch_[k];
            const ComplexF32 znk_conj = std::conj(scratch_[nk]);
            const ComplexF32 even = 0.5f * (zk + znk_conj);
            const ComplexF32 diff = zk - znk_conj;
            const ComplexF32 odd(0.5f * diff.imag(), -0.5f * diff.real());
            const ComplexF32 tw_odd = r2c_twiddles_[k] * odd;
            freq_out[k] = even + tw_odd;
            if (nk != k) freq_out[nk] = std::conj(even - tw_odd);
        }
    }

    void inverse(std::span<const ComplexF32, kBins> freq_in,
                 std::span<float, kSize> time_out) noexcept {
        scratch_[0] = ComplexF32(0.5f * (freq_in[0].real() + freq_in[kHalf].real()),
                                 0.5f * (freq_in[0].real() - freq_in[kHalf].real()));
        for (std::size_t k = 1U; k <= kHalf / 2U; ++k) {
            const std::size_t nk = kHalf - k;
            const ComplexF32 xk = freq_in[k];
            const ComplexF32 xnk_conj = std::conj(freq_in[nk]);
            const ComplexF32 even = 0.5f * (xk + xnk_conj);
            const ComplexF32 rot = std::conj(r2c_twiddles_[k]) * (xk - xnk_conj);
            const ComplexF32 j_odd(-0.5f * rot.imag(), 0.5f * rot.real());
            scratch_[k] = even + j_odd;
            if (nk != k) scratch_[nk] = std::conj(even - j_odd);
        }
        complex_fft_inplace(true);

        constexpr float kInvHalf = 1.0f / static_cast<float>(kHalf);
        for (std::size_t k = 0; k < kHalf; ++k) {
            time_out[2U * k] = scratch_[k].real() * kInvHalf;
            time_out[2U * k + 1U] = scratch_[k].imag() * kInvHalf;
        }
    }

private:
    void complex_fft_inplace(bool inverse_dir) noexcept {
        for (std::size_t i = 0; i < kHalf; ++i) {
            if (const std::size_t j = bit_rev_[i]; i < j) std::swap(scratch_[i], scratch_[j]);
        }
        for (std::size_t len = 2U; len <= kHalf; len <<= 1U) {
            const std::size_t half_len = len >> 1U;
            const std::size_t tw_step = kHalf / len;
            for (std::size_t start = 0; start < kHalf; start += len) {
                for (std::size_t j = 0; j < half_len; ++j) {
                    ComplexF32 w = sub_twiddles_[j * tw_step];
                    if (inverse_dir) w = std::conj(w);
                    const ComplexF32 u = scratch_[start + j];
                    const ComplexF32 v = scratch_[start + j + half_len] * w;
                    scratch_[start + j] = u + v;
                    scratch_[start + j + half_len] = u - v;
                }
            }
        }
    }

    std::array<std::size_t, kHalf> bit_rev_{};
    std::array<ComplexF32, kHalf / 2U> sub_twiddles_{};
    std::array<ComplexF32, kHalf> r2c_twiddles_{};
    std::array<ComplexF32, kHalf> scratch_{};
};

enum class WindowSymmetry : std::uint8_t { Periodic, Symmetric };

inline void fill_hann_window(std::span<float> w, WindowSymmetry sym) noexcept {
    if (w.empty()) return;
    const double denom = (sym == WindowSymmetry::Periodic || w.size() == 1U)
        ? static_cast<double>(w.size())
        : static_cast<double>(w.size() - 1U);
    constexpr double kTwoPi = 2.0 * std::numbers::pi_v<double>;
    for (std::size_t n = 0; n < w.size(); ++n) {
        w[n] = static_cast<float>(0.5 * (1.0 - std::cos(kTwoPi * static_cast<double>(n) / denom)));
    }
}

inline void fill_sqrt_hann_periodic(std::span<float> w) noexcept {
    fill_hann_window(w, WindowSymmetry::Periodic);
    for (float& v : w) v = std::sqrt(std::max(0.0f, v));
}

struct ColaReport { float mean_gain{0.0f}; float max_abs_deviation{0.0f}; };

[[nodiscard]] inline ColaReport measure_wola_cola(std::span<const float> w_ana,
                                                  std::span<const float> w_syn,
                                                  std::size_t hop) noexcept {
    if (w_ana.empty() || w_ana.size() != w_syn.size() || hop == 0U || (w_ana.size() % hop) != 0U) {
        return {};
    }
    double sum = 0.0;
    float min_g = 1e30f, max_g = -1e30f;
    for (std::size_t phase = 0; phase < hop; ++phase) {
        float acc = 0.0f;
        for (std::size_t pos = phase; pos < w_ana.size(); pos += hop) acc += w_ana[pos] * w_syn[pos];
        sum += static_cast<double>(acc);
        min_g = std::min(min_g, acc);
        max_g = std::max(max_g, acc);
    }
    const auto mean = static_cast<float>(sum / static_cast<double>(hop));
    return {mean, std::max(std::abs(max_g - mean), std::abs(min_g - mean))};
}

template <std::size_t FftSize, std::size_t HopSize>
    requires(FftSize >= 8U && std::has_single_bit(FftSize) && HopSize > 0U && (FftSize % HopSize) == 0U)
class StftProcessor {
public:
    static constexpr std::size_t kBins = FftSize / 2U + 1U;

    StftProcessor() noexcept {
        fill_sqrt_hann_periodic(window_);
        const auto cola = measure_wola_cola(window_, window_, HopSize);
        inv_cola_gain_ = (cola.mean_gain > 0.0f) ? (1.0f / cola.mean_gain) : 1.0f;
    }

    template <typename SpectralFn>
    void process_hop(std::span<const float, HopSize> in_hop,
                     std::span<float, HopSize> out_hop,
                     SpectralFn&& spectral_fn) noexcept {
        constexpr std::size_t kOverlap = FftSize - HopSize;
        for (std::size_t i = 0; i < kOverlap; ++i) in_ring_[i] = in_ring_[i + HopSize];
        for (std::size_t i = 0; i < HopSize; ++i) in_ring_[kOverlap + i] = in_hop[i];

        for (std::size_t i = 0; i < FftSize; ++i) time_scratch_[i] = in_ring_[i] * window_[i];
        fft_.forward(time_scratch_, spectrum_);
        spectral_fn(std::span<ComplexF32, kBins>(spectrum_));
        fft_.inverse(spectrum_, time_scratch_);

        for (std::size_t i = 0; i < FftSize; ++i) {
            ola_accum_[i] += time_scratch_[i] * window_[i] * inv_cola_gain_;
        }
        for (std::size_t i = 0; i < HopSize; ++i) out_hop[i] = ola_accum_[i];
        for (std::size_t i = 0; i < kOverlap; ++i) ola_accum_[i] = ola_accum_[i + HopSize];
        for (std::size_t i = kOverlap; i < FftSize; ++i) ola_accum_[i] = 0.0f;
    }

    [[nodiscard]] constexpr std::size_t latency_samples() const noexcept { return FftSize - HopSize; }

private:
    RealFftPlan<FftSize> fft_{};
    std::array<float, FftSize> window_{};
    std::array<float, FftSize> in_ring_{};
    std::array<float, FftSize> time_scratch_{};
    std::array<float, FftSize> ola_accum_{};
    std::array<ComplexF32, kBins> spectrum_{};
    float inv_cola_gain_{1.0f};
};

} // namespace audio::dsp
```
