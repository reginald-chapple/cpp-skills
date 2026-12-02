# Clang Static Analyzer (`--analyze`), `clang-tidy` & `NOLINT` Governance

*Distilled from LLVM `ClangStaticAnalyzer.md`, `analyzer/checkers.md`, `clang-tools-extra/clang-tidy/`, `NoLintDirectiveHandler.cpp`, and `AST/ODRHash.cpp`, empirically verified on Apple Clang 21 (`-std=c++23`).*

## 1. Path-Sensitive Symbolic Execution via `clang++ --analyze`

Unlike Sema warnings (which inspect types and local CFG dataflow), Clang Static Analyzer performs **path-sensitive symbolic execution**—tracking branch constraints, heap allocation provenance, moved-from state machines, and constructor/destructor call graphs. Crucially, `--analyze` is compiled directly into `clang++`, so it works out of the box on macOS Xcode toolchains even when `clang-tidy` or `scan-build` are not installed.

```sh
# Critical CI trap: plain -Werror does NOT fail on Static Analyzer diagnostics;
# always pass -Xanalyzer -analyzer-werror so analyzer findings return exit code 1!
clang++ -std=c++23 --analyze -Werror -Xanalyzer -analyzer-werror \
  -Xanalyzer -analyzer-checker=core,cplusplus,optin.cplusplus,security.ArrayBound,unix \
  -Xanalyzer -analyzer-config -Xanalyzer optin.cplusplus.UninitializedObject:Pedantic=true \
  -Xanalyzer -analyzer-config -Xanalyzer cplusplus.Move:WarnOn=All \
  -Xanalyzer -analyzer-output=text src/module.cpp -o /dev/null
```

### High-Value C++ Symbolic Checkers & Configuration Traps

| Checker Package / Name | Defect Class Detected | Critical Configuration / Behavior Note |
| :--- | :--- | :--- |
| `core` (`CallAndMessage`, `NullDereference`, `BitwiseShift`, `uninitialized.*`) | Null `this`/pointer deref, uninitialized value reads/args, negative or `>= width` bit shifts | **Never disable `core`**—all C++ path modeling depends on it. Enable `core.CallAndMessage:ArgPointeeInitializedness=true` for strict C-struct out/in checks. |
| `cplusplus.NewDelete`, `NewDeleteLeaks`, `ArrayDelete`, `unix.MismatchedDeallocator` | UAF, double-`delete`, path-conditional memory leaks, `new[]` paired with scalar `delete`, `malloc`/`delete` mismatch | Models custom RAII wrappers defined in visible headers; flags exception/early-return leaks prior to smart-pointer adoption. |
| `cplusplus.Move` | Method calls, copies, or second `std::move` on moved-from objects | Default `WarnOn=KnownsAndLocals` skips member fields! Pass `cplusplus.Move:WarnOn=All`. Methods named `clear`, `reset`, `assign`, `resize`, `empty` are recognized as safe/reinitializing. |
| `cplusplus.InnerPointer` | Dereferencing `.c_str()` / `.data()` after `std::string` mutation, destruction, or `std::move` | Tracks raw inner buffer pointers across `append`, `reserve`, `clear`, and move construction. |
| `cplusplus.PlacementNew` | Placement `new (buf) T` into under-sized or under-aligned storage | Requires `alignas(T) std::byte buf[sizeof(T)]`—plain `std::byte buf[sizeof(T)]` warns on `alignof(T) > 1`! |
| `optin.cplusplus.VirtualCall` | Calling `virtual` methods inside constructors or destructors (`OOP50-CPP`) | Catches both direct and indirect intra-TU helper calls from ctors/dtors where dynamic dispatch has not yet bound `Derived`. |
| `optin.cplusplus.UninitializedObject` | Deep subfield inspection after constructor completion | **Default trap:** `Pedantic=false` suppresses warnings when *every* field of a struct is uninitialized! Always set `Pedantic=true`. |
| `security.ArrayBound` & `unix.BlockInCriticalSection` | Symbolic OOB indexing & blocking `sleep`/lock calls inside critical sections | Complements `-Wunsafe-buffer-usage` when analyzing legacy C-interop translation units. |

---

## 2. High-Signal `clang-tidy` Verification Suite

When `clang-tidy` and `compile_commands.json` (`cmake -DCMAKE_EXPORT_COMPILE_COMMANDS=ON`) are available, validate configuration integrity first via `clang-tidy --verify-config` (catches misspelled check globs!) and promote bug-finding checks to hard errors:

