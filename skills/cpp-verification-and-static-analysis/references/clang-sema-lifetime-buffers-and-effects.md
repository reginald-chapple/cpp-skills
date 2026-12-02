# Clang Sema Contracts: Lifetime Safety, Safe Buffers, Thread Safety & Function Effects

*Distilled from LLVM Clang `LifetimeSafety.md`, `CheckExprLifetime.cpp`, `SafeBuffers.md`, `ThreadSafetyAnalysis.md`, and `FunctionEffectAnalysis.md`, empirically verified on Apple Clang 21 (`-std=c++23`).*

## 1. Clang Front-End Contract Passes at a Glance

| Verification Pass | Activation Flags | Core Annotations | Bugs Caught at Compile Time (`0` Runtime Cost) |
| :--- | :--- | :--- | :--- |
| **Lifetime Safety** (Polonius CFG loans + Sema) | `-Xclang -flifetime-safety -Wlifetime-safety-permissive -Wlifetime-safety-validations -Wdangling -Wdangling-gsl -Wreturn-stack-address` | `[[clang::lifetimebound]]`, `[[clang::noescape]]`, `[[gsl::Owner]]`, `[[gsl::Pointer]]` | Use-after-scope (`v = local`), UAF after `delete`, stack-return via view, dangling view fields, escaping `noescape` callbacks |
| **C++ Safe Buffers** | `-Wunsafe-buffer-usage` + `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` | `[[clang::unsafe_buffer_usage]]`, `#pragma clang unsafe_buffer_usage begin/end` | Raw pointer `p[i]` / `p + n`, `memcpy`, `unique_ptr<T[]>::operator[]`, unverified `std::span(ptr, len)`, `&vec[0]` decay |
| **Thread Safety** (Capability type system) | `-Wthread-safety -Wthread-safety-negative` | `CAPABILITY("mutex")`, `SCOPED_CAPABILITY`, `GUARDED_BY`, `PT_GUARDED_BY`, `REQUIRES`, `EXCLUDES`, `ACQUIRED_BEFORE` | Unprotected shared reads/writes, lock-order inversion, double lock/missing unlock, calling `EXCLUDES(mu)` while holding `mu` |
| **Function Effects** (Realtime / hot-path) | `-Wfunction-effects -Wperf-constraint-implies-noexcept` | `noexcept [[clang::nonblocking]]`, `noexcept [[clang::nonallocating]]`, `[[clang::blocking]]` | Heap `new`/`delete`, `throw`/`catch`, `static` local init locks, `thread_local`, unannotated indirect/extern calls |

> **Apple Clang 21 / Clang 21 Trap:** Passing `-Wlifetime-safety-permissive` alone is accepted without error on Clang 21, **but the CFG loan pass does not execute unless `-Xclang -flifetime-safety` is also passed!** Always verify with a known use-after-scope probe or pass `-Xclang -flifetime-safety` on Clang 21.

---

## 2. Lifetime Safety Annotations & Move-First-Then-Alias

Clang distinguishes **Owners** (`std::string`, `std::vector`, `std::unique_ptr`, or custom `[[gsl::Owner]]`) from **Pointers/Views** (`std::string_view`, `std::span`, raw pointers, or custom `[[gsl::Pointer]]`). Without `[[clang::lifetimebound]]` on view-returning methods/constructors, cross-call borrows are treated optimistically and dangling temporaries slip past Sema.

- **Method & parameter `[[clang::lifetimebound]]`:** Place after `const`/`noexcept` on member functions whose return borrows `*this`, and on parameters whose storage backs the return value or constructed view.
- **Move-first-then-alias rule:** Clang's scope-based loan tracker flags aliasing *before* `std::move` (`p = a.get(); b = std::move(a);`) under `-Wlifetime-safety-strict`. Always transfer ownership **first**, then form views/pointers from the destination owner (`b = std::move(a); p = b.get();`).
- **Experimental invalidation check:** Add `-Wlifetime-safety-experimental-invalidation` during deep audits to flag container element pointers/iterators used across `vector::push_back`, `unique_ptr::reset`, or `std::destroy_at`.

