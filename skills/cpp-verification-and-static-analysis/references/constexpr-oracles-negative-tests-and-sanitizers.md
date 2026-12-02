# `constexpr` UB Oracles, `-Xclang -verify` Negative Tests, `libc++` Hardening & Sanitizers

*Distilled from LLVM Clang `ConstantInterpreter.md` (`AST/ByteCode`), `libcxx/docs/Hardening.md`, `libcxx/test/support/`, and Clang `AddressSanitizer.md` / `UndefinedBehaviorSanitizer.md` / `ThreadSanitizer.md` / `TypeSanitizer.md` / `RealtimeSanitizer.md`, empirically verified on Apple Clang 21 (`-std=c++23`).*

## 1. Dual `constexpr` + Runtime Verification (`ByteCode` UB & Leak Oracle)

In ISO C++20/23, **undefined behavior is ill-formed inside constant evaluation**. Clang's constant evaluator and stack-based bytecode interpreter (`-fexperimental-new-constant-interpreter`) attach inline descriptors and `Block` metadata to every allocation and subobject, deterministically rejecting at compile time:
- Use-after-scope / use-after-free (`DeadBlock` pointer tracking), double-`delete`, and **any unfreed transient `new` allocation (compile-time leak detector!)**;
- Out-of-bounds array/pointer arithmetic (even one-past-end dereference), uninitialized field reads, inactive `union` member reads, strict-aliasing punning, signed integer overflow, and invalid shifts.

**Gold-Standard `libc++` Test Idiom:** Write every pure C++20/23 algorithm/container unit test as a single `constexpr bool check_*()` function, then run it **both** inside `static_assert(check_*())` (compile-time UB/leak proof) and inside `main()` under `ASan` + `UBSan` (codegen/optimizer proof):

```cpp
// Compile & run: clang++ -std=c++23 -O1 -g -fexperimental-new-constant-interpreter \
//   -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG -fsanitize=address,undefined \
//   dual_oracle.cpp -o dual_oracle && ./dual_oracle
#include <cassert>
#include <cstddef>
#include <memory>
#include <numeric>
#include <vector>

[[nodiscard]] constexpr bool verify_ring_accumulation() {
    // Transient constexpr std::vector exercises allocator, bounds, and leak-free destruction!
    std::vector<int> buf{10, 20, 30, 40};
    buf.push_back(50);
    auto scratch = std::make_unique<int>(std::accumulate(buf.begin(), buf.end(), 0));
    return buf.size() == 5 && *scratch == 150; // Forgetting release/delete in raw code fails static_assert!
}

static_assert(verify_ring_accumulation(), "Compile-time constexpr UB/leak oracle failed");

int main() {
    assert(verify_ring_accumulation());
    return 0;
}
```

---

## 2. Negative Compile-Fail Verification (`-Xclang -verify` & Archetypes)

Testing only happy-path compilation leaves **over-permissive templates**, **missing `= delete` rvalue overloads**, and **missing `[[clang::lifetimebound]]` annotations** completely undetected. Prove rejection in two complementary ways:

### A. In-TU Concept & Minimal Archetype Proofs (`static_assert(!requires ...)`)
Test generic templates with a **minimal archetype** providing *only* the Concept's stated operations (catching accidental hidden requirements like default-constructibility or copyability), and assert that near-miss types are rejected:

```cpp
// Compile: clang++ -std=c++23 -Wall -Wextra -Wpedantic -Werror -fsyntax-only archetypes.cpp
#include <concepts>
#include <cstddef>

template <class R>
concept ByteSource = requires(R& r) {
    { r.next_byte() } -> std::same_as<unsigned char>;
    { r.exhausted() } noexcept -> std::convertible_to<bool>;
};

template <ByteSource Src>
[[nodiscard]] constexpr std::size_t drain_count(Src& src) {
    std::size_t n = 0;
    while (!src.exhausted()) {
        (void)src.next_byte();
        ++n;
    }
    return n;
}

// 1. Minimal move-disabled, non-default-constructible archetype proves zero hidden requirements
struct MinimalSource {
    int rem;
    explicit constexpr MinimalSource(int r) noexcept : rem(r) {}
    MinimalSource() = delete;
    MinimalSource(const MinimalSource&) = delete;
    constexpr unsigned char next_byte() noexcept { --rem; return 0xABu; }
    [[nodiscard]] constexpr bool exhausted() const noexcept { return rem <= 0; }
};

// 2. Near-miss type (missing noexcept on exhausted()) MUST be rejected by ByteSource
struct ThrowingExhaustedSource {
    unsigned char next_byte() noexcept { return 0; }
    bool exhausted() const { return true; } // Missing noexcept!
};

static_assert(ByteSource<MinimalSource>);
static_assert(!ByteSource<ThrowingExhaustedSource>);
// Note: wrap concrete call rejection in a generic lambda so 's' is type-dependent (SFINAE-soft)!
static_assert(![]<class T = ThrowingExhaustedSource> {
    return requires(T s) { drain_count(s); };
}());
```

### B. Diagnostic Harness Proofs (`*.verify.cpp` via `clang++ -Xclang -verify`)
Clang's built-in `-verify` consumer fails with a non-zero exit code if **any** expected error/warning/note is missing OR if **any** unexpected diagnostic fires.

