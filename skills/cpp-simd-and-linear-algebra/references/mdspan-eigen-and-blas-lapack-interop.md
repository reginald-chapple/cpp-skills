# `std::mdspan` Strides, `Eigen` Traps & Zero-Copy BLAS/LAPACK Solvers

## 1. Dense Solver & Decomposition Selection Matrix

| Problem Type | Matrix Properties | LAPACK Routine | `Eigen` Solver | Complexity / Why |
| :--- | :--- | :--- | :--- | :--- |
| Linear solve $Ax = b$ | Symmetric Positive-Definite (SPD) | `dpotrf` + `dpotrs` | `Eigen::LLT` | $\frac{1}{3}n^3$ flops (**2x faster** than LU; fails fast if non-SPD) |
| Linear solve $Ax = b$ | Symmetric indefinite | `dsysv` | `Eigen::LDLT` | $\frac{1}{3}n^3$ flops with Bunch-Kaufman pivoting |
| Linear solve $Ax = b$ | General nonsingular $n \times n$ | `dgesv` (`dgetrf`+`dgetrs`) | `Eigen::PartialPivLU` | $\frac{2}{3}n^3$ flops; **2–3x faster** and more accurate than $A^{-1}b$ |
| Least squares $\min \|Ax - b\|_2$ | Overdetermined $m > n$, full rank | `dgels` | `Eigen::HouseholderQR` | $2mn^2 - \frac{2}{3}n^3$; avoids squaring $\kappa(A^T A) = \kappa(A)^2$ |
| Rank-deficient / ill-conditioned | $\kappa_2(A) = \sigma_{\max}/\sigma_{\min} > 10^{12}$ | `dgesdd` / `dgelsd` | `Eigen::BDCSVD` | Truncates tiny $\sigma_i < \text{tol}\cdot\sigma_{\max}$ cleanly |
| Symmetric eigensystem $Av = \lambda v$ | Symmetric / Hermitian $A = A^T$ | `dsyevd` | `Eigen::SelfAdjointEigenSolver` | Real orthogonal eigenvectors guaranteed; faster than `dgeev` |

---

## 2. C++23 `std::mdspan` Layouts & Zero-Copy CBLAS / LAPACK Interop

| C++23 `<mdspan>` Layout | Memory Element `(i, j)` | BLAS Order | Leading Dimension (`lda`) Expression |
| :--- | :--- | :--- | :--- |
| **`std::layout_right`** (default) | `data[i * stride(0) + j]` | `CblasRowMajor` | `static_cast<int>(A.stride(0))` (**must be $\ge$ cols**) |
| **`std::layout_left`** (Fortran) | `data[i + j * stride(1)]` | `CblasColMajor` | `static_cast<int>(A.stride(1))` (**must be $\ge$ rows**) |
| **`std::layout_stride`** (submatrix) | `data[i * s0 + j * s1]` | Row if `s1==1`; Col if `s0==1` | `s0` (when `s1 == 1`) or `s1` (when `s0 == 1`) |

> **Two `std::mdspan` C++23 syntax gotchas:**
> 1. `std::mdspan`'s `(ptr, ext0, ext1)` constructor is `explicit`—construct named views (`ColMatrix<double>{buf.data(), m, n}`), not bare `{buf.data(), m, n}` braced arguments.
> 2. `std::layout_stride::mapping` takes a **`std::dextents<size_t, R>`** (not a `std::array`) as its first parameter alongside the `std::array<size_t, R>` strides!

### Compile-Verified `std::mdspan` + CBLAS + Fortran/Accelerate LAPACK Solvers