```cpp
// Compile: clang++ -std=c++23 -Xclang -flifetime-safety -Wlifetime-safety-permissive \
//   -Wlifetime-safety-validations -Wdangling -Werror -fsyntax-only lifetime_contracts.cpp
#include <cstddef>
#include <memory>
#include <string>
#include <string_view>
#include <utility>

struct [[gsl::Owner]] PacketBuffer {
    std::string payload;
    explicit PacketBuffer(std::string s) noexcept : payload(std::move(s)) {}

    // Binds returned view lifetime to *this; PacketBuffer{"tmp"}.header() now warns!
    [[nodiscard]] std::string_view header() const noexcept [[clang::lifetimebound]] {
        return std::string_view{payload}.substr(0, payload.size() < 4 ? payload.size() : 4);
    }
};

struct [[gsl::Pointer]] PacketSlice {
    std::string_view bytes;
    PacketSlice() = default;
    explicit PacketSlice(const PacketBuffer& buf [[clang::lifetimebound]]) noexcept
        : bytes(buf.header()) {}
};

// Callback promises never to stash 'slice' in a global or member (-Wlifetime-safety-noescape)
template <class Fn>
void inspect_slice(const PacketSlice* slice [[clang::noescape]], Fn&& fn) {
    std::forward<Fn>(fn)(slice->bytes);
}

int verify_move_first_then_alias() {
    std::unique_ptr<PacketBuffer> dst;
    PacketSlice view;
    {
        auto src = std::make_unique<PacketBuffer>("PING:42");
        dst = std::move(src);       // 1. Transfer ownership FIRST
        view = PacketSlice{*dst};   // 2. Borrow from surviving owner 'dst'
    }
    std::size_t len = 0;
    inspect_slice(&view, [&](std::string_view sv) { len = sv.size(); });
    return len == 4 ? 0 : 1;
}
```

---

## 3. C++ Safe Buffers (`-Wunsafe-buffer-usage`) & Boundary Quarantine

`-Wunsafe-buffer-usage` enforces continuous bounds propagation from allocation site (`std::array`, `std::vector`) through safe views (`std::span`), paired with `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` so `span::operator[]` traps deterministically on OOB.

- **Never forge `std::span(target_ptr, source_len)`:** Construct `std::span` with the target's **actual** allocation count, then slice via `.first(desired_len)` (which bounds-checks `desired_len <= target_size` in `fast` hardening mode!).
- **Quarantine C interop in tiny audited helpers:** Prefer `#pragma clang unsafe_buffer_usage begin/end` over `#pragma clang diagnostic ignored` so security auditors can grep every raw-pointer adoption point in one command. Mark legacy `(T*, size_t)` overloads `[[clang::unsafe_buffer_usage]]` while delegating to the safe `std::span<T>` overload.

```cpp
// Compile: clang++ -std=c++23 -O2 -Wunsafe-buffer-usage -Werror \
//   -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST -fsyntax-only safe_buffers.cpp
#include <array>
#include <cstddef>
#include <cstdint>
#include <span>

// Audited C-ABI boundary quarantine: caller MUST supply exact allocation count of 'ptr'.
#pragma clang unsafe_buffer_usage begin
template <class T>
[[nodiscard]] constexpr std::span<T> unsafe_forge_span(T* ptr, std::size_t actual_count) noexcept {
    return std::span<T>{ptr, actual_count};
}
#pragma clang unsafe_buffer_usage end

[[nodiscard]] constexpr std::uint32_t checksum_bytes(std::span<const std::uint8_t> buf) noexcept {
    std::uint32_t acc = 0;
    for (std::uint8_t b : buf) {
        acc += b;
    }
    return acc;
}

// Legacy ABI compatibility shim: flags callers under -Wunsafe-buffer-usage to migrate to span
[[clang::unsafe_buffer_usage]]
[[nodiscard]] inline std::uint32_t checksum_bytes(const std::uint8_t* ptr, std::size_t n) noexcept {
    return checksum_bytes(unsafe_forge_span(ptr, n));
}

constexpr bool verify_safe_slice() {
    std::array<std::uint8_t, 8> frame{1, 2, 3, 4, 5, 6, 7, 8};
    auto prefix = std::span{frame}.first(4); // Hardened bounds check in fast mode
    return checksum_bytes(prefix) == 10u;
}
static_assert(verify_safe_slice());
```

