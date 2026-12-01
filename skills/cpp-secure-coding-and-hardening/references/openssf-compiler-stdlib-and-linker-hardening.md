# OpenSSF Compiler, C++ Standard Library, and Linker Hardening

*Synthesized from the OpenSSF Best Practices Working Group "Compiler Options Hardening Guide for C and C++" (2026-08-20, CC BY 4.0) and CISA/NSA C++ Memory-Safety Guidance (2023–2026).*

## 1. Spatial vs. Temporal Memory Safety in Modern C++

Microsoft and Chromium security teams attribute ~70% of patched CVEs to memory-safety defects. Modern C++ splits mitigation across two orthogonal axes that **must be combined**:

| Safety Axis | Bug Classes Addressed | Modern C++ Mechanism | Residual Hazard When Used Alone |
| :--- | :--- | :--- | :--- |
| **Temporal** (Lifetime) | Double-free, leak, manual-`delete` UAF | `std::unique_ptr`, `std::shared_ptr`, RAII containers | Reference cycles (`shared_ptr` without `weak_ptr`); dangling non-owning views/references |
| **Spatial** (Bounds) | Buffer over-read/write, pointer/length mismatch | `std::span<T>`, `std::mdspan` (C++23), hardened stdlib | **Views do not own!** A `span` over a reallocated or destroyed `vector` is still UAF |

```cpp
#include <cstddef>
#include <span>
#include <vector>

void parse_frame(std::span<const std::byte> frame); // Spatial: pointer + size travel together

void temporal_trap_demo(std::byte extra) {
    std::vector<std::byte> buf(64);
    std::span<const std::byte> view{buf}; // Non-owning view into buf's heap storage
    buf.push_back(extra);                 // REALLOCATES buf -> 'view' now dangles!
    // parse_frame(view);                 // BUG (EXP54-CPP): temporal UAF despite std::span!
    parse_frame(std::span{buf});          // SAFE: form transient view at the call site
}
```

### Enabling C++ Standard Library Precondition Hardening (ABI-Safe)

By default (`_LIBCPP_HARDENING_MODE_NONE` / unasserted `libstdc++`), out-of-bounds `span::operator[]`, `vector::operator[]`, empty `span::front()`, and disengaged `optional::operator*` are unchecked undefined behavior. Enable ABI-preserving constant-time traps in production:

| Standard Library | Production Flag (ABI-Safe) | Extended / CI Test Flag | Notes & ABI Impact |
| :--- | :--- | :--- | :--- |
| **LLVM `libc++` 18.1+** (Linux Clang, Apple Clang) | `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` | `_LIBCPP_HARDENING_MODE_EXTENSIVE` or `_DEBUG` | **Never breaks ABI.** Traps security-critical OOB with `SIGTRAP` (`__builtin_verbose_trap`). Replaces deprecated `_LIBCPP_ENABLE_ASSERTIONS`. |
| **GNU `libstdc++` 6+** | `-D_GLIBCXX_ASSERTIONS` | `-D_GLIBCXX_DEBUG` *(breaks ABI!)* | `_GLIBCXX_ASSERTIONS` is ABI-safe (up to ~1–6% overhead in tight loops). `_GLIBCXX_DEBUG` alters container layout—never mix across TUs! |
| **MSVC STL** | `/sdl` + `/GS` | `_ITERATOR_DEBUG_LEVEL=2` *(Debug ABI only)* | Pair with linker `/DYNAMICBASE /HIGHENTROPYVA /NXCOMPAT /guard:cf /cetcompat /ZH:SHA_256`. |

---

## 2. OpenSSF (2026) Production Compiler & Linker Flag Matrix

### Compile-Time Warning & Trojan-Source Gates

