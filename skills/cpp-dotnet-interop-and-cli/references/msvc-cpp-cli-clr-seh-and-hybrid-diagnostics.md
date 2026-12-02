# Windows `MSVC v180` `C++/CLI` (`/clr`), SEH, `__declspec` & Hybrid Sanitizer/Diagnostic Workflows

Distilled from **Microsoft Visual C++ Language Reference (`refs/cpp-cpp-msvc-180.pdf`)**, **Microsoft `.NET` `C++/CLI` (`/clr:netcore`) Interop Specifications**, and **Hybrid `ASan` / `CRT` / `.NET` Diagnostic Tooling**.

## 1. Key `MSVC v180` Language & ABI Rules (`refs/cpp-cpp-msvc-180.pdf`)

| `MSVC v180` Construct | PDF Section | Exact Compiler Behavior & Memory/ABI Rule |
| :--- | :---: | :--- |
| **`nullptr` vs. `__nullptr` under `/clr`** | p. 130 | Under `/clr`, `nullptr` denotes the **managed GC null handle** (`System::Object^`), whereas `__nullptr` denotes the **native C++ null pointer**! Use `__nullptr` whenever disambiguating native pointers inside `/clr` TUs. |
| **`/clr:pure` & `/clr:safe` removal** | p. 145 | Deprecated in VS 2015 and **unsupported since VS 2017+**. Use `/clr:netcore` (for `.NET 8/10` on Windows) or `/clr` (for `.NET Framework`), and never combine `/clr` with `__ptr32` / `__ptr64`. |
| **`__ptr32` / `__ptr64` truncation** | p. 145 | Assigning a 64-bit heap address above 4 GB to `T* __ptr32` silently truncates the upper 32 bits (`UAF`/crash). Never use fixed-width pointer modifiers in standard x64/ARM64 code. |
| **Mixing SEH (`__try`) & C++ (`try`)** | p. 845 | Cannot mix `__try`/`__except`/`__finally` and C++ `try`/`catch` in the **same function**. `/EHsc` unwinds C++ objects *only* on `throw`, **not** on hardware SEH faults; `/EHa` enables asynchronous unwind (+ `_set_se_translator`), though destructors of partially passed by-value args on null-fn-ptr faults still may not run. |
| **Calling conventions** | p. 1004–1025 | Standardize cross-DLL/P/Invoke exports on explicit **`__cdecl`** (`CallConvCdecl`). `__vectorcall` passes SIMD vector/HVA aggregates in SSE/AVX registers (`Windows x64`), breaking callers compiled expecting `__cdecl`. |
| **`__declspec(appdomain)`** | p. 1065 | Allocates a separate copy of a global/static per managed AppDomain under `/clr`. Never mix references between per-`appdomain` and per-process native globals. |
| **`__declspec(empty_bases)`** | p. 1084 | Enables full Empty Base Class Optimization across multiple inheritance on MSVC (which otherwise pads secondary empty bases). **ABI-breaking**—every TU sharing the struct must see identical `__declspec(empty_bases)`. |
| **`__declspec(noalias)` / `restrict`** | p. 1095 | `noalias` promises a function touches only direct 1st-level pointer args (no globals/2nd-level pointers!); violating it causes silent optimizer miscompiles. `restrict` marks returned heap pointers as unaliased (`malloc`-like). |
| **`__declspec(no_sanitize_address)`** | p. 1101 | Suppresses compiler ASan instrumentation on a specific function/global only (does *not* disable ASan runtime interceptors in callees). |
| **`__declspec(safebuffers)`** | p. 1112 | Disables `/GS` stack-cookie checks in a function—**avoid** unless profiler-proven in an isolated leaf verified by `cl /analyze` and bounds proofs (`inlining` interacts subtly with caller/callee `/GS`). |

---

## 2. Windows `C++/CLI` (`/clr:netcore`) Bridge Architecture

Never compile your core math, simulation, or domain C++23 library with `/clr`! Keep 99% of C++ in a pure ISO C++23 static/shared library (`cl /std:c++20 /permissive- /Zc:__cplusplus /Zc:preprocessor /EHsc /utf-8`) and compile **only** a thin adapter `.cpp` with `/clr:netcore`:

### Mandatory `ref class` Dual `~Wrapper()` (`Dispose`) + `!Wrapper()` (`Finalize`) Pattern
In `C++/CLI`, **`~ClassName()` compiles to `IDisposable::Dispose()`** (deterministic), while **`!ClassName()` compiles to `Object::Finalize()`** (GC fallback thread). Omitting `!ClassName()` leaks the native C++ object whenever a C# caller forgets `using`!