---

## 4. Compile-Time Thread Safety (`-Wthread-safety`) & Function Effects (`[[clang::nonblocking]]`)

Wrap `std::mutex` in a thin `CAPABILITY("mutex")` + `SCOPED_CAPABILITY` RAII pair so Clang statically verifies lock acquisition, `GUARDED_BY` member access, `ACQUIRED_BEFORE` lock ordering, and negative capabilities (`EXCLUDES(mu_)` / `REQUIRES(!mu_)`). On real-time or lock-free paths, combine `noexcept [[clang::nonblocking]]` with `-Wfunction-effects` to statically ban heap allocation, `throw`/`catch`, `static` local initialization locks, `thread_local`, and unannotated calls (`std::function` strips `nonblocking`—accept templated callables or `[[clang::nonblocking]]` function pointers instead!).

```cpp
// Compile: clang++ -std=c++23 -Wthread-safety -Wthread-safety-negative \
//   -Wfunction-effects -Wperf-constraint-implies-noexcept -Werror -fsyntax-only effects_threads.cpp
#include <algorithm>
#include <cstddef>
#include <mutex>
#include <span>

#if defined(__clang__)
#define TSA_ATTR(x) __attribute__((x))
#else
#define TSA_ATTR(x)
#endif

class TSA_ATTR(capability("mutex")) CheckedMutex {
    std::mutex mu_;
public:
    void lock() TSA_ATTR(acquire_capability()) { mu_.lock(); }
    // Place GNU __attribute__ AFTER noexcept on member declarators!
    void unlock() noexcept TSA_ATTR(release_capability()) { mu_.unlock(); }
    [[nodiscard]] const CheckedMutex& operator!() const noexcept { return *this; }
};

class TSA_ATTR(scoped_lockable) CheckedLock {
    CheckedMutex& mu_;
public:
    explicit CheckedLock(CheckedMutex& mu) TSA_ATTR(acquire_capability(mu)) : mu_(mu) { mu_.lock(); }
    ~CheckedLock() noexcept TSA_ATTR(release_capability()) { mu_.unlock(); }
    CheckedLock(const CheckedLock&) = delete;
    CheckedLock& operator=(const CheckedLock&) = delete;
};

class TelemetryLedger {
    mutable CheckedMutex mu_;
    double total_ TSA_ATTR(guarded_by(mu_)) = 0.0;
public:
    // requires_capability(!mu_) enforces negative capability under -Wthread-safety-negative
    void record(double sample) TSA_ATTR(requires_capability(!mu_)) {
        CheckedLock lk{mu_};
        add_locked(sample);
    }
    [[nodiscard]] double snapshot() const TSA_ATTR(requires_capability(!mu_)) {
        CheckedLock lk{mu_};
        return total_;
    }
private:
    void add_locked(double v) noexcept TSA_ATTR(requires_capability(mu_)) { total_ += v; }
};

// Statically proven: no new/delete, no locks, no throw/catch, no static-local init, no thread_local
[[nodiscard]] inline float clamp_gain_rt(std::span<float> samples, float limit) noexcept
    [[clang::nonblocking]] {
    float peak = 0.0f;
    for (float& x : samples) {
        x = std::clamp(x, -limit, limit); // Inline constexpr template inferred nonblocking
        peak = (x > peak) ? x : peak;
    }
    return peak;
}
```
