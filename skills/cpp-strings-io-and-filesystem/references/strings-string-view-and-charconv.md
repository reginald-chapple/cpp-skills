# `std::string`, `std::string_view` Lifetimes & Zero-Alloc `<charconv>`

Distilled from **ISO C++ Core Guidelines (`SL.str.1`–`SL.str.12`)**, **SEI CERT C++ (`STR50-CPP`–`STR53-CPP`)**, and **cppreference C++20/C++23 (`<string>`, `<string_view>`, `<charconv>`)**.

## 1. Text Representation & Parameter Passing Matrix

| Type | Ownership & Null-Termination | Pass Convention | Primary Use Case & Critical Pitfall |
| :--- | :--- | :--- | :--- |
| **`std::string`** | Owns contiguous heap/SSO buffer; **always null-terminated** (`s.c_str()`, `s.data()`). | By value when sink owns/stores (`std::move(s)`); `std::string&` for in-place mutation. | Owning text (`SL.str.1`). Small String Optimization (SSO, ~15–22 bytes) avoids heap allocs for short tokens, **invalidating interior pointers on move**! |
| **`std::string_view`** | Non-owning `{const char*, size_t}` (`16 B`); **`data()` is NOT guaranteed null-terminated!** | **By value** (`std::string_view sv`, 2 registers—faster than `const std::string&`!). | Read-only slicing/parsing (`SL.str.2`). **Never** pass `sv.data()` to `fopen`/`printf("%s")` or outlive the backing character buffer! |
| **`const char*` (`czstring`)** | Non-owning pointer to `'\0'`-terminated C string (`SL.str.3`). | By value (`const char*`). | C/POSIX FFI boundaries (`open`, `dlopen`, `getenv`). Always check `!= nullptr` before constructing `string` or `string_view`! |
| **`std::span<char>`** | Non-owning mutable `{char*, size_t}`; not null-terminated (`SL.str.11`). | By value (`std::span<char>`). | In-place character mutation (`to_chars`, ASCII case folding) without owning or resizing the backing storage. |
| **`std::u8string` / `u8string_view`** | Distinct `char8_t` UTF-8 types (C++20). | Same as `string` / `string_view`. | Explicit UTF-8 encoding contracts (`<filesystem>` `.u8string()`). Does not alias `char*` under strict aliasing (`reinterpret_cast` from `char8_t*` to `const char*` is legal, not vice versa!). |

---

## 2. Number Parsing & Formatting Comparison (`<charconv>` vs. Legacy APIs)

| API | Heap Alloc? | Locale Dependent? | Error Reporting | Verdict |
| :--- | :--- | :--- | :--- | :--- |
| **`std::from_chars` / `std::to_chars`** | **Zero** | **No** (always `"C"` `.`) | `{ptr, std::errc}` struct (no throw) | **Gold standard** for parsers, serializers, HTTP/JSON/FIX engines, and hot loops. |
| **`std::stoi` / `std::stod`** | **Yes** (requires `std::string`!) | `stod` **breaks** when `LC_NUMERIC` uses `,`! | Throws `invalid_argument` / `out_of_range` | Skips leading whitespace silently and accepts `"42abc"` unless `pos` index is verified. Avoid in parsers! |
| **`atoi` / `atof`** | Zero | Yes (`atof`) | **None (`0` on error; UB on overflow!)** | **Banned (`CERT ERR34-C`).** Cannot distinguish `"0"` from `"invalid"` and triggers UB on overflow. |
| **`std::stringstream`** | **Yes** | **Yes** (global locale mutex!) | Stream `failbit` | 10x–50x slower than `<charconv>` due to virtual dispatch, heap buffer, and global locale lock contention. |

> **Apple Clang / macOS SDK Portability Fact:** Integer `std::from_chars`/`std::to_chars` works across all C++17+ targets. **Floating-point `std::from_chars`/`std::to_chars` works out-of-the-box in Apple Clang 21 targeting macOS 13.3+**, GCC 11+, and MSVC, **but fails to compile (`'to_chars' is unavailable: introduced in macOS 13.3`) if `-mmacosx-version-min` is set below `13.3`**.

---

## 3. Anti-Patterns vs. Compile-Verified C++23 Idioms

