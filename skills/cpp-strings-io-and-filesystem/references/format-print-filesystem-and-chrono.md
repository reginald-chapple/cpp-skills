# `<format>`, `<print>`, `<fstream>`, `<filesystem>`, `<chrono>` & `<random>`

Distilled from **ISO C++ Core Guidelines (`SL.io.*`, `SL.str.5`)**, **SEI CERT C++ (`FIO51-CPP`, `DCL50-CPP`, `MSC50-CPP`)**, and **cppreference C++20/C++23**.

## 1. Modern C++20/23 Library Replacements & Toolchain Portability

| Domain | Legacy / Bug-Prone Pattern | Idiomatic C++20/23 Replacement | Apple Clang 21 / GCC / MSVC Note |
| :--- | :--- | :--- | :--- |
| **String formatting** | `sprintf` / `snprintf` / `ostringstream` | `std::format("x={:#x}", v)` / `std::format_to_n` | Supported across Apple Clang 21, GCC 13+, MSVC. |
| **Console / `FILE*` output** | `printf` / `std::cout << ... << std::endl` | `std::println("ok: {}", v)` (`<print>`) | Supported in Apple Clang 21, GCC 14+, MSVC (writes UTF-8 directly without `iostream` sync overhead). |
| **Dynamic format string** | Non-literal `printf(user_fmt)` *(format-string exploit!)* | `std::vformat(rt_fmt, std::make_format_args(a...))` | Throws `std::format_error` cleanly on malformed specifiers (`std::runtime_format` requires C++26 `-std=c++2c`). |
| **Fixed-buffer stream** | Deprecated `std::strstream` (`<strstream>`) | `std::ispanstream` / `std::ospanstream` (`<spanstream>`) | Supported in GCC 12+ & MSVC; **absent in Apple Clang 21 `libc++`**—guard with `#if __has_include(<spanstream>)`! |
| **Filesystem paths** | Manual `dir + "/" + file`, `stat()`, `const char*` | `std::filesystem::path` (`dir / file`, `error_code` APIs) | Windows `path::value_type` is `wchar_t` (`p.c_str()` is `const wchar_t*`, **not** `const char*`!). |
| **Interval / timeout** | `gettimeofday`, `time(nullptr)`, `system_clock` | `std::chrono::steady_clock::now()` + `250ms` | Calendar `year_month_day` works everywhere; `current_zone()`/`zoned_time` is **absent in Apple Clang 21 `libc++`**. |
| **Bounded random int** | `std::rand() % N` *(LCG + modulo bias!)* | `std::mt19937_64` + `std::uniform_int_distribution` | Rejection-samples internally to guarantee exact uniform probability across `[lo, hi]`. |

---

## 2. Critical Pitfalls Across `<filesystem>`, `<fstream>`, `<chrono>` & `<random>`

1. **Windows `wchar_t` vs. POSIX `char` Trap in `std::filesystem::path`:**
   - On Linux/macOS, `path::value_type` is `char`; on Windows, `path::value_type` is `wchar_t` (UTF-16).
   - Calling `const char* s = p.c_str();` or passing `p.native()` to an API expecting `std::string` compiles on macOS/Linux and **hard-fails to compile on MSVC/Windows**!
   - **Fix:** Pass `const std::filesystem::path&` directly to `<fstream>` (`std::ifstream{p}`), extract UTF-8 portably via `p.u8string()`, and construct paths from UTF-8 buffers via `std::filesystem::path{std::u8string_view{...}}`.
2. **Prefer Non-Throwing `std::error_code` Overloads in `<filesystem>`:**
   - Single-argument `fs::exists(p)`, `fs::file_size(p)`, and `fs::directory_iterator(p)` throw `std::filesystem::filesystem_error` on `EACCES` (permission denied) or race-deleted entries.
   - Pass `std::error_code ec;` + `fs::directory_options::skip_permission_denied` so missing files and unreadable subdirectories are handled as ordinary control flow.
3. **`CERT FIO51-CPP` & Stream Loop Discipline (`SL.io.2`, `SL.io.50`):**
   - **Never write `while (!in.eof())`:** `eofbit` is set *only after* a read attempts to read past EOF, causing the loop body to process the final failed/unmodified buffer one extra time! Always loop on `while (std::getline(in, line))` or `while (in.read(...))`.
   - **Explicit `close()` + `.fail()` check:** If an exception triggers `std::terminate()`, destructors of open stack `std::ofstream`s are **skipped** (`CERT FIO51-CPP`), losing buffered data; even during normal destruction, `~basic_ofstream()` swallows flush `ENOSPC`/`EIO` errors! Explicitly `flush()`, `close()`, and test `!out.fail()`.
