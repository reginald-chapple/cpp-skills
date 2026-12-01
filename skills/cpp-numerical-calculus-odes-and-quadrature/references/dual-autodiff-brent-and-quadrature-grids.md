# `Dual<double>` Autodiff, Complex-Step, `TOMS 748` & Smolyak Quadrature

## 1. Differentiation Without Subtractive Cancellation

### Why Finite Differences Hit a Hard Accuracy Ceiling in `binary64`
With IEEE 754 `double` ($\varepsilon_{\text{mach}} = 2^{-52} \approx 2.22 \times 10^{-16}$), evaluating $f(x + h) - f(x)$ for tiny $h$ cancels the leading mantissa bits, amplifying rounding noise as $\mathcal{O}(\varepsilon_{\text{mach}} / h)$:

| Differentiation Method | Formula | Optimal Step $h^*$ | Best Achievable Relative Error | Key Constraint |
| :--- | :--- | :--- | :--- | :--- |
| **Forward Finite Difference** | $\frac{f(x+h) - f(x)}{h}$ | $\sqrt{\varepsilon_{\text{mach}}} \approx 1.5 \times 10^{-8}$ | $\sim 10^{-8}$ (loses half precision!) | Black-box `double` functions only |
| **Central Finite Difference** | $\frac{f(x+h) - f(x-h)}{2h}$ | $\varepsilon_{\text{mach}}^{1/3} \approx 6.1 \times 10^{-6}$ | $\sim 10^{-11}$ ($2n$ evaluations for $\nabla f$) | Still noisy inside L-BFGS / Jacobian loops |
| **Complex-Step Derivative** | $\frac{\operatorname{Im} f(x + i h)}{h}$ | $10^{-20}$ to $10^{-100}$ | **$\sim 10^{-16}$ (full machine precision)** | $f$ must be holomorphic (no `std::abs` / `<` on `z`) |
| **Forward-Mode `Dual<double>`** | $f(x + \dot{x}\varepsilon) = f(x) + f'(x)\dot{x}\varepsilon$ ($\varepsilon^2 = 0$) | Exact ($h = 0$) | **$\sim 10^{-16}$ (full machine precision)** | Templated C++ function; $O(n)$ passes for $\mathbb{R}^n \to \mathbb{R}^m$ |

> **Jacobian sizing rule:** Forward-mode `Dual<double>` computes one Jacobian column per pass ($n$ passes for $f: \mathbb{R}^n \to \mathbb{R}^m$) with **zero heap traffic**. When differentiating a scalar loss wrt thousands of parameters ($m = 1,\; n \gg 10^2$), switch to reverse-mode adjoint taping (`Stan Math`, `Enzyme`, or `CppAD`).

---

## 2. Deterministic Quadrature Router ($d \le 15$) & Bracketed Root-Finding

Before spawning Monte Carlo workers, dispatch deterministic integration by latent dimension $d$, domain geometry, and smoothness:

| Dimension & Domain | Smoothness / Singularity | Primary Quadrature Engine | Critical Scaling / Parameter Gotcha |
| :--- | :--- | :--- | :--- |
| **$d = 1$, $[a, b]$ or $[a, \infty)$** | Smooth $C^\infty$ / oscillatory | **`gauss_kronrod<double, 15>`** (`Boost.Math`) | Pass `max_depth` (e.g., `5–10`) to cap adaptive sub-interval splits |
| **$d = 1$, $(a, b)$** | Endpoint singularity ($x^{-1/2}, \ln x$) | **`tanh_sinh<double>`** (`Boost.Math`) | Integrand must not underflow/NaN at $a + \varepsilon$; handles integrable blowups in $\sim 6$ levels |
| **$d = 1\text{--}4$, $\mathcal{N}(\mu, \sigma^2)$** | Smooth polynomial-like latent $g(X)$ | **Gauss–Hermite** (tensor product for $d \le 4$) | Transform physicists' nodes: **`x = mu + sqrt(2)*sigma*x_i`**, multiply sum by **`1 / sqrt(pi)`**! |
| **$3 < d \le 15$, $[-1, 1]^d$** | Smooth bounded mixed derivatives | **Heiss–Winschel Smolyak Sparse Grid** | Use **nested** 1D rules (Clenshaw–Curtis / Genz–Keister) so levels share nodes! |
| **$d > 15$ or kinked** | Bounded Hardy–Krause / discontinuous | Escalate to **Scrambled Sobol RQMC / HMC** | Never run tensor grids ($10^{10}$ points!) or Smolyak on step-function indicators |

