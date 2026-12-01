# Smart Pointers, Stateless C Deleters, `std::out_ptr` & View Lifetime Rules

Distilled from **C++ Core Guidelines (`R.3–R.4`, `R.10–R.13`, `R.20–R.37`)**, **Alheraki's *Modern C++ From Zero to Professional* (Ch. 10, 21)**, **Safeguard's *Modern C++ Security: Smart Pointers & Static Analysis***, and **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 13)**.

## 1. Ownership & Observer Selection Table (`R.3`, `R.4`, `R.20–R.24`)

| Pointer / View Type | Owns Lifetime? | `sizeof` (64-bit) | Heap Overhead | Primary Role |
| :--- | :---: | :---: | :--- | :--- |
| **`T` (scoped value)** | **Yes (stack/member)** | `sizeof(T)` | **Zero** | Default choice whenever polymorphism/heap lifetime isn't required (`R.5`). |
| **`std::unique_ptr<T>`** | **Yes (exclusive)** | **8 B** | `sizeof(T)` only | Sole dynamic owner, factories, Pimpl, polymorphic hierarchies (`R.21`). |
| **`std::unique_ptr<T, StatelessDel>`** | **Yes (exclusive)** | **8 B** (EBO!) | C resource | Wrapping `FILE*`, `sqlite3*`, `SSL*`, `mmap` with zero size/call overhead. |
| **`std::shared_ptr<T>`** | **Yes (ref-counted)** | **16 B** | Atomic ctrl block | True non-hierarchical shared lifetime across independent async owners (`R.22`). |
| **`std::weak_ptr<T>`** | **No (ticket to ctrl)** | **16 B** | Shares ctrl block | Breaking `shared_ptr` cycles (`R.24`), non-owning caches, observer lists. |
| **`T&` / `const T&`** | **No (`R.4`)** | Alias | **Zero** | Non-null borrowed single object outliving the current call/scope. |
| **`T*` / `const T*`** | **No (`R.3`)** | **8 B** | **Zero** | Nullable or reseatable borrowed single object (`nullptr` allowed). |
| **`std::span<T>` / `string_view`** | **No (`F.24`)** | **16 B** | **Zero** | Borrowed contiguous buffer / slice (**bounds-aware, NOT lifetime-aware!**). |

---

## 2. Zero-Overhead C Handle RAII & C++23 `std::out_ptr` / `std::inout_ptr`

### Stateless `struct` Deleter + `std::out_ptr` (`<memory>`)
Legacy C libraries return handles via `Err open_thing(const char* path, Handle** out)` and free them via `void close_thing(Handle*)`. Prior to C++23, callers wrote error-prone raw `Handle* raw = nullptr; open_thing(..., &raw); UniqueHandle h{raw};`. C++23 **`std::out_ptr`** automates this safely even if smart-pointer conversion/reset logic runs on scope exit of the temporary!

```cpp
#include <cstdio>
#include <memory>

// 1. Stateless deleter struct: 8-byte unique_ptr + inlined cleanup call!
struct FileDeleter {
    void operator()(std::FILE* fp) const noexcept {
        if (fp) std::fclose(fp);
    }
};
using UniqueFile = std::unique_ptr<std::FILE, FileDeleter>;
static_assert(sizeof(UniqueFile) == sizeof(std::FILE*)); // 8 bytes (vs 16 bytes with fn pointer!)

// 2. Bridging C `Handle**` APIs with C++23 `std::out_ptr` and `std::inout_ptr`
struct CBuffer { unsigned char* data; std::size_t cap; };
int c_buf_alloc(std::size_t cap, CBuffer** out) noexcept;
int c_buf_grow(std::size_t new_cap, CBuffer** inout) noexcept; // frees/reallocs *inout on success!
void c_buf_free(CBuffer* b) noexcept;

struct CBufferDeleter {
    void operator()(CBuffer* b) const noexcept { c_buf_free(b); }
};
using UniqueCBuffer = std::unique_ptr<CBuffer, CBufferDeleter>;

[[nodiscard]] UniqueCBuffer make_and_grow_cbuffer() {
    UniqueCBuffer buf;
    // `std::out_ptr(buf)` resets `buf` (freeing any old resource first) and writes new CBuffer* in:
    if (c_buf_alloc(64uz, std::out_ptr(buf)) != 0) {
        return nullptr;
    }
    // `std::inout_ptr(buf)` calls `buf.release()` BEFORE passing `&raw` so C realloc doesn't double-free!
    if (c_buf_grow(256uz, std::inout_ptr(buf)) != 0) {
        return nullptr;
    }
    return buf; // Guaranteed elision / move
}
```

