# Sanitizers (`ASan`/`UBSan`/`TSan`), `LLDB`/`GDB`/VS Debuggers & Linker Triage

Distilled from ***Modern C++ From Zero to Professional* (Ch. 33)**, **Microsoft Visual Studio AddressSanitizer & Linker Docs (`cpp-overview-msvc-180`)**, and **LLVM/GCC Sanitizer Manuals**, verified on Clang 21.

## 1. Cross-Toolchain Runtime Sanitizer Matrix

| Sanitizer | Defects Caught Deterministically | Clang / GCC Flags | MSVC (`cl.exe` x64 / ARM64) | Critical Compatibility Rules |
| :--- | :--- | :--- | :--- | :--- |
| **AddressSanitizer (`ASan`)** | Heap/stack/global OOB, use-after-free, use-after-return/scope, `new[]`/`delete` mismatch | `-fsanitize=address -fno-omit-frame-pointer -g -O1` | `/fsanitize=address /Zi` + linker `/INCREMENTAL:NO` | **Incompatible with `TSan` and `MSan`**; on MSVC, strip `/RTC1` (Basic Runtime Checks) and `/ZI` (Edit-and-Continue)! |
| **UndefinedBehavior (`UBSan`)** | Signed overflow, null/misaligned deref, shift past width, bad `enum`/`bool`, invalid downcast | `-fsanitize=undefined -fno-sanitize-recover=all -g -O1` | *(Use `clang-cl -fsanitize=undefined` on Windows)* | Fail CI immediately on first UB via `-fno-sanitize-recover=all` + `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`. |
| **LeakSanitizer (`LSan`)** | Unreachable heap allocations at process exit | Bundled in `-fsanitize=address` on Linux (x86_64/ARM64) | *(Use CRT `_CrtSetDbgFlag` or `Application Verifier`)* | On macOS `AppleClang`, `detect_leaks=1` is unsupported in Xcode ASan—run `leaks --atExit -- ./app`! |
| **ThreadSanitizer (`TSan`)** | Data races (unsynchronized concurrent read/write), lock-order inversions (deadlocks) | `-fsanitize=thread -fno-omit-frame-pointer -g -O1` | *(Unsupported in `cl.exe`; test concurrency on Clang/GCC)* | **Run in its own dedicated CI preset** (~5–10x RAM, ~5–15x CPU overhead; cannot combine with `ASan`). |
| **MemorySanitizer (`MSan`)** | Reading uninitialized heap/stack bytes before branching/syscalls | `clang++ -fsanitize=memory -fsanitize-memory-track-origins=2` | *(Linux Clang only)* | Requires **all** C++ libraries (including `libc++`!) to be instrumented with MSan to prevent false positives. |

### Production CMake Helper Handling the MSVC `/RTC1` + `/INCREMENTAL` ASan Trap
On Windows, CMake's default `CMAKE_CXX_FLAGS_DEBUG` injects `/RTC1` and `/INCREMENTAL`, both of which cause `cl /fsanitize=address` builds to fail with `D8016: '/RTC1' and '/fsanitize=address' command-line options are incompatible` or linker `LNK4300`:
```cmake
function(pkg_enable_asan target_name)
  if(MSVC)
    # Strip /RTC1 from Debug flags in caller scope so MSVC ASan compiles cleanly:
    string(REGEX REPLACE "/RTC(su|[1su])" "" CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG}")
    set(CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG}" PARENT_SCOPE)
    target_compile_options(${target_name} PRIVATE /fsanitize=address /Zi)
    target_link_options(${target_name} PRIVATE /INCREMENTAL:NO /DEBUG)
  else()
    target_compile_options(${target_name} PRIVATE
      -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -g -O1)
    target_link_options(${target_name} PRIVATE -fsanitize=address,undefined)
  endif()
endfunction()
```

### CI Sanitizer Environment & Standard Library Hardening Flags
```sh
# Deterministic non-zero exit codes + symbolized stack traces for CTest
export ASAN_OPTIONS="strict_string_checks=1:detect_stack_use_after_return=1:check_initialization_order=1:strict_init_order=1:halt_on_error=1"
export UBSAN_OPTIONS="print_stacktrace=1:halt_on_error=1"
export TSAN_OPTIONS="halt_on_error=1:second_deadlock_stack=1"
```
- **GCC `libstdc++` bounds checks:** `-D_GLIBCXX_ASSERTIONS` (low-overhead ABI-compatible checks for Release/CI!) or `-D_GLIBCXX_DEBUG` (full iterator tracking; **ABI-breaking** across targets).
- **LLVM / Apple `libc++` (`LLVM 18+` / `AppleClang 21`):** `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` (production-safe `span`/`vector`/`optional` bounds assertions) or `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG`.
- **MSVC STL:** Debug `/MDd` sets `_ITERATOR_DEBUG_LEVEL=2` automatically; pass `/D_CONTAINER_DEBUG_LEVEL=1` for lightweight bounds checks in Release builds.