```cpp
#define ACCELERATE_NEW_LAPACK 1
#include <Accelerate/Accelerate.h> // On Linux/OpenBLAS: <cblas.h> + <lapack.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <mdspan>
#include <span>
#include <vector>

template <typename T>
using RowMatrix = std::mdspan<T, std::dextents<std::size_t, 2>, std::layout_right>;

template <typename T>
using ColMatrix = std::mdspan<T, std::dextents<std::size_t, 2>, std::layout_left>;

using StridedColMatrix = std::mdspan<double, std::dextents<std::size_t, 2>, std::layout_stride>;

// Zero-copy column-major submatrix slice preserving parent leading dimension (stride(1))!
[[nodiscard]] inline StridedColMatrix submatrix_col_major(
    ColMatrix<double> parent, std::size_t r0, std::size_t c0,
    std::size_t rows, std::size_t cols) noexcept {
    double* base = parent.data_handle() + r0 + c0 * parent.stride(1);
    return StridedColMatrix{
        base,
        std::layout_stride::mapping{std::dextents<std::size_t, 2>{rows, cols},
                                    std::array<std::size_t, 2>{1u, parent.stride(1)}}};
}

// Row-major CBLAS GEMM: C = alpha * A * B + beta * C (WARNING: pass beta = 0.0 if C has NaNs!)
inline void gemm_row_major(RowMatrix<const double> A, RowMatrix<const double> B,
                           RowMatrix<double> C, double alpha = 1.0, double beta = 0.0) {
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans,
                static_cast<int>(A.extent(0)), static_cast<int>(B.extent(1)),
                static_cast<int>(A.extent(1)), alpha,
                A.data_handle(), static_cast<int>(A.stride(0)),
                B.data_handle(), static_cast<int>(B.stride(0)),
                beta, C.data_handle(), static_cast<int>(C.stride(0)));
}

// Column-major SPD Cholesky solve (dpotrf_ + dpotrs_): zero hidden transpose allocations!
[[nodiscard]] inline int solve_spd_cholesky(ColMatrix<double> A, std::span<double> b) {
    const int n = static_cast<int>(A.extent(0));
    const int nrhs = 1;
    const int lda = static_cast<int>(A.stride(1)); // layout_left: stride(1) == lda!
    int info = 0;
    const char uplo = 'L';

    dpotrf_(&uplo, &n, A.data_handle(), &lda, &info);
    if (info != 0) return info; // info > 0: leading minor not positive-definite!
    dpotrs_(&uplo, &n, &nrhs, A.data_handle(), &lda, b.data(), &n, &info);
    return info;
}

// Divide-and-Conquer SVD condition number kappa_2(A) = sigma_max / sigma_min with lwork = -1 query
[[nodiscard]] inline double condition_number_svd(ColMatrix<double> A_scratch) {
    const int m = static_cast<int>(A_scratch.extent(0));
    const int n = static_cast<int>(A_scratch.extent(1));
    const int lda = static_cast<int>(A_scratch.stride(1));
    const int min_mn = std::min(m, n);

    std::vector<double> s(static_cast<std::size_t>(min_mn));
    std::vector<int> iwork(static_cast<std::size_t>(8 * min_mn));
    const char jobz = 'N';
    int lwork = -1, info = 0;
    double work_query = 0.0;

    // 1. Query optimal workspace size (pre-allocate `work` outside hot loops in production!)
    dgesdd_(&jobz, &m, &n, A_scratch.data_handle(), &lda, s.data(),
            nullptr, &m, nullptr, &min_mn, &work_query, &lwork, iwork.data(), &info);
    lwork = static_cast<int>(work_query);
    std::vector<double> work(static_cast<std::size_t>(lwork));

    // 2. Compute singular values in descending order: s[0] = sigma_max, s[min_mn-1] = sigma_min
    dgesdd_(&jobz, &m, &n, A_scratch.data_handle(), &lda, s.data(),
            nullptr, &m, nullptr, &min_mn, work.data(), &lwork, iwork.data(), &info);
    if (info != 0 || s.back() == 0.0) return INFINITY;
    return s.front() / s.back();
}
```

---

## 3. `Eigen` Expression-Template Gotchas, `Eigen::Map` & No-Malloc Discipline

