---
name: cpp-simd-and-linear-algebra
description: >-
  Guides high-performance numerical linear algebra, explicit SIMD vectorization,
  and IEEE 754 floating-point stability in C++20/23: C++23 std::mdspan (layout_right,
  layout_left, layout_stride) zero-copy interop with CBLAS, LAPACK, OpenBLAS, and
  macOS Accelerate; LU/Cholesky/QR/SVD solver selection; Eigen expression-template
  lifetime traps (auto = A * B), Eigen::Map, and EIGEN_RUNTIME_NO_MALLOC; SoA
  auto-vectorization (alignas(64), __restrict, std::assume_aligned) plus <arm_neon.h>
  and <immintrin.h> AVX2/FMA kernels; and Neumaier summation without -ffast-math.
  Use when writing matrix solvers, scientific/ML/robotics kernels, or SIMD C++.
---

# C++20/23 SIMD Vectorization, `std::mdspan`, `Eigen` & Dense Linear Algebra

Production numerical C++20/23 synthesized from **ISO C++23 `<mdspan>` (`P0009`)**, **Eigen 3.4+**, **Reference CBLAS/LAPACK**, **OpenBLAS / Apple Accelerate**, **ARM NEON / Intel AVX2+FMA**, and **IEEE 754-2019** numerical stability principles.

> **Scope Distinction:** Use **`cpp-simd-and-linear-algebra`** for `std::mdspan` matrix views, BLAS/LAPACK/`Eigen` solvers, SIMD intrinsics, SoA vectorization, and IEEE 754 accuracy. See **`cpp-performance-and-low-level-memory`** for general CPU cache/allocator tuning, **`cpp-containers-iterators-and-ranges`** for 1D `std::span`/ranges, and **`cpp-embedded-and-realtime`** for hard real-time DSP callback rules.

## Core Numerical, `Eigen` & SIMD Rules

### 1. Numerical Solver Discipline & C++23 `std::mdspan` Layout Strides
- **Solve, never invert:** Never compute $A^{-1}$ (`getri` / `.inverse()`) to evaluate $x = A^{-1}b$—factoring $A$ is **2–3x faster** and avoids rounding-error blowup. Select factorizations by matrix structure:
  - **Symmetric Positive-Definite (SPD — covariance, $A^T A + \lambda I$):** Cholesky (`dpotrf` + `dpotrs` / `Eigen::LLT`) — half the flops of LU!
  - **General square nonsingular ($n \times n$):** Partial-pivoting LU (`dgesv` / `dgetrf` + `dgetrs` / `PartialPivLU`).
  - **Overdetermined least squares ($\min \|Ax - b\|_2$, $m > n$):** Householder QR (`dgels` / `HouseholderQR`) — avoids squaring condition numbers ($\kappa(A^T A) = \kappa(A)^2$!) in normal equations.
  - **Rank-deficient or ill-conditioned ($\kappa_2(A) = \sigma_{\max}/\sigma_{\min} > 10^{12}$ in `double`):** Divide-and-Conquer SVD (`dgesdd` / `BDCSVD`) or Tikhonov regularization $(A^T A + \lambda I)x = A^T b$.
- **Eliminate `lda`/`ldb` bugs with C++23 `std::mdspan` (`m[i, j]`):** Wrap flat contiguous `std::vector<double>` buffers in `std::mdspan` using **`std::layout_right`** (C++ row-major, `lda = A.stride(0)`) or **`std::layout_left`** (Fortran/LAPACK column-major, `lda = A.stride(1)`). Prefer `layout_left` + caller-allocated workspace (`lwork = -1` query) when calling LAPACK so `LAPACKE` never `malloc`s hidden transpose buffers!

