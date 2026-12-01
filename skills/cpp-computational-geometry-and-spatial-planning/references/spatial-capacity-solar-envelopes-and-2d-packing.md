# Site Massing (`FAR`), 3D Solar Shadow Envelopes & `MaxRects` 2D Packing

## 1. Origin-Shifted Shoelace Moments, Setbacks & `FAR` Capacity

### Preventing Precision Loss in Shoelace Area & Centroids
Evaluating the textbook Shoelace sum $\frac{1}{2}\sum_i (x_i y_{i+1} - x_{i+1} y_i)$ directly on global UTM coordinates ($x \approx 5 \times 10^5\,\text{m},\; y \approx 5.5 \times 10^6\,\text{m}$) forms products near $2.75 \times 10^{12}$ (`binary64` unit-in-last-place $\approx 0.5\,\text{mm}^2$), wiping out 12+ digits when subtracting adjacent terms on small parcels! **Always translate vertices by `origin = pts[0]`** before summing area and first moments, then add `origin` back to the local centroid:

$$A = \frac{1}{2}\sum_{i=0}^{n-1} (x'_i y'_{i+1} - x'_{i+1} y'_i), \qquad \mathbf{c} = \mathbf{p}_0 + \frac{1}{6A}\sum_{i=0}^{n-1} (\mathbf{p}'_i + \mathbf{p}'_{i+1})(x'_i y'_{i+1} - x'_{i+1} y'_i)$$

### Zoning Envelope & `FAR` Massing Equations
Given total parcel area $A_{\text{parcel}}$, net buildable area after inward boundary setbacks and easement exclusions $A_{\text{setback}}$, maximum lot coverage $\kappa_{\max} \in (0, 1]$, Floor Area Ratio limit $\text{FAR}_{\max}$, and height cap $F_{\max}$ floors:
- **Permissible floorplate:** $A_{\text{fp}} = \min(A_{\text{setback}},\, \kappa_{\max} A_{\text{parcel}})$
- **Permissible floor count & Gross/Net Floor Area:** $F = \min\!\left(F_{\max},\, \lfloor \text{FAR}_{\max} A_{\text{parcel}} / A_{\text{fp}} \rfloor\right)$, $\text{GFA} = F \cdot A_{\text{fp}}$, $\text{NFA} = \eta_{\text{core}} \cdot \text{GFA}$.

---

## 2. 3D Solar Shadow Projection & Urban Right-to-Light Envelopes

In a local East-North-Up (`ENU`) metric frame with solar altitude $\alpha \in (0, \pi/2]$ above the horizon and solar azimuth $\psi$ measured clockwise from North ($\psi = \pi$ is due South in the Northern Hemisphere), the unit vector toward the sun is $\mathbf{s} = (\sin\psi\cos\alpha,\, \cos\psi\cos\alpha,\, \sin\alpha)$.
- **Ground shadow offset (`z = 0`):** A roof point at height $h$ casts a shadow displaced along **`-solar_azimuth`** by **`shadow_len = h / std::tan(alpha)`**:
  $$\Delta E = -\frac{h \sin\psi}{\tan\alpha}, \qquad \Delta N = -\frac{h \cos\psi}{\tan\alpha}$$
  *Mandatory grazing guard:* Clamp or reject $\alpha < 2^\circ$ where $\cot\alpha \to \infty$ produces multi-kilometer numerical shadow spikes!
- **Knowles' Solar Envelope (Right-to-Light height bound):** To guarantee direct sunlight at a neighbor's protected window sill $(E_w, N_w, z_{\text{sill}})$ across critical winter-solstice morning/afternoon sun vectors $(\alpha_k, \psi_k)$, any site point $(E, N)$ lying sunward of the window ($d_k = (E - E_w)\sin\psi_k + (N - N_w)\cos\psi_k > 0$) must satisfy $h(E, N) \le \min_k \big(z_{\text{sill}} + d_k \tan\alpha_k\big)$.

---

## 3. 2D Floorplate, Module & Pallet Packing (`MaxRects BSSF` vs. `Guillotine`)

| 2D Packing Variant | Free-Space Representation | When to Select |
| :--- | :--- | :--- |
| **`MaxRects` + `BSSF`** (Best-Short-Side-Fit) | Overlapping maximal empty rectangles; split & dominance-pruned per placement | **Highest area utilization** for architectural modules, MEP skids, texture atlases, and mixed pallets |
| **Guillotine `BSSF`** | Disjoint empty rectangles split strictly edge-to-edge along one axis | Sheet-metal/glass/timber saw cutting or structural bay grids requiring full-span cuts |
| **Skyline Bottom-Left** | 1D upper-envelope step profile (`x`, `width`, `y_top`) | Ultra-fast $O(N \log N)$ roll-fed strip packing or thousands of online placements |