### The 4 Classic `Eigen` Production Bugs
1. **`auto` holding lazy expression proxies (#1 bug):**
   ```cpp
   // BUG: `C` is `Eigen::Product<MatrixXd, MatrixXd>`, NOT a `MatrixXd`!
   // If temporaries die, `C` dangles; if read `K` times, `A * B` recomputes `K` times!
   // auto C = (A + B) * D;              // <-- DANGLING REFERENCE TO TEMPORARY (A + B)!

   Eigen::MatrixXd C = (A + B) * D;      // GOOD: evaluates once into concrete storage
   auto C_ok = ((A + B) * D).eval();     // GOOD: .eval() forces concrete MatrixXd
   ```
2. **In-place transpose aliasing:** `A = A.transpose();` corrupts `A` mid-copy in release builds (caught by assertion in debug)! Use **`A.transposeInPlace();`** (or `A = A.transpose().eval();`).
3. **Hidden temporary in `C += A * B`:** By default `Eigen` assumes `C` might alias `A` or `B` in matrix products and allocates a temporary `MatrixXd` on every `+=`! When `C` does not alias `A` or `B`, write **`C.noalias() += A * B;`** for direct FMA accumulation with zero heap calls.
4. **Unaligned fixed-size members pre-C++17 / custom allocators:** `Eigen::Vector4d` / `Matrix4f` require 16/32-byte alignment (automatic via C++17 over-aligned `operator new`, but raw placement buffers must use `alignas(32)` or `Eigen::DontAlign`).

### Zero-Copy `Eigen::Map` Over `std::mdspan` & `EIGEN_RUNTIME_NO_MALLOC`

```cpp
// Compile with: -DEIGEN_RUNTIME_NO_MALLOC (and -DEIGEN_MPL2_ONLY if avoiding LGPL modules)
#include <Eigen/Dense>

using RowMajMat = Eigen::Matrix<double, Eigen::Dynamic, Eigen::Dynamic, Eigen::RowMajor>;
using ConstRowMap = Eigen::Map<const RowMajMat, Eigen::Unaligned, Eigen::OuterStride<>>;
using MutRowMap   = Eigen::Map<RowMajMat, Eigen::Unaligned, Eigen::OuterStride<>>;

void kalman_cov_predict_no_heap(RowMatrix<const double> F_md,
                                RowMatrix<const double> P_md,
                                RowMatrix<const double> Q_md,
                                RowMatrix<double> P_next_md,
                                RowMatrix<double> FP_scratch_md) {
    // Wrap C++23 std::mdspan views into Eigen::Map with zero copying!
    ConstRowMap F(F_md.data_handle(), F_md.extent(0), F_md.extent(1),
                  Eigen::OuterStride<>(F_md.stride(0)));
    ConstRowMap P(P_md.data_handle(), P_md.extent(0), P_md.extent(1),
                  Eigen::OuterStride<>(P_md.stride(0)));
    ConstRowMap Q(Q_md.data_handle(), Q_md.extent(0), Q_md.extent(1),
                  Eigen::OuterStride<>(Q_md.stride(0)));
    MutRowMap FP(FP_scratch_md.data_handle(), FP_scratch_md.extent(0), FP_scratch_md.extent(1),
                 Eigen::OuterStride<>(FP_scratch_md.stride(0)));
    MutRowMap P_next(P_next_md.data_handle(), P_next_md.extent(0), P_next_md.extent(1),
                     Eigen::OuterStride<>(P_next_md.stride(0)));

    // Aborts immediately in debug/relwithdebinfo if any expression allocates on the heap!
    Eigen::internal::set_is_malloc_allowed(false);
    FP.noalias() = F * P;
    P_next = Q;
    P_next.noalias() += FP * F.transpose();
    Eigen::internal::set_is_malloc_allowed(true);
}
```

### Thread-Pool & BLAS Oversubscription Guardrails
- **macOS Accelerate (macOS 15+ `<Accelerate/Accelerate.h>`):** Call `BLASSetThreading(BLAS_THREADING_SINGLE_THREADED);` on worker threads (or set `VECLIB_MAXIMUM_THREADS=1`).
- **OpenBLAS / Intel MKL / Eigen:** Call `openblas_set_num_threads(1);` / `mkl_set_num_threads(1);` / `Eigen::setNbThreads(1);` at process startup whenever request/simulation parallelism already runs in outer C++ `std::jthread` pools.