4. **Why `rand() % N` Has Modulo Bias (`CERT MSC50-CPP`):**
   - If a generator produces uniform values in `[0, R)` and `R` is not an exact multiple of `N`, the lower buckets `[0, R % N)` receive **one extra mapping** compared to `[R % N, N)` (e.g., if `RAND_MAX == 32767` and `N == 20000`, numbers `0..12767` occur **twice as often** as `12768..19999`!). `std::uniform_int_distribution` eliminates bias via Lemire/rejection sampling.

---

## 3. Compile-Verified `<format>`, `FIO51-CPP` Binary I/O, `<chrono>` & `<random>`

```cpp
#include <cassert>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <format>
#include <fstream>
#include <print>
#include <random>
#include <span>
#include <string>
#include <string_view>
#include <system_error>

// 1. Custom std::formatter<T> (CRITICAL: format() MUST be const-qualified in C++20/23!)
struct Endpoint {
    std::string host;
    std::uint16_t port{};
};

template <>
struct std::formatter<Endpoint> {
    constexpr auto parse(std::format_parse_context& ctx) {
        return ctx.begin(); // Supports "{}"
    }
    auto format(const Endpoint& ep, std::format_context& ctx) const {
        return std::format_to(ctx.out(), "{}:{}", ep.host, ep.port);
    }
};

// 2. Dynamic Runtime Format Strings via std::vformat (C++20/23 portable)
// Passing a non-constant string to std::format(rt_fmt, ...) fails consteval checking;
// std::vformat validates at runtime and throws std::format_error if rt_fmt is malformed:
[[nodiscard]] std::string render_dynamic_template(std::string_view rt_fmt,
                                                  std::string_view user,
                                                  int id) {
    return std::vformat(rt_fmt, std::make_format_args(user, id));
}

// 3. Binary I/O via std::span<const std::byte> + CERT FIO51-CPP Explicit Close/Check
[[nodiscard]] bool write_binary_file(const std::filesystem::path& target,
                                     std::span<const std::byte> payload,
                                     std::error_code& ec) noexcept {
    ec.clear();
    std::filesystem::create_directories(target.parent_path(), ec);
    if (ec) {
        return false;
    }
    std::ofstream out{target, std::ios::binary | std::ios::trunc};
    if (!out.is_open()) {
        ec = std::make_error_code(std::errc::io_error);
        return false;
    }
    out.write(reinterpret_cast<const char*>(payload.data()),
              static_cast<std::streamsize>(payload.size_bytes()));
    out.flush();
    out.close(); // CERT FIO51-CPP: release descriptor & detect delayed flush/ENOSPC failures!
    if (out.fail()) {
        ec = std::make_error_code(std::errc::io_error);
        return false;
    }
    return true;
}

// 4. Monotonic steady_clock Intervals, C++20 Calendar & Unbiased <random>
void verify_io_chrono_and_random() {
    Endpoint ep{"127.0.0.1", 8080};
    assert(std::format("listen={}", ep) == "listen=127.0.0.1:8080");
    assert(render_dynamic_template("user={}#{}", "ada", 7) == "user=ada#7");

    // Stack-buffered zero-alloc formatting via format_to_n:
    char stack_buf[32];
    const auto res = std::format_to_n(stack_buf, sizeof(stack_buf) - 1, "ep={}", ep);
    *res.out = '\0';
    assert(std::string_view{stack_buf} == "ep=127.0.0.1:8080");

    // Non-throwing <filesystem> + UTF-8 u8string() round-trip:
    const auto dir = std::filesystem::temp_directory_path() / "cpp_skills_io_check";
    const auto file = dir / "frame.bin";
    assert(!file.u8string().empty());

    const std::byte pkt[4]{std::byte{0xCA}, std::byte{0xFE}, std::byte{0xBA}, std::byte{0xBE}};
    std::error_code ec;
    assert(write_binary_file(file, pkt, ec) && !ec);
    assert(std::filesystem::file_size(file, ec) == 4 && !ec);
    std::filesystem::remove_all(dir, ec);

    // Monotonic elapsed time (NEVER use system_clock::now() for latency/timeouts!):
    using namespace std::chrono_literals;
    const auto start = std::chrono::steady_clock::now();
    const auto deadline = start + 250ms;
    const auto us = std::chrono::duration_cast<std::chrono::microseconds>(deadline - start);
    assert(us.count() == 250'000);

    // Compile-time validated C++20 calendar date:
    constexpr std::chrono::year_month_day ymd{std::chrono::December / 1 / 2026};
    static_assert(ymd.ok());

    // Unbiased statistical PRNG (use thread_local or per-worker engine, never re-seed per call!):
    thread_local std::mt19937_64 rng{std::random_device{}()};
    std::uniform_int_distribution<int> bucket{0, 99};
    const int pick = bucket(rng);
    assert(pick >= 0 && pick <= 99);
}
```