| Option | Toolchain | Security Purpose |
| :--- | :--- | :--- |
| `-Wall -Wextra -Wpedantic` | GCC, Clang | Baseline defect, lifetime, and standards diagnostics |
| `-Wformat -Wformat=2 -Werror=format-security` | GCC, Clang | Blocks attacker-controlled `printf(user_str)` format-string exploits |
| `-Wconversion -Wsign-conversion` | GCC, Clang | Catches silent signed/unsigned wraparound and truncating integer casts |
| `-Wimplicit-fallthrough` | GCC 7+, Clang 4+ | Flags unannotated `switch` fall-throughs (require `[[fallthrough]];`) |
| `-Wbidi-chars=any` *(or `=any,ucn`)* | GCC 12+ *(GCC only)* | Defeats **Trojan Source** (CVE-2021-42574) Unicode bidi reordering. On Clang, enforce via `clang-tidy` `misc-misleading-bidirectional,misc-confusable-identifiers,misc-misleading-identifier`. |
| `-Wtrampolines` | GCC 4.3+ *(GCC only)* | Rejects executable-stack nested-function trampolines |
| `-Werror=<specific>` *(avoid blanket `-Werror` in dist tarballs)* | GCC, Clang | Enforce `-Werror` in CI; use selective `-Werror=return-type -Werror=format-security` in distributed build scripts so newer compilers do not break downstream builds. |

### Runtime Exploit Mitigations & Linker Hardening

| Mitigation | Linux ELF (GCC / Clang) | macOS Mach-O (Apple Clang 21) | Windows (MSVC `cl` / `link`) | Purpose & Trade-offs |
| :--- | :--- | :--- | :--- | :--- |
| **Checked `libc` calls** | `-O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=3` | `-O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=3` | `/sdl` | Dynamic `__builtin_dynamic_object_size` bounds checks on `memcpy`/`snprintf`. **Disable in ASan builds!** |
| **Strict flex arrays** | `-fstrict-flex-arrays=3` | `-fstrict-flex-arrays=3` | *(standard `[]`)* | Only `T data[]` is flexible; restores `_FORTIFY_SOURCE` & `-fsanitize=bounds` checks on trailing `T c[4]`. |
| **Stack canaries** | `-fstack-protector-strong` | `-fstack-protector-strong` | `/GS` | Places stack-frame canary before saved return address; aborts via `__stack_chk_fail` on smash. |
| **Stack-clash probes** | `-fstack-clash-protection` | *(kernel guard pages; flag unused on ARM64)* | *(automatic `_chkstk`)* | Probes large stack frames per page so allocations cannot leapfrog the OS stack guard gap. |
| **Zero auto vars** | `-ftrivial-auto-var-init=zero` *(+ GCC 15 `-fzero-init-padding-bits=all`)* | `-ftrivial-auto-var-init=zero` | `/sdl` *(init checks)* | Eliminates uninitialized stack/union-padding info leaks and wild pointers. **Omit under MSan/Valgrind.** |
| **Retain null/wrap checks** | `-fno-delete-null-pointer-checks -fno-strict-overflow` | `-fno-delete-null-pointer-checks -fno-strict-overflow` | `/sdl` | Prevents `-O2` from deleting security checks after accidental deref or signed two's-complement wraparound. |
| **Hardware CFI (ROP/JOP)** | `-fcf-protection=full` (x86_64 CET) / `-mbranch-protection=standard` (ARM64 PAC+BTI) | `-mbranch-protection=standard` (ARM64) | `/guard:cf /cetcompat` | Hardware shadow stack + indirect branch tracking / pointer authentication. |
| **Zero scratch GPRs** | `-fzero-call-used-regs=used-gpr` *(Clang 16+ / GCC 11+)* | `-fzero-call-used-regs=used-gpr` | — | Zeroes caller-saved GPRs on `ret`; limits secret register lifetime and cuts ROP write gadgets ~20–36% (<1% perf cost). |
| **PIE / ASLR** | `-fPIE -pie` *(executables)* / `-fPIC -shared` *(DSOs)* | *(PIE default: `MH_PIE`)* | `/DYNAMICBASE /HIGHENTROPYVA` | Full 64-bit address-space layout randomization for code and data segments. |
| **Full RELRO & NX stack** | `-Wl,-z,relro,-z,now -Wl,-z,noexecstack` | *(`__DATA_CONST` + NX default)* | `/NXCOMPAT` | Resolves entire GOT/PLT eagerly at startup and maps `.got.plt` read-only; marks stack non-executable. |
| **DSO `dlopen` & trim** | `-Wl,-z,nodlopen -Wl,--as-needed -Wl,--no-copy-dt-needed-entries` | `-Wl,-dead_strip_dylibs` | `/OPT:REF` | Sets `DF_1_NOOPEN` on non-plugin shared libs and drops unused transitive DSOs/initializers. |

