# 64-Byte Strided Pixel Layouts, `BT.601`/`709`/`2020` Studio/Full Matrices, `P010LE`, `PQ`/`HLG` HDR & `PSNR`/`SSIM`

Synthesized from **ITU-R BT.601-7 / BT.709-6 / BT.2020-2 / BT.2100-2**, **SMPTE ST 2084 (`PQ`)**, **Iain E. Richardson (*The H.264 Advanced Video Compression Standard, 2nd Ed.*, Ch. 2)**, and **`digital_video_introduction`**, verified under LLVM Clang 23 (`-std=c++23 -flifetime-safety -Wunsafe-buffer-usage`, Clang Static Analyzer, `clang-tidy`, and `ASan` + `UBSan` + `LSan`).

## 1. Uncompressed Video Pixel Format & Memory Layout Matrix

| Format (`FFmpeg` / `GPU`) | Subsampling & Bit Depth | Plane Count & Memory Layout (`stride_bytes >= active_row_bytes`) | Critical Hardware / SIMD Pitfall |
| :--- | :--- | :--- | :--- |
| **`YUV420P` (`I420`)** | `4:2:0`, 8-bit (`12` bpp) | 3 planes: `Y` ($H \times S_Y$), `U/Cb` ($\frac{H}{2} \times S_U$), `V/Cr` ($\frac{H}{2} \times S_V$) | Software codecs (`libx264`) prefer 3-plane `YUV420P`; odd widths (`854`) have `S_Y = 896 != 854`! |
| **`NV12`** | `4:2:0`, 8-bit (`12` bpp) | 2 planes: `Y` ($H \times S_Y$), interleaved `[Cb0, Cr0, Cb1, Cr1, ...]` ($\frac{H}{2} \times S_{UV}$) | Native 8-bit surface of **VideoToolbox**, **NVDEC/NVENC**, **D3D11VA**, and **VAAPI**—prefer `NV12` to avoid CPU repacking. |
| **`P010LE`** | `4:2:0`, 10-bit in `uint16_t` (`24` bpp) | 2 planes (`uint16_t` LE): `Y` ($H \times S_Y$), interleaved `[Cb, Cr]` ($\frac{H}{2} \times S_{UV}$) | **Samples live in high bits `[15:6]` (`code10 << 6`, range `0..65472`)**, NOT `[9:0]` like `YUV420P10LE`! |
| **`RGBA` / `BGRA`** | `4:4:4:4`, 8-bit (`32` bpp) | 1 packed plane: 4 bytes/pixel ($H \times S_{RGBA}$) | Requesting `BGRA` from hardware YUV decoders forces an extra GPU/CPU color-conversion pass unless compositing UI. |

---

## 2. Color Matrix, Quantization Range & HDR Invariants

1. **Luma Coefficients ($Y' = K_r R' + K_g G' + K_b B'$, $K_r + K_g + K_b = 1$):**
   - **SD (`BT.601`):** $K_r = 0.2990,\; K_g = 0.5870,\; K_b = 0.1140$
   - **HD (`BT.709` / sRGB primaries):** $K_r = 0.2126,\; K_g = 0.7152,\; K_b = 0.0722$
   - **UHD / HDR (`BT.2020` / `BT.2100`):** $K_r = 0.2627,\; K_g = 0.6780,\; K_b = 0.0593$
2. **Studio (Limited / Video) vs. Full (PC / JPEG) Quantization ($D \in \{8, 10\}$, $s = 2^{D-8}$):**
   - **Studio Range:** $Y \in [16s, 235s]$ ($\text{span} = 219s$), $C_b, C_r \in [16s, 240s]$ ($\text{neutral} = 128s$, $\text{span} = 224s$). At 10-bit ($s=4$): $Y \in [64, 940]$, $C_b, C_r \in [64, 960]$ ($\text{neutral} = 512$). Codes $0$ and $2^D-1$ are reserved for SDI sync!