> **Critical Clang Internals Trap (`AnalysisBasedWarnings`):** Post-Sema CFG passes (`-Wlifetime-safety*`, `-Wthread-safety`, `-Wunsafe-buffer-usage`, `-Wfunction-effects`) are **skipped across the entire TU whenever any hard Sema `error:` occurs**! Keep hard compile-fail tests (`= delete`, `static_assert`) and CFG warning `.verify.cpp` files in separate translation units.

```cpp
// 1. Hard Sema rejection suite: deleted_rvalue.verify.cpp
// clang++ -std=c++23 -fsyntax-only -Xclang -verify deleted_rvalue.verify.cpp
#include <string>
#include <string_view>

struct SafeView {
    std::string_view sv;
    explicit SafeView(const std::string& s [[clang::lifetimebound]]) noexcept : sv(s) {}
    SafeView(std::string&&) = delete; // expected-note {{'SafeView' has been explicitly marked deleted here}}
};

void reject_rvalue() {
    SafeView bad{std::string{"tmp"}}; // expected-error {{call to deleted constructor of 'SafeView'}}
    (void)bad;
}
```

```cpp
// 2. CFG & attribute warning suite: cfg_contracts.verify.cpp
// clang++ -std=c++23 -Xclang -flifetime-safety -Wlifetime-safety-permissive \
//   -Wdangling -Wfunction-effects -fsyntax-only -Xclang -verify cfg_contracts.verify.cpp
#include <string>
#include <string_view>

struct SafeOwner {
    std::string data;
    std::string_view view() const noexcept [[clang::lifetimebound]] { return data; }
};

void blocking_helper(); // expected-note {{declaration cannot be inferred 'nonblocking' because it has no definition in this translation unit}}

void test_cfg_contracts() {
    std::string_view sv = SafeOwner{"tmp"}.view(); // expected-warning {{temporary whose address is used as value of local variable 'sv' will be destroyed at the end of the full-expression}}
    (void)sv;

    std::string_view escaped;
    {
        std::string scoped = "short-lived";
        escaped = scoped;  // expected-warning {{object whose reference is captured does not live long enough}}
    }                      // expected-note {{destroyed here}}
    (void)escaped.size();  // expected-note {{later used here}}
}

void rt_step() noexcept [[clang::nonblocking]] {
    blocking_helper(); // expected-warning {{function with 'nonblocking' attribute must not call non-'nonblocking' function 'blocking_helper'}}
}
```

---

## 3. `libc++` Hardening Modes & Dynamic Sanitizer Matrix

### `libc++` Hardening Modes & Assertion Semantics (`refs/libcxx/docs/Hardening.md`)
- **Production default:** `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` (`valid-element-access` + `valid-input-range` via single-instruction `quick-enforce` trap; zero ABI break).
- **High-assurance production:** `_LIBCPP_HARDENING_MODE_EXTENSIVE` (adds `non-null`, `non-overlapping-ranges`, `argument-within-domain`, `compatible-allocator`).
- **CI / Test verification:** `-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG` (enables `semantic-requirement` + `internal` checks with verbose `enforce` error messages; on GCC `libstdc++`, use `-D_GLIBCXX_DEBUG` in isolated test builds). During rollout on legacy services, `-D_LIBCPP_ASSERTION_SEMANTIC=_LIBCPP_ASSERTION_SEMANTIC_OBSERVE` logs violations before switching to `quick-enforce`.

### Multi-Job Sanitizer Matrix & Platform Nuances

| CI Verification Job | Compiler & Linker Flags | Required Runtime Env & Platform Notes |
| :--- | :--- | :--- |
| **1. Memory + UB + Bounds (`ASan` + `UBSan`)** | `-O1 -g -fno-omit-frame-pointer -fno-optimize-sibling-calls -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG -fsanitize=address,undefined,nullability,implicit-integer-truncation,local-bounds,float-divide-by-zero` | `ASAN_OPTIONS=detect_stack_use_after_return=1:strict_string_checks=1:check_initialization_order=1:strict_init_order=1` `UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1`. *(Note: `-fsanitize=implicit-integer-sign-change` works on Linux LLVM Clang, but is unsupported on Apple Darwin!)* |
| **2. Data Races & Deadlocks (`TSan`)** | `-O1 -g -fno-omit-frame-pointer -fsanitize=thread` *(incompatible with ASan—separate binary!)* | `TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1`. Catches unsynchronized shared memory accesses and lock-order inversions (`5x–15x` CPU). |
| **3. Strict Aliasing TBAA (`TySan`)** | `-O1 -g -fno-omit-frame-pointer -fsanitize=type` *(upstream LLVM `compiler-rt`; keep at `-O1`!)* | `TYSAN_OPTIONS=print_stacktrace=1`. Uses `8x` shadow memory to catch illegal C++ type-punning / TBAA violations before `-O2`/`-O3` miscompiles them. |
| **4. Realtime Determinism (`RTSan`)** | `-O1 -g -fsanitize=realtime` *(upstream LLVM Linux/macOS `compiler-rt`)* | Intercepts `malloc`, `free`, `pthread_mutex_lock`, and syscalls inside any `[[clang::nonblocking]]` call tree at runtime with near-zero overhead. |
| **5. Uninitialized Reads (`MSan`)** | `-O1 -g -fsanitize=memory -fsanitize-memory-track-origins=2` *(Linux x86_64/arm64)* | **Requires `libc++` and all C++ dependencies instrumented with MSan** to avoid false positives inside standard library internals. |