```cpp
#include <cassert>
#include <charconv>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <system_error>

// 1. Null-Pointer Guard at C FFI Boundaries
// C++23 (`P2166R1`) deletes `std::string(nullptr)` and `std::string_view(nullptr)` so literal
// `nullptr` fails at compile time—but a runtime null `const char*` is STILL Undefined Behavior!
[[nodiscard]] constexpr std::string_view safe_sv(const char* c_str) noexcept {
    return c_str != nullptr ? std::string_view{c_str} : std::string_view{};
}

// 2. Dangling `string_view` Anti-Patterns vs. Safe Alternatives
// ANTI-PATTERN A (Dangling return to local/temporary):
//   std::string_view bad_prefix(std::string s) { return std::string_view{s}.substr(0, 3); } // UAF!
// ANTI-PATTERN B (Temporary lifetime extension does NOT propagate through member calls!):
//   std::string_view bad = std::string{"hello world"}.substr(0, 5); // UAF at semicolon!
// FIX: Accept `std::string_view` when slicing caller-owned input, or return owning `std::string`
//      when constructing new text:
[[nodiscard]] constexpr std::string_view trim_ascii_ws(std::string_view sv) noexcept {
    constexpr std::string_view ws = " \t\r\n";
    const auto first = sv.find_first_not_of(ws);
    if (first == std::string_view::npos) {
        return {};
    }
    const auto last = sv.find_last_not_of(ws);
    return sv.substr(first, last - first + 1);
}

// 3. Strict, Zero-Allocation <charconv> Integer & Floating-Point Parsers
template <class Int>
[[nodiscard]] std::optional<Int> parse_strict_int(std::string_view sv, int base = 10) noexcept {
    Int value{};
    const char* first = sv.data();
    const char* last  = sv.data() + sv.size();
    const auto [ptr, ec] = std::from_chars(first, last, value, base);
    // CRITICAL: Check BOTH `ec == std::errc{}` AND `ptr == last`!
    // Without `ptr == last`, "1024px" silently succeeds with value == 1024.
    // Note: std::from_chars NEVER skips leading whitespace and rejects leading '+'!
    if (ec != std::errc{} || ptr != last) {
        return std::nullopt;
    }
    return value;
}

[[nodiscard]] std::optional<double> parse_strict_f64(std::string_view sv) noexcept {
    double value{};
    const char* first = sv.data();
    const char* last  = sv.data() + sv.size();
    const auto [ptr, ec] = std::from_chars(first, last, value, std::chars_format::general);
    if (ec != std::errc{} || ptr != last) {
        return std::nullopt;
    }
    return value;
}

// 4. C++23 `resize_and_overwrite`: Zero-Double-Init Buffer Fill
// Classic `s.resize(N)` zeroes all N bytes before a C API or `to_chars` overwrites them.
// `resize_and_overwrite` allocates uninitialized capacity and shrinks to the exact count returned:
[[nodiscard]] std::string format_u64_fast(std::uint64_t v) {
    std::string out;
    out.resize_and_overwrite(20, [v](char* buf, std::size_t cap) noexcept {
        const auto [ptr, ec] = std::to_chars(buf, buf + cap, v);
        return ec == std::errc{} ? static_cast<std::size_t>(ptr - buf) : 0uz;
    });
    return out;
}

void verify_strings_and_charconv() {
    // Proof that sv.data() is NOT null-terminated after substr():
    constexpr std::string_view line = "Content-Length: 512\r\n";
    constexpr std::string_view name = line.substr(0, 14); // "Content-Length"
    static_assert(name == "Content-Length");
    static_assert(name.data()[name.size()] == ':'); // NOT '\0'! Passing name.data() to printf("%s") over-reads!

    // C++20/23 prefix, suffix, and substring predicates (replace `find(...) != npos`!):
    static_assert(line.starts_with("Content-") && line.ends_with("\r\n") && line.contains("512"));

    assert(safe_sv(nullptr).empty());
    assert(trim_ascii_ws("  \t42\r\n") == "42");
    assert(parse_strict_int<std::int32_t>("1024") == 1024);
    assert(!parse_strict_int<std::int32_t>("1024px").has_value());
    assert(!parse_strict_int<std::int32_t>("+1024").has_value()); // '+' is rejected by from_chars!
    assert(parse_strict_f64("3.14159") == 3.14159);
    assert(format_u64_fast(9876543210ULL) == "9876543210");
}
```

---

## 4. `std::string_view` & C-API Interop Rules

- **Passing `string_view` to `printf` / `snprintf` (when `<print>` is unavailable):** Use the `.*` precision specifier with explicit `int` cast (`std::snprintf(buf, sizeof(buf), "%.*s", static_cast<int>(sv.size()), sv.data())`), clamping `sv.size()` to `INT_MAX`.
- **Passing `string_view` to OS calls expecting `czstring` (`open`, `stat`, `dlopen`):** Stack-copy short names into a bounded `std::array<char, 256>` + `'\0'` fast path, falling back to `std::string{sv}` only when `sv.size() >= 256`.
- **Use `using namespace std::string_view_literals;` (`"key"sv`) over `"key"s` (`SL.str.12`):** `"literal"sv` is a `constexpr` zero-allocation compile-time constant with known `.size()` (including embedded `'\0'` bytes!), whereas `"literal"s` constructs a runtime `std::string`.