*(Note: GCC 14+ also offers umbrella `-fhardened -Whardened` on GNU/Linux targets, though explicit flags remain portable across Clang and GCC.)*

### Discouraged Options & Separate Debug Info (OpenSSF §4 & §6)
- **Never hard-code untrusted `-Wl,-rpath` (`DT_RPATH` / `DT_RUNPATH`):** Relative paths (`.` / `./lib`) or `$ORIGIN` in privileged binaries enable shared-object hijacking via working-directory or hardlink manipulation.
- **Ship stripped binaries with detached debug symbols:** Preserve full crash debuggability without exposing `.symtab`/`.debug_*` symbols in deployed ELF binaries:
  ```sh
  objcopy --only-keep-debug ./service ./service.debug
  objcopy --strip-unneeded --remove-section=.comment ./service
  objcopy --add-gnu-debuglink=service.debug ./service
  ```

---

## 3. Portable CMake Hardening Function

```cmake
include(CheckCXXCompilerFlag)
include(CheckLinkerFlag)

function(target_enable_openssf_hardening tgt)
  if(MSVC)
    target_compile_options(${tgt} PRIVATE /W4 /sdl /GS /guard:cf /ZH:SHA_256 /permissive-)
    target_link_options(${tgt} PRIVATE /DYNAMICBASE /HIGHENTROPYVA /NXCOMPAT /guard:cf /cetcompat)
    return()
  endif()

  target_compile_definitions(${tgt} PRIVATE
    $<$<NOT:$<CONFIG:Debug>>:_FORTIFY_SOURCE=3>
    _GLIBCXX_ASSERTIONS
    _LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST)

  set(_cxx_flags
    -Wall -Wextra -Wpedantic -Wformat=2 -Werror=format-security
    -Wconversion -Wsign-conversion -Wimplicit-fallthrough
    -fstack-protector-strong -fstack-clash-protection -fstrict-flex-arrays=3
    -ftrivial-auto-var-init=zero -fno-delete-null-pointer-checks -fno-strict-overflow
    -fzero-call-used-regs=used-gpr -Wbidi-chars=any -Wtrampolines)
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
    list(APPEND _cxx_flags -fcf-protection=full)
  elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64|ARM64")
    list(APPEND _cxx_flags -mbranch-protection=standard)
  endif()

  foreach(_f IN LISTS _cxx_flags)
    string(MAKE_C_IDENTIFIER "HAS${_f}" _var)
    check_cxx_compiler_flag("${_f}" ${_var})
    if(${_var})
      target_compile_options(${tgt} PRIVATE "${_f}")
    endif()
  endforeach()

  set_property(TARGET ${tgt} PROPERTY POSITION_INDEPENDENT_CODE ON)
  foreach(_lf IN ITEMS -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,--as-needed)
    string(MAKE_C_IDENTIFIER "HAS_LINK${_lf}" _lvar)
    check_linker_flag(CXX "${_lf}" ${_lvar})
    if(${_lvar})
      target_link_options(${tgt} PRIVATE "${_lf}")
    endif()
  endforeach()
endfunction()
```