> **High-Throughput I/O Tip:** `std::make_unique<std::byte[]>(65536)` value-initializes (zero-fills) all 64 KiB! When immediately overwriting the buffer via `fread`/`recv`, use C++20 **`std::make_unique_for_overwrite<std::byte[]>(65536)`** to eliminate redundant `memset` traffic.

---

## 3. `std::shared_ptr`, `std::weak_ptr` & `enable_shared_from_this` Traps (`R.22`, `R.24`)

### Trap 1: `make_shared` Delayed Deallocation Under Long-Lived `weak_ptr`
- **`std::make_shared<T>(args...)`** performs **1 allocation** holding `[ ControlBlock | T ]` contiguously.
- When the strong reference count drops to `0`, `~T()` executes immediately, **but the underlying `[ ControlBlock | T ]` heap chunk cannot be `free()`d until the weak reference count ALSO drops to `0`**!
- **Rule:** Prefer `std::make_shared<T>` by default (`R.22`), *except* when `sizeof(T)` is huge (e.g., 10 MB texture/frame) and `std::weak_ptr<T>` entries remain in an unpruned cache—use `std::shared_ptr<T>(new T(...))` there so `T`'s 10 MB frees immediately when strong count hits `0`.

### Trap 2: Safe `std::enable_shared_from_this` Pattern
1. **Must inherit `public std::enable_shared_from_this<Self>`** (private inheritance silently leaves the internal weak pointer uninitialized -> throws `std::bad_weak_ptr`!).
2. **Never call `shared_from_this()` inside a constructor** (the external `shared_ptr` control block does not own `this` yet!).
3. **Prevent stack/raw construction** using a private passkey tag + static factory:

```cpp
#include <memory>

class TcpSession : public std::enable_shared_from_this<TcpSession> {
    struct Passkey {};
    int sock_;
public:
    explicit TcpSession(Passkey, int sock) noexcept : sock_{sock} {}

    [[nodiscard]] static std::shared_ptr<TcpSession> create(int sock) {
        return std::make_shared<TcpSession>(Passkey{}, sock);
    }

    [[nodiscard]] auto make_read_completion() {
        // Pins strong lifetime (or use `weak_from_this()` if session cancellation is desired):
        return [self = shared_from_this()]() noexcept { return self->sock_; };
    }
};
```

---

## 4. Smart-Pointer Parameter Rules (`R.30–R.37`) & Bounds vs. Lifetime Safety

### Core Guidelines Smart-Pointer Signature Rules (`R.30–R.36`)
- **`void inspect(const Widget& w)` / `void inspect(const Widget* w)`:** Default for **all** functions that merely use `w` (`R.30`, `F.7`)! Never write `void inspect(const std::unique_ptr<Widget>&)`—it artificially couples callers to heap allocation.
- **`void consume(std::unique_ptr<Widget> w)`:** Sink assuming exclusive ownership (`R.32`).
- **`void reseat(std::unique_ptr<Widget>& w)`:** Function replaces/modifies caller's smart pointer (`R.33`).
- **`void share(std::shared_ptr<Widget> w)`:** Function retains a co-owning reference (`R.34`).

### Bounds Safety != Lifetime Safety (`R.37` & Dangling Views)
```cpp
#include <memory>
#include <span>
#include <vector>

void lifetime_hazards_demo() {
    std::vector<int> buf{1, 2, 3, 4};
    std::span<const int> slice{buf}; // Bounds-safe view (knows size == 4)

    // HAZARD 1: Mutating container capacity invalidates `slice`!
    buf.push_back(5); // Reallocates heap array!
    // int bad = slice[0]; // USE-AFTER-FREE UB! `span` checks index < 4, NOT whether `buf` moved!

    // HAZARD 2 (`R.37`): Aliased global/member smart pointer reset during call!
    static std::shared_ptr<int> g_cfg = std::make_shared<int>(99);
    auto reload_config = [](const int& current_val) {
        g_cfg = std::make_shared<int>(100); // Destroys old int(99) mid-function!
        return current_val;                 // DANGLING READ if caller passed `*g_cfg` directly!
    };
    // FIX (`R.37`): Pin a local `shared_ptr` copy on the stack before passing `*pin`!
    const auto pin = g_cfg;
    const int safe_val = reload_config(*pin);
    (void)safe_val;
}
```
