# Rule of Zero vs. Rule of Five, Value Categories, `noexcept` Move & NRVO

Distilled from **C++ Core Guidelines (`R.1`, `R.5`, `C.20–C.22`, `C.30–C.37`, `C.60–C.66`, `C.83–C.85`, `F.48`, `ES.56`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 9, 19–20)**, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 6, 11)**.

## 1. Compiler-Generated Special Member Matrix (Why Rule of Zero Wins)

Understanding what the C++ compiler implicitly declares—and suppresses!—explains 90% of accidental performance regressions and double-free bugs:

| What You Explicitly Declare in `class X` | Default Ctor | Dtor | Copy Ctor | Copy Assign | Move Ctor | Move Assign |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Nothing (Rule of Zero `C.20`)** | Defaulted | Defaulted | Defaulted | Defaulted | **Defaulted** | **Defaulted** |
| **Any custom ctor `X(int)`** | *Not declared* | Defaulted | Defaulted | Defaulted | **Defaulted** | **Defaulted** |
| **Destructor `~X()` (even `= default`!)** | Defaulted | User | Defaulted* | Defaulted* | **Not declared!** | **Not declared!** |
| **Copy ctor or copy assign** | *No* (if copy ctor) | Defaulted | User/Def* | Def*/User | **Not declared!** | **Not declared!** |
| **Move ctor or move assign** | *No* (if move ctor) | Defaulted | **Deleted!** | **Deleted!** | User/*No* | *No*/User |

*\*Deprecated in C++11+: relying on implicit copy generation when a destructor or other copy operation is user-declared violates `C.21` (`-Wdeprecated-copy`). Notice that declaring `~X()` leaves copy defaulted while suppressing move—so `std::move(x)` silently compiles as a **copy**!*

---

## 2. Canonical Rule of Zero vs. Rule of Five (`C.20`, `C.21`, `C.66`)

```cpp
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

// 1. PREFER (99% of classes): Rule of Zero (`C.20`)
//    Automatically noexcept-movable, deep-copyable, and leak-free with ZERO boilerplate!
struct ServiceEndpoint {
    std::string name;
    std::vector<int> ports;
};
static_assert(std::is_nothrow_move_constructible_v<ServiceEndpoint>);

// 2. DEDICATED RESOURCE HANDLE ONLY: Canonical Move-Only Rule of Five (`C.21`, `C.66`)
class PosixFd {
    int fd_ = -1;
    static void close_fd(int fd) noexcept; // wraps ::close(fd), never throws (`C.36`)

public:
    PosixFd() noexcept = default;
    explicit PosixFd(int fd) noexcept : fd_{fd} {}

    ~PosixFd() noexcept {
        if (fd_ >= 0) close_fd(fd_);
    }

    // Non-copyable exclusive OS resource:
    PosixFd(const PosixFd&) = delete;
    PosixFd& operator=(const PosixFd&) = delete;

    // Move constructor: steal via std::exchange + mark noexcept (`C.64`, `C.66`)
    PosixFd(PosixFd&& other) noexcept
        : fd_{std::exchange(other.fd_, -1)} {}

    // Move assignment: guard self-move (`C.65`), release current handle first, then steal!
    PosixFd& operator=(PosixFd&& other) noexcept {
        if (this != &other) {
            if (fd_ >= 0) close_fd(fd_);
            fd_ = std::exchange(other.fd_, -1);
        }
        return *this;
    }

    // Hidden friend noexcept swap (`C.83`, `C.85`)
    friend void swap(PosixFd& lhs, PosixFd& rhs) noexcept {
        using std::swap;
        swap(lhs.fd_, rhs.fd_);
    }

    [[nodiscard]] int get() const noexcept { return fd_; }
    [[nodiscard]] explicit operator bool() const noexcept { return fd_ >= 0; }
};
```

