---
name: cpp-secure-coding-and-hardening
description: >-
  Guides vulnerability-free C++20/23 development, standard library bounds
  hardening, binary exploit mitigations, and supply-chain security synthesized
  from the OpenSSF Compiler Options Hardening Guide for C and C++ (2026), SEI
  CERT C++ Coding Standard, and CISA/NSA memory-safety guidance: spatial vs.
  temporal safety (unique_ptr, std::span, _LIBCPP_HARDENING_MODE_FAST,
  _GLIBCXX_ASSERTIONS), OpenSSF compiler/linker flags (_FORTIFY_SOURCE=3,
  -fstrict-flex-arrays=3, -fzero-call-used-regs=used-gpr, -Wbidi-chars=any,
  PIE, Full RELRO, CET/PAC+BTI), CERT C++ lifetime/OOP/crypto rules, libFuzzer
  + ASan/UBSan harnesses, and post-xz (CVE-2024-3094) dependency pinning/SBOMs.
  Use when writing security-critical C++, hardening production builds, handling
  secrets, fuzzing parsers, or auditing C++ dependency manifests.
---

# Secure C++ Coding, Binary Hardening & Supply-Chain Defense

Vulnerability prevention, runtime bounds enforcement, and binary/supply-chain hardening synthesized from the **OpenSSF *Compiler Options Hardening Guide for C and C++* (2026-08-20)**, the **CMU SEI CERT C++ Coding Standard**, and **2026 CISA/Safeguard C++ Memory-Safety & Supply-Chain Guidance**.

> **Scope Distinction:** Use **`cpp-secure-coding-and-hardening`** for vulnerability mitigation, stdlib/compiler/linker hardening flags, secret/crypto hygiene, fuzzing, and SBOM/dependency pinning. Use **`cpp-raii-move-semantics-and-smart-pointers`** for general ownership mechanics, **`cpp-error-handling-and-contracts`** for exception/`std::expected` design, **`cpp-compilers-portability-and-msvc`** for general cross-platform toolchain setup, and **`cpp-code-review`** for PR audit workflows.

## High-Priority Security Rules

### 1. Spatial vs. Temporal Memory Safety & Stdlib Bounds Hardening
- **Orthogonal guarantees:** `std::unique_ptr` / `std::shared_ptr` enforce **temporal** lifetime/ownership (eliminating manual `delete` double-free/UAF), while `std::span<T>` / `std::mdspan` pair pointer + extent for **spatial** bounds safety. **Warning:** `std::span` and `std::string_view` are non-owning views—holding one across `std::vector::push_back()` reallocation or scope exit is still a dangling-pointer UAF!
- **Enable ABI-preserving C++ stdlib precondition traps in production:** Without hardening macros, `span::operator[]`, `vector::operator[]`, and `optional::operator*` OOB/null accesses are silent UB:
  - **Clang `libc++` 18+:** `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` (deterministic `SIGTRAP` on security-critical OOB; `_EXTENSIVE` adds non-critical UB checks; `_DEBUG` for test builds).
  - **GCC `libstdc++`:** `-D_GLIBCXX_ASSERTIONS` in production (`-D_GLIBCXX_DEBUG` breaks container ABI—use only in isolated test builds).
  - **MSVC:** `/sdl /GS /guard:cf /cetcompat /ZH:SHA_256`.

### 2. OpenSSF (2026) Compiler & Linker Exploit Mitigations
Build production C++ at `-O2` (required for `_FORTIFY_SOURCE` object-size tracking and dataflow diagnostics):
- **Fortification, stack & flex-arrays:** `-O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fstack-clash-protection -fstrict-flex-arrays=3` (treats only `[]` as flexible array, restoring bounds checks on trailing `T[N]`).
- **UB & uninitialized-leak suppression:** `-ftrivial-auto-var-init=zero -fno-delete-null-pointer-checks -fno-strict-overflow` (plus GCC 15+ `-fzero-init-padding-bits=all`).
- **Hardware CFI & register wiping:** x86_64 `-fcf-protection=full` (Intel CET) or AArch64 `-mbranch-protection=standard` (PAC+BTI), paired with `-fzero-call-used-regs=used-gpr` (limits secret register lifetime and cuts kernel-measured ROP gadgets ~20–36%).
- **Trojan Source & ELF/Mach-O linking:** GCC `-Wbidi-chars=any` (Clang: `clang-tidy` `misc-misleading-bidirectional`); Linux ELF `-fPIE -pie -Wl,-z,relro,-z,now -Wl,-z,noexecstack -Wl,-z,nodlopen -Wl,--as-needed` (never ship `-Wl,-rpath` with relative/`$ORIGIN` paths).