---

## 2. Debugger Rosetta Stone (`LLDB` vs. `GDB` vs. Visual Studio / `WinDbg`)

Compile debug targets with `-g -O0` (or `-O1 -fno-omit-frame-pointer` / `/Od /Zi`):

| Debugging Task | `LLDB` (macOS / Clang) | `GDB` (Linux / GCC) | Visual Studio / `CDB` (`WinDbg`) |
| :--- | :--- | :--- | :--- |
| **Launch with args** | `lldb -- ./app --port 8080` -> `r` | `gdb --args ./app --port 8080` -> `r` | `devenv /DebugExe app.exe --port 8080` |
| **Open crash core / dump** | `lldb ./app -c /cores/core.1234` | `gdb ./app core` (`coredumpctl debug`) | Open `crash.dmp` -> *Debug with Native Only* |
| **Break at file:line** | `b recorder.cpp:42` | `break recorder.cpp:42` | `F9` / ``bp `recorder.cpp:42` `` |
| **Conditional break** | `b recorder.cpp:42 -c 'val < 0.0'` | `break recorder.cpp:42 if val < 0.0` | Right-click breakpoint -> *Conditions* |
| **Break on C++ `throw`** | `br set -E c++` | `catch throw` | *Exception Settings* -> check `C++ Exceptions` |
| **Hardware watchpoint** | `watchpoint set variable -w write obj.n_` | `watch obj.n_` | *New Breakpoint* -> **Data Breakpoint** |
| **All thread backtraces** | `bt all` | `thread apply all bt full` | *Threads* Window / `~* kp` |
| **Evaluate expression** | `expr rec.sample_count()` (`p ...`) | `print rec.sample_count()` | *Immediate* Window (`? rec.sample_count()`) |
| **Inspect raw memory** | `memory read -fx -s4 -c8 ptr` | `x/8xw ptr` | *Memory* Window / `dd ptr L8` |

### Embedding a Visual Studio / VS Code `CodeLLDB` `.natvis` Visualizer
Attach `telemetry.natvis` to your CMake library target (`target_sources(telemetry_core INTERFACE $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/telemetry.natvis>)`) so opaque Pimpl or custom SoA types render cleanly in Watch windows:
```xml
<?xml version="1.0" encoding="utf-8"?>
<AutoVisualizer xmlns="http://schemas.microsoft.com/vstudio/debugger/natvis/2010">
  <Type Name="telemetry::Recorder">
    <DisplayString>{{ channel={impl_->channel_name} n={impl_->samples.size()} }}</DisplayString>
    <Expand>
      <Item Name="[channel]">impl_->channel_name</Item>
      <ExpandedItem>impl_->samples</ExpandedItem>
    </Expand>
  </Type>
</AutoVisualizer>
```

---

## 3. Binary & Symbol Inspection Rosetta (`ELF` vs. `Mach-O` vs. `PE/COFF`)

| Inspection Goal | Linux (`ELF`) | macOS (`Mach-O`) | Windows (`PE/COFF` Developer Prompt) |
| :--- | :--- | :--- | :--- |
| **Defined exported symbols** | `nm -D --defined-only -C libpkg.so` | `nm -gU -C libpkg.dylib` | `dumpbin /EXPORTS pkg.dll` |
| **Dynamic library deps** | `ldd ./app` / `readelf -d ./app` | `otool -L ./app` | `dumpbin /DEPENDENTS app.exe` |
| **Inspect embedded RPATH** | `readelf -d ./app \| grep RUNPATH` | `otool -l ./app \| grep -A2 LC_RPATH` | *(None — Windows searches `.exe` dir + `PATH`)* |
| **Check MSVC CRT directive** | N/A | N/A | `dumpbin /DIRECTIVES foo.obj` (`DEFAULTLIB:MSVCRT`) |
| **Disassemble w/ C++ names** | `objdump -d -C -M intel ./app` | `objdump -d --symbolize-operands ./app` | `dumpbin /DISASM app.obj` |
| **Demangle raw symbol** | `c++filt _ZN9telemetry8RecorderD1Ev` | `c++filt _ZN9telemetry8RecorderD1Ev` | `undname ?mean@Recorder@telemetry@@QEBANXZ` |

---