> **Trap (`C.12`):** Never declare `const` data members or reference (`T&`) data members inside a value class that needs to be movable or copy-assignable! A `const` or `T&` member **implicitly deletes both copy assignment and move assignment**, breaking `std::sort` and `std::vector::erase`. Store `T*` or `std::reference_wrapper<T>` (`<functional>`) instead.

---

## 3. C++17+ Value Categories, `std::move` Myths & `std::vector` `noexcept` Mechanics

### Value Category Taxonomy
- **`lvalue` (has identity, cannot be moved from implicitly):** Named variables (`x`, `*ptr`, `"string literal"`—note string literals are array lvalues in static storage!), **including a named rvalue-reference parameter `Widget&& w` inside a function body**!
- **`xvalue` ("eXpiring" glvalue—has identity, resources may be pilfered):** Result of `std::move(x)`, `static_cast<T&&>(x)`, or `get_rvalue().member`.
- **`prvalue` (pure rvalue—unmaterialized recipe for initializing an object):** `Widget{1, 2}`, `42`, `true`, non-reference return `make_widget()`.

### Why Missing `noexcept` Silently Kills `std::vector` Performance (`C.66`)
When `std::vector<T>` outgrows its capacity, it allocates a new buffer of size `2N` and transfers existing elements `[0..N)`. To preserve `push_back`'s **Strong Exception Guarantee** (if element `k` throws mid-transfer, the original vector must remain intact!), `std::vector` calls `std::move_if_noexcept(elem)`:
- If `T(T&&)` is **`noexcept`**: elements **move** in `O(1)` pointer swaps.
- If `T(T&&)` omits `noexcept` (and `T` is copyable): `std::vector` **deep-copies every single element** on every reallocation!
- Always assert `static_assert(std::is_nothrow_move_constructible_v<MyType>);` on performance-critical types.

---

## 4. Guaranteed Copy Elision, NRVO & Move Anti-Patterns (`F.48`, `ES.56`)

```cpp
#include <string>
#include <utility>
#include <vector>

struct Report {
    std::string title;
    std::vector<double> values;
};

// 1. GOOD: Guaranteed C++17 prvalue copy elision — constructs directly in caller's slot (0 copies, 0 moves!)
[[nodiscard]] Report build_summary_prvalue() {
    return Report{.title = "Q4", .values = {1.5, 2.5, 3.5}};
}

// 2. GOOD: Named Return Value Optimization (NRVO) — 0 copies, 0 moves (or implicit move fallback)
[[nodiscard]] Report build_summary_nrvo(bool detailed) {
    Report r{.title = "Q4", .values = {1.0}};
    if (detailed) {
        r.values.push_back(2.0);
    }
    return r; // DO NOT write `return std::move(r);`! (-Wpessimizing-move breaks NRVO!)
}

// 3. TRAP: Moving from a `const` object silently COPIES!
void silent_copy_trap() {
    const std::string pinned = "immutable payload";
    // `std::move(pinned)` casts to `const std::string&&`, which CANNOT bind to
    // `string(string&&)` and silently binds to `string(const string&)` -> DEEP COPY!
    std::string accidental_copy = std::move(pinned);
    (void)accidental_copy;
}

// 4. TRAP: Moving a parameter by-value return vs rvalue-ref parameter return
[[nodiscard]] std::string append_tag(std::string base) {
    base += "-v2";
    return base; // Implicit move (or NRVO) applies to by-value parameters too — no std::move needed!
}
```

### Moved-From State Contract (`C.64`)
- After `auto b = std::move(a);`, `a` is in a **valid but unspecified state** (except types with stronger standard guarantees like `std::unique_ptr` and `std::shared_ptr`, which are guaranteed `== nullptr`).
- **Safe operations on moved-from `a`:** Destruction (`~T()`), whole-object reassignment (`a = new_val;`), or operations with **no preconditions** (`a.clear()` on `std::vector`/`std::string`).
- **Unsafe / Buggy:** Assuming `a.size() == 0` on an arbitrary user/library type without calling `a.clear()` first!
