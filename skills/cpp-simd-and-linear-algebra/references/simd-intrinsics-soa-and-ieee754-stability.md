# Cross-Platform SIMD (`NEON` / `AVX2`), SoA Layout & IEEE 754 Stability

## 1. Memory Layout (`AoS` vs. `SoA`) & Auto-Vectorization Contracts

### Why Array-of-Structs (`AoS`) Stalls SIMD Units
In `struct ParticleAoS { float x, y, z; };`, adjacent `x` coordinates sit **12 bytes apart** (stride 3). Loading 8 `x` values into an AVX2 `ymm` register forces slow `vpgatherdd` or 3 vector loads + cross-lane permutes, wasting up to 66% of memory bandwidth when a kernel only touches `x` and `y`!

```cpp
#include <cstddef>
#include <memory>

// GOOD: Structure-of-Arrays (SoA) aligned to 64-byte cache lines & AVX-512/AVX2/NEON boundaries
template <std::size_t Capacity>
struct ParticlesSoA {
    static_assert(Capacity % 16 == 0, "Pad SoA capacity to SIMD lane multiple (16 floats = 64B)");
    alignas(64) float x[Capacity];
    alignas(64) float y[Capacity];
    alignas(64) float z[Capacity];
    alignas(64) float vx[Capacity];
    alignas(64) float vy[Capacity];
    alignas(64) float vz[Capacity];
};

// Pure C++20 auto-vectorizable kernel: `__restrict` proves non-aliasing;
// `std::assume_aligned<64>` eliminates scalar prologue peel loops!
void integrate_positions(float dt,
                         const float* __restrict vx_raw,
                         float* __restrict x_raw,
                         std::size_t n) noexcept {
    const float* __restrict vx = std::assume_aligned<64>(vx_raw);
    float* __restrict x        = std::assume_aligned<64>(x_raw);

    for (std::size_t i = 0; i < n; ++i) {
        x[i] += dt * vx[i]; // Emits tight unrolled vfmaq_f32 / vfmadd213ps loop at -O3!
    }
}
```
*Verification tip:* Pass `-Rpass=loop-vectorize -Rpass-missed=loop-vectorize` on Clang (`-fopt-info-vec-optimized` on GCC) to verify that hot inner loops vectorize instead of silently falling back to scalar code due to pointer aliasing or loop-carried dependencies.

---

## 2. Explicit Cross-Platform SIMD Intrinsics (`<arm_neon.h>` & `<immintrin.h>`)

| Operation (`float32`) | ARM64 NEON (`128-bit`, 4 lanes) | x86_64 AVX2 + FMA (`256-bit`, 8 lanes) |
| :--- | :--- | :--- |
| Vector register type | `float32x4_t` | `__m256` |
| Broadcast scalar `a` | `vdupq_n_f32(a)` | `_mm256_set1_ps(a)` |
| Aligned load / store | `vld1q_f32(p)` / `vst1q_f32(p, v)` | `_mm256_load_ps(p)` / `_mm256_store_ps(p, v)` |
| Unaligned load / store | `vld1q_f32(p)` / `vst1q_f32(p, v)` | `_mm256_loadu_ps(p)` / `_mm256_storeu_ps(p, v)` |
| Fused multiply-add ($c + a \cdot b$) | **`vfmaq_f32(c, a, b)`** (*accum first!*) | **`_mm256_fmadd_ps(a, b, c)`** (*accum last!*) |
| Horizontal sum across lanes | `vaddvq_f32(v)` (single AArch64 `faddp` tree) | Extract high `128b` (`_mm256_extractf128_ps`) + `_mm_add_ps` + shuffles |

> **Critical argument-order & x86 transition gotchas:**
> 1. **NEON `vfmaq_f32(acc, a, b)`** takes the **accumulator first** (`acc + a * b`), whereas **AVX2 `_mm256_fmadd_ps(a, b, acc)`** takes the **accumulator third** (`a * b + acc`)! Mixing them up silently computes the wrong formula.
> 2. **Avoid `vmlaq_f32` on NEON:** `vmlaq_f32` performs non-fused multiply then add (two roundings); always use **`vfmaq_f32`** for IEEE 754 single-rounding FMA!
> 3. **x86 AVX-to-SSE penalty:** When compiling helper TUs with `-mavx2` that call legacy SSE code, ensure `-mavx2` / `vzeroupper` discipline is consistent so dirty upper `ymm` bits don't stall SSE instructions.

### Compile-Verified SIMD FMA Dot Product & SAXPY With Scalar Cleanup Tail