## 4. Linker & Loader Failure Triage (`Compile` vs. `Link` vs. `Load`)

| Diagnostic Signature | Toolchain Code | Root Cause & Immediate Fix |
| :--- | :--- | :--- |
| **`unresolved external symbol`** / **`undefined reference to`** | MSVC `LNK2019` / `LNK2001`; `ld` / `lld` | 1. Declared function or non-`inline` `static` member never defined (`SF.5`).<br>2. Template body placed in `.cpp` instead of `.hpp`/`.cppm`.<br>3. Missing library in `target_link_libraries()` or missing `PKG_API` `__declspec(dllexport)`.<br>4. C header included in C++ without `extern "C"` (C++ name mangling mismatch!). |
| **`undefined reference to vtable for Base`** | GCC / Clang `ld` / `lld` | First non-inline, non-pure `virtual` **key function** (typically `virtual ~Base();`) declared in `.hpp` without a body or `= default;`! |
| **`symbol already defined in a.obj`** / **`multiple definition of`** | MSVC `LNK2005`; `ld` | ODR violation (`SF.2`): non-`inline` function, variable, or full specialization `template<> void fn<int>()` defined inside a `.hpp` included by 2+ TUs—mark `inline` or move to `.cpp`. |
| **`defaultlib 'MSVCRTD' conflicts with use of other libs`** | MSVC `LNK4098` | Mixing `/MD` (Release CRT), `/MDd` (Debug CRT), and `/MT` (Static CRT) in one link! Unify `CMAKE_MSVC_RUNTIME_LIBRARY` and `vcpkg` triplets (`x64-windows` vs. `x64-windows-static`). |
| **`Library not loaded` / `cannot open shared object` / `0xc0000135`** | `dyld` / `ld.so` / Windows Loader | Shared library missing at runtime. On Windows (`STATUS_DLL_NOT_FOUND` = `0xc0000135`), copy dependent DLLs beside tests via `cmake -E copy_if_different $<TARGET_RUNTIME_DLLS:tgt> $<TARGET_FILE_DIR:tgt>` (`COMMAND_EXPAND_LISTS`). |

---

## 5. Surgical Sanitizer Suppressions & Postmortem Symbolication

Never disable an entire sanitizer job because one unmodifiable third-party C library triggers a benign leak or intentional unsigned wrap. Scope suppressions narrowly and document the ticket/vendor reason:

### Compile-Time Function Attribute (`no_sanitize`) Across Clang, GCC & MSVC
```cpp
#if defined(_MSC_VER) && !defined(__clang__)
  #define PKG_NO_ASAN __declspec(no_sanitize_address)
  #define PKG_NO_UBSAN
#elif defined(__clang__)
  #define PKG_NO_ASAN  __attribute__((no_sanitize("address")))
  #define PKG_NO_UBSAN __attribute__((no_sanitize("undefined")))
#elif defined(__GNUC__)
  #define PKG_NO_ASAN  __attribute__((no_sanitize_address))
  #define PKG_NO_UBSAN __attribute__((no_sanitize("undefined")))
#else
  #define PKG_NO_ASAN
  #define PKG_NO_UBSAN
#endif

// Example: low-level allocator hook inspecting redzones or hardware ring buffer
PKG_NO_ASAN inline void inspect_raw_page(const unsigned char* page) noexcept {
    (void)page;
}
```

### Runtime Suppression Files (`lsan.supp` / `tsan.supp` / `ubsan.supp`)
```text
# cmake/sanitizers/lsan.supp — invoked via LSAN_OPTIONS="suppressions=${SOURCE_DIR}/cmake/sanitizers/lsan.supp"
leak:libfontconfig.so
leak:CFInitialize

# cmake/sanitizers/tsan.supp — invoked via TSAN_OPTIONS="suppressions=${SOURCE_DIR}/cmake/sanitizers/tsan.supp"
race:third_party::legacy_telemetry_counter
```

### Production Crash Address Symbolication (When Core Dumps Are Too Large)
Strip release binaries only **after** archiving separated debug info (`dsymutil app -o app.dSYM` on macOS, `objcopy --only-keep-debug app app.debug` on Linux, `.pdb` on Windows), then translate raw hex stack offsets offline:
```sh
# Linux / Cross-platform LLVM symbolizer (accepts raw hex offsets from crash logs)
llvm-symbolizer -e ./app.debug -f -C -i 0x4012a4

# macOS Mach-O ASLR slide-aware symbolication against archived .dSYM
atos -o ./app.dSYM/Contents/Resources/DWARF/app -arch arm64 -l 0x100000000 0x1000048f8
```