### 2. `Eigen` Expression-Template Traps, Zero-Copy `Map` & BLAS Threading
- **Ban `auto` on `Eigen` expressions (#1 `Eigen` bug):** Writing `auto C = A * B;` or `auto v = A.row(i) + B.row(i);` does **not** compute a matrix—it captures a lightweight expression-template DAG holding references to temporaries or operands that dangle or re-evaluate O(N) times! Always write explicit concrete types (`Eigen::MatrixXd C = A * B;`) or force evaluation with **`.eval()`** (`auto C = (A * B).eval();`).
- **Zero-copy interop & zero-heap hot loops:** Bridge external `std::span` / `std::mdspan` buffers via `Eigen::Map<const Eigen::MatrixXd, Eigen::Aligned64, Eigen::OuterStride<>>`. Compile real-time/solver loops with `-DEIGEN_RUNTIME_NO_MALLOC` and guard hot sections with `Eigen::internal::set_is_malloc_allowed(false)` (`noalias()` on `C.noalias() += A * B;` avoids temporary allocation!).
- **Prevent $N^2$ thread oversubscription:** When outer C++ code uses threads/OpenMP, force single-threaded BLAS (`openblas_set_num_threads(1)`, `VECLIB_MAXIMUM_THREADS=1` / `BLASSetThreading(BLAS_THREADING_SINGLE_THREADED)`, `Eigen::setNbThreads(1)`).

### 3. Explicit SIMD (`<arm_neon.h>` / `<immintrin.h>`) & SoA Auto-Vectorization
- **Structure-of-Arrays (SoA) over AoS:** `struct Vec3 { float x, y, z; }` forces expensive stride-3 gather/scatter shuffles. Store contiguous `alignas(64)` arrays (`x[N]`, `y[N]`, `z[N]`) and annotate kernel pointers with `__restrict` + **`std::assume_aligned<64>(ptr)`** so Clang/GCC emits aligned vector loads without prologue peel loops.
- **Cross-platform FMA intrinsics + scalar cleanup tail:** Pair `#if defined(__ARM_NEON)` (`vfmaq_f32`, 4-wide `float32x4_t`) and `#elif defined(__AVX2__) && defined(__FMA__)` (`_mm256_fmadd_ps`, 8-wide `__m256`) with a scalar `std::fma` tail loop for `n % Lanes != 0`.

### 4. IEEE 754 Floating-Point Stability (`-fno-fast-math` & Compensated Summation)
- **Never enable `-ffast-math` / `-Ofast` globally:** `-ffinite-math-only` turns `std::isnan(x)` into a constant `false` UB trap, and `-fassociative-math` algebraically destroys Kahan/Neumaier error-compensation terms! Enable hardware FMA safely via **`-ffp-contract=fast`** while preserving strict IEEE 754 semantics.
- **Compensated summation & hybrid tolerances:** Use Neumaier summation for large reductions and test floating-point equality with $|a - b| \le \text{atol} + \text{rtol} \cdot \max(|a|, |b|)$ plus relative residual $\|Ax - b\|_2 / (\|A\|_F \|x\|_2 + \|b\|_2)$.

## Build & Verification Commands

```sh
# macOS Apple Silicon (AMX Accelerate NEW_LAPACK + ARM NEON + vectorization diagnostics)
clang++ -std=c++23 -O3 -ffp-contract=fast -DACCELERATE_NEW_LAPACK \
  -Wall -Wextra -Wpedantic -Rpass=loop-vectorize linalg_simd.cpp \
  -framework Accelerate -o linalg_simd

# Linux x86_64 (AVX2 + FMA + OpenBLAS/LAPACKE, preserving strict IEEE 754 NaN/associativity)
# clang++ -std=c++23 -O3 -mavx2 -mfma -fno-fast-math -ffp-contract=fast \
#   -Wall -Wextra $(pkg-config --cflags --libs openblas lapacke eigen3) linalg_simd.cpp -o linalg_simd
```

## References
- [`std::mdspan` Strides, `Eigen` Traps & Zero-Copy BLAS/LAPACK Solvers](./references/mdspan-eigen-and-blas-lapack-interop.md) — `layout_right`/`layout_left`/`layout_stride` CBLAS & LAPACK Cholesky/QR/SVD patterns, `Eigen` expression lifetimes, and `EIGEN_RUNTIME_NO_MALLOC`.
- [Cross-Platform SIMD (`NEON` / `AVX2`), SoA Layout & IEEE 754 Stability](./references/simd-intrinsics-soa-and-ieee754-stability.md) — `alignas(64)` SoA + `std::assume_aligned`, `vfmaq_f32`/`_mm256_fmadd_ps` kernels, `-ffast-math` hazards, Neumaier summation, and hybrid tolerance checks.