```cpp
#if defined(__ARM_NEON)
#include <arm_neon.h>
#elif defined(__AVX2__)
#include <immintrin.h>
#endif

#include <cmath>
#include <cstddef>
#include <memory>

// Computes y[i] = a * x[i] + y[i] over 64-byte-aligned buffers of arbitrary length `n`
void saxpy_fma_aligned(float a,
                       const float* __restrict x_raw,
                       float* __restrict y_raw,
                       std::size_t n) noexcept {
    const float* __restrict x = std::assume_aligned<64>(x_raw);
    float* __restrict y        = std::assume_aligned<64>(y_raw);

    std::size_t i = 0;
#if defined(__ARM_NEON)
    const float32x4_t va = vdupq_n_f32(a);
    for (; i + 4 <= n; i += 4) {
        const float32x4_t vx = vld1q_f32(x + i);
        float32x4_t vy       = vld1q_f32(y + i);
        vy = vfmaq_f32(vy, va, vx); // acc = vy + va * vx
        vst1q_f32(y + i, vy);
    }
#elif defined(__AVX2__) && defined(__FMA__)
    const __m256 va = _mm256_set1_ps(a);
    for (; i + 8 <= n; i += 8) {
        const __m256 vx = _mm256_load_ps(x + i);
        __m256 vy       = _mm256_load_ps(y + i);
        vy = _mm256_fmadd_ps(va, vx, vy); // acc = va * vx + vy
        _mm256_store_ps(y + i, vy);
    }
#endif
    // Mandatory scalar tail for trailing `n % Lanes` elements!
    for (; i < n; ++i) {
        y[i] = std::fma(a, x[i], y[i]);
    }
}

// 4-accumulator unrolled SIMD dot product hiding 4-cycle FMA pipeline latency!
[[nodiscard]] float dot_f32_unaligned(const float* x, const float* y, std::size_t n) noexcept {
    std::size_t i = 0;
    float tail_sum = 0.0f;
#if defined(__ARM_NEON)
    float32x4_t acc0 = vdupq_n_f32(0.0f);
    float32x4_t acc1 = vdupq_n_f32(0.0f);
    for (; i + 8 <= n; i += 8) {
        acc0 = vfmaq_f32(acc0, vld1q_f32(x + i),     vld1q_f32(y + i));
        acc1 = vfmaq_f32(acc1, vld1q_f32(x + i + 4), vld1q_f32(y + i + 4));
    }
    tail_sum = vaddvq_f32(vaddq_f32(acc0, acc1));
#elif defined(__AVX2__) && defined(__FMA__)
    __m256 acc0 = _mm256_setzero_ps();
    for (; i + 8 <= n; i += 8) {
        acc0 = _mm256_fmadd_ps(_mm256_loadu_ps(x + i), _mm256_loadu_ps(y + i), acc0);
    }
    __m128 lo = _mm256_castps256_ps128(acc0);
    __m128 hi = _mm256_extractf128_ps(acc0, 1);
    __m128 s  = _mm_add_ps(lo, hi);
    s = _mm_hadd_ps(s, s);
    s = _mm_hadd_ps(s, s);
    tail_sum = _mm_cvtss_f32(s);
#endif
    for (; i < n; ++i) {
        tail_sum = std::fma(x[i], y[i], tail_sum);
    }
    return tail_sum;
}
```
*Note on C++26 `std::simd` (`<simd>`):* Where portable SIMD abstractions are desired today before full C++26 `<simd>` deployment, libraries such as `eve`, `highway` (`hwy`), or `xsimd` provide lane-agnostic wrappers over the exact intrinsics above.

---

## 3. IEEE 754 Floating-Point Stability & `-ffast-math` Hazards

| Compiler Flag | What It Does | Safe in Numerical / Solver Code? |
| :--- | :--- | :--- |
| **`-ffp-contract=fast`** | Fuses `a * b + c` into single-rounding hardware FMA | **Yes** (faster *and* lower rounding error!) |
| **`-fno-math-errno`** | Prevents `std::sqrt`/`std::log` from touching thread-local `errno` | **Yes** (enables vectorizing `<cmath>` calls) |
| **`-ffinite-math-only`** (inside `-ffast-math`) | Assumes `NaN` and `Inf` never exist; `std::isnan(x)` compiles to `false`! | **NO** — silently passes corrupted `NaN` solver outputs! |
| **`-fassociative-math`** (inside `-ffast-math`) | Reassociates `(a + b) - a` to `b` | **NO** — reduces Kahan/Neumaier compensation `comp` to `0.0`! |

### Neumaier Compensated Summation & Hybrid `atol` / `rtol` Tolerance

Standard Kahan summation fails when the next summand `v` is much larger in magnitude than the running `sum` (e.g., `[1.0, 1e100, 1.0, -1e100]` yields `0.0` instead of `2.0`!). **Neumaier's improvement** handles both relative magnitudes in $O(n)$ time with $O(\varepsilon_{\text{mach}})$ error independent of $n$:

```cpp
#include <algorithm>
#include <cmath>
#include <span>

// Compile WITHOUT -fassociative-math / -ffast-math!
[[nodiscard]] inline double neumaier_sum(std::span<const double> vals) noexcept {
    double sum  = 0.0;
    double comp = 0.0; // Running compensation for lost low-order bits
    for (double v : vals) {
        const double t = sum + v;
        if (std::abs(sum) >= std::abs(v)) {
            comp += (sum - t) + v; // Low-order bits of `v` were lost
        } else {
            comp += (v - t) + sum; // Low-order bits of `sum` were lost
        }
        sum = t;
    }
    return sum + comp;
}

// Combined absolute + relative tolerance: |a - b| <= atol + rtol * max(|a|, |b|)
// Pure relative check fails near 0.0; pure absolute check fails for |a| ~ 1e9!
[[nodiscard]] inline bool approx_equal(double a, double b,
                                       double rtol = 1e-12,
                                       double atol = 1e-15) noexcept {
    if (std::isnan(a) || std::isnan(b)) return false;
    if (a == b) return true; // Exact match & same-sign infinity (+Inf == +Inf)
    if (std::isinf(a) || std::isinf(b)) return false;
    return std::abs(a - b) <= (atol + rtol * std::max(std::abs(a), std::abs(b)));
}
```
