---
name: cpp-computational-geometry-and-spatial-planning
description: >-
  Guides robust computational geometry, spatial indexing, site massing, solar envelopes,
  and 2D rectangle packing in C++20/23: Shewchuk adaptive predicate error bounds vs
  CGAL exact kernels; WGS84-to-metric (UTM / ENU) projection and Haversine distance;
  Boost.Geometry polygon invariants (bg::correct, bg::is_valid), boolean overlays, and
  setback buffers; O(N log N) STR bulk-packed bgi::rtree kNN/window queries and
  integer-scaled Boost.Polygon Voronoi catchments; Shoelace FAR capacity, 3D solar
  shadow/right-to-light envelopes, and Maximal-Rectangles BSSF 2D floorplate/pallet packing.
  Use when building GIS, CAD/urban-planning, facility-location, or 2D bin-packing engines in C++.
---

# C++20/23 Computational Geometry, Spatial Indexing & Site Planning

Production spatial C++20/23 synthesized from **Boost.Geometry / Boost.Polygon (1.80+)**, **Shewchuk's Adaptive Floating-Point Predicates**, **CGAL Exact-Predicate Kernels (`EPICK`)**, **Knowles' Urban Solar Envelopes**, and **Jylänki's Maximal-Rectangles 2D Packing**.

> **Scope Distinction:** Use **`cpp-computational-geometry-and-spatial-planning`** for planar/geodesic geometry, `bgi::rtree` spatial indexing, Voronoi catchments, site/solar envelopes, and 2D bin packing. See **`cpp-linear-integer-and-stochastic-optimization`** to solve $p$-median or Capacitated Facility Location MILPs over spatial cost matrices, **`cpp-scheduling-graphs-and-discrete-event-simulation`** for road-network `Dijkstra`/`A*` routing, and **`cpp-simd-and-linear-algebra`** for SIMD batch transforms.

## Core Geometric, Spatial-Index & Site-Planning Rules

### 1. Robust Predicates, Metric Projections & `Boost.Geometry` Validity
- **Never trust naive cross-product zero tests:** Evaluating `(b.x - a.x)*(c.y - a.y) - (b.y - a.y)*(c.x - a.x) == 0` on metric UTM coordinates ($x \sim 5 \times 10^5, y \sim 5 \times 10^6$) suffers catastrophic cancellation that flips orientation signs on near-collinear edges and corrupts sweep-line / boolean topology! Always shift coordinates to a local site origin, guard determinants with a Shewchuk error-bound filter ($|\det| > (3\varepsilon + 16\varepsilon^2)(|L| + |R|)$), or use **`CGAL::Exact_predicates_inexact_constructions_kernel` (`EPICK`)** instead of epsilon-snapping vertices blindly.
- **Never compute Euclidean area or buffers on raw WGS84 `(lon, lat)` degrees:** $1^\circ$ of longitude shrinks by $\cos(\phi)$ toward the poles, distorting areas, centroids, and setback distances! Project `(lon, lat)` to a local metric CRS (**UTM** or local tangent **East-North-Up `ENU`** meters) before planar operations, or use `bg::srs` / Haversine / Karney geodesics for global point-to-point distances.
- **Enforce `Boost.Geometry` ring invariants before overlays:** Default `bg::model::polygon` requires **clockwise (`CW`) outer rings, counter-clockwise (`CCW`) holes, and closed endpoints**. Call `bg::correct(poly)` to fix orientation/closure, then **always check `bg::is_valid(poly, reason)`** (catching bowtie self-intersections that `bg::correct` cannot repair!) before `bg::intersection`, `bg::union_`, `bg::difference`, or inward `bg::buffer` (`-setback_m`).

### 2. Bulk-Packed `bgi::rtree`, Exact `Voronoi` & Facility Cost Matrices
- **Bulk-load static spatial indexes via range constructors:** Construct `bgi::rtree<Value, bgi::quadratic<16>>(items.begin(), items.end())` rather than looping `.insert()`. Range construction runs **Sort-Tile-Recursive (`STR`) bulk packing** in $O(N \log N)$ time, cutting node bounding-box overlap and speeding up `bgi::nearest(pt, k)` and `bgi::intersects(box)` queries by **~2–3x**!
- **Scale metric sites to `int32_t` for `boost::polygon::voronoi`:** `construct_voronoi` guarantees exact, degeneracy-free sweep-line topology only over 32-bit signed integers. Shift metric coordinates relative to site origin, scale to integer millimeters/centimeters (`std::llround`), and clamp within $\pm 10^9$ (`< 2^{30}`) to prevent determinant overflow.
- **Precompute facility-location service matrices cleanly:** Pair `bgi::rtree` radius/kNN candidate pruning or circuity-scaled Haversine distances ($c_{ij} = \rho \cdot d_{\text{geo}}(i, j)$) into flat row-major cost tables for downstream $p$-median / Capacitated Facility Location solvers.

