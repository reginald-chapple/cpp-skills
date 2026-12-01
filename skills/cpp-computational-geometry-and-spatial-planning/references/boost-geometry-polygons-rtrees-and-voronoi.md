# `Boost.Geometry` Polygons, STR Bulk `R-tree` & Exact `Voronoi` Catchments

## 1. Geometric Predicates, Coordinate Reference Systems & Polygon Invariants

### Why Naive Cross Products & Raw `(lon, lat)` Degrees Fail

1. **Catastrophic cancellation in orientation predicates:** Testing collinearity with `(b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) == 0.0` on large projected coordinates (e.g., UTM Northing $\approx 5.5 \times 10^6\,\text{m}$) subtracts two nearly equal `binary64` products, losing 30–50 mantissa bits. Inconsistent left/right turn answers cause sweep-line boolean overlays and Delaunay triangulations to loop infinitely or throw topology exceptions!
2. **Degree-space metric distortion:** Treating WGS84 `(lon, lat)` degrees as Cartesian $(x, y)$ ignores meridian convergence ($\Delta x \propto \cos\phi$). At $\phi = 51.5^\circ$ (London), $1^\circ$ of longitude is $69.4\,\text{km}$ while $1^\circ$ of latitude is $111.3\,\text{km}$—corrupting Euclidean polygon areas by $> 37\%$ and turning circular setback buffers into ellipses!

| Spatial Requirement | Recommended Strategy | Avoid |
| :--- | :--- | :--- |
| Site-scale parcels, buffers & overlays ($< 50\,\text{km}$) | Project `(lon, lat)` to **UTM** (`bg::srs`) or local tangent **ENU meters** centered at site $(\lambda_0, \phi_0)$ | Running `bg::area` / `bg::buffer` on raw WGS84 degrees |
| Orientation / in-circle sign tests | Shift to local origin + **Shewchuk Stage-A error bound**, or **`CGAL` `EPICK`** exact predicates | Unshifted determinant `== 0.0` or arbitrary `1e-6` vertex snapping |
| Regional / global point-to-point distance | **Haversine** (spherical, $\sim 0.3\%$ error) or **Karney / `bg::cs::geographic`** (WGS84 ellipsoid) | Planar $\sqrt{\Delta\lambda^2 + \Delta\phi^2}$ |
| Polygon boolean overlays (`intersection`, `difference`, `union_`) | `bg::correct(poly)` followed by **`bg::is_valid(poly, reason)`** | Passing unclosed, CCW-outer, or self-intersecting bowtie rings |

> **Critical `Boost.Geometry` contract:** By default, `bg::model::polygon<Point>` expects **clockwise (`CW`) exterior rings, counter-clockwise (`CCW`) interior hole rings, and closed rings** (`ring.front() == ring.back()`). `bg::correct(poly)` reverses misoriented rings and appends missing closing vertices, **but it does NOT untangle figure-8 / bowtie self-intersections**—always gate boolean and `bg::buffer` calls behind `bg::is_valid`!

---

## 2. STR Bulk-Loaded `bgi::rtree`, Exact `Voronoi` & Facility Cost Matrices

### Why Bulk Packing Beats Incremental `rtree::insert`
Inserting $N$ geometries one by one into `boost::geometry::index::rtree` triggers repeated node splits and overlapping bounding boxes. Passing `[begin, end)` directly to the **`rtree` range constructor** activates **Sort-Tile-Recursive (`STR`) packing** in $O(N \log N)$ time—minimizing dead space and accelerating `bgi::nearest` ($k$-NN) and `bgi::intersects` (window) queries by **2–3x**.

### Scaling Metric Sites to `int32_t` for `boost::polygon::voronoi`
`boost::polygon::construct_voronoi` guarantees exact, degeneracy-free Voronoi diagrams (even on cocircular grid sites!) by evaluating extended-exponent predicates over **32-bit signed integer** inputs (`point_data<int32_t>`). Always subtract a local metric origin `(x0, y0)`, multiply by a clean unit factor (e.g., `1000.0` for millimeters), round via `std::llround`, and clamp to $[-10^9, 10^9]$ ($\le 2^{30}$) so internal pairwise differences never overflow `int32_t`.

---

## 3. Compile-Verified C++23 Reference Implementation