### 3. SEI CERT C++ Rules & Cryptographic Hygiene
- **Pre-validate integer allocation math:** Check `count > (SIZE_MAX - hdr) / sizeof(T)` or `__builtin_mul_overflow` *before* arithmetic—post-op signed checks (`a + b < a`) are deleted at `-O2`.
- **Lifetime, OOP & termination (`EXP54-CPP`, `EXP61-CPP`, `OOP50-CPP`, `OOP51-CPP`, `FIO51-CPP`, `DCL50-CPP`):** Never let `[&]` lambdas or coroutines outlive captured locals; never call `virtual` methods in ctors/dtors; `= delete` copy/move on polymorphic bases to prevent slicing; close/flush RAII streams *before* `std::terminate()`/`std::_Exit()` (which skip stack unwinding!); ban C `va_list` in favor of variadic templates.
- **Secrets, timing & CSPRNGs (`MSC06-C`, `MSC50-CPP`):** Wipe secrets via RAII `SecretBuffer` using `memset_s`, `explicit_bzero`, `SecureZeroMemory`, or `volatile` writes + `asm volatile("" ::: "memory")`; compare MACs/tokens in constant time (never `memcmp`/`operator==`); draw randomness from OS CSPRNGs (`arc4random_buf`, `getrandom`, `BCryptGenRandom`—**never** `std::mt19937`, `rand()`, or unverified `std::random_device`).

### 4. Continuous Fuzzing, Sanitizers & Supply-Chain Pinning (Post-`xz` CVE-2024-3094)
- **Fuzz untrusted parsers in CI:** Drive `LLVMFuzzerTestOneInput` harnesses compiled with `-O1 -g -fsanitize=fuzzer,address,undefined -U_FORTIFY_SOURCE` (omit `-D_FORTIFY_SOURCE` and `-ftrivial-auto-var-init` in sanitizer builds so ASan/MSan detect raw bugs).
- **Pin transitive C++ dependencies & emit SBOMs:** Lock `vcpkg.json` `builtin-baseline` to a 40-char commit SHA, commit Conan `conan.lock`, pin CMake `FetchContent_Declare` with `URL_HASH SHA256=...` (never branch names like `main`), and generate CycloneDX/SPDX SBOMs on every release build.

## Verification Workflow

```sh
# 1. Hardened C++23 compile check (macOS Apple Clang 21 / Linux Clang 18+)
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wformat=2 -Werror=format-security \
  -Wconversion -Wsign-conversion -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=3 \
  -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST -fstrict-flex-arrays=3 \
  -fstack-protector-strong -ftrivial-auto-var-init=zero -fno-strict-overflow \
  -fno-delete-null-pointer-checks -fzero-call-used-regs=used-gpr -c target.cpp

# 2. Verify ELF (readelf) or Mach-O (otool) binary mitigations
readelf -l -d ./app 2>/dev/null | grep -E 'GNU_STACK|BIND_NOW|GNU_RELRO|NOOPEN' || otool -hv ./app
```

## References
- [OpenSSF Compiler, Stdlib & Linker Hardening](./references/openssf-compiler-stdlib-and-linker-hardening.md) — Spatial vs. temporal safety, `libc++`/`libstdc++`/MSVC hardening modes, OpenSSF 2026 flag tables, CMake helper, and debug-info stripping.
- [SEI CERT C++ Memory, Lifetime, OOP & Crypto Rules](./references/cert-cpp-memory-lifetime-and-oop-rules.md) — Checked allocation math, `EXP54/61-CPP`, `OOP50/51-CPP`, `FIO51-CPP`, `SecretBuffer`, `ct_equal`, and OS CSPRNG wrappers.
- [Fuzzing, Sanitizers & C++ Supply-Chain SBOMs](./references/fuzzing-sanitizers-and-supply-chain-sbom.md) — `libFuzzer` + `FuzzedDataProvider` harnesses, ASan/UBSan/TSan CI presets, `vcpkg`/Conan/`FetchContent` SHA pinning, and CycloneDX SBOMs.
