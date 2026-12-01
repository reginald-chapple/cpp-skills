---
name: cpp-strings-io-and-filesystem
description: >-
  Guides C++20/23 text ownership, fast parsing, formatting, file/binary I/O,
  paths, clocks, and PRNGs: std::string vs. std::string_view lifetime &
  non-null-terminated sv.data() traps (SL.str.1-SL.str.5), C++23 deleted
  string(nullptr) & resize_and_overwrite, locale-free <charconv>
  (std::from_chars/std::to_chars), <format> & <print> (std::vformat, custom
  std::formatter<T>), <fstream>/<spanstream> & CERT FIO51-CPP, <filesystem>
  UTF-8/wchar_t & error_code APIs, <chrono> steady_clock, and <random>
  distributions. Use when parsing protocols, formatting text/logs, handling
  cross-platform file paths, measuring latency, or sampling unbiased PRNGs.
---

# C++20/23 Strings, `<charconv>`, `<format>`, Filesystem, Chrono & Random

Definitive text, parsing, formatting, I/O, and time/random reference distilled from **ISO C++ Core Guidelines (`SL.str.*`, `SL.io.*`)**, **SEI CERT C++ (`FIO51-CPP`, `STR50-CPP`)**, **cppreference C++20/C++23**, **Eckel & Allison's *Thinking in C++, Vol. 2* (Ch. 17–18)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 7, 22, 29–30)**.

> **Scope Distinction:** Use **`cpp-strings-io-and-filesystem`** for `<string>`, `<string_view>`, `<charconv>`, `<format>`/`<print>`, `<fstream>`/`<filesystem>`, `<chrono>`, and `<random>`. Use **`cpp-containers-iterators-and-ranges`** for general STL containers/views, **`cpp-compilers-portability-and-msvc`** for Win32 narrow/wide ABI details, and **`cpp-secure-coding-and-hardening`** for TOCTOU descriptor security and cryptographic CSPRNGs.

## High-Priority String, I/O, Filesystem & Timing Rules

