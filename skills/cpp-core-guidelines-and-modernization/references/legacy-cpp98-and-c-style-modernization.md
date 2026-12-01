# Legacy C / C++98 to Modern C++20/23 Refactoring Playbook & GSL Vocabulary

*Synthesized from ISO C++ Core Guidelines (`CPL: C-Style Programming`, `GSL: Guidelines Support Library`, `Appendix B: Modernizing Code`) and Ayman Alheraki, "Modern C++ From Zero to Professional" (2026, Ch. 31–32).*

## 1. Side-by-Side Legacy -> C++20/23 Modernization Matrix

| Legacy C / C++98 Construct | Defect / Maintenance Hazard | Modern C++20/23 Replacement | Automated `clang-tidy` Check |
| :--- | :--- | :--- | :--- |
| `#define BUF_SZ 1024` | Untyped, unscoped, invisible in debuggers | `inline constexpr std::size_t buf_sz = 1024;` | `cppcoreguidelines-macro-usage` |
| `#define MAX(a,b) ((a)>(b)?(a):(b))` | Double-evaluates `MAX(i++, j++)`; no type safety | `std::max` or constrained `constexpr` template / `consteval` | `cppcoreguidelines-macro-usage` |
| `#define LOG(m) log(__FILE__, __LINE__, m)` | Macro bloat, pollutes all namespaces | Default parameter `std::source_location::current()` | — |
| `NULL` or `0` for pointers | Ambiguous `int` overload resolution (`f(0)` calls `f(int)`) | `nullptr` (`std::nullptr_t`) | `modernize-use-nullptr` |
| `typedef void (*Cb)(int);` | Hard-to-read declarators; cannot be templated | `using Cb = void (*)(int);` (supports alias templates!) | `modernize-use-using` |
| `T arr[N];` + `f(arr, N)` | Array-to-pointer decay loses extent; OOB risk | `std::array<T, N>` (storage) + `std::span<T>` (view) | `modernize-avoid-c-arrays` |
| `new T(...)` / `delete p` | Leaks on exceptions, double-free, unclear ownership | `std::make_unique<T>(...)` (`std::shared_ptr` only if shared) | `cppcoreguidelines-owning-memory` |
| `new T[n]` / `delete[] p` / `malloc` | Loses length `n`; `malloc` skips constructors! | `std::vector<T>` (or `std::string` for text) | `cppcoreguidelines-no-malloc` |
| `(T)expr` or `T(expr)` C-cast | Silently chains `const_cast` + `reinterpret_cast`! | `static_cast<T>`, `dynamic_cast<T>`, `std::bit_cast<To>`, `narrow<T>` | `cppcoreguidelines-pro-type-cstyle-cast` |
| `union U { int i; float f; };` | Reading inactive member is **undefined behavior** in C++! | `std::variant<int, float>` (tagged) or `std::bit_cast` (bits) | `cppcoreguidelines-pro-type-union-access` |
| `enum Color { RED, GREEN };` | Leaks `RED` into enclosing scope; implicit `int` conversion | `enum class Color : std::uint8_t { Red, Green };` | `modernize-use-scoped-enums` |
| Virtual overrides missing `override` | Signature mismatch silently hides base method instead of overriding | `virtual ~Base() = default;` + `void fn() override;` | `modernize-use-override` |
| `void register_cb(void (*fn)(void*), void* ctx)` | Type-erased `void*` cast UB; manual context lifetime | `template <std::invocable F>` or `std::move_only_function` / `std::function` | — |
| `printf` / `sprintf` / `va_list` | Format-string exploits, buffer overruns, `va_arg` stack UB | `std::format` / `std::print` (C++23) or variadic templates | `modernize-use-std-print` |
| `#ifndef _FOO_H_` | Leading `_Capital` is reserved UB | `#ifndef MYPKG_FOO_HPP` (or `#pragma once` per house rule) | `bugprone-reserved-identifier` |
| Inheritance for code reuse (`class App : public Logger`) | Tight coupling, slicing, fragile base class (Ch. 32.5) | Member composition (`Logger logger_;`) or concepts | — |

---

## 2. Zero-Dependency GSL Vocabulary (`not_null`, `narrow`, `narrow_cast`, `finally`)

When linking `Microsoft.GSL` (`<gsl/gsl>`) is not feasible, encapsulate these four Core Guidelines primitives in a project foundation header (`P.11` / `GSL`):