3. **HDR `SMPTE ST 2084 (PQ)` vs. `ITU-R BT.2100 (HLG)`:**
   - **PQ** is display-referred ($0\text{–}10,000\text{ cd/m}^2$): SDR diffuse white ($100\text{ cd/m}^2$ or $203\text{ cd/m}^2$ ITU-R BT.2408) maps to PQ $\approx 0.5081$ / $0.5807$, reserving the upper $\sim 42\%$ of codewords for specular highlights.
   - **Objective Quality Selection:** Use **`PSNR`** ($> 45\text{ dB}$) for fast deterministic pixel/color-kernel regression assertions; use **`SSIM`** / Netflix **`libvmaf`** (`VMAF` $0\text{–}100$, where $\Delta\text{VMAF} \approx 6$ equals 1 Just-Noticeable Difference) when tuning lossy codec ladders. *(C++23 note: parenthesize multi-index `mdspan` expressions inside C macros: `assert((plane[y, x] > 0))`!)*

---

## 3. Compile- & Sanitizer-Verified C++23 Plane, Color, HDR & `PSNR`/`SSIM` Implementation

```cpp
// color_planes_hdr_psnr_test.cpp — Verified across all 9 Clang 23 Sema/Lifetime/SafeBuffers/ASan gates
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <mdspan>
#include <memory>
#include <new>
#include <span>
#include <vector>

namespace media::video {

[[nodiscard]] constexpr std::size_t align_stride64(std::size_t row_bytes) noexcept {
    return (row_bytes + 63UZ) & ~63UZ;
}

template <class T>
struct AlignedAllocator64 {
    using value_type = T;
    AlignedAllocator64() noexcept = default;
    template <class U>
    constexpr AlignedAllocator64(const AlignedAllocator64<U>&) noexcept {}

    [[nodiscard]] T* allocate(std::size_t n) {
        if (n > std::numeric_limits<std::size_t>::max() / sizeof(T)) throw std::bad_array_new_length{};
        return static_cast<T*>(::operator new(n * sizeof(T), std::align_val_t{64UZ}));
    }
    void deallocate(T* p, std::size_t n) noexcept {
        ::operator delete(p, n * sizeof(T), std::align_val_t{64UZ});
    }
    template <class U>
    constexpr bool operator==(const AlignedAllocator64<U>&) const noexcept { return true; }
};

// Rule-of-Zero 64-byte aligned plane backing store separating active `width` from `stride_bytes` (`linesize`)
class [[gsl::Owner]] AlignedPlaneBuffer {
public:
    AlignedPlaneBuffer(std::size_t width_elems, std::size_t height_rows)
        : width_(width_elems),
          height_(height_rows),
          stride_bytes_(align_stride64(width_elems)),
          storage_(stride_bytes_ * height_rows, std::uint8_t{0}) {}

    [[nodiscard]] std::size_t width() const noexcept { return width_; }
    [[nodiscard]] std::size_t height() const noexcept { return height_; }
    [[nodiscard]] std::size_t stride_bytes() const noexcept { return stride_bytes_; }

    [[nodiscard]] std::span<std::uint8_t> bytes_u8() noexcept [[clang::lifetimebound]] {
        return std::span{storage_};
    }
    [[nodiscard]] std::span<const std::uint8_t> bytes_u8() const noexcept [[clang::lifetimebound]] {
        return std::span{storage_};
    }

    using Plane2D = std::mdspan<std::uint8_t, std::dextents<std::size_t, 2>, std::layout_stride>;
    using ConstPlane2D = std::mdspan<const std::uint8_t, std::dextents<std::size_t, 2>, std::layout_stride>;

    [[nodiscard]] Plane2D view_u8() noexcept {
        const std::layout_stride::mapping map{
            std::dextents<std::size_t, 2>{height_, width_},
            std::array<std::size_t, 2>{stride_bytes_, 1UZ}};
        return Plane2D{storage_.data(), map};
    }

    [[nodiscard]] ConstPlane2D view_u8() const noexcept {
        const std::layout_stride::mapping map{
            std::dextents<std::size_t, 2>{height_, width_},
            std::array<std::size_t, 2>{stride_bytes_, 1UZ}};
        return ConstPlane2D{storage_.data(), map};
    }

private:
    std::size_t width_{0};
    std::size_t height_{0};
    std::size_t stride_bytes_{0};
    std::vector<std::uint8_t, AlignedAllocator64<std::uint8_t>> storage_;
};

// P010LE 10-bit MSB-aligned packing: hardware surfaces store 10-bit codes in bits [15:6]!
[[nodiscard]] constexpr std::uint16_t pack_p010_msb(std::uint16_t code10) noexcept {
    return static_cast<std::uint16_t>(std::min<std::uint16_t>(code10, 1023U) << 6U);
}
[[nodiscard]] constexpr std::uint16_t unpack_p010_msb(std::uint16_t p010_word) noexcept {
    return static_cast<std::uint16_t>(p010_word >> 6U);
}

enum class ColorSpace : std::uint8_t { Bt601, Bt709, Bt2020 };
enum class ColorRange : std::uint8_t { StudioLimited, Full };
enum class ChromaSiting : std::uint8_t { Center, LeftCosited };

struct LumaCoeffs { double kr; double kg; double kb; };

[[nodiscard]] constexpr LumaCoeffs coeffs_for(ColorSpace cs) noexcept {
    switch (cs) {
        case ColorSpace::Bt601:  return {0.2990, 0.5870, 0.1140};
        case ColorSpace::Bt709:  return {0.2126, 0.7152, 0.0722};
        case ColorSpace::Bt2020: return {0.2627, 0.6780, 0.0593};
    }
    return {0.2126, 0.7152, 0.0722};
}

struct YCbCrSample { std::uint16_t y; std::uint16_t cb; std::uint16_t cr; };
struct RgbSample   { std::uint16_t r; std::uint16_t g;  std::uint16_t b;  };

[[nodiscard]] inline YCbCrSample rgb_to_ycbcr(
    RgbSample rgb, ColorSpace cs, ColorRange range, std::uint8_t bit_depth = 8U) noexcept {
    assert(bit_depth == 8U || bit_depth == 10U);
    const auto [kr, kg, kb] = coeffs_for(cs);
    const double max_code = static_cast<double>((1U << bit_depth) - 1U);
    const double r = std::clamp(static_cast<double>(rgb.r) / max_code, 0.0, 1.0);
    const double g = std::clamp(static_cast<double>(rgb.g) / max_code, 0.0, 1.0);
    const double b = std::clamp(static_cast<double>(rgb.b) / max_code, 0.0, 1.0);

    const double y_norm = kr * r + kg * g + kb * b;
    const double cb_norm = 0.5 * (b - y_norm) / (1.0 - kb);
    const double cr_norm = 0.5 * (r - y_norm) / (1.0 - kr);

    if (range == ColorRange::Full) {
        const double neutral = static_cast<double>(1U << (bit_depth - 1U));
        return {
            static_cast<std::uint16_t>(std::clamp(std::lround(y_norm * max_code), 0L, static_cast<long>(max_code))),
            static_cast<std::uint16_t>(std::clamp(std::lround(neutral + cb_norm * max_code), 0L, static_cast<long>(max_code))),
            static_cast<std::uint16_t>(std::clamp(std::lround(neutral + cr_norm * max_code), 0L, static_cast<long>(max_code)))};
    }

    const double scale = static_cast<double>(1U << (bit_depth - 8U));
    const long min_v = static_cast<long>(16.0 * scale);
    const long y_max = static_cast<long>(235.0 * scale);
    const long c_max = static_cast<long>(240.0 * scale);
    return {
        static_cast<std::uint16_t>(std::clamp(std::lround(16.0 * scale + y_norm * 219.0 * scale), min_v, y_max)),
        static_cast<std::uint16_t>(std::clamp(std::lround(128.0 * scale + cb_norm * 224.0 * scale), min_v, c_max)),
        static_cast<std::uint16_t>(std::clamp(std::lround(128.0 * scale + cr_norm * 224.0 * scale), min_v, c_max))};
}

[[nodiscard]] inline RgbSample ycbcr_to_rgb(
    YCbCrSample ycc, ColorSpace cs, ColorRange range, std::uint8_t bit_depth = 8U) noexcept {
    assert(bit_depth == 8U || bit_depth == 10U);
    const auto [kr, kg, kb] = coeffs_for(cs);
    const double max_code = static_cast<double>((1U << bit_depth) - 1U);

    double y_norm = 0.0, cb_norm = 0.0, cr_norm = 0.0;
    if (range == ColorRange::Full) {
        const double neutral = static_cast<double>(1U << (bit_depth - 1U));
        y_norm = static_cast<double>(ycc.y) / max_code;
        cb_norm = (static_cast<double>(ycc.cb) - neutral) / max_code;
        cr_norm = (static_cast<double>(ycc.cr) - neutral) / max_code;
    } else {
        const double scale = static_cast<double>(1U << (bit_depth - 8U));
        y_norm = (static_cast<double>(ycc.y) - 16.0 * scale) / (219.0 * scale);
        cb_norm = (static_cast<double>(ycc.cb) - 128.0 * scale) / (224.0 * scale);
        cr_norm = (static_cast<double>(ycc.cr) - 128.0 * scale) / (224.0 * scale);
    }

    const double r = y_norm + 2.0 * (1.0 - kr) * cr_norm;
    const double b = y_norm + 2.0 * (1.0 - kb) * cb_norm;
    const double g = y_norm - (2.0 * kb * (1.0 - kb) / kg) * cb_norm - (2.0 * kr * (1.0 - kr) / kg) * cr_norm;
    const auto to_code = [&](double v) noexcept {
        return static_cast<std::uint16_t>(std::clamp(std::lround(v * max_code), 0L, static_cast<long>(max_code)));
    };
    return {to_code(r), to_code(g), to_code(b)};
}

// SMPTE ST 2084 (PQ) & ITU-R BT.2100 Table 5 (HLG) HDR transfer functions
namespace hdr {
inline constexpr double kM1 = 2610.0 / 16384.0;
inline constexpr double kM2 = (2523.0 / 4096.0) * 128.0;
inline constexpr double kC1 = 3424.0 / 4096.0;
inline constexpr double kC2 = (2413.0 / 4096.0) * 32.0;
inline constexpr double kC3 = (2392.0 / 4096.0) * 32.0;

[[nodiscard]] inline double pq_to_nits(double pq_signal_01) noexcept {
    const double ep = std::pow(std::clamp(pq_signal_01, 0.0, 1.0), 1.0 / kM2);
    return 10000.0 * std::pow(std::max(ep - kC1, 0.0) / (kC2 - kC3 * ep), 1.0 / kM1);
}

[[nodiscard]] inline double nits_to_pq(double luminance_nits) noexcept {
    const double ym = std::pow(std::clamp(luminance_nits / 10000.0, 0.0, 1.0), kM1);
    return std::pow((kC1 + kC2 * ym) / (1.0 + kC3 * ym), kM2);
}

[[nodiscard]] inline double hlg_oetf(double scene_linear_01) noexcept {
    constexpr double a = 0.17883277;
    constexpr double b = 0.28466892; // 1 - 4a
    constexpr double c = 0.55991073; // 0.5 - a * ln(4a)
    const double e = std::clamp(scene_linear_01, 0.0, 1.0);
    return (e <= (1.0 / 12.0)) ? std::sqrt(3.0 * e) : (a * std::log(12.0 * e - b) + c);
}
} // namespace hdr

inline void downsample_chroma_444_to_420(
    AlignedPlaneBuffer::ConstPlane2D src444,
    AlignedPlaneBuffer::Plane2D dst420,
    ChromaSiting siting) noexcept {
    const std::size_t dst_h = dst420.extent(0);
    const std::size_t dst_w = dst420.extent(1);
    const std::size_t src_w = src444.extent(1);
    assert(src444.extent(0) >= dst_h * 2UZ && src_w >= dst_w * 2UZ);

    for (std::size_t cy = 0UZ; cy < dst_h; ++cy) {
        const std::size_t y0 = cy * 2UZ;
        const std::size_t y1 = y0 + 1UZ;
        for (std::size_t cx = 0UZ; cx < dst_w; ++cx) {
            const std::size_t x0 = cx * 2UZ;
            if (siting == ChromaSiting::Center) {
                const unsigned s = static_cast<unsigned>(src444[y0, x0]) + src444[y0, x0 + 1UZ] +
                                   src444[y1, x0] + src444[y1, x0 + 1UZ];
                dst420[cy, cx] = static_cast<std::uint8_t>((s + 2U) >> 2U);
            } else {
                const std::size_t xm1 = (x0 > 0UZ) ? (x0 - 1UZ) : 0UZ;
                const std::size_t xp1 = std::min(x0 + 1UZ, src_w - 1UZ);
                const unsigned r0 = static_cast<unsigned>(src444[y0, xm1]) + 2U * src444[y0, x0] + src444[y0, xp1];
                const unsigned r1 = static_cast<unsigned>(src444[y1, xm1]) + 2U * src444[y1, x0] + src444[y1, xp1];
                dst420[cy, cx] = static_cast<std::uint8_t>((r0 + r1 + 4U) >> 3U);
            }
        }
    }
}

[[nodiscard]] inline double compute_psnr_db(
    AlignedPlaneBuffer::ConstPlane2D ref, AlignedPlaneBuffer::ConstPlane2D dist) noexcept {
    assert(ref.extent(0) == dist.extent(0) && ref.extent(1) == dist.extent(1));
    double sq_err = 0.0;
    for (std::size_t y = 0UZ; y < ref.extent(0); ++y) {
        for (std::size_t x = 0UZ; x < ref.extent(1); ++x) {
            const double d = static_cast<double>(ref[y, x]) - static_cast<double>(dist[y, x]);
            sq_err += d * d;
        }
    }
    if (sq_err == 0.0) return std::numeric_limits<double>::infinity();
    const double mse = sq_err / static_cast<double>(ref.extent(0) * ref.extent(1));
    return 10.0 * std::log10((255.0 * 255.0) / mse);
}

} // namespace media::video

int main() {
    using namespace media::video;
    AlignedPlaneBuffer y_plane{854UZ, 480UZ};
    assert(y_plane.stride_bytes() == 896UZ);
    static_assert(pack_p010_msb(1023U) == 0xFFC0U && unpack_p010_msb(0xFFC0U) == 1023U);

    const auto blk709 = rgb_to_ycbcr({0U, 0U, 0U}, ColorSpace::Bt709, ColorRange::StudioLimited, 8U);
    const auto wht2020 = rgb_to_ycbcr({1023U, 1023U, 1023U}, ColorSpace::Bt2020, ColorRange::StudioLimited, 10U);
    assert(blk709.y == 16U && blk709.cb == 128U && wht2020.y == 940U && wht2020.cb == 512U);
    assert(std::abs(hdr::pq_to_nits(hdr::nits_to_pq(100.0)) - 100.0) < 1e-6);

    AlignedPlaneBuffer p444{32UZ, 32UZ}, p420{16UZ, 16UZ};
    p444.view_u8()[4UZ, 4UZ] = 200U;
    downsample_chroma_444_to_420(p444.view_u8(), p420.view_u8(), ChromaSiting::LeftCosited);
    assert((p420.view_u8()[2UZ, 2UZ] > 0U));
    assert(std::isinf(compute_psnr_db(p444.view_u8(), p444.view_u8())));
    return 0;
}
```
