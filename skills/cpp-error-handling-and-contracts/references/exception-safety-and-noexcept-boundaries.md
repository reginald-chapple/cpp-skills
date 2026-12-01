# Exception-Safety Guarantees, `noexcept` Discipline & FFI Firewalls

Distilled from **ISO C++ Core Guidelines (`E.6`, `E.12`–`E.19`, `E.31`)**, **SEI CERT C++ (`ERR50-CPP`–`ERR61-CPP`, `DCL57-CPP`, `FIO51-CPP`)**, and **David Abrahams' Exception-Safety Classification**.

## 1. Abrahams Exception-Safety Guarantees

| Guarantee Level | Post-Throw Program State | Mandatory Targets & Implementation Strategy |
| :--- | :--- | :--- |
| **Nothrow / No-fail (`noexcept`)** | Never throws; always succeeds in bounded steps. | **Mandatory (`E.16`)** for destructors (`~T()`), `operator delete`, move ctors, move assignment, and `swap`. |
| **Strong (Commit-or-Rollback)** | State is **bit-for-bit / observationally identical** to pre-call state. | Mutating transactions (`push_back`, `insert`, `Ledger::append`). Build modified state in side buffers, then swap/move-commit exclusively via `noexcept` operations! |
| **Basic (No-Leak Valid-State)** | Zero resource leaks (`E.6`); all class invariants hold; exact values unspecified. | Minimum baseline for **every** C++ function (`operator=`, multi-step in-place algorithms). |
| *No Guarantee (Forbidden)* | Leaked heap/FD handles, unlocked/stuck mutexes, broken invariants, UAF. | Eliminated systematically by replacing raw `new`/`fclose`/`unlock` with RAII handles and `ScopeFail` guards. |

---

## 2. Critical `noexcept` & Unwinding Gotchas

1. **Why Blind `noexcept` Causes Silent Data Loss (`CERT ERR50-CPP`, `CERT FIO51-CPP`):**
   - Marking a function `noexcept` is a hard ABI promise—**not** a compiler check that callees cannot throw (`-Wexceptions` only warns on literal `throw` inside the body!).
   - If a callee throws inside a `noexcept` function, the C++ runtime invokes `std::terminate()`, **which is permitted to abort immediately without unwinding the stack**. Local RAII destructors never run, mutexes stay locked, and buffered `std::ofstream` data is lost (`CERT FIO51-CPP`)!
   - **Rule:** Mark `noexcept` **only** on leaf operations, destructors, moves, `swap`, C-ABI firewalls that internally `catch (...)`, or generic wrappers using `noexcept(noexcept(expr))`.
2. **Missing `noexcept` on Move Constructors Silently Kills `std::vector` Performance:**
   - During `std::vector<T>::push_back` reallocation, `vector` can only preserve the **Strong Guarantee** by moving elements if `std::is_nothrow_move_constructible_v<T>` is `true` (`std::move_if_noexcept`).
   - If `T(T&&)` omits `noexcept` (and `T` is copyable), `std::vector` falls back to **`O(N)` deep copying** every element on every capacity doubling! Always `static_assert(std::is_nothrow_move_constructible_v<T>);`.
3. **Polymorphic Slicing & Rethrow Traps (`E.15`, `E.31`, `CERT ERR61-CPP`):**
   - `catch (std::exception e)` copies only the base subobject (`e.what()` reverts to `"std::exception"`!). Always `catch (const std::exception& e)`.
   - Inside a `catch` block, rethrow with `throw;` (preserves dynamic exception object), **never** `throw e;` (copies & slices the static type of `e`!).
4. **Transporting Exceptions Across Threads (`std::exception_ptr`):**
   - Exceptions cannot unwind across `std::jthread` stacks or callback queues; capture inside worker `catch (...)` via `std::exception_ptr ep = std::current_exception();` and rethrow on the consumer thread via `std::rethrow_exception(ep);`.

---

## 3. Compile-Verified Strong Guarantee, `ScopeFail` & `extern "C"` Firewall