| Verification Domain | Must-Enable `clang-tidy` Checks (`refs/clang-tidy/`) |
| :--- | :--- |
| **Lifetimes, Views & Coroutines** | `bugprone-dangling-handle`, `bugprone-use-after-move`, `bugprone-return-const-ref-from-parameter`, `bugprone-capturing-this-in-member-variable`, `cppcoreguidelines-avoid-capturing-lambda-coroutines`, `cppcoreguidelines-avoid-reference-coroutine-parameters`, `cppcoreguidelines-no-suspend-with-lock` |
| **Nullability, `string_view` & `optional`** | `bugprone-suspicious-stringview-data-usage` (`sv.data()` to C APIs), `bugprone-stringview-nullptr`, `bugprone-not-null-terminated-result`, `bugprone-unchecked-optional-access` (flow-sensitive dataflow check!), `bugprone-string-constructor` |
| **Templates, OOP & Exceptions** | `bugprone-forwarding-reference-overload`, `bugprone-crtp-constructor-accessibility`, `bugprone-exception-escape`, `bugprone-unused-raii`, `bugprone-unused-return-value`, `cppcoreguidelines-slicing`, `cppcoreguidelines-special-member-functions`, `cppcoreguidelines-virtual-class-destructor` |
| **Move, Casts & Security** | `performance-noexcept-move-constructor`, `performance-noexcept-swap`, `performance-move-const-arg`, `bugprone-raw-memory-call-on-non-trivial-type` (`memcpy` on non-trivially-copyable `T`), `bugprone-signed-char-misuse`, `misc-misleading-bidirectional` |

---

## 3. Strict `NOLINT` Governance & AST / ODR Verification

### Auditing `NOLINT` Directives (`NoLintDirectiveHandler`)
Suppressions frequently hide real defects introduced by AI or hurried edits. Enforce four non-negotiable rules on every diff:
1. **Ban bare & wildcard suppressions:** Reject `// NOLINT`, `// NOLINTNEXTLINE`, `// NOLINT(*)`, and category globs like `// NOLINT(bugprone-*)`:
   ```sh
   grep -rnE 'NOLINT(NEXTLINE|BEGIN)?(\s*($|//|--|\(\s*\*\s*\)|\([a-z-]+-\*\)))' include/ src/
   ```
2. **Require exact check ID + rationale:** Only accept `// NOLINTNEXTLINE(cppcoreguidelines-pro-type-reinterpret-cast) -- MMIO register base at fixed hardware address`.
3. **Balance block directives:** Every `// NOLINTBEGIN(check-name)` must close with `// NOLINTEND(check-name)` in the same scope; `clang-tidy` flags unmatched blocks via `clang-tidy-nolint`.
4. **Never silence lifetime or UB errors with `NOLINT`:** Fix the ownership/contract (`[[clang::lifetimebound]]`, `std::bit_cast`, `std::span`) instead.

### AST Dump & Cross-TU `ODRHash` Verification
- **Verify overload resolution, implicit casts & NRVO directly in Clang's AST:** When auditing tricky forwarding templates, CTAD guides, or value categories, dump the filtered AST:
  ```sh
  clang++ -std=c++23 -Xclang -ast-dump -Xclang -ast-dump-filter=make_slot -fsyntax-only src/slot.cpp
  ```
- **Catch silent cross-TU ODR mismatches (`refs/AST/ODRHash.cpp`):** Different `#ifdef` preprocessor flags across `.cpp` files can silently alter `struct` layouts or `inline` definitions. Compile and link multi-TU targets with `-flto=thin -Werror=odr` (GCC: `-flto -Werror=odr -Wlto-type-mismatch`) so the linker/AST importer hashes record definitions across translation units.

---

## 4. Analyzer-Clean Placement Storage & Reinitialization Pattern

```cpp
// Verify: clang++ -std=c++23 --analyze -Werror -Xanalyzer -analyzer-werror \
//   -Xanalyzer -analyzer-checker=core,cplusplus,optin.cplusplus,security.ArrayBound \
//   -Xanalyzer -analyzer-config -Xanalyzer optin.cplusplus.UninitializedObject:Pedantic=true \
//   -Xanalyzer -analyzer-config -Xanalyzer cplusplus.Move:WarnOn=All \
//   -Xanalyzer -analyzer-output=text placement_and_move.cpp -o /dev/null
#include <cstddef>
#include <memory>
#include <new>
#include <string>
#include <utility>

template <class T>
class InlineSlot {
    // alignas(T) is mandatory; omitting it triggers [cplusplus.PlacementNew]!
    alignas(T) std::byte storage_[sizeof(T)]{};
    bool engaged_ = false; // Every field initialized -> passes UninitializedObject:Pedantic=true

public:
    InlineSlot() noexcept = default;
    ~InlineSlot() noexcept { reset(); }

    InlineSlot(const InlineSlot&) = delete;
    InlineSlot& operator=(const InlineSlot&) = delete;

    template <class... Args>
    T& emplace(Args&&... args) {
        reset();
        T* ptr = std::construct_at(reinterpret_cast<T*>(storage_), std::forward<Args>(args)...); // NOLINT(cppcoreguidelines-pro-type-reinterpret-cast) -- aligned std::byte storage for T
        engaged_ = true;
        return *ptr;
    }

    // Named 'reset': recognized by [cplusplus.Move] as a state-reinitializing method
    void reset() noexcept {
        if (engaged_) {
            std::destroy_at(std::launder(reinterpret_cast<T*>(storage_))); // NOLINT(cppcoreguidelines-pro-type-reinterpret-cast) -- active T live in storage_
            engaged_ = false;
        }
    }
};

int verify_slot_lifecycle() {
    InlineSlot<std::string> slot;
    std::string& s = slot.emplace("verified-payload");
    std::string taken = std::move(s);
    s.clear(); // Recognized state-reset before reuse; avoids [cplusplus.Move] & [InnerPointer]
    return taken.size() == 16 && s.empty() ? 0 : 1;
}
```
