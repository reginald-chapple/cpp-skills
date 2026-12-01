# Class Invariants, Initialization Order, `explicit(bool)` & Hidden Friend Operators

Distilled from **C++ Core Guidelines (`C.1–C.13`, `C.40–C.52`, `C.86`, `C.131`, `C.160–C.168`, `I.27`)**, **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 4, 5, 12)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 15–17)**.

## 1. `struct` vs. `class` Decision Table & Representation Invariants (`C.2`, `C.4`, `C.131`)

| Design Question | Choose `struct` | Choose `class` | Core Guideline |
| :--- | :--- | :--- | :--- |
| **Can fields vary independently?** | **Yes** (`Point{x, y}`, `PoolConfig`) | **No** (`Matrix`: `data_.size() == r * c`) | **`C.2` / `C.8`** |
| **Initialization style** | Aggregate `{.x = 1, .y = 2}` + default initializers | Validating `explicit` constructors (`C.40`, `C.42`) | **`C.45` / `C.48`** |
| **Trivial getters/setters?** | **Avoid!** Make fields directly `public` (`C.131`) | Expose domain operations, not raw field mutators | **`C.9` / `C.131`** |
| **Helper functions (`to_json`, `norm`)** | Non-member functions in the **same namespace** | Non-member unless private access is required | **`C.4` / `C.5`** |

---

## 2. Declaration-Order Initialization Trap (`C.47`, `C.13`) & `explicit(bool)` (`C.46`)

### Anti-Pattern vs. Fix: `-Wreorder` Uninitialized Member Read
C++ destroys members in exact **reverse** order of construction; because only one destructor exists regardless of which constructor ran, **every constructor initializes members in the exact top-to-bottom order they appear in the class body**:

```cpp
#include <concepts>
#include <cstddef>
#include <stdexcept>
#include <utility>
#include <vector>

// ANTI-PATTERN (C.47 / -Wreorder UB!):
// class BrokenGrid {
//     std::vector<double> cells_; // Declared FIRST -> initialized FIRST using garbage `cols_ * rows_`!
//     std::size_t rows_;
//     std::size_t cols_;
// public:
//     BrokenGrid(std::size_t r, std::size_t c) : rows_{r}, cols_{c}, cells_(rows_ * cols_) {}
// };

// IDIOMATIC (C.13, C.47, C++23 multi-arg operator[] + deducing `this`):
class Grid2D {
    std::size_t rows_ = 0;          // 1. Dimensions declared FIRST
    std::size_t cols_ = 0;          // 2.
    std::vector<double> cells_;     // 3. Buffer declared AFTER dimensions!

public:
    // C.46: Mark constructors callable with 1 arg `explicit` (note defaulted `c` & `fill`!)
    explicit Grid2D(std::size_t r, std::size_t c = 1, double fill = 0.0)
        : rows_{r}, cols_{c}, cells_(r * c, fill) {
        if (r == 0 || c == 0) {
            throw std::invalid_argument{"Grid2D dimensions must be > 0"};
        }
    }

    // C++23 P2128R6 multi-index `grid[r, c]` + P0847R7 `this Self&&` (replaces 4 const/&/&& overloads!)
    // GOTCHA: Inside C preprocessor macros like `assert`, parenthesize `assert((grid[1, 2] == 0.0))`!
    template <typename Self>
    [[nodiscard]] auto&& operator[](this Self&& self, std::size_t r, std::size_t c) noexcept {
        return std::forward_like<Self>(self.cells_[r * self.cols_ + c]);
    }

    [[nodiscard]] std::size_t rows() const noexcept { return rows_; }
    [[nodiscard]] std::size_t cols() const noexcept { return cols_; }
};

// C++20 Conditional `explicit(bool)` for generic value wrappers:
template <typename T>
class Envelope {
    T payload_;
public:
    template <typename U>
        requires std::constructible_from<T, U>
    constexpr explicit(!std::convertible_to<U, T>) Envelope(U&& val)
        : payload_(std::forward<U>(val)) {} // Direct `()` avoids int->double list-narrowing rejects!

    [[nodiscard]] constexpr const T& value() const noexcept { return payload_; }
};
```