```cpp
#if defined(__clang__) || defined(__GNUC__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wdeprecated-enum-float-conversion"
#endif
#include <boost/geometry.hpp>
#include <boost/geometry/geometries/point_xy.hpp>
#include <boost/geometry/geometries/polygon.hpp>
#include <boost/geometry/index/rtree.hpp>
#include <boost/polygon/voronoi.hpp>
#if defined(__clang__) || defined(__GNUC__)
#pragma GCC diagnostic pop
#endif

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <numbers>
#include <span>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace bg  = boost::geometry;
namespace bgi = boost::geometry::index;

using Point2D   = bg::model::d2::point_xy<double>;
using Polygon2D = bg::model::polygon<Point2D>; // Default: CW outer, CCW holes, closed
using MultiPoly = bg::model::multi_polygon<Polygon2D>;
using Box2D     = bg::model::box<Point2D>;

// 1. Local Tangent East-North-Up (ENU) metric projection from WGS84 (lon_deg, lat_deg)
struct LocalMetricProjector {
    double lon0_rad;
    double lat0_rad;
    double cos_lat0;
    static constexpr double kEarthRadiusM = 6'371'008.8;

    explicit LocalMetricProjector(double origin_lon_deg, double origin_lat_deg) noexcept
        : lon0_rad(origin_lon_deg * (std::numbers::pi / 180.0)),
          lat0_rad(origin_lat_deg * (std::numbers::pi / 180.0)),
          cos_lat0(std::cos(lat0_rad)) {}

    [[nodiscard]] Point2D to_enu_meters(double lon_deg, double lat_deg) const noexcept {
        const double lon = lon_deg * (std::numbers::pi / 180.0);
        const double lat = lat_deg * (std::numbers::pi / 180.0);
        return Point2D{kEarthRadiusM * (lon - lon0_rad) * cos_lat0,
                       kEarthRadiusM * (lat - lat0_rad)};
    }
};

// Shewchuk Stage-A error-filtered 2D orientation test (+1 CCW, -1 CW, 0 ambiguous)
[[nodiscard]] int orient2d_filtered(Point2D a, Point2D b, Point2D c) noexcept {
    const double det_l = (a.x() - c.x()) * (b.y() - c.y());
    const double det_r = (a.y() - c.y()) * (b.x() - c.x());
    const double det   = det_l - det_r;
    const double bound = 3.3306690738754716e-16 * (std::abs(det_l) + std::abs(det_r));
    if (std::abs(det) > bound) return (det > 0.0) ? 1 : -1;
    return 0; // Indistinguishable from collinear in binary64 -> dispatch to exact kernel!
}

// 2. Validated inward parcel setback buffer + boolean easement subtraction
[[nodiscard]] MultiPoly buildable_zone(Polygon2D parcel, Polygon2D easement, double setback_m) {
    bg::correct(parcel);
    bg::correct(easement);
    std::string reason;
    if (!bg::is_valid(parcel, reason) || !bg::is_valid(easement, reason)) {
        throw std::invalid_argument("Invalid polygon topology: " + reason);
    }

    bg::strategy::buffer::distance_symmetric<double> dist(-std::abs(setback_m));
    bg::strategy::buffer::join_miter join(4.0);
    bg::strategy::buffer::end_flat end;
    bg::strategy::buffer::point_circle circle(16);
    bg::strategy::buffer::side_straight side;

    MultiPoly inset;
    bg::buffer(parcel, inset, dist, side, join, end, circle);
    MultiPoly net_buildable;
    bg::difference(inset, easement, net_buildable);
    return net_buildable;
}

// 3. STR Bulk-Packed R-tree + Haversine Facility Cost Matrix (for p-median / CFL)
using IndexedSite = std::pair<Point2D, std::size_t>;
using SpatialTree = bgi::rtree<IndexedSite, bgi::quadratic<16>>;

[[nodiscard]] SpatialTree build_bulk_rtree(std::span<const Point2D> pts) {
    std::vector<IndexedSite> items;
    items.reserve(pts.size());
    for (std::size_t i = 0; i < pts.size(); ++i) items.emplace_back(pts[i], i);
    return SpatialTree(items.begin(), items.end()); // O(N log N) STR bulk packing!
}

[[nodiscard]] double haversine_m(double lon1_deg, double lat1_deg,
                                 double lon2_deg, double lat2_deg) noexcept {
    constexpr double kRad = std::numbers::pi / 180.0;
    const double s_lat = std::sin(0.5 * (lat2_deg - lat1_deg) * kRad);
    const double s_lon = std::sin(0.5 * (lon2_deg - lon1_deg) * kRad);
    const double a = s_lat * s_lat +
                     std::cos(lat1_deg * kRad) * std::cos(lat2_deg * kRad) * (s_lon * s_lon);
    return 2.0 * 6'371'008.8 * std::asin(std::min(1.0, std::sqrt(a)));
}

[[nodiscard]] std::vector<double> facility_cost_matrix(
    std::span<const Point2D> demands_lonlat,
    std::span<const Point2D> facilities_lonlat,
    double road_circuity = 1.28) {
    std::vector<double> cost(demands_lonlat.size() * facilities_lonlat.size());
    for (std::size_t i = 0; i < demands_lonlat.size(); ++i) {
        for (std::size_t j = 0; j < facilities_lonlat.size(); ++j) {
            cost[i * facilities_lonlat.size() + j] =
                road_circuity * haversine_m(demands_lonlat[i].x(), demands_lonlat[i].y(),
                                            facilities_lonlat[j].x(), facilities_lonlat[j].y());
        }
    }
    return cost;
}

// 4. Integer-scaled Boost.Polygon Voronoi diagram (exact predicates on int32_t mm grid)
[[nodiscard]] std::size_t count_finite_voronoi_edges(std::span<const Point2D> sites_m,
                                                     Point2D origin_m,
                                                     double scale_to_mm = 1000.0) {
    using IntPt = boost::polygon::point_data<std::int32_t>;
    constexpr double kBound = 1.0e9; // Within [-2^30, 2^30] so exact determinants never overflow
    std::vector<IntPt> pts;
    pts.reserve(sites_m.size());
    for (const auto& p : sites_m) {
        const double sx = std::clamp((p.x() - origin_m.x()) * scale_to_mm, -kBound, kBound);
        const double sy = std::clamp((p.y() - origin_m.y()) * scale_to_mm, -kBound, kBound);
        pts.emplace_back(static_cast<std::int32_t>(std::llround(sx)),
                         static_cast<std::int32_t>(std::llround(sy)));
    }
    boost::polygon::voronoi_diagram<double> vd;
    boost::polygon::construct_voronoi(pts.begin(), pts.end(), &vd);
    std::size_t finite = 0;
    for (const auto& e : vd.edges()) {
        if (e.is_primary() && e.is_finite()) ++finite;
    }
    return finite;
}

int main() {
    LocalMetricProjector proj(-0.1276, 51.5072);
    assert(proj.to_enu_meters(-0.1260, 51.5072).x() > 100.0);
    assert(orient2d_filtered({5e5, 5e6}, {5e5 + 12.0, 5e6 + 12.0}, {5e5 + 24.0, 5e6 + 24.0 + 1e-13}) == 0);

    Polygon2D parcel, easement;
    bg::append(parcel.outer(), Point2D{0, 0});
    bg::append(parcel.outer(), Point2D{100, 0});
    bg::append(parcel.outer(), Point2D{100, 80});
    bg::append(parcel.outer(), Point2D{0, 80});
    bg::append(easement.outer(), Point2D{5, 5});
    bg::append(easement.outer(), Point2D{25, 5});
    bg::append(easement.outer(), Point2D{25, 20});
    bg::append(easement.outer(), Point2D{5, 20});
    assert(std::abs(bg::area(buildable_zone(parcel, easement, 5.0)) - 6000.0) < 1e-6);

    const std::vector<Point2D> sites{{10, 10}, {50, 50}, {90, 20}, {25, 75}};
    auto tree = build_bulk_rtree(sites);
    std::vector<IndexedSite> hits;
    tree.query(bgi::nearest(Point2D{48, 52}, 1), std::back_inserter(hits));
    assert(hits.size() == 1 && hits[0].second == 1);
    assert(count_finite_voronoi_edges(sites, {0, 0}) > 0);
    assert(facility_cost_matrix(sites, sites).size() == 16);
    return 0;
}
```
