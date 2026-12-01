# C++23 Toolchain Support Matrix (`libc++` / `libstdc++` / `MSVC`) & Portable Shims

Distilled from **cppreference C++23 Compiler Support**, **Microsoft C++ (`MSVC v180`)**, and **empirical feature-test probing on Apple Clang 21.0.0 (`clang-2100.4.1.1`, `_LIBCPP_VERSION = 220106`, `-std=c++23`)**.

## 1. Compiler Frontend vs. Standard Library Matrix

Passing `-std=c++23` (or `/std:c++latest /Zc:__cplusplus` on MSVC) enables C++23 in the **compiler frontend**, while headers and `std::` facilities depend on the **paired C++ standard library** (`libstdc++`, LLVM/Apple `libc++`, or `MSVC STL`):

| C++23 Feature / Header | `<version>` Macro | GCC 14+ (`libstdc++`) | LLVM Clang 19+ (`libc++`) | Apple Clang 21 (`libc++` 22) | MSVC 19.40+ (`v180`) |
| :--- | :--- | :---: | :---: | :---: | :---: |
| `deducing this` (`P0847`) + `forward_like` | `__cpp_explicit_this_parameter` | **Yes** | **Yes** | **Yes** (`202110L`) | **Yes** |
| `operator[i, j]` (`P2128`) & `static ()`/`[]` | `__cpp_multidimensional_subscript` | **Yes** | **Yes** | **Yes** (`202211L`) | **Yes** (19.44+) |
| `if consteval`, `0uz`, `auto(x)`, `[[assume]]` | `__cpp_if_consteval` / `__cpp_auto_cast` | **Yes** | **Yes** | **Yes** | **Yes** (19.43+) |
| `<expected>` + monadic ops (`P0323`, `P2505`) | `__cpp_lib_expected >= 202211L` | **Yes** | **Yes** | **Yes** (`202211L`) | **Yes** |
| `<print>` (`std::print`, `std::println`) | `__cpp_lib_print >= 202207L` | **Yes** | **Yes** | **Yes** (`202207L`) | **Yes** |
| `<mdspan>` (`P0009R18`) | `__cpp_lib_mdspan >= 202207L` | **Yes** (GCC 16 full) | **Yes** | **Yes** (`202207L`) | **Yes** |
| `<flat_map>` & `<flat_set>` (`P0429`, `P1222`) | `__cpp_lib_flat_map` / `flat_set` | **Yes** (GCC 15+) | **Yes** (Clang 20+) | **Yes** (`202511L`) | **Yes** (19.51+) |
| `std::ranges::to` (`P1206`) & `views::zip` | `__cpp_lib_ranges_to_container` | **Yes** | **Yes** | **Yes** (`202202L`) | **Yes** |
| `views::enumerate`, `chunk`, `slide`, `stride` | `__cpp_lib_ranges_enumerate`, etc. | **Yes** | Partial (21–23) | **MISSING!** | **Yes** |
| `std::move_only_function` (`P0288R9`) | `__cpp_lib_move_only_function` | **Yes** | **No** | **MISSING!** | **Yes** |
| `std::start_lifetime_as<T>` (`P2590R2`) | `__cpp_lib_start_lifetime_as` | **No** (GCC 16+) | **No** | **MISSING!** | **No** (19.51+) |
| `<spanstream>`, `<stacktrace>`, `<generator>`, `<stdfloat>` | `__has_include(<...>)` | **Yes** (`-lstdc++exp` for stacktrace) | Partial | **ALL 4 MISSING!** | `<spanstream>`/`<stacktrace>`/`<generator>` Yes |
| `import std;` (`P2465R3`) | `__cpp_lib_modules >= 202207L` | GCC 15+ (`-fmodules`) | CMake 3.30+ Ninja | Needs CMake module build | **Yes** |

---

## 2. Drop-In Cross-Platform C++23 Compatibility Header (`cpp23_compat.hpp`)

Include `<version>` (not `<ciso646>`, which was removed in C++20!) before testing `__cpp_lib_*` macros, and provide clean zero-UB fallbacks for `libc++` gaps:

