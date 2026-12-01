# SEI CERT C++ Memory, Lifetime, OOP, and Cryptographic Hygiene

*Synthesized from the CMU SEI CERT C++ Coding Standard (2016/2026 wiki), SEI CERT C rules inherited by C++, and OWASP/ANSSI cryptographic memory guidelines.*

## 1. High-Severity SEI CERT C++ Rule Map

| Rule ID | Summary | Typical Exploit / Failure Mode | Modern C++20/23 Mitigation |
| :--- | :--- | :--- | :--- |
| **`INT30-C` / `INT32-C`** | Pre-validate unsigned wrap & signed overflow | Wrapped `count * sizeof(T) + hdr` allocates tiny heap block -> heap buffer overflow | Check `count > (SIZE_MAX - hdr) / sizeof(T)` or `__builtin_mul_overflow` before allocation |
| **`EXP54-CPP`** | Never access an object outside its lifetime | UAF via dangling reference, invalidated `vector` iterator/`span`, or uninitialized read | Bind views tightly to call scopes; never return refs/views to temporaries; `-ftrivial-auto-var-init=zero` |
| **`EXP61-CPP`** | Lambda must not outlive reference-captured locals | Returning or queuing `[&]` lambda accesses popped stack frame -> RCE / info leak | Capture value/move (`[x, p = std::move(ptr)]`); forbid default `[&]` on async/stored callbacks |
| **`CTR50-CPP` / `STR50-CPP`** | Guarantee container indices & string bounds/nulls | Unchecked `operator[]` OOB; passing non-null-terminated `string_view::data()` to C `fopen`/`strlen` | Enable `_LIBCPP_HARDENING_MODE_FAST` / `_GLIBCXX_ASSERTIONS`; pass `czstring` or `std::string::c_str()` to C |
| **`OOP50-CPP`** | Do not invoke `virtual` functions in ctors or dtors | Derived subobject is not yet constructed (or already destroyed); dispatches to base or pure-virtual abort | Call `private` non-virtual helpers from ctors/dtors, or pass state explicitly into base constructor |
| **`OOP51-CPP`** | Do not slice derived objects | Passing `Derived` by value to `Base` copies only `Base` subobject, corrupting invariants | `= delete` copy/move constructors and assignment on polymorphic base classes (`C.67`); pass `Base&` / `unique_ptr<Base>` |
| **`ERR50-CPP` / `FIO51-CPP`** | Do not abruptly terminate with open RAII resources | `std::terminate()`, `std::abort()`, and `std::_Exit()` **do not unwind the stack**—destructors never run! | Close/flush files in an inner lexical scope *before* calling `terminate()`, and never throw out of `noexcept` / dtors |
| **`DCL50-CPP`** | Do not define C-style variadic (`...` / `va_list`) functions | Missing sentinel or mismatched `va_arg` type causes immediate stack-read/write UB | Use constrained variadic function templates (`template <std::integral... Ts>`) or `std::format` |

---

## 2. Overflow-Checked Allocation & Variadic Templates (`INT30-C`, `DCL50-CPP`)

Never test overflow *after* signed addition/multiplication (`if (a + b < a)` is UB and stripped by `-O2`):

```cpp
#include <concepts>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <new>
#include <stdexcept>

template <typename T>
[[nodiscard]] constexpr std::size_t checked_byte_size(std::size_t count,
                                                      std::size_t header_bytes = 0) {
    constexpr std::size_t max_sz = std::numeric_limits<std::size_t>::max();
    if (header_bytes > max_sz || count > (max_sz - header_bytes) / sizeof(T)) {
        throw std::bad_array_new_length{};
    }
    return header_bytes + count * sizeof(T);
}

// DCL50-CPP compliant replacement for C va_list integer accumulation
template <std::integral... Ints>
[[nodiscard]] constexpr std::int64_t checked_sum(Ints... vals) {
    std::int64_t total = 0;
    bool overflow = false;
    ((overflow = overflow || __builtin_add_overflow(total, vals, &total)), ...);
    if (overflow) {
        throw std::overflow_error{"signed overflow in checked_sum"};
    }
    return total;
}
```

---

## 3. Lifetime, OOP Hierarchy & Termination Safety (`EXP61-CPP`, `OOP50/51-CPP`, `FIO51-CPP`)

```cpp
#include <exception>
#include <fstream>
#include <memory>
#include <span>
#include <string>
#include <string_view>

// EXP61-CPP: Stored/returned lambda owns its state by move-capture (never [&]!)
[[nodiscard]] inline auto make_prefix_matcher(std::string prefix) {
    return [p = std::move(prefix)](std::string_view input) noexcept {
        return input.starts_with(p);
    };
}

// OOP50-CPP + OOP51-CPP: Non-slicable polymorphic base with non-virtual ctor/dtor hooks
class AuditSink {
public:
    explicit AuditSink(std::string_view id) { init_tag(id); } // non-virtual helper!
    virtual ~AuditSink() noexcept { clear_tag(); }            // non-virtual noexcept!

    AuditSink(const AuditSink&) = delete;                     // OOP51-CPP: blocks slicing
    AuditSink& operator=(const AuditSink&) = delete;
    AuditSink(AuditSink&&) = delete;
    AuditSink& operator=(AuditSink&&) = delete;

    [[nodiscard]] virtual bool write_record(std::span<const std::byte> rec) = 0;

private:
    void init_tag(std::string_view id) { tag_ = id; }
    void clear_tag() noexcept { tag_.clear(); }
    std::string tag_;
};

// FIO51-CPP: Force RAII destructor to flush/close BEFORE std::terminate()!
[[noreturn]] inline void record_fatal_and_terminate(const char* path,
                                                    std::string_view msg) noexcept {
    try {
        std::ofstream log{path, std::ios::out | std::ios::app};
        log << msg << '\n';
    } catch (...) {
        // Swallow I/O exceptions on fatal path so destructor still runs cleanly
    } // <-- log.~basic_ofstream() closes file descriptor HERE
    std::terminate();
}
```

