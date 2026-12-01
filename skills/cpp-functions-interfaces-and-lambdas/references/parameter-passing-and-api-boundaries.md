# Parameter-Passing Matrix, View Boundaries & Overload Safety

Distilled from **C++ Core Guidelines (`I.4`, `I.11`, `I.13`, `I.23–I.24`, `F.15–F.27`, `F.42–F.49`, `F.51`, `F.60`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 8)**, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 7, 9)**.

## 1. Complete C++ Core Guidelines Parameter-Passing Matrix (`F.15–F.27`, `F.60`)

| Intent | Type Characteristics | Idiomatic Signature | Core Guideline & Rationale |
| :--- | :--- | :--- | :--- |
| **In (read-only)** | `TriviallyCopyable`, `<= 2–3` words (`int`, `double`, `Vec2`, ptr) | `void f(T x)` (by value) | **`F.16`**: Passed in CPU registers; avoids pointer indirection and aliasing reloads. |
| **In (read-only text)** | Any string (`std::string`, `char*`, substring) | `void f(std::string_view sv)` | **`F.16` / SL.str.2**: By value (2 words); zero heap copy for string literals or slices. |
| **In (contiguous sequence)** | `vector<T>`, `array<T,N>`, C array, subrange | `void f(std::span<const T> s)` | **`F.24` / `I.13`**: By value (2 words); carries pointer + count together safely. |
| **In (expensive copy)** | Large struct, `map`, `vector` needing container API | `void f(const Widget& w)` | **`F.16`**: Zero copy; binds to both lvalues and temporaries. |
| **In (optional / nullable)** | Expensive object where "none" is valid | `void f(const Widget* w)` | **`F.60`**: Explicit `nullptr` check at call & callee sites (`const T&` cannot be null). |
| **In-Out (mutate in place)** | Existing caller object or buffer capacity reuse | `void f(Widget& w)` / `std::span<T>` | **`F.17`**: Communicates mutation; non-null required (`I.12`). |
| **Sink (will retain copy/move)** | Cheap-to-move (`std::string`, `std::vector`) | `void set(std::string s)` + `std::move(s)` | **Alheraki Ch. 8**: 1 signature; lvalue costs 1 copy + 1 move, rvalue costs 2 moves. |
| **Sink (move-only ownership)** | Exclusive heap ownership transfer | `void adopt(std::unique_ptr<T> p)` | **`R.32` / `F.26`**: Caller must pass temporary or explicit `std::move(ptr)` at call site. |
| **Sink (hot-path zero extra move)** | Large `std::array` or non-trivial move cost | `f(const T&)` + `f(T&&)` (or `&&` only `F.18`) | **`F.18`**: Saves 1 move construction vs. pass-by-value sink. |
| **Forwarding (generic factory)** | Template forwarding to inner constructor/call | `template<class U> void g(U&& x)` | **`F.19`**: Use `std::forward<U>(x)` **exactly once** on the last use of `x`. |

---

## 2. Return-Value Discipline (`F.20`, `F.21`, `F.43–F.49`)

| Return Pattern | Verdict | Why |
| :--- | :--- | :--- |
| `ParseResult parse(std::string_view);` | **Prefer (`F.20`, `F.21`)** | C++17 guaranteed prvalue copy elision + NRVO makes returning structs zero-copy. |
| `std::expected<Data, Err> load();` | **Prefer (C++23)** | Explicit value-or-error sum type without out-parameters or exception overhead. |
| `const std::string build_name();` | **Banned (`F.49`)** | `const` on a by-value return **blocks move constructors** at the caller (`const T&&` falls back to copy!). |
| `return std::move(local_vec);` | **Banned (`F.48`)** | Inhibits Named Return Value Optimization (`-Wpessimizing-move`). Return `local_vec;` bare! |
| `const T& get_item() const noexcept;` | **Valid (`F.44`)** | Safe **only** when referring to subobject outliving the call (**never** a temporary or local `F.43`!). |
| `T&& bad_unwrap();` | **Banned (`F.45`)** | Returning `T&&` to a temporary or local dangles immediately before the next statement. |
| `void parse(sv, OutStruct& out);` | **Exception only** | Justified **only** when reusing `out.buffer`'s existing heap `capacity()` across thousands of loop iterations. |