### 1. `std::string` vs. `std::string_view` Lifetimes & Null-Termination (`SL.str.1`–`SL.str.3`)
- **`sv.data()` is NOT guaranteed null-terminated (#1 `string_view` bug!):** Calling `sv.substr(pos, len)` or `sv.remove_suffix(n)` leaves `sv.data()[sv.size()]` pointing at an interior character, **not** `'\0'`. **Never** pass `sv.data()` to C APIs expecting `czstring` (`fopen`, `printf("%s")`, `atoi`, `dlopen`)! Use `std::print("{}", sv)`, bounded `printf("%.*s", static_cast<int>(sv.size()), sv.data())`, or materialize a `std::string` at C FFI boundaries.
- **Prevent dangling `string_view`s:** Pass `std::string_view` by value for read-only parameters, **never** return `std::string_view` to a local/temporary `std::string`, and avoid `std::string_view sv = compute_string();` (the temporary `std::string` dies at the semicolon!).
- **Guard `nullptr` and avoid double-zeroing buffers:** C++23 (`P2166R1`) explicitly `= delete`s `std::string(nullptr)` and `std::string_view(nullptr)` at compile time, **but a runtime null `const char*` is still Undefined Behavior**—wrap nullable C pointers in `p ? std::string_view{p} : std::string_view{}`. Use C++23 `s.resize_and_overwrite(cap, fn)` when filling `std::string` directly from C/OS read APIs or `to_chars`.

### 2. Zero-Allocation, Locale-Independent `<charconv>` (`std::from_chars` / `std::to_chars`)
- **Prefer `<charconv>` over `stoi`/`stod`, `atoi`, `sscanf`, and `stringstream`:** `<charconv>` never allocates heap memory, never throws exceptions, ignores global `LC_NUMERIC` decimal-comma locales, and operates directly on `[sv.data(), sv.data() + sv.size())` slices.
- **Check BOTH `ec` and `ptr`:** `std::from_chars` stops at the first non-digit (`"1024px"` parses `1024` with `ec == std::errc{}`!). Always verify `ec == std::errc{} && ptr == sv.data() + sv.size()` when parsing full tokens.
- **macOS deployment target note:** Integer `<charconv>` works everywhere; floating-point `std::to_chars` / `std::from_chars` works in Apple Clang 21 targeting **macOS 13.3+**, but fails with `'to_chars' is unavailable: introduced in macOS 13.3` if `-mmacosx-version-min` is older than `13.3`.

### 3. Compile-Time Checked `<format>` & `<print>`
- **Replace `printf` (`CERT DCL50-CPP`) and `iostream` chains with `std::format` / `std::println`:** Format strings are validated at compile time via `consteval` `std::format_string<Args...>`; use `std::format_to_n(buf, sizeof(buf), ...)` for zero-allocation stack formatting.
- **Dynamic format strings & custom formatters:** Pass runtime-loaded format templates via `std::vformat(rt_fmt, std::make_format_args(args...))` in C++20/23 (`std::runtime_format` is C++26 `P2918R2`). When specializing `std::formatter<T>`, ensure `format(const T&, FormatContext&) const` is **`const`-qualified**!

### 4. Stream State, Binary `std::byte` Spans & `CERT FIO51-CPP` (`<fstream>`, `<spanstream>`)
- **Never loop on `while (!in.eof())` (`SL.io.2`):** Test the read expression directly (`while (std::getline(in, line))` or `if (in.read(...))`), and use `'\n'` instead of flushing `std::endl` (`SL.io.50`). Represent raw binary buffers as `std::span<const std::byte>` (`SL.str.5`).
- **Close & verify output files explicitly (`CERT FIO51-CPP`):** `std::terminate()` halts execution without unwinding the stack or flushing open `std::ofstream` destructors, and destructor `close()` silently swallows disk-full flush errors! Call `out.flush(); out.close(); if (out.fail()) { ... }` on critical writes. Guard C++23 `<spanstream>` with `#if __has_include(<spanstream>)` (supported in GCC 12+/MSVC, absent in Apple Clang 21 `libc++`).

### 5. `<filesystem>`, `<chrono>` Monotonic Clocks & Unbiased `<random>`
- **Cross-platform `<filesystem>`:** Compose paths with `dir / "file.bin"`. On Windows, `path::value_type` is `wchar_t` (`p.c_str()` will **not** compile as `const char*`!)—extract UTF-8 explicitly via `p.u8string()` or `p.string()`, and prefer non-throwing `std::error_code` overloads (`fs::exists(p, ec)`, `fs::directory_iterator(p, opts, ec)`) for routine filesystem probes.
- **Measure elapsed time ONLY with `std::chrono::steady_clock`:** `system_clock` jumps forward or backward on NTP/DST adjustments! Pass typed durations (`using namespace std::chrono_literals; 250ms`), and guard C++20 `current_zone()`/`zoned_time` with `#if defined(__cpp_lib_chrono) && __cpp_lib_chrono >= 201907L` (calendar `year_month_day` works in Apple Clang 21 `libc++`, `tzdb` does not).
- **Eliminate `rand() % N` modulo bias:** Seed `std::mt19937_64` and sample through `std::uniform_int_distribution<Int>{lo, hi}` (`mt19937_64` is statistical, **not** cryptographic!).

## Build & Verification Commands

```sh
# Compile C++23 string/format/filesystem code with strict format/conversion checks + ASan/UBSan
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined \
  -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG \
  -Wall -Wextra -Wpedantic -Wconversion app.cpp -o app_san
```

## References
- [`std::string`, `std::string_view` Lifetimes & Zero-Alloc `<charconv>`](./references/strings-string-view-and-charconv.md) — Ownership rules, `sv.data()` null-termination bugs, `nullptr` guards, `resize_and_overwrite`, and strict integer/float `<charconv>` parsers.
- [`<format>`, `<print>`, `<fstream>`, `<filesystem>`, `<chrono>` & `<random>`](./references/format-print-filesystem-and-chrono.md) — Custom `std::formatter<T>`, `std::vformat`, `CERT FIO51-CPP` binary writes, UTF-8/Windows `path` handling, `steady_clock`, and modulo-bias-free PRNGs.
