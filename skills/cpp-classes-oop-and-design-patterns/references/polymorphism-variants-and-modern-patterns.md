# Polymorphic Hierarchies, `std::variant`, Type Erasure & Modern GoF Patterns

Distilled from **C++ Core Guidelines (`C.10`, `C.35`, `C.67`, `C.82`, `C.120–C.153`)**, **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 14, 15, 22, 24, 25)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 18)**.

## 1. Polymorphic Base-Class Safety Checklist (`C.35`, `C.67`, `C.82`, `C.128`, `C.152`)

```cpp
#include <memory>

// 1. Ownership-capable polymorphic interface (`C.35`, `C.67`, `C.121`, `C.130`)
class Codec {
public:
    Codec() = default;
    virtual ~Codec() = default; // PUBLIC + VIRTUAL: safe `unique_ptr<Codec>` destruction (`C.35`)

    // CRITICAL (`C.67`): Suppress public copy/move so `Codec c = zstd_codec;` CANNOT slice!
    Codec(const Codec&) = delete;
    Codec& operator=(const Codec&) = delete;
    Codec(Codec&&) = delete;
    Codec& operator=(Codec&&) = delete;

    [[nodiscard]] virtual int encode(int block) const = 0;
    [[nodiscard]] virtual std::unique_ptr<Codec> clone() const = 0; // Explicit polymorphic copy (`C.130`)
};

// 2. Non-owning Mixin / CRTP base (`C.35` second branch):
class NonOwningPolicyBase {
protected:
    // PROTECTED + NON-VIRTUAL: zero vptr bloat, and `delete base_ptr;` is a compile error!
    ~NonOwningPolicyBase() = default;
};

// 3. Derived implementation (`C.128`: write `override` or `final`, NEVER repeat `virtual`!)
class DeltaCodec final : public Codec {
    int offset_ = 0;
public:
    explicit DeltaCodec(int off) noexcept : offset_{off} {}
    [[nodiscard]] int encode(int block) const override { return block - offset_; }
    [[nodiscard]] std::unique_ptr<Codec> clone() const override {
        return std::make_unique<DeltaCodec>(offset_);
    }
};
```

### Three Classic Inheritance UB / Bug Traps (Eckel Ch. 15, 24 & Core Guidelines)
1. **Virtual calls inside constructors or destructors (`C.82`):** While `Base::Base()` runs, `Derived` members are **uninitialized**, so C++ binds virtual calls to `Base`'s vtable! Never call virtual hooks in ctors/dtors; use a `static` factory (`C.50`) that constructs `Derived` first and then calls `init()`.
2. **Default arguments on virtual functions (`C.140`):** Default arguments are resolved **statically** from the pointer/reference type (`Base*`), while the body dispatches **dynamically** to `Derived::fn()`! Never override default arguments.
3. **Pointer arithmetic on `Base*` (`C.152`):** Passing `Derived arr[4]` to `void process(Base* p)` steps by `sizeof(Base)` instead of `sizeof(Derived)`—instant memory corruption! Pass `std::span<Derived>` or `std::span<const std::unique_ptr<Base>>`.

---

## 2. Modern C++20/23 4-Way Polymorphism Trade-Off Matrix

| Mechanism | Type Set | Operation Set | Memory Layout & Heap | Dispatch Cost | Best Fit |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`virtual` (`unique_ptr<Base>`)** | **Open** (plugins/ABI) | Closed (vtable) | 1 heap alloc/obj, pointer chasing | Indirect vcall | Runtime plugins, shared-lib boundaries, deep lifetime graphs. |
| **`std::variant<Ts...>` + `visit`** | **Closed** (known list) | **Open** (new visitors) | **Inline contiguous** (`sizeof == max + tag`) | Jump table / branch | AST nodes, protocol frames, FSM states, double dispatch. |
| **C++20 `concept` Templates** | **Open** (compile-time) | **Open** | **Inline value** (`zero` tag/vptr) | **Zero (inlined)** | High-throughput kernels, generic algorithms, policy classes. |
| **Value Type Erasure (`AnyX`)** | **Open** (non-intrusive) | Closed (Concept) | Value wrapper (SBO or 1 alloc) | Indirect vcall | `std::function`, heterogeneous UI/command lists with value copy. |

---

## 3. Closed-Set Polymorphism: `std::variant` + `Overloaded` State & Double Dispatch