---

## 3. Symmetric Operator Overloading via the Hidden `friend` Idiom (`C.161`, `C.168`)

Why define binary operators (`+`, `-`, `*`, `==`, `swap`, `<<`) as **inline `friend` functions inside the `class` body** instead of member functions or free namespace functions?
1. **Beats member operators (`C.161`):** A member `Ticks operator+(Ticks rhs) const` only converts the *right* operand (`Ticks{5} + 1` works if implicit, `1 + Ticks{5}` fails!). Hidden friends treat LHS and RHS symmetrically.
2. **Beats namespace free functions:** Hidden friends are **excluded from normal unqualified/qualified name lookup** and participate **only in Argument-Dependent Lookup (ADL)** when an operand's associated type is `Ticks`—drastically cutting compiler overload-resolution work and diagnostic spam!

```cpp
#include <compare>
#include <cstdint>
#include <ostream>

class Microseconds {
    std::int64_t us_ = 0;

public:
    constexpr Microseconds() noexcept = default;
    constexpr explicit Microseconds(std::int64_t us) noexcept : us_{us} {}

    [[nodiscard]] constexpr std::int64_t count() const noexcept { return us_; }
    [[nodiscard]] constexpr explicit operator bool() const noexcept { return us_ != 0; } // C.164!

    // 1. Compound mutating operators are MEMBERS returning `T&`:
    constexpr Microseconds& operator+=(Microseconds rhs) noexcept {
        us_ += rhs.us_;
        return *this;
    }
    constexpr Microseconds& operator-=(Microseconds rhs) noexcept {
        us_ -= rhs.us_;
        return *this;
    }

    // 2. Symmetric binary operators are HIDDEN FRIENDS delegating to `+=` / `-=`:
    [[nodiscard]] friend constexpr Microseconds operator+(Microseconds a, Microseconds b) noexcept {
        a += b;
        return a;
    }
    [[nodiscard]] friend constexpr Microseconds operator-(Microseconds a, Microseconds b) noexcept {
        a -= b;
        return a;
    }
    [[nodiscard]] friend constexpr Microseconds operator*(Microseconds a, std::int64_t n) noexcept {
        return Microseconds{a.us_ * n};
    }
    [[nodiscard]] friend constexpr Microseconds operator*(std::int64_t n, Microseconds a) noexcept {
        return Microseconds{n * a.us_};
    }

    friend std::ostream& operator<<(std::ostream& os, Microseconds t) {
        return os << t.us_ << "us";
    }

    // Defaulted `<=>` synthesizes all 6 comparisons (==, !=, <, <=, >, >=)!
    auto operator<=>(const Microseconds&) const noexcept = default;
};
```

---

## 4. ABI-Stable Pimpl Idiom & The Incomplete-Type Destructor Trap (`I.27`)

When hiding private headers and member layout behind `std::unique_ptr<Impl>` (`Pimpl`), **never leave the destructor or move operations implicitly inline in `.hpp`**! `std::default_delete<Impl>` invokes `static_assert(sizeof(Impl) > 0)`, which fails to compile in callers where `Impl` is forward-declared!

```cpp
// === engine.hpp ===
#include <memory>

class Engine {
    struct Impl;                    // Forward declaration only — zero private #includes leaked!
    std::unique_ptr<Impl> pimpl_;
public:
    Engine();
    ~Engine() noexcept;             // DECLARED here, defaulted in engine.cpp!
    Engine(Engine&&) noexcept;      // DECLARED here, defaulted in engine.cpp!
    Engine& operator=(Engine&&) noexcept;
    Engine(const Engine&) = delete;
    Engine& operator=(const Engine&) = delete;
    void step(double dt);
};

// === engine.cpp ===
struct Engine::Impl {
    double accum = 0.0;
};
Engine::Engine() : pimpl_{std::make_unique<Impl>()} {}
Engine::~Engine() noexcept = default;              // `Impl` is complete here — compiles cleanly!
Engine::Engine(Engine&&) noexcept = default;
Engine& Engine::operator=(Engine&&) noexcept = default;
void Engine::step(double dt) { pimpl_->accum += dt; }
```