### Bracketed Root-Finding (`toms748_solve` vs. Raw Newton–Raphson)
Raw Newton–Raphson $x_{k+1} = x_k - f(x_k)/f'(x_k)$ diverges violently when $|f'(x_k)|$ shrinks near inflection points or asymptotes (for $\arctan(x) = 0$, any $|x_0| > 1.3917$ oscillates to $\pm\infty$!). Whenever a sign-change bracket $[a, b]$ with $f(a)\cdot f(b) \le 0$ is available, use **`boost::math::tools::toms748_solve`** (cubic + quadratic + double-secant interpolation inside a guaranteed shrinking bracket, beating Brent's method in function evaluations).

---

## 3. Compile-Verified C++23 Reference Implementation

```cpp
#include <boost/math/quadrature/gauss_kronrod.hpp>
#include <boost/math/quadrature/tanh_sinh.hpp>
#include <boost/math/tools/roots.hpp>

#include <array>
#include <cassert>
#include <cmath>
#include <complex>
#include <concepts>
#include <cstdint>
#include <numbers>
#include <vector>

// 1. Zero-Overhead Forward-Mode Automatic Differentiation (Dual<T>)
template <std::floating_point T = double>
struct Dual {
    T val{};
    T dot{};

    constexpr Dual operator+(const Dual& r) const noexcept { return {val + r.val, dot + r.dot}; }
    constexpr Dual operator-(const Dual& r) const noexcept { return {val - r.val, dot - r.dot}; }
    constexpr Dual operator-() const noexcept { return {-val, -dot}; }
    constexpr Dual operator*(const Dual& r) const noexcept { return {val * r.val, dot * r.val + val * r.dot}; }
    constexpr Dual operator/(const Dual& r) const noexcept {
        const T inv = T{1} / r.val;
        return {val * inv, (dot * r.val - val * r.dot) * inv * inv};
    }
    friend Dual exp(const Dual& x) noexcept { const T e = std::exp(x.val); return {e, e * x.dot}; }
    friend Dual log(const Dual& x) noexcept { return {std::log(x.val), x.dot / x.val}; }
    friend Dual sin(const Dual& x) noexcept { return {std::sin(x.val), std::cos(x.val) * x.dot}; }
    friend Dual cos(const Dual& x) noexcept { return {std::cos(x.val), -std::sin(x.val) * x.dot}; }
    friend Dual pow(const Dual& x, T p) noexcept {
        return {std::pow(x.val, p), p * std::pow(x.val, p - T{1}) * x.dot};
    }
};

// Complex-step derivative Im(f(x + i*h)) / h at h = 1e-20: zero subtractive cancellation!
template <typename HolomorphicFn>
[[nodiscard]] double complex_step_deriv(HolomorphicFn&& f, double x, double h = 1e-20) {
    return f(std::complex<double>{x, h}).imag() / h;
}

// 2. 5-Node Gauss-Hermite Expectation E[g(X)] for X ~ N(mu, sigma^2)
// Scales nodes by sqrt(2)*sigma + mu and divides weights by sqrt(pi)!
template <typename Fn>
[[nodiscard]] double gauss_hermite_normal_expectation(Fn&& g, double mu, double sigma) {
    static constexpr std::array<double, 5> kX = {
        -2.0201828704560856, -0.9585724646138185, 0.0, 0.9585724646138185, 2.0201828704560856};
    static constexpr std::array<double, 5> kW = {
        0.019953242059045913, 0.39361932315224116, 0.9453087204829419, 0.39361932315224116, 0.019953242059045913};
    double sum = 0.0;
    for (std::size_t i = 0; i < kX.size(); ++i) {
        sum += kW[i] * g(mu + std::numbers::sqrt2 * sigma * kX[i]);
    }
    return sum * std::numbers::inv_sqrtpi;
}

// 3. Nested 1D Clenshaw-Curtis + Heiss-Winschel Smolyak Sparse Grid on [-1, 1]^D
struct Rule1D { std::vector<double> x, w; };

[[nodiscard]] Rule1D clenshaw_curtis_1d(int level) {
    if (level == 1) return {{0.0}, {2.0}};
    const int n = 1 << (level - 1); // Nested nodes: m = 2^(level-1) + 1
    Rule1D r{std::vector<double>(n + 1), std::vector<double>(n + 1, 0.0)};
    for (int j = 0; j <= n; ++j) r.x[j] = std::cos(j * std::numbers::pi / n);
    for (int j = 0; j <= n; ++j) {
        double s = 0.0;
        for (int k = 1; k <= n / 2; ++k) {
            const double b = (2 * k == n) ? 1.0 : 2.0;
            s += (b / (4.0 * k * k - 1.0)) * std::cos(2.0 * k * j * std::numbers::pi / n);
        }
        r.w[j] = (((j == 0 || j == n) ? 1.0 : 2.0) / n) * (1.0 - s);
    }
    return r;
}

[[nodiscard]] int binom_int(int n, int k) noexcept {
    if (k < 0 || k > n) return 0;
    int res = 1;
    for (int i = 1; i <= k; ++i) res = res * (n - k + i) / i;
    return res;
}

template <std::size_t D, typename Fn>
[[nodiscard]] double smolyak_hypercube(Fn&& f, int q) {
    std::vector<Rule1D> rules(q + 2);
    for (int l = 1; l <= q + 1; ++l) rules[l] = clenshaw_curtis_1d(l);

    double total = 0.0;
    std::array<int, D> idx{};
    auto levels = [&](auto& self, std::size_t dim, int sum) -> void {
        if (dim == D) {
            if (sum < std::max(static_cast<int>(D), q + 1)) return;
            const int d_rem = static_cast<int>(D) + q - sum;
            const int coeff = ((d_rem % 2 == 0) ? 1 : -1) * binom_int(static_cast<int>(D) - 1, d_rem);
            if (coeff == 0) return;
            std::array<double, D> pt{};
            auto eval = [&](auto& eself, std::size_t k, double wp) -> double {
                if (k == D) return wp * f(pt);
                double sub = 0.0;
                for (std::size_t m = 0; m < rules[idx[k]].x.size(); ++m) {
                    pt[k] = rules[idx[k]].x[m];
                    sub += eself(eself, k + 1, wp * rules[idx[k]].w[m]);
                }
                return sub;
            };
            total += coeff * eval(eval, 0, 1.0);
            return;
        }
        const int max_l = static_cast<int>(D) + q - sum - static_cast<int>(D - 1 - dim);
        for (int l = 1; l <= max_l; ++l) { idx[dim] = l; self(self, dim + 1, sum + l); }
    };
    levels(levels, 0, 0);
    return total;
}

// 4. Bracketed TOMS 748 Root-Finding (guaranteed superlinear convergence)
template <typename Fn>
[[nodiscard]] double solve_bracketed_toms748(Fn&& f, double lo, double hi, std::uintmax_t max_it = 100) {
    boost::math::tools::eps_tolerance<double> tol(50);
    auto [a, b] = boost::math::tools::toms748_solve(f, lo, hi, tol, max_it);
    return 0.5 * (a + b);
}

int main() {
    auto fn = [](auto x) { auto s = sin(x), c = cos(x); return exp(x) / (s * s * s + c * c * c); };
    assert(std::abs(fn(Dual<double>{0.75, 1.0}).dot - complex_step_deriv(fn, 0.75)) < 1e-15);

    const double gk = boost::math::quadrature::gauss_kronrod<double, 15>::integrate(
        [](double x) { return std::cos(x * x); }, 0.0, 1.0, 5, 1e-12);
    boost::math::quadrature::tanh_sinh<double> ts;
    assert(gk > 0.9045 && std::abs(ts.integrate([](double x) { return std::log(x) / std::sqrt(x); }, 0.0, 1.0) + 4.0) < 1e-13);
    assert(std::abs(gauss_hermite_normal_expectation([](double x) { return x * x * x * x; }, 2.0, 3.0) - 475.0) < 1e-12);

    const double sm = smolyak_hypercube<4>(
        [](const std::array<double, 4>& x) { return (x[0] * x[0] * x[0] * x[0]) + (x[1] * x[1]) * (x[2] * x[2]); }, 3);
    assert(std::abs(sm - (224.0 / 45.0)) < 1e-13);
    assert(std::abs(solve_bracketed_toms748([](double x) { return std::atan(x) - 0.5; }, -5.0, 5.0) - std::tan(0.5)) < 1e-14);
    return 0;
}
```