```cpp
#include <cstdint>
#include <expected>
#include <span>
#include <string>
#include <string_view>
#include <vector>

enum class DecodeErr : std::uint8_t { Truncated, BadMagic };

struct [[nodiscard]] PacketHeader {
    std::uint32_t magic{};
    std::uint16_t payload_len{};
};

// IDIOMATIC: `std::span<const std::byte>` in by value; `std::expected` out by value
[[nodiscard]] std::expected<PacketHeader, DecodeErr>
decode_header(std::span<const std::uint8_t> wire) noexcept {
    if (wire.size() < 6uz) [[unlikely]] {
        return std::unexpected{DecodeErr::Truncated};
    }
    const std::uint32_t magic = (static_cast<std::uint32_t>(wire[0]) << 24u) |
                                (static_cast<std::uint32_t>(wire[1]) << 16u) |
                                (static_cast<std::uint32_t>(wire[2]) << 8u)  |
                                 static_cast<std::uint32_t>(wire[3]);
    if (magic != 0xCAFE'BABEu) {
        return std::unexpected{DecodeErr::BadMagic};
    }
    const auto len = static_cast<std::uint16_t>((wire[4] << 8u) | wire[5]);
    return PacketHeader{.magic = magic, .payload_len = len};
}

// LEGITIMATE IN-OUT EXCEPTION: Reusing pre-allocated `std::string` capacity in a tight read loop
void append_escaped_line(std::string_view raw, std::string& reusable_buf) {
    reusable_buf.clear(); // Keeps heap capacity intact across iterations!
    reusable_buf.reserve(raw.size());
    for (const char c : raw) {
        if (c != '\r') reusable_buf.push_back(c);
    }
}
```

---

## 3. Overload Traps, `"literal"` -> `bool` Hijacks & Strong Options (`I.4`, `I.24`, `F.51`)

### Trap 1: String Literal & Pointer Implicit Conversion to `bool`
In C++ overload resolution, **any Standard Conversion Sequence beats any User-Defined Conversion Sequence**:
- `"https://..."` has type `const char[N]` -> decays to `const char*` -> converts to `bool` (`true`) via **Standard Boolean Conversion**.
- Converting `"https://..."` to `std::string` **or even `std::string_view`** requires a user-defined constructor -> **loses** to `void set(bool)`!

```cpp
#include <concepts>
#include <cstdint>
#include <string>
#include <string_view>

class SettingStore {
public:
    // ANTI-PATTERN: `void put(std::string_view k, bool v);`
    // Calling `store.put("mode", "fast")` silently calls `put("mode", true)`!

    // IDIOMATIC C++20 FIX: Constrain `bool` with `std::same_as<bool>`!
    template <std::same_as<bool> B>
    void put(std::string_view key, B flag) {
        store_bool(key, flag);
    }

    void put(std::string_view key, std::string_view text) {
        store_text(key, text);
    }

    // Also block implicit float-to-int truncation if providing integral overload:
    template <std::integral Int>
        requires (!std::same_as<Int, bool>)
    void put(std::string_view key, Int count) {
        store_int(key, static_cast<std::int64_t>(count));
    }

private:
    void store_bool(std::string_view, bool) {}
    void store_text(std::string_view, std::string_view) {}
    void store_int(std::string_view, std::int64_t) {}
};
```

### Trap 2: Positional `bool` / `int` Soup -> Designated-Initializer Structs (`I.23`, `I.24`)
```cpp
#include <chrono>
#include <cstdint>
#include <string_view>

// ANTI-PATTERN (I.24): `open_pool("db.internal", 5432, 32, 5000, true, false);`
// Callers inevitably swap `max_conns` with `timeout_ms` or `tls` with `read_only`!

// IDIOMATIC C++20: Aggregate options struct with default member initializers
struct PoolConfig {
    std::string_view host = "localhost";
    std::uint16_t port = 5432;
    std::uint16_t max_connections = 16;
    std::chrono::milliseconds connect_timeout{2500};
    bool require_tls = true;
    bool read_only = false;
};

void open_pool(const PoolConfig& cfg = {});

void caller_demo() {
    // Self-documenting C++20 designated initializers (must match declaration order!):
    open_pool({
        .host = "db.internal",
        .max_connections = 64,
        .require_tls = true,
    });
}
```