### 3. Site Massing (`FAR`), Solar Envelopes & 2D Floorplate/Pallet Packing
- **Origin-shifted Shoelace moments & `FAR` massing:** Subtract `pts[0]` before accumulating Shoelace cross products $x'_i y'_{i+1} - x'_{i+1} y'_i$ for signed area and centroid; intersect inward boundary setbacks with lot-coverage caps (`min(setback_area, cov * parcel_area)`) and Floor Area Ratio (`max_gfa = FAR * parcel_area`) to size floor counts and net-to-gross core efficiency.
- **3D solar shadow projection & right-to-light envelopes:** At solar altitude $\alpha > 0$ and clockwise-from-North azimuth $\psi$, a roof vertex of height $h$ casts a ground shadow offset **`h / std::tan(altitude)`** along **`-solar_azimuth`** ($\Delta E = -h\sin\psi/\tan\alpha,\; \Delta N = -h\cos\psi/\tan\alpha$). Guard grazing angles ($\alpha < 2^\circ$) and bound permissible site height by $h_{\max} = z_{\text{sill}} + d_{\text{sun}} \tan\alpha$.
- **Maximal-Rectangles Best-Short-Side-Fit (`BSSF`) 2D packing:** Sort offline rectangular modules by decreasing area/max-side, score candidate free-space placements (and $90^\circ$ rotations) by $\min(W_{\text{free}} - w, H_{\text{free}} - h)$, apply Maximal-Rectangles or Guillotine splits (when structural bay / saw cuts must run edge-to-edge), and prune dominated sub-rectangles after every split.

### 4. Spatial Algorithm Selection Summary
- **Point-in-polygon / kNN / range queries ($N > 10^2$):** Bulk-packed `bgi::rtree<Value, bgi::quadratic<16>>`.
- **Exact planar proximity / service catchments:** Origin-shifted millimeter `int32_t` `boost::polygon::voronoi`.
- **Boolean parcel overlays & inward setbacks:** `bg::correct` + `bg::is_valid` + `bg::buffer` / `bg::difference` in metric UTM/ENU.
- **Orthogonal floorplate / pallet layout:** Offline area-sorted `MaxRects BSSF` (or `Guillotine BSSF` for full-span cuts).

## Build & Verification Commands

```sh
# macOS Apple Silicon (Boost 1.80+ header-only Geometry, R-tree & Voronoi + ASan/UBSan)
# Use -isystem /opt/homebrew/include so Boost internal headers never trip -Werror
clang++ -std=c++23 -O2 -fno-fast-math -isystem /opt/homebrew/include \
  -Wall -Wextra -Wpedantic -Werror -fsanitize=address,undefined \
  spatial_engine.cpp -o spatial_engine && ./spatial_engine

# Linux / CMake (target_include_directories(spatial_engine SYSTEM PRIVATE ${Boost_INCLUDE_DIRS}))
# g++ -std=c++23 -O3 -fno-fast-math -Wall -Wextra -Wpedantic spatial_engine.cpp -o spatial_engine
```

## References
- [`Boost.Geometry` Polygons, STR Bulk `R-tree` & Exact `Voronoi` Catchments](./references/boost-geometry-polygons-rtrees-and-voronoi.md) — ENU metric projection, Shewchuk orientation filter, `bg::correct` + `bg::is_valid` setback buffers, `bgi::rtree` packing, integer `Voronoi`, and facility cost matrices.
- [Site Massing (`FAR`), 3D Solar Shadow Envelopes & `MaxRects` 2D Packing](./references/spatial-capacity-solar-envelopes-and-2d-packing.md) — Origin-shifted Shoelace area/centroid, `FAR` capacity sizing, right-to-light solar altitude ray bounds, and `BSSF` / Guillotine 2D packing.
