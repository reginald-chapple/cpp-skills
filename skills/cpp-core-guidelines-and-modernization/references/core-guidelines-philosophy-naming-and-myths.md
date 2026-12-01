# C++ Core Guidelines Philosophy, Safety Profiles, Naming, and Non-Rules

*Synthesized from the ISO C++ Core Guidelines (`P: Philosophy`, `Pro: Profiles`, `NL: Naming and Layout`, `NR: Non-Rules and Myths`) and Ayman Alheraki, "Modern C++ From Zero to Professional" (2026, Ch. 31–32).*

## 1. Core Guidelines Philosophy (`P.1–P.13`)

| Rule | Principle | Concrete C++20/23 Practice |
| :--- | :--- | :--- |
| **`P.1` / `P.3`** | Express ideas & intent directly in code | Replace raw loops with named `<ranges>`/`<algorithm>` calls (`std::ranges::find_if`); encode domain units in types (`std::chrono::milliseconds`, `Point2D`), not comments. |
| **`P.2`** | Write in portable ISO Standard C++ | Isolate compiler/OS extensions (`__attribute__`, `#pragma`, POSIX/Win32) behind clean headers; compile with `-Wpedantic` / `/permissive-`. |
| **`P.4` / `P.5`** | Static type safety & compile-time checks | Prefer `std::variant` over naked `union`, `enum class` over `int`/`bool` flags, `static_assert` and `concepts` over runtime type/size checks. |
| **`P.6` / `P.7`** | Make runtime-only invariants checkable early | Pass `std::span<T>` instead of `(T*, size_t)` so size travels with the pointer; validate external inputs once into strong types rather than re-parsing `std::string` everywhere. |
| **`P.8` / `P.9`** | Leak zero resources; waste neither time nor space | Bind every heap block, socket, file, and lock to an RAII owner; avoid redundant `strlen()` in loop headers, struct padding bloat, or accidental copy-only classes that suppress move semantics. |
| **`P.10`** | Prefer immutable data to mutable data | Default locals to `const` / `constexpr`; mark non-mutating methods `const`; immutable objects cannot suffer data races. |
| **`P.11–P.13`** | Encapsulate messy constructs; use tools & stdlib | Hide unavoidable pointer arithmetic/casts inside tested abstractions (`vector`, `span`); default to STL + GSL + static analyzers/sanitizers instead of hand-rolled containers. |

### Expressing Intent & Immutability (`P.1`, `P.4`, `P.10`)

```cpp
#include <chrono>
#include <cstdint>
#include <string_view>

// BAD (P.1 / P.4): What unit is 250? What do the two bools mean at the call site?
// void connect_peer(std::uint64_t id, int timeout, bool tls, bool readonly);

// GOOD: Illegal parameter swaps fail at compile time; call sites read like prose
enum class PeerId : std::uint64_t {};
enum class TlsPolicy : std::uint8_t { Required, Disabled };
enum class AccessMode : std::uint8_t { ReadOnly, ReadWrite };

void connect_peer(PeerId peer, std::chrono::milliseconds timeout,
                  TlsPolicy tls, AccessMode mode);

// P.10 + ES.28: Immediately-Invoked Lambda Expression (IILE) keeps complex state const
[[nodiscard]] inline std::uint32_t choose_backoff_ms(bool congested, std::uint32_t attempt) {
    const std::uint32_t base_ms = [&]() noexcept -> std::uint32_t {
        if (congested) return 500U;
        return (attempt == 0U) ? 25U : 100U;
    }();
    return base_ms << (attempt < 5U ? attempt : 5U);
}
```

---

## 2. Core Guidelines Safety Profiles (`Pro.type`, `Pro.bounds`, `Pro.lifetime`)

Profiles group deterministic, locally checkable restrictions that eliminate whole vulnerability classes during gradual legacy adoption:
- **`Pro.type` (`Type.1–Type.8`):** Bans `reinterpret_cast`, C-style `(T)x` / functional `T(x)` casts, `const_cast`, `static_cast` downcasts (use `dynamic_cast`), uninitialized variables/members (`Type.5`/`Type.6`), naked `union` (`std::variant`), and `va_arg` (`Type.8`).
- **`Pro.bounds` (`Bounds.1–Bounds.4`):** Bans raw pointer arithmetic, non-constant C-array indexing, array-to-pointer decay, and unchecked `(T*, count)` stdlib overloads—routing sequence indexing through bounds-checked `span`.
- **`Pro.lifetime` (`Lifetime.1`):** Flags dereferences of null, uninitialized, invalidated, or out-of-scope pointers, references, `span`s, and `string_view`s.
- **2026 Standardization Reality:** WG21 language-level *Profiles* remain under active design for C++26 and beyond; enforce them **today** by combining `clang-tidy` (`cppcoreguidelines-pro-*`, `bugprone-use-after-move`, `-Wdangling`) with stdlib runtime hardening (`-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST` / `-D_GLIBCXX_ASSERTIONS`).

---

## 3. Naming, Layout & Identifier Hygiene (`NL.1–NL.27`)

