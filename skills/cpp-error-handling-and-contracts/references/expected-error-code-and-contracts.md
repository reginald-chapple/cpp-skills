# `std::expected<T, E>`, `<system_error>` Categories & Interface Contracts

Distilled from **ISO C++ Core Guidelines (`E.1`–`E.8`, `E.26`–`E.28`)**, **cppreference C++23 (`<expected>`, `<system_error>`, `<source_location>`)**, and **WG21 `P2900` Contracts**.

## 1. Architectural Error-Mechanism Decision Matrix

| Mechanism | Happy-Path / Error Cost | Heap / RTTI Required? | Ideal Architectural Boundary | Anti-Pattern to Reject |
| :--- | :--- | :--- | :--- | :--- |
| **`throw` / `try`–`catch`** | `~0` cycles happy path; `1–10 us` unwind on throw | Yes (cxa exception buffer + RTTI) | Constructors (`E.5`), operators, deep call graphs, rare invariant/resource failures. | Throwing on routine user-input validation or high-frequency network parse loops (`E.3`). |
| **`std::expected<T, E>`** *(C++23)* | Deterministic register/stack union + branch | **No** (if `T` and `E` are inline) | Parsers, network/RPC codecs, file/DB queries, `-fno-exceptions` codebases. | Calling unchecked `.value()` without handling `.error()`, or stuffing heavy heap strings in `E` on hot paths. |
| **`std::error_code`** | Two pointers (`int` + `const error_category*`, `16 B`) | **Zero** (category is static singleton!) | Low-level OS/POSIX/Win32 wrappers, `<filesystem>`, ABI-stable C++ libraries (`E.27`). | Reading global `errno` several statements after a syscall (`E.28`—clobbered by logging/allocations!). |
| **`std::optional<T>`** | Inline `T` + `bool` flag | **No** | Lookup/query functions where "not found" is normal and unambiguous (`find_key`). | Returning `nullopt` from multi-cause I/O or parser operations where callers need to know *why* it failed! |
| **Precondition trap (`Expects`)** | 1 branch in hardened builds (`0` if elided, never caught!) | **Zero** | Narrow-contract caller bugs (`index < size()`, `ptr != nullptr`, `min <= max`). | Validating untrusted external wire/user data with `assert()` (compiled out under `-DNDEBUG`!). |

---

## 2. `std::expected<T, E>` & `<system_error>` Design Rules

1. **Keep `E` lightweight and copyable (`enum class` or `std::error_code`):**
   - `sizeof(std::expected<T, E>)` is `max(sizeof(T), sizeof(E)) + align`. Using a 1-to-4-byte `enum class` keeps `expected<uint64_t, ParseErrc>` in **two CPU registers**!
2. **Check `has_value()` / `if (res)` before `*res`, and compose via monadic operations:**
   - Just like `std::optional`, dereferencing `*res` or `res->m` when `!res.has_value()` is **Undefined Behavior** (whereas `res.value()` throws `std::bad_expected_access<E>`).
   - Chain multi-step pipelines without nested `if (!r) return std::unexpected{r.error()};` boilerplate using C++23 `.and_then(fn)` (`T -> expected<U, E>`), `.transform(fn)` (`T -> U`), `.or_else(fn)` (`E -> expected<T, E>`), and `.transform_error(fn)` (`E -> E2`).
   - Use **`std::expected<void, E>`** for fallible side-effecting functions (`write_header() -> std::expected<void, IoErrc>`, returning `{}` on success).
3. **Bridge domain `enum class` errors into `std::error_code` without allocations:**
   - Specialize `std::is_error_code_enum<MyErrc> : std::true_type` and provide an ADL `make_error_code(MyErrc)` returning `{static_cast<int>(e), my_category()}` where `my_category()` holds a `static const` singleton (`std::error_category` compares categories by **singleton address**!).

---

## 3. Compile-Verified `std::expected`, Custom `error_category` & Narrow Contracts