```cpp
#include <cassert>
#include <cstdint>
#include <exception>
#include <stdexcept>
#include <type_traits>
#include <utility>
#include <vector>

// 1. Strong Exception-Safety Guarantee + noexcept Move / Swap Discipline
class Ledger {
    std::vector<std::int64_t> entries_;
    std::int64_t running_sum_{0};

public:
    Ledger() = default;

    // Move ctor, move assignment, and swap MUST be noexcept so std::vector moves in O(1):
    Ledger(Ledger&& other) noexcept
        : entries_(std::move(other.entries_)),
          running_sum_(std::exchange(other.running_sum_, 0)) {}

    Ledger& operator=(Ledger&& other) noexcept {
        if (this != &other) {
            entries_ = std::move(other.entries_);
            running_sum_ = std::exchange(other.running_sum_, 0);
        }
        return *this;
    }

    friend void swap(Ledger& a, Ledger& b) noexcept {
        using std::swap;
        swap(a.entries_, b.entries_);
        swap(a.running_sum_, b.running_sum_);
    }

    // STRONG GUARANTEE (commit-or-rollback):
    // Phase 1 (may throw): allocate & validate inside local `staged` buffer.
    // Phase 2 (noexcept):  commit atomically via noexcept move/scalar assignment!
    void append_batch_strong(const std::vector<std::int64_t>& batch) {
        std::vector<std::int64_t> staged = entries_;
        staged.reserve(staged.size() + batch.size());
        std::int64_t new_sum = running_sum_;
        for (std::int64_t delta : batch) {
            if (delta == 0) {
                throw std::invalid_argument{"zero ledger delta forbidden"};
            }
            staged.push_back(delta);
            new_sum += delta;
        }
        // --- NOEXCEPT COMMIT LINE (nothing below can throw!) ---
        entries_ = std::move(staged);
        running_sum_ = new_sum;
    }

    [[nodiscard]] std::int64_t sum() const noexcept { return running_sum_; }
    [[nodiscard]] std::size_t size() const noexcept { return entries_.size(); }
};

static_assert(std::is_nothrow_move_constructible_v<Ledger>);
static_assert(std::is_nothrow_swappable_v<Ledger>);

// 2. ScopeFail Rollback Guard via C++17/20 std::uncaught_exceptions() (E.19)
// Comparing uncaught count on entry vs. exit works safely even inside nested destructors!
template <class Fn>
class ScopeFail {
    Fn fn_;
    int uncaught_on_entry_{std::uncaught_exceptions()};
    bool active_{true};

public:
    explicit ScopeFail(Fn fn) noexcept(std::is_nothrow_move_constructible_v<Fn>)
        : fn_(std::move(fn)) {}

    ScopeFail(const ScopeFail&) = delete;
    ScopeFail& operator=(const ScopeFail&) = delete;

    void release() noexcept { active_ = false; }

    ~ScopeFail() noexcept {
        if (active_ && std::uncaught_exceptions() > uncaught_on_entry_) {
            try {
                fn_();
            } catch (...) {
                // Destructors MUST swallow exceptions to prevent std::terminate() (E.16)!
            }
        }
    }
};

// 3. Mandatory Exception Firewall at `extern "C"` Boundary (CERT ERR59-CPP)
enum CApiStatus : int {
    C_API_OK          = 0,
    C_API_ERR_INVALID = -1,
    C_API_ERR_NOMEM   = -2,
    C_API_ERR_UNKNOWN = -99,
};

extern "C" int ledger_apply_c_api(Ledger* lg, std::int64_t delta) noexcept {
    if (lg == nullptr) {
        return C_API_ERR_INVALID;
    }
    try {
        lg->append_batch_strong({delta});
        return C_API_OK;
    } catch (const std::invalid_argument&) {
        return C_API_ERR_INVALID; // Derived handlers BEFORE base handlers (E.31), by const&!
    } catch (const std::bad_alloc&) {
        return C_API_ERR_NOMEM;
    } catch (...) {
        return C_API_ERR_UNKNOWN; // Catch-all barrier prevents UB across C ABI!
    }
}

void verify_exception_safety() {
    Ledger lg;
    lg.append_batch_strong({10, 20});

    bool rolled_back = false;
    try {
        ScopeFail rollback{[&] { rolled_back = true; }};
        lg.append_batch_strong({5, 0, 15}); // Throws std::invalid_argument on 0
    } catch (const std::exception&) {}

    assert(rolled_back && lg.sum() == 30 && lg.size() == 2); // Strong guarantee intact!
    assert(ledger_apply_c_api(&lg, 0) == C_API_ERR_INVALID);
    assert(ledger_apply_c_api(&lg, 12) == C_API_OK && lg.sum() == 42);
}
```