```cpp
#include <concepts>
#include <stdexcept>
#include <type_traits>
#include <utility>

namespace app::gsl {

struct narrowing_error : std::runtime_error {
    narrowing_error() : std::runtime_error{"narrowing conversion changed value"} {}
};

// Marks intentional, reviewed truncation so grep/audits can find it (GSL.util)
template <typename To, typename From>
[[nodiscard]] constexpr To narrow_cast(From v) noexcept {
    return static_cast<To>(v);
}

// Checked integral narrowing using C++20 mixed-sign-safe std::cmp_not_equal (ES.46)
template <std::integral To, std::integral From>
[[nodiscard]] constexpr To narrow(From v) {
    if (std::cmp_not_equal(v, static_cast<To>(v))) {
        throw narrowing_error{};
    }
    return static_cast<To>(v);
}

// Compile-time & runtime non-null pointer contract (F.23 / I.12)
template <typename Ptr>
    requires std::is_pointer_v<Ptr>
class not_null {
public:
    not_null(std::nullptr_t) = delete;
    not_null& operator=(std::nullptr_t) = delete;

    constexpr explicit(false) not_null(Ptr p) : ptr_{p} {
        if (ptr_ == nullptr) {
            throw std::invalid_argument{"not_null received nullptr"};
        }
    }

    [[nodiscard]] constexpr Ptr get() const noexcept { return ptr_; }
    [[nodiscard]] constexpr operator Ptr() const noexcept { return ptr_; }
    [[nodiscard]] constexpr Ptr operator->() const noexcept { return ptr_; }
    [[nodiscard]] constexpr decltype(auto) operator*() const noexcept { return *ptr_; }

private:
    Ptr ptr_;
};

// Scope guard for one-off C cleanup actions lacking a dedicated RAII type (E.19)
template <std::invocable F>
class final_action {
public:
    constexpr explicit final_action(F fn) noexcept : fn_{std::move(fn)} {}
    final_action(const final_action&) = delete;
    final_action& operator=(const final_action&) = delete;
    final_action(final_action&& other) noexcept
        : fn_{std::move(other.fn_)}, active_{std::exchange(other.active_, false)} {}
    ~final_action() noexcept {
        if (active_) {
            fn_();
        }
    }

private:
    F fn_;
    bool active_{true};
};

template <std::invocable F>
[[nodiscard]] constexpr auto finally(F&& fn) noexcept {
    return final_action<std::decay_t<F>>{std::forward<F>(fn)};
}

using czstring = const char*; // Explicit null-terminated C string alias (GSL.view)

} // namespace app::gsl
```

---

## 3. Replacing Macros, Type-Punning Casts & `void*` Callbacks

```cpp
#include <bit>
#include <concepts>
#include <cstdint>
#include <format>
#include <functional>
#include <source_location>
#include <string>
#include <string_view>

// 1. Replace __FILE__ / __LINE__ logging macros with std::source_location (C++20)
[[nodiscard]] inline std::string format_audit(
    std::string_view event,
    std::source_location loc = std::source_location::current()) {
    return std::format("{}:{}: {}", loc.file_name(), loc.line(), event);
}

// 2. Replace UB *(uint32_t*)&flt or union type-punning with constexpr std::bit_cast (C++20)
[[nodiscard]] constexpr std::uint32_t float_bits(float v) noexcept {
    return std::bit_cast<std::uint32_t>(v);
}

// 3. Replace void (*cb)(void* ctx) with zero-overhead constrained templates
//    (or std::move_only_function<void()> when #ifdef __cpp_lib_move_only_function is available;
//     note libstdc++ 12+ and MSVC 19.32+ ship it, while Apple Clang 21 libc++ still requires
//     std::function or a template parameter)
template <std::invocable<std::uint64_t> Callback>
void poll_metrics(std::uint64_t sample, Callback&& on_sample) {
    std::invoke(std::forward<Callback>(on_sample), sample);
}
```

---

## 4. Clean `extern "C"` Boundary Wrapping (`CPL.1–CPL.3`) & Gradual Adoption (`App. B`)

Never let raw C handles, `(unsigned char*, size_t)` pairs, or C error codes leak across your C++ codebase (`CPL.3`). Wrap C libraries once at the boundary, and **never allow C++ exceptions to unwind across an `extern "C"` frame** (immediate UB!):

```cpp
#include <cstddef>
#include <memory>
#include <span>
#include <stdexcept>

extern "C" {
struct c_cipher_ctx;
c_cipher_ctx* c_cipher_create(int mode) noexcept;
void c_cipher_destroy(c_cipher_ctx* ctx) noexcept;
int c_cipher_update(c_cipher_ctx* ctx, const unsigned char* in, std::size_t len) noexcept;
}

struct CipherDeleter {
    void operator()(c_cipher_ctx* ctx) const noexcept { c_cipher_destroy(ctx); }
};

class CipherSession {
public:
    explicit CipherSession(int mode) : ctx_{c_cipher_create(mode)} {
        if (!ctx_) {
            throw std::runtime_error{"c_cipher_create failed"};
        }
    }

    void update(std::span<const std::byte> chunk) {
        const int rc = c_cipher_update(
            ctx_.get(),
            reinterpret_cast<const unsigned char*>(chunk.data()),
            chunk.size());
        if (rc != 0) {
            throw std::runtime_error{"c_cipher_update error"};
        }
    }

private:
    std::unique_ptr<c_cipher_ctx, CipherDeleter> ctx_;
};

// Exporting a C-callable callback from C++: catch ALL exceptions before returning to C!
extern "C" inline int mypkg_c_hook(const unsigned char* buf, std::size_t len) noexcept {
    if (buf == nullptr && len != 0) {
        return -1;
    }
    try {
        std::span<const std::byte> view{reinterpret_cast<const std::byte*>(buf), len};
        return view.empty() ? 0 : 1;
    } catch (...) {
        return -2; // Translate C++ exception -> integer error code at ABI boundary
    }
}
```

### Gradual Modernization Sequence for Million-Line Codebases (`Appendix B`)
1. **Turn on non-breaking compiler/tidy gates on new & touched files first** (`-Wall -Wextra -Wconversion`, `clang-tidy-diff.py` in CI).
2. **Harden module interfaces before internals:** Upgrade function boundaries from `(T*, int)` and owning `T*` to `std::span<T>`, `std::string_view`, and `std::unique_ptr<T>` (using `gsl::owner<T*>` temporarily where ABI freezes signatures).
3. **Run safe mechanical `clang-tidy --fix` passes in isolated commits:** `modernize-use-nullptr`, `modernize-use-override`, `modernize-use-using`—never mix automated syntax diffs with behavioral changes.
4. **Prioritize high-exposure components:** Refactor untrusted network/file parsers and resource-leaking error paths to RAII containers (`std::vector`, `std::string`) before touching stable internal math modules.
