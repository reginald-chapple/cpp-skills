# CI Sanitizers, `libFuzzer` Harnesses, and C++ Supply-Chain Security

*Synthesized from OpenSSF Compiler Options Hardening Guide §5 (2026-08-20) and 2026 C++ Supply-Chain Security Guidance (post-`xz`/liblzma CVE-2024-3094 and `zlib` CVE-2022-37434).*

## 1. Compiler Sanitizers in CI vs. Production (OpenSSF §5)

Sanitizers instrument C++ at compile time (~2×–4× slowdown vs. Valgrind's 20×–50×), catching silent memory corruption and UB on every executed test/fuzz path.

| Sanitizer | Compiler / Linker Flags | Defects Caught | Mandatory Incompatibility Rules |
| :--- | :--- | :--- | :--- |
| **AddressSanitizer + LeakSanitizer** | `-O1 -g -fno-omit-frame-pointer -fno-optimize-sibling-calls -fsanitize=address` | Heap/stack/global OOB, UAF, use-after-return, use-after-scope, init-order fiasco, leaks | **Incompatible with TSan** and **incompatible with `-D_FORTIFY_SOURCE`** (causes false negatives—pass `-U_FORTIFY_SOURCE`!). Never mix GCC-ASan and Clang-ASan objects. |
| **UndefinedBehaviorSanitizer** | `-O1 -g -fsanitize=undefined -fno-sanitize-recover=all` | Signed overflow, null/misaligned deref, invalid shift, bad enum/bool, vptr type mismatch | Combines cleanly with ASan (`-fsanitize=address,undefined`). |
| **ThreadSanitizer** | `-O2 -g -fsanitize=thread` | Data races (unsynchronized concurrent read/write), lock-order inversions | **Mutually exclusive with ASan and LSan.** Instrument *all* non-system C++ TUs (including `libc++` when feasible). |
| **MemorySanitizer** *(Clang Linux)* | `-O1 -g -fno-omit-frame-pointer -fsanitize=memory -fsanitize-memory-track-origins=2` | Uninitialized memory reads across stack and heap | **Omit `-ftrivial-auto-var-init`** (auto-zeroing masks uninitialized-read bugs!) and link against MSan-instrumented `libc++`. |
| **Production Minimal UBSan** | Clang: `-fsanitize=undefined -fsanitize-minimal-runtime` / GCC 13+: `-fsanitize=undefined -fsanitize-trap=undefined` | Traps UB in release builds with zero `UBSAN_OPTIONS` env-var attack surface | **Never** ship full ASan/TSan/UBSan runtimes in setuid/production binaries (`ASAN_OPTIONS=log_path=...` enables root file clobbering!). |

### Aggressive CI Environment Presets

```sh
export ASAN_OPTIONS="strict_string_checks=1:detect_stack_use_after_return=1:check_initialization_order=1:strict_init_order=1:halt_on_error=1"
export UBSAN_OPTIONS="print_stacktrace=1:halt_on_error=1"
ctest --test-dir build-asan --output-on-failure
```

---

## 2. Structure-Aware Parser Fuzzing with `libFuzzer` + `FuzzedDataProvider`

Static analysis misses deep state-machine overflows; sanitizers only catch bugs on executed inputs. Combine `libFuzzer` with ASan + UBSan + `_LIBCPP_HARDENING_MODE_FAST` on every untrusted wire, file, decompression, or RPC parser:

```cpp
// fuzz_tlv_parser.cpp — compile-verified C++23 libFuzzer harness
#include <cstddef>
#include <cstdint>
#include <fuzzer/FuzzedDataProvider.h>
#include <span>
#include <vector>

[[nodiscard]] bool parse_tlv_frame(std::span<const std::byte> buf,
                                   std::uint8_t max_records) noexcept {
    std::size_t pos = 0;
    std::uint8_t count = 0;
    while (pos + 2 <= buf.size()) {
        if (++count > max_records) {
            return false;
        }
        const auto tag = std::to_integer<std::uint8_t>(buf[pos]);
        const auto len = std::to_integer<std::uint8_t>(buf[pos + 1]);
        pos += 2;
        if (len > buf.size() - pos) { // Subtraction avoids pos + len wraparound!
            return false;
        }
        auto payload = buf.subspan(pos, len); // Hardened libc++ bounds-checks subspan!
        (void)tag;
        (void)payload;
        pos += len;
    }
    return pos == buf.size();
}

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
    FuzzedDataProvider fdp{data, size};
    const auto max_records = fdp.ConsumeIntegralInRange<std::uint8_t>(1, 32);
    const std::vector<std::uint8_t> raw = fdp.ConsumeRemainingBytes<std::uint8_t>();
    const auto* bytes = reinterpret_cast<const std::byte*>(raw.data());
    (void)parse_tlv_frame(std::span<const std::byte>{bytes, raw.size()}, max_records);
    return 0;
}
```

### Building & Running the Fuzz Target

```sh
# Linux Clang / upstream LLVM Clang (e.g., Homebrew llvm on macOS):
clang++ -std=c++23 -O1 -g -fno-omit-frame-pointer -U_FORTIFY_SOURCE \
  -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST \
  -fsanitize=fuzzer,address,undefined fuzz_tlv_parser.cpp -o fuzz_tlv

mkdir -p corpus seeds && ./fuzz_tlv corpus seeds -max_total_time=60 -timeout=5
```
*(macOS Xcode note: Apple's bundled Xcode toolchain ships `<fuzzer/FuzzedDataProvider.h>` and accepts `-fsanitize=fuzzer-no-link,address,undefined`, but omits `libclang_rt.fuzzer_osx.a`—link `libFuzzer` binaries with upstream Homebrew LLVM `clang++` or inside a Linux CI container.)*

---

## 3. C++ Supply-Chain Security & SBOM Generation (Post-`xz` CVE-2024-3094)

The 2024 `xz`/liblzma backdoor (CVE-2024-3094, CVSS 10.0) injected malicious object code through release build tarballs of a transitive compression dependency, while `zlib` CVE-2022-37434 exposed millions of statically/transitively linked C++ binaries via a heap overflow in `inflate`. Because C++ lacks a single built-in lockfile ecosystem, enforce **cryptographic pinning + per-build SBOMs** across every dependency channel:

### 1. Pin `vcpkg` Manifests (`vcpkg.json`) to an Exact Commit SHA

```json
{
  "name": "telemetry-agent",
  "version-semver": "1.4.0",
  "builtin-baseline": "a4b8910e5d7f32c9184e7b6a1234567890abcdef",
  "dependencies": [
    { "name": "openssl", "version>=": "3.3.2" },
    { "name": "zlib", "version>=": "1.3.1" }
  ],
  "overrides": [
    { "name": "zlib", "version": "1.3.1" }
  ]
}
```

### 2. Pin CMake `FetchContent` with Immutable `URL_HASH SHA256` (Never Branch Names!)

```cmake
include(FetchContent)

# BAD: GIT_TAG main / master silently pulls upstream compromises on reconfigure!
# GOOD: Prefer release archive URL + verified SHA-256 (or full 40-hex commit SHA):
FetchContent_Declare(
  fmt
  URL      https://github.com/fmtlib/fmt/releases/download/11.0.2/fmt-11.0.2.zip
  URL_HASH SHA256=40fc58bebcf38c759e19a7bd74fb6f92f2c3f8b0e2a9b1a3b7f4a0c1d2e3f4a5
  SYSTEM
)
FetchContent_MakeAvailable(fmt)
```

### 3. Lock Conan Graphs & Emit CycloneDX / SPDX SBOMs in CI

```sh
# Conan 2: generate and enforce deterministic lockfile in CI
conan lock create . --lockfile-out=conan.lock
conan install . --lockfile=conan.lock --build=missing

# Emit CycloneDX JSON SBOM from Conan 2 or Syft (for binaries/containers/vcpkg trees)
syft dir:. -o cyclonedx-json=sbom.cdx.json
# Note: vcpkg automatically emits SPDX 2.2 SBOMs in:
#   <installed>/<triplet>/share/<port>/vcpkg.spdx.json
```

## 4. C++ Supply-Chain & Sanitizer Release Gate Checklist
- [ ] Zero floating branches (`main`, `master`, `HEAD`) in `FetchContent`, Git submodules, or custom build scripts.
- [ ] Every downloaded tarball verified against an explicit `SHA256` hash checked into version control; vendored archives audited for binary test blobs (`xz` attack vector).
- [ ] `vcpkg.json` `builtin-baseline` or `conan.lock` committed and enforced in CI (`--locked` / `--lockfile`).
- [ ] CycloneDX (`sbom.cdx.json`) or SPDX (`*.spdx.json`) SBOM archived per build artifact so new transitive CVEs can be queried in minutes.
- [ ] Separate CI jobs run: (a) ASan + UBSan (`-U_FORTIFY_SOURCE`), (b) TSan, and (c) hardened `-O2` release build + binary `readelf`/`otool` verification.