---

## 4. Cryptographic Secret Erasure, Constant-Time Compare & OS CSPRNGs

### Dead-Store-Resistant `SecretBuffer` (`MSC06-C`)
Optimizing compilers delete `std::memset(key, 0, sizeof(key))` or `std::ranges::fill(key, 0)` at the end of a destructor because `key` is never read again. Combine an explicit platform wipe with an optimizer memory barrier, and isolate secret keys from public IV/scratch buffers:

```cpp
#include <array>
#include <cstddef>
#include <cstring>
#include <span>

#if defined(_WIN32)
#include <windows.h>
#endif

inline void secure_zero_memory(void* ptr, std::size_t len) noexcept {
    if (ptr == nullptr || len == 0) {
        return;
    }
#if defined(__STDC_LIB_EXT1__)
    (void)memset_s(ptr, len, 0, len);
#elif defined(_WIN32)
    SecureZeroMemory(ptr, len);
#else
    volatile auto* vp = static_cast<volatile unsigned char*>(ptr);
    for (std::size_t i = 0; i < len; ++i) {
        vp[i] = 0U;
    }
#if defined(__GNUC__) || defined(__clang__)
    asm volatile("" : : "r"(ptr) : "memory");
#endif
#endif
}

template <std::size_t N>
class SecretBuffer {
public:
    SecretBuffer() noexcept = default;
    SecretBuffer(const SecretBuffer&) = delete;
    SecretBuffer& operator=(const SecretBuffer&) = delete;
    SecretBuffer(SecretBuffer&&) = delete;
    SecretBuffer& operator=(SecretBuffer&&) = delete;

    ~SecretBuffer() noexcept { secure_zero_memory(bytes_.data(), bytes_.size()); }

    [[nodiscard]] std::span<std::byte, N> span() noexcept { return bytes_; }
    [[nodiscard]] std::span<const std::byte, N> span() const noexcept { return bytes_; }

private:
    alignas(16) std::array<std::byte, N> bytes_{};
};
```
*(For long-lived server master keys on POSIX, also pin pages with `mlock()` so secrets never hit swap, and mark pages `madvise(..., MADV_DONTDUMP)` on Linux.)*

### Constant-Time MAC / Token Verification & OS CSPRNGs (`MSC50-CPP`)
- **Never** compare HMACs, session tokens, or password hashes with `std::memcmp`, `std::equal`, or `std::string_view::operator==` (early exit leaks prefix length via timing).
- **Never** generate keys, nonces, salts, or session IDs with `std::mt19937`, `std::rand()`, or unverified `std::random_device` (historical MinGW implementations were deterministic!). Call OS kernel CSPRNGs directly:

```cpp
#include <cerrno>
#include <cstddef>
#include <span>
#include <system_error>

#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__)
#include <stdlib.h>
#elif defined(__linux__)
#include <sys/random.h>
#elif defined(_WIN32)
#include <windows.h>
#include <bcrypt.h>
#endif

[[nodiscard]] inline bool ct_equal(std::span<const std::byte> a,
                                   std::span<const std::byte> b) noexcept {
    if (a.size() != b.size()) {
        return false;
    }
    volatile unsigned char diff = 0U;
    for (std::size_t i = 0; i < a.size(); ++i) {
        diff = static_cast<unsigned char>(
            diff | static_cast<unsigned char>(a[i] ^ b[i]));
    }
    return ((1U & ((static_cast<unsigned int>(diff) - 1U) >> 8U)) != 0U);
}

inline void fill_csprng(std::span<std::byte> out) {
    if (out.empty()) {
        return;
    }
#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__)
    arc4random_buf(out.data(), out.size());
#elif defined(__linux__)
    std::size_t done = 0;
    while (done < out.size()) {
        ssize_t rc = ::getrandom(out.data() + done, out.size() - done, 0);
        if (rc < 0) {
            if (errno == EINTR) continue;
            throw std::system_error{errno, std::generic_category(), "getrandom"};
        }
        done += static_cast<std::size_t>(rc);
    }
#elif defined(_WIN32)
    NTSTATUS st = BCryptGenRandom(nullptr, reinterpret_cast<PUCHAR>(out.data()),
                                  static_cast<ULONG>(out.size()),
                                  BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (st < 0) {
        throw std::runtime_error{"BCryptGenRandom failed"};
    }
#endif
}
```