| Guideline | Rule | Anti-Pattern | Modern Convention |
| :--- | :--- | :--- | :--- |
| **`NL.8`** | Never use implementation-reserved identifiers | `#ifndef _ENGINE_HPP_` or `int __count;` | `MYPKG_ENGINE_HPP`, `count_` *(trailing `_` for private members is valid!)* |
| **`NL.9` / `Enum.5`** | `ALL_CAPS` is **exclusively** for preprocessor macros | `constexpr int MAX_SZ = 64; enum State { IDLE };` | `constexpr int max_sz = 64; enum class State { Idle };` |
| **`NL.5`** | Never encode Hungarian type warts in names | `strUserName`, `iRetryCount`, `bActive` | `user_name`, `retry_count`, `is_active` |
| **`NL.10` / `NL.8`** | Consistent house naming (`snake_case` default) | Mixing `getData()`, `Get_User()`, `fetch_id()` | Match project style consistently; leave third-party styles untouched |
| **`NL.11`** | Make numeric & unit literals readable | `299792458`, `0xFF00FF00`, `sleep(100)` | `299'792'458`, `0xFF00'FF00U`, `100ms` (`std::chrono_literals`) |
| **`NL.16`** | Conventional class declaration order | Alternating `private:` / `public:` blocks | `public:` (types -> ctors/dtor -> methods) -> `protected:` -> `private:` (helpers & `member_` data) |
| **`NL.18–NL.26`** | C++ declarators, one decl/line, prefix `const`, `f()` | `int* a, b;` (`b` is `int`!), `void f(void);` | `int* a = nullptr;` and `int* b = nullptr;` on separate lines; `const T* p`; `void f();` |
| **`NL.1–NL.3`** | Crisp comments stating *intent/why*, not syntax | `++i; // increment i` | Document invariants, thread-safety contracts, complexity, and non-obvious trade-offs |

---

## 4. Debunking Cargo-Cult C++ Non-Rules & Myths (`NR.1–NR.7` & Ch. 31–32)

Legacy C89, 1990s OOP, and embedded folklore produced widespread rules that actively **increase** defects in modern C++:

| Myth / Non-Rule | Why It Causes Bugs in Modern C++ | Core Guidelines Replacement |
| :--- | :--- | :--- |
| **`NR.1`: Declare all variables at the top of a function** | Forces uninitialized variables (`int rc; double x;`) far above their first valid value, breeding uninitialized reads. | **`ES.20` / `ES.21`:** Declare each variable at first use and initialize immediately (ideally `const`). |
| **`NR.2`: Exactly one `return` statement per function** | Forces deeply nested `if`/`else` pyramids and mutable `result` temporaries that inhibit NRVO and obscure preconditions. | Return early on guard clauses (`if (input.empty()) return ...;`); RAII runs destructors on every exit path! |
| **`NR.3`: Never use C++ exceptions** | Error-code plumbing across 15 call frames is routinely ignored; leaks come from raw pointers, not exceptions. | Pair exceptions with RAII for general C++; use `std::expected<T, E>` for local high-frequency parse failures or measured `-fno-exceptions` RTOS targets. |
| **`NR.4` & Java OOP Myth: One class per file / single `Object` root** | Explodes header/TU count, slows builds, and forces `void*`-like downcasting (`dynamic_cast`) instead of value types/concepts. | Group cohesive classes/functions in one module/header namespace; prefer composition & templates over deep inheritance (Ch. 32.5). |
| **`NR.5`: Two-phase `Init()` / `Cleanup()` construction** | Creates "zombie" half-constructed objects whose invariants do not hold until callers remember to invoke `obj.Init()`. | Establish full class invariants inside the constructor (or return `std::expected<Obj, Err>` from a `static create()` factory) and release in `~Obj()`. |
| **`NR.6`: Cleanup at function bottom via `goto exit;`** | Jumping across non-trivial C++ initializers is ill-formed, and C-style `goto exit` forgets cleanup on newly added resources. | **`R.1` (RAII):** Destructors of `unique_ptr`, `lock_guard`, and `final_action` run deterministically in reverse order. |
| **`NR.7`: Make base data members `protected`** | `protected` data is unbounded global state across every future derived class—any subclass can break base invariants! | Keep all non-trivial class data `private`; expose narrow `protected` or `public` invariant-preserving member functions. |
| **STL Speed Myth: "Avoid `std::vector`/algorithms; use raw `new[]`"** | Hand-rolled `malloc`/`new[]` buffers lose size, miss SSO/move optimizations, and introduce leaks/OOB bugs (*Modern C++* Ch. 31.2). | Default to `std::vector` + `.reserve()`, `std::array`, and `<algorithm>`/`<ranges>`; benchmark before writing custom allocators. |

### Before vs. After: Eliminating `NR.1`, `NR.2`, `NR.5`, and `NR.6` Together

```cpp
#include <cstddef>
#include <span>
#include <stdexcept>
#include <vector>

// MODERN REPLACEMENT: Constructor establishes invariant (no Init()/Cleanup(), no goto exit,
// early guard return, variables declared const at point of use)
class FrameBuffer {
public:
    explicit FrameBuffer(std::size_t width, std::size_t height)
        : width_{require_positive(width)},
          height_{require_positive(height)},
          pixels_(width_ * height_, std::byte{0}) {} // Ready-to-use immediately; Rule of Zero dtor!

    [[nodiscard]] std::size_t count_nonzero() const noexcept {
        if (pixels_.empty()) {
            return 0; // NR.2: clean early return
        }
        std::size_t active = 0; // NR.1: declared at point of use, not top of function
        for (std::byte px : pixels_) {
            if (px != std::byte{0}) {
                ++active;
            }
        }
        return active;
    }

private:
    [[nodiscard]] static std::size_t require_positive(std::size_t dim) {
        if (dim == 0 || dim > 32'768U) {
            throw std::invalid_argument{"invalid FrameBuffer dimension"};
        }
        return dim;
    }

    std::size_t width_;
    std::size_t height_;
    std::vector<std::byte> pixels_; // NR.7: strictly private data!
};
```