```cpp
#include <cassert>
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <expected>
#include <source_location>
#include <string>
#include <string_view>
#include <system_error>

// 1. Zero-Allocation Custom std::error_category + ADL make_error_code (E.27, E.28)
enum class ConfigErrc : int {
    EmptyInput     = 1,
    MalformedInt   = 2,
    PortOutOfRange = 3,
};

template <>
struct std::is_error_code_enum<ConfigErrc> : std::true_type {};

struct ConfigErrorCategory final : std::error_category {
    [[nodiscard]] const char* name() const noexcept override { return "config"; }
    [[nodiscard]] std::string message(int ev) const override {
        switch (static_cast<ConfigErrc>(ev)) {
            case ConfigErrc::EmptyInput:     return "empty configuration token";
            case ConfigErrc::MalformedInt:   return "malformed integer syntax";
            case ConfigErrc::PortOutOfRange: return "TCP port outside [1, 65535]";
        }
        return "unknown config error";
    }
};

// CRITICAL: Must return a reference to a single process-wide static instance!
[[nodiscard]] inline const std::error_category& config_category() noexcept {
    static const ConfigErrorCategory instance{};
    return instance;
}

[[nodiscard]] inline std::error_code make_error_code(ConfigErrc e) noexcept {
    return {static_cast<int>(e), config_category()};
}

// 2. C++23 std::expected<T, E> Monadic Pipeline (.and_then / .transform / expected<void, E>)
[[nodiscard]] std::expected<std::int64_t, ConfigErrc>
parse_i64(std::string_view sv) noexcept {
    if (sv.empty()) {
        return std::unexpected{ConfigErrc::EmptyInput};
    }
    std::int64_t val{};
    const auto [ptr, ec] = std::from_chars(sv.data(), sv.data() + sv.size(), val);
    if (ec != std::errc{} || ptr != sv.data() + sv.size()) {
        return std::unexpected{ConfigErrc::MalformedInt};
    }
    return val;
}

[[nodiscard]] std::expected<std::uint16_t, ConfigErrc>
parse_tcp_port(std::string_view sv) noexcept {
    return parse_i64(sv)
        .and_then([](std::int64_t raw) -> std::expected<std::uint16_t, ConfigErrc> {
            if (raw < 1 || raw > 65535) {
                return std::unexpected{ConfigErrc::PortOutOfRange};
            }
            return static_cast<std::uint16_t>(raw);
        });
}

// 3. Preconditions & Postconditions for Narrow Contracts (E.7, E.8, E.26)
// Distinguish EXTERNAL INPUT VALIDATION (`parse_tcp_port` returns `std::expected`) from
// INTERNAL CALLER PRECONDITIONS (`privileged_port_offset` traps immediately on logic bugs!):
constexpr void contract_check(bool cond,
                              const char* expr,
                              std::source_location loc = std::source_location::current()) noexcept {
    if (!cond) {
        (void)expr;
        (void)loc;
        std::abort(); // Hardened fail-fast even when -DNDEBUG disables <cassert> assert()!
    }
}
#define CPP_EXPECTS(cond) contract_check((cond), #cond)
#define CPP_ENSURES(cond) contract_check((cond), #cond)

[[nodiscard]] constexpr std::uint16_t privileged_port_offset(std::uint16_t port) noexcept {
    CPP_EXPECTS(port >= 1024u); // Precondition: caller MUST supply a non-privileged port
    const auto offset = static_cast<std::uint16_t>(port - 1024u);
    CPP_ENSURES(offset <= 64511u);
    return offset;
}

void verify_expected_and_contracts() {
    auto ok = parse_tcp_port("8080");
    assert(ok.has_value() && *ok == 8080);
    assert(privileged_port_offset(*ok) == 7056);

    auto bad = parse_tcp_port("70000");
    assert(!bad.has_value() && bad.error() == ConfigErrc::PortOutOfRange);

    // Seamless zero-allocation promotion to std::error_code at subsystem boundaries:
    std::error_code ec = bad.error();
    assert(ec == ConfigErrc::PortOutOfRange);
    assert(ec.category().name() == std::string_view{"config"});
}
```

---

## 4. C++20/23 Preconditions vs. ISO C++26 Contracts (`P2900`) Preview

- **Never use `<cassert>` `assert(validate_input(pkt))` for security or side effects:** `assert(...)` expands to `((void)0)` in release builds (`-DNDEBUG`), completely deleting both the check and any function call inside it!
- **Prefer type-system & compile-time contracts first (`E.7`):** Replace nullable `T*` with `T&` or `std::span<T, N>`, raw `int` flags with scoped `enum class`, and template assumptions with C++20 `requires` clauses so invalid states cannot compile.
- **C++26 Contracts (`P2900`) syntax preview (`-std=c++2c` only—NOT valid in `-std=c++23`!):**
  - Function declarations gain `int isqrt(int x) pre(x >= 0) post(r: r >= 0);` and bodies gain `contract_assert(cond);` (distinct from contextual `assert`). Until toolchains ship full C++26 `P2900` semantics (`ignore` / `observe` / `enforce` / `quick_enforce`), use hardened `CPP_EXPECTS` / `GSL` `Expects` macros in C++20/23 codebases.