> **Offline ordering rule:** Greedy `BSSF` is sensitive to arrival order. For offline batches, **sort candidate rectangles by decreasing area (`w * h`) or decreasing `max(w, h)`** before calling `insert_bssf`!

---

## 4. Compile-Verified C++23 Reference Implementation

```cpp
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstddef>
#include <limits>
#include <numbers>
#include <optional>
#include <span>
#include <stdexcept>
#include <vector>

struct Vec2 {
    double x = 0.0;
    double y = 0.0;
};

// 1. Origin-shifted Shoelace signed area & area-weighted centroid (safe at UTM scale!)
struct PolygonMoments {
    double signed_area = 0.0;
    Vec2 centroid{};
};

[[nodiscard]] PolygonMoments compute_polygon_moments(std::span<const Vec2> pts) {
    if (pts.size() < 3) throw std::invalid_argument("Polygon requires >= 3 vertices");
    const Vec2 origin = pts[0];
    double twice_area = 0.0, cx_acc = 0.0, cy_acc = 0.0;

    for (std::size_t i = 0; i < pts.size(); ++i) {
        const Vec2 p = {pts[i].x - origin.x, pts[i].y - origin.y};
        const Vec2 q = {pts[(i + 1) % pts.size()].x - origin.x,
                        pts[(i + 1) % pts.size()].y - origin.y};
        const double cross = p.x * q.y - q.x * p.y;
        twice_area += cross;
        cx_acc     += (p.x + q.x) * cross;
        cy_acc     += (p.y + q.y) * cross;
    }
    if (std::abs(twice_area) < 1e-12) throw std::domain_error("Degenerate zero-area polygon");
    const double inv_3a = 1.0 / (3.0 * twice_area);
    return {0.5 * twice_area, {origin.x + cx_acc * inv_3a, origin.y + cy_acc * inv_3a}};
}

struct SiteCapacity {
    double floorplate_m2 = 0.0;
    int floors           = 0;
    double gross_area_m2 = 0.0;
    double net_area_m2   = 0.0;
};

[[nodiscard]] SiteCapacity evaluate_site_capacity(double parcel_m2, double setback_m2,
                                                  double max_coverage, double max_far,
                                                  int max_floors, double efficiency = 0.82) noexcept {
    const double fp = std::min(setback_m2, max_coverage * parcel_m2);
    if (fp <= 0.0 || max_floors <= 0) return {};
    const int floors = std::clamp(static_cast<int>(std::floor((max_far * parcel_m2) / fp)), 0, max_floors);
    const double gfa = floors * fp;
    return {fp, floors, gfa, gfa * efficiency};
}

// 2. 3D Solar Shadow Offset & Right-to-Light Solar Envelope Height Bound
[[nodiscard]] Vec2 project_roof_shadow_offset(double height_m, double altitude_rad, double azimuth_rad) {
    if (altitude_rad < 2.0 * (std::numbers::pi / 180.0)) {
        throw std::domain_error("Solar altitude below 2 deg grazing cutoff");
    }
    const double len = height_m / std::tan(altitude_rad);
    return {-len * std::sin(azimuth_rad), -len * std::cos(azimuth_rad)};
}

[[nodiscard]] double max_solar_envelope_height(Vec2 site_pt, Vec2 window_pt, double z_sill_m,
                                               double altitude_rad, double azimuth_rad) noexcept {
    const double along_sun = (site_pt.x - window_pt.x) * std::sin(azimuth_rad) +
                             (site_pt.y - window_pt.y) * std::cos(azimuth_rad);
    if (along_sun <= 0.0) return std::numeric_limits<double>::infinity();
    return z_sill_m + along_sun * std::tan(altitude_rad);
}

// 3. Maximal-Rectangles Best-Short-Side-Fit (BSSF) 2D Packer with 90-Degree Rotation
struct Rect { double x = 0.0, y = 0.0, w = 0.0, h = 0.0; };
struct Placement { Rect rect{}; bool rotated = false; };

class MaxRectsPacker {
public:
    MaxRectsPacker(double bin_w, double bin_h) : free_{{0.0, 0.0, bin_w, bin_h}} {}

    [[nodiscard]] std::optional<Placement> insert_bssf(double w, double h, bool allow_rot = true) {
        constexpr double kEps = 1e-9;
        std::size_t best_i = free_.size();
        double best_s = std::numeric_limits<double>::infinity();
        double best_l = std::numeric_limits<double>::infinity();
        Placement best{};

        auto try_fit = [&](std::size_t i, double rw, double rh, bool rot) {
            const Rect& fr = free_[i];
            if (rw <= fr.w + kEps && rh <= fr.h + kEps) {
                const double s = std::min(std::max(0.0, fr.w - rw), std::max(0.0, fr.h - rh));
                const double l = std::max(std::max(0.0, fr.w - rw), std::max(0.0, fr.h - rh));
                if (s < best_s - kEps || (std::abs(s - best_s) <= kEps && l < best_l - kEps)) {
                    best_i = i; best_s = s; best_l = l;
                    best = Placement{Rect{fr.x, fr.y, rw, rh}, rot};
                }
            }
        };
        for (std::size_t i = 0; i < free_.size(); ++i) {
            try_fit(i, w, h, false);
            if (allow_rot && std::abs(w - h) > kEps) try_fit(i, h, w, true);
        }
        if (best_i == free_.size()) return std::nullopt;
        split_and_prune(best.rect);
        return best;
    }

private:
    std::vector<Rect> free_;

    static bool intersects(const Rect& a, const Rect& b) noexcept {
        constexpr double kEps = 1e-9;
        return !(b.x >= a.x + a.w - kEps || b.x + b.w <= a.x + kEps ||
                 b.y >= a.y + a.h - kEps || b.y + b.h <= a.y + kEps);
    }
    static bool contains(const Rect& out, const Rect& in) noexcept {
        constexpr double kEps = 1e-9;
        return in.x >= out.x - kEps && in.y >= out.y - kEps &&
               in.x + in.w <= out.x + out.w + kEps && in.y + in.h <= out.y + out.h + kEps;
    }

    void split_and_prune(const Rect& u) {
        constexpr double kEps = 1e-9;
        std::vector<Rect> next;
        for (const Rect& fr : free_) {
            if (!intersects(fr, u)) { next.push_back(fr); continue; }
            if (u.x > fr.x + kEps) next.push_back({fr.x, fr.y, u.x - fr.x, fr.h});
            if (u.x + u.w < fr.x + fr.w - kEps)
                next.push_back({u.x + u.w, fr.y, (fr.x + fr.w) - (u.x + u.w), fr.h});
            if (u.y > fr.y + kEps) next.push_back({fr.x, fr.y, fr.w, u.y - fr.y});
            if (u.y + u.h < fr.y + fr.h - kEps)
                next.push_back({fr.x, u.y + u.h, fr.w, (fr.y + fr.h) - (u.y + u.h)});
        }
        free_.clear();
        for (std::size_t i = 0; i < next.size(); ++i) {
            bool dom = false;
            for (std::size_t j = 0; j < next.size() && !dom; ++j) {
                if (i != j && contains(next[j], next[i]) &&
                    (next[j].w * next[j].h > next[i].w * next[i].h + kEps || j < i)) dom = true;
            }
            if (!dom) free_.push_back(next[i]);
        }
    }
};

int main() {
    const std::vector<Vec2> utm_rect = {{500000.0, 5500000.0}, {500040.0, 5500000.0},
                                        {500040.0, 5500030.0}, {500000.0, 5500030.0}};
    const auto mom = compute_polygon_moments(utm_rect);
    assert(std::abs(mom.signed_area - 1200.0) < 1e-9 && std::abs(mom.centroid.x - 500020.0) < 1e-9);
    assert(evaluate_site_capacity(2000.0, 1300.0, 0.60, 4.5, 10, 0.80).floors == 7);
    assert(std::abs(project_roof_shadow_offset(30.0, std::numbers::pi / 4.0, std::numbers::pi).y - 30.0) < 1e-9);
    assert(std::abs(max_solar_envelope_height({0, 0}, {0, 20}, 2.0, std::numbers::pi / 4.0, std::numbers::pi) - 22.0) < 1e-9);

    MaxRectsPacker packer(12.0, 8.0);
    for (Vec2 m : {Vec2{8, 4}, Vec2{8, 4}, Vec2{4, 4}, Vec2{4, 4}}) assert(packer.insert_bssf(m.x, m.y).has_value());
    assert(!packer.insert_bssf(1.0, 1.0).has_value());
    return 0;
}
```