```cpp
// PlanCliBridge.cpp — Compiled ONLY on Windows MSVC with `/clr:netcore /std:c++20 /permissive- /EHsc`
#include "native_plan_engine.hpp" // Pure ISO C++ header (no <coroutine>, <atomic>, or C++20 modules!)
#include <msclr/auto_gcroot.h>
#include <vcclr.h>

using namespace System;
using namespace System::Runtime::InteropServices;

namespace Planning::Cli {

public ref class ManagedPlanEngine sealed {
private:
    native::PlanEngine* m_native; // Raw pointer to native heap; owned exclusively here

    void ReleaseNative() noexcept {
        if (m_native != __nullptr) { // Always `__nullptr` for native pointers under `/clr`!
            delete m_native;
            m_native = __nullptr;
        }
    }

public:
    explicit ManagedPlanEngine(int dimension) : m_native(__nullptr) {
        if (dimension <= 0) throw gcnew ArgumentOutOfRangeException("dimension");
        try {
            m_native = new native::PlanEngine(static_cast<std::size_t>(dimension));
        } catch (const std::bad_alloc&) {
            throw gcnew OutOfMemoryException();
        } catch (const std::exception& ex) {
            throw gcnew InvalidOperationException(gcnew String(ex.what()));
        }
    }

    // 1. Deterministic C# `using` -> IDisposable::Dispose() (suppresses finalizer automatically)
    ~ManagedPlanEngine() {
        this->!ManagedPlanEngine();
    }

    // 2. Nondeterministic GC fallback -> Object::Finalize() (MUST be idempotent & non-throwing!)
    !ManagedPlanEngine() {
        ReleaseNative();
    }

    double Evaluate(array<double>^ weights) {
        if (m_native == __nullptr) throw gcnew ObjectDisposedException("ManagedPlanEngine");
        if (weights == nullptr)    throw gcnew ArgumentNullException("weights"); // Managed `nullptr`!
        if (weights->Length == 0)  return 0.0;

        // Scoped `cli::pin_ptr` pins the GC array ONLY until `p_pinned` leaves scope!
        cli::pin_ptr<double> p_pinned = &weights[0];
        const double* native_borrow = p_pinned; // NEVER store `native_borrow` inside `m_native`!
        try {
            return m_native->evaluate_unaligned(native_borrow, static_cast<std::size_t>(weights->Length));
        } catch (const std::exception& ex) {
            throw gcnew InvalidOperationException(gcnew String(ex.what()));
        }
    }
};

// Holding a managed reference inside a native C++ callback adapter requires `msclr::auto_gcroot`:
class NativeCallbackBridge {
    msclr::auto_gcroot<Action<double>^> m_callback; // Registers a GC GCHandle root automatically!
public:
    explicit NativeCallbackBridge(Action<double>^ cb) : m_callback(cb) {}
    void notify(double v) const {
        if (static_cast<Action<double>^>(m_callback) != nullptr) {
            m_callback->Invoke(v);
        }
    }
};

} // namespace Planning::Cli
```

---

## 3. Hybrid Leak & Memory-Safety Diagnostics (`macOS`, `Linux`, `Windows`)

### A. Why Running `ASan` Directly on `dotnet` Needs Special Flags
If you must load an ASan-instrumented native library inside `dotnet` (instead of testing native C++ standalone first):
1. **Linux / macOS (Homebrew LLVM):** Preload the ASan runtime (`LD_PRELOAD` / `DYLD_INSERT_LIBRARIES` on an ad-hoc/non-SIP host) and disable SEGV interception + LSan exit noise:
   ```sh
   ASAN_OPTIONS="allow_user_segv_handler=1:handle_segv=0:detect_leaks=0:halt_on_error=1"
   ```
2. **Windows MSVC (`cl /fsanitize=address /Zi` + linker `/INCREMENTAL:NO`):** Pure native `.dll`s loaded via P/Invoke or `/clr` can be compiled with `/fsanitize=address` (do **not** pass `/RTC1`, which conflicts with ASan; do **not** pass `/fsanitize=address` to the `/clr` TU itself).

### B. Windows MSVC CRT Debug Heap Snapshot Gate (`_CrtMemDifference`)
Inside Windows native C++ unit tests (`Debug` `/MDd`), bracket every slice test with a deterministic CRT heap checkpoint so zero leaked blocks slip through CI:
```cpp
#if defined(_MSC_VER) && defined(_DEBUG)
  #define _CRTDBG_MAP_ALLOC
  #include <cstdlib>
  #include <crtdbg.h>

  struct ScopedCrtLeakGate {
      _CrtMemState start{}, end{}, diff{};
      ScopedCrtLeakGate() { _CrtMemCheckpoint(&start); }
      ~ScopedCrtLeakGate() noexcept(false) {
          _CrtMemCheckpoint(&end);
          if (_CrtMemDifference(&diff, &start, &end)) {
              _CrtMemDumpStatistics(&diff);
              _CrtMemDumpAllObjectsSince(&start);
              std::abort(); // Fail slice test immediately on any leaked CRT block!
          }
      }
  };
#endif
```

### C. `.NET 10` CLI Memory & GC-Root Triage (`dotnet-counters`, `dotnet-gcdump`, `dotnet-dump`)
When `dotnet test` or a long-running slice shows rising memory, separate **managed GC retention** (un-disposed `SafeHandle`s, static event subscribers, rooted `GCHandle`s) from **unmanaged C++ leaks**:
```sh
# 1. Watch live managed GC heap (`gc-heap-size`) vs. total process `working-set`
~/.dotnet/tools/dotnet-counters monitor --process-id <PID> --counters System.Runtime

# 2. If `gc-heap-size` grows or `SafeHandle` finalizers aren't running, capture a lightweight GC root graph:
~/.dotnet/tools/dotnet-gcdump collect -p <PID> -o slice_roots.gcdump

# 3. If `gc-heap-size` is flat while `working-set` / `plan_debug_live_bytes()` climbs -> native C++ leak!
#    Capture full crash/heap dump or run native test binary under LLVM LSan / macOS `leaks --atExit`:
~/.dotnet/tools/dotnet-dump collect -p <PID> -o slice_full.dmp
```