```cpp
#include <cstdint>
#include <string>
#include <variant>

// C++20 aggregate CTAD needs NO explicit deduction guide for `Overloaded`!
template <class... Ts>
struct Overloaded : Ts... {
    using Ts::operator()...;
};

// Modernizing GoF State Pattern (Eckel Ch. 25): Impossible states cannot exist!
struct Disconnected {};
struct Connecting   { int attempt = 1; };
struct Connected    { std::uint32_t session_id = 0; };
using LinkState = std::variant<Disconnected, Connecting, Connected>;

struct EvConnect {};
struct EvAck     { std::uint32_t session_id; };
struct EvDrop    {};
using LinkEvent = std::variant<EvConnect, EvAck, EvDrop>;

// Multi-variant `std::visit` implements GoF Double-Dispatch without cyclic `IVisitor` classes!
[[nodiscard]] inline LinkState step_fsm(const LinkState& state, const LinkEvent& ev) noexcept {
    return std::visit(Overloaded{
        [](Disconnected, EvConnect)        -> LinkState { return Connecting{.attempt = 1}; },
        [](Connecting c, EvConnect)        -> LinkState { return Connecting{.attempt = c.attempt + 1}; },
        [](Connecting,   EvAck ack)        -> LinkState { return Connected{.session_id = ack.session_id}; },
        [](const auto&,  EvDrop)           -> LinkState { return Disconnected{}; },
        [](const auto& s, const auto&)     -> LinkState { return s; } // Unhandled transition -> no-op
    }, state, ev);
}
```

---

## 4. Open-Set Value Polymorphism (Type Erasure) & Modernized GoF Catalog

When you want **open extension** (users add unrelated structs without inheriting from a base class!) *and* **value semantics** (`std::vector<AnyRenderer>`), encapsulate inheritance privately inside a value wrapper:

```cpp
#include <concepts>
#include <memory>
#include <type_traits>
#include <utility>
#include <vector>

class AnyRenderer {
    struct Concept {
        virtual ~Concept() = default;
        [[nodiscard]] virtual int draw() const = 0;
        [[nodiscard]] virtual std::unique_ptr<Concept> clone() const = 0;
    };
    template <typename T>
    struct Model final : Concept {
        T obj;
        explicit Model(T v) noexcept(std::is_nothrow_move_constructible_v<T>) : obj{std::move(v)} {}
        [[nodiscard]] int draw() const override { return render_primitive(obj); } // Non-intrusive ADL!
        [[nodiscard]] std::unique_ptr<Concept> clone() const override {
            return std::make_unique<Model<T>>(obj);
        }
    };
    std::unique_ptr<Concept> self_;

public:
    template <typename T>
        requires (!std::same_as<std::remove_cvref_t<T>, AnyRenderer>)
    AnyRenderer(T&& x) : self_{std::make_unique<Model<std::decay_t<T>>>(std::forward<T>(x))} {}

    AnyRenderer(const AnyRenderer& rhs) : self_{rhs.self_->clone()} {}
    AnyRenderer& operator=(const AnyRenderer& rhs) {
        if (this != &rhs) self_ = rhs.self_->clone();
        return *this;
    }
    AnyRenderer(AnyRenderer&&) noexcept = default;
    AnyRenderer& operator=(AnyRenderer&&) noexcept = default;
    [[nodiscard]] int draw() const { return self_->draw(); }
};
```

### Classic GoF Patterns (Eckel Ch. 25) -> Idiomatic C++20/23 Replacements
| Classic GoF Pattern | Legacy C++98 Implementation | Idiomatic C++20/23 Replacement |
| :--- | :--- | :--- |
| **Singleton (`I.3`)** | Global pointer + manual double-checked lock | **Avoid (`I.3`)**; prefer explicit dependency injection. If unavoidable, C++11 magic `static T instance;` is thread-safe. |
| **Strategy** | `IStrategy*` heap hierarchy | Template policy `class Sorter<Policy>` (compile-time) or `std::function` / `move_only_function` member (runtime). |
| **Command** | `ICommand` subclasses with `execute()` | Lambda closures (`[*this, args...]`) stored in `std::move_only_function<void()>` queues. |
| **Visitor** | Cyclic `accept(IVisitor&)` across base/derived | `std::variant<Nodes...>` + `std::visit(Overloaded{...}, node)`. |
| **Observer** | `std::vector<IObserver*>` (**dangles on delete!**) | `std::vector<std::weak_ptr<IObserver>>` pruned atomically via `std::erase_if` on expired `lock()`, or scoped subscription tokens. |
| **Factory** | Raw `Base* create()` | Static factory returning `std::unique_ptr<Base>` or `std::expected<Concrete, Err>`. |