```cpp
#ifndef CPP23_COMPAT_HPP
#define CPP23_COMPAT_HPP

#include <concepts>
#include <cstddef>
#include <cstring>
#include <functional>
#include <memory>
#include <ranges>
#include <type_traits>
#include <utility>
#include <version>

namespace cpp23_compat {

// 1. Portable `views::enumerate` (falls back to `views::zip(views::iota(0td), r)` on Apple Clang `libc++`)
inline constexpr auto enumerate = []<std::ranges::viewable_range R>(R&& r) {
#if defined(__cpp_lib_ranges_enumerate) && __cpp_lib_ranges_enumerate >= 202302L
    return std::views::enumerate(std::forward<R>(r));
#else
    return std::views::zip(std::views::iota(std::ptrdiff_t{0}), std::forward<R>(r));
#endif
};

// 2. Portable `unreachable()` (`<utility>`)
[[noreturn]] inline void unreachable() noexcept {
#if defined(__cpp_lib_unreachable) && __cpp_lib_unreachable >= 202202L
    std::unreachable();
#elif defined(_MSC_VER) && !defined(__clang__)
    __assume(false);
#else
    __builtin_unreachable();
#endif
}

// 3. Strict-aliasing-safe wire reader when `std::start_lifetime_as<T>` (`P2590`) is missing!
// Never fall back to `reinterpret_cast<const T*>(src)` (UB if object lifetime was not started);
// `std::memcpy` into `T` compiles to an identical single load instruction under `-O2`!
template <typename T>
    requires std::is_trivially_copyable_v<T>
[[nodiscard]] inline T read_implicit_wire(const std::byte* src) noexcept {
#if defined(__cpp_lib_start_lifetime_as) && __cpp_lib_start_lifetime_as >= 202207L
    return *std::start_lifetime_as<const T>(src);
#else
    T out;
    std::memcpy(&out, src, sizeof(T));
    return out;
#endif
}

// 4. `MoveOnlyFn<R(Args...)>` fallback when `std::move_only_function` is missing (`libc++` 22)
#if defined(__cpp_lib_move_only_function) && __cpp_lib_move_only_function >= 202110L
template <typename Sig>
using MoveOnlyFn = std::move_only_function<Sig>;
#else
template <typename Sig>
class MoveOnlyFn;

template <typename R, typename... Args>
class MoveOnlyFn<R(Args...)> {
    struct Concept {
        virtual ~Concept() = default;
        virtual R call(Args...) = 0;
    };
    template <typename F>
    struct Model final : Concept {
        F fn;
        explicit Model(F&& f) : fn(std::move(f)) {}
        R call(Args... args) override { return std::invoke(fn, std::forward<Args>(args)...); }
    };
    std::unique_ptr<Concept> impl_;
public:
    MoveOnlyFn() = default;
    template <typename F>
        requires (!std::same_as<std::remove_cvref_t<F>, MoveOnlyFn>) && std::invocable<F&, Args...>
    MoveOnlyFn(F&& f) : impl_(std::make_unique<Model<std::decay_t<F>>>(std::forward<F>(f))) {}
    explicit operator bool() const noexcept { return static_cast<bool>(impl_); }
    R operator()(Args... args) { return impl_->call(std::forward<Args>(args)...); }
};
#endif

} // namespace cpp23_compat
#endif // CPP23_COMPAT_HPP
```

---

## 3. Migrating Off C++23 Library Removals & Deprecations (`P2166`, `P1413`)

### 1. `std::string(nullptr)` & `std::string_view(nullptr)` Deleted (`P2166R1`)
- **Problem:** `std::string s = nullptr;` and `std::string_view sv(0);` previously resolved to `const char*` constructors and crashed at runtime (`strlen(nullptr)` UB). C++23 explicitly deletes `basic_string(std::nullptr_t) = delete;` and `basic_string_view(std::nullptr_t) = delete;`.
- **Remaining runtime trap:** Passing a runtime variable `const char* cstr = getenv("FOO"); std::string_view sv(cstr);` **still compiles** and triggers UB if `cstr == nullptr`! Normalize nullable C strings with `std::string_view sv = cstr ? std::string_view{cstr} : std::string_view{};`.

### 2. Replacing Deprecated `std::aligned_storage` (`P1413R3`)
`std::aligned_storage_t<Len, Align>` is deprecated in C++23 because it is not a `std::byte`/`unsigned char` array (preventing implicit nested object creation) and invites missing-`std::launder` UB. Always use `alignas(T) std::byte buf[sizeof(T)]`:

```cpp
#include <cstddef>
#include <memory>
#include <new>
#include <utility>

template <typename T>
class ManualSlot {
    alignas(T) std::byte buf_[sizeof(T)]; // Idiomatic C++23 replacement for aligned_storage_t
    bool engaged_{false};
public:
    template <typename... Args>
    T& emplace(Args&&... args) {
        reset();
        T* p = std::construct_at(reinterpret_cast<T*>(buf_), std::forward<Args>(args)...);
        engaged_ = true;
        return *p;
    }
    void reset() noexcept {
        if (engaged_) {
            std::destroy_at(std::launder(reinterpret_cast<T*>(buf_)));
            engaged_ = false;
        }
    }
    ~ManualSlot() { reset(); }
};
```
