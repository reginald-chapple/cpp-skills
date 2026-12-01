---
name: cpp-classes-oop-and-design-patterns
description: >-
  Guides C++20/23 class design, invariants, operator overloading, polymorphism,
  and modern design patterns: struct vs class invariants, explicit and
  explicit(bool) constructors, default member initializers and -Wreorder
  declaration-order traps, Hidden Friend symmetric operators, C++23 multi-arg
  operator[] and deducing this, polymorphic base destructors (public virtual vs
  protected non-virtual), object-slicing prevention, banning virtual calls in
  ctors/dtors, override/final, and choosing between virtual hierarchies,
  std::variant + Overloaded visitors, Concepts, and Type Erasure across Strategy,
  Command, State, Observer, and Pimpl patterns (C.1-C.9, C.35, C.46-C.48, C.67,
  C.82, C.120-C.168). Use when designing C++ types, hierarchies, or patterns.
---

# C++20/23 Classes, Invariants, Polymorphism & Modern Design Patterns

Object-oriented, value-semantic, and algebraic type design distilled from the **C++ Core Guidelines (`C`, `I.25–I.27`)**, **Eckel's *Thinking in C++, 2nd Ed.* (Ch. 4, 5, 12, 14, 15, 22, 24, 25)**, and **Alheraki's *Modern C++ From Zero to Professional* (Ch. 15–18)**, verified under Clang (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-classes-oop-and-design-patterns`** for class invariants, operators, inheritance vs. `std::variant`/Type Erasure, and GoF patterns. Use **`cpp-raii-move-semantics-and-smart-pointers`** for Rule of Zero/Five and smart-pointer mechanics, **`cpp-templates-concepts-and-metaprogramming`** for CRTP/Concept metaprogramming, and **`cpp-cmake-modules-and-project-architecture`** for C++20 modules and shared-library ABI layout.

## Critical Class Design & Polymorphism Rules

### 1. `struct` vs. `class` Invariants, `explicit` & Init Order (`C.2`, `C.4`, `C.46`, `C.47`)
- **Invariant split (`C.2`, `C.4`):** Use `struct` when members can vary independently (enabling aggregate `{.field = val}` initialization); use `class` with private data whenever constructors must establish and preserve a representation invariant. Make helpers non-member namespace functions unless they require direct access to private state (`C.4`, `C.5`).
- **`explicit` by default (`C.46`, `C.164`):** Mark **every** constructor callable with 1 argument (including multi-arg constructors with defaults!) `explicit`—and mark conversion operators `explicit operator bool() const noexcept`. In generic wrappers, forward implicitness via C++20 `explicit(!std::convertible_to<From, To>)`.
- **Declaration-order initialization trap (`C.47`, `-Wreorder`):** Data members initialize strictly in **class top-to-bottom declaration order**, *never* the order written in `: b_{x}, a_{b_}`! Always declare capacities/dimensions *above* buffers that depend on them (`C.13`), and prefer in-class default member initializers (`int port_ = 5432;`, `C.45`, `C.48`).

### 2. Hidden `friend` Operators, C++23 `operator[r, c]` & Deducing `this` (`C.161`, `C.168`)
- **Hidden Friend idiom (`C.161`, `C.168`):** Define mutating compound assignments (`+=`, `-=`) as members, and define symmetric binary operators (`+`, `*`, `==`, `swap`, `<<`) as **inline `friend` functions inside the class body**. Hidden friends are invisible to ordinary lookup (found *only* via ADL), shrinking overload sets while allowing symmetric conversions on both LHS and RHS (`3 * Fee{10}` and `Fee{10} * 3`).
- **C++23 multidimensional `operator[]` & `this Self&&`:** Replace proxy-row `m[r][c]` hacks with C++23 `operator[](std::size_t r, std::size_t c)` (parenthesize inside C macros: `assert((m[1, 2] == 0))`!), and deduplicate `const`/`&`/`&&` accessors with `template <class Self> auto&& at(this Self&& self, ...)` + `std::forward_like<Self>(...)`.

### 3. Polymorphic Hierarchies: Destructors, Slicing & Constructor Dispatch (`C.35`, `C.67`, `C.82`)
- **Base destructor law (`C.35`, `C.127`):** A base class destructor must be **either `public` and `virtual`** (if deleted via `Base*`) **or `protected` and non-`virtual`** (if used only as a non-owning mixin)—deleting a derived object through a non-virtual `Base*` is **Undefined Behavior**.
- **Eliminate Object Slicing (`C.67`, `C.130`):** Polymorphic bases must `= delete` (or make `protected`) copy and move constructors/assignments so `Base b = derived;` fails at compile time instead of silently slicing derived state; expose deep copying via `virtual std::unique_ptr<Base> clone() const = 0;`.
- **Ban virtual calls in ctors/dtors (`C.82`) & `override` hygiene (`C.128`, `C.152`):** Inside `Base()` and `~Base()`, `*this` has dynamic type `Base` (`Derived` does not exist yet/anymore!). Write **exactly one** of `virtual`, `override`, or `final` per declaration (`C.128`), and never convert `Derived[]` to `Base*` (`C.152`).

### 4. Polymorphism Selection: `virtual` vs. `std::variant` vs. Concepts vs. Type Erasure
- **Prefer concrete value types over hierarchies (`C.10`, `C.120`):**
  - **Closed set of types, many operations:** `std::variant<Circle, Rect>` + `std::visit(Overloaded{...}, v)` (contiguous `std::vector` storage, zero heap allocation, compiler-checked exhaustiveness).
  - **Open set known at compile time:** C++20 `concept` constraints (zero indirect-call cost, full inlining).
  - **Open runtime plugins / ABI boundaries:** Pure abstract interface (`C.121`) held by `std::unique_ptr<IBase>`.
  - **Open runtime set needing value semantics:** Type Erasure (`AnyDrawable` wrapping private `Concept`/`Model<T>`).

### 5. Modernizing Classic GoF Design Patterns (Eckel Ch. 25 -> C++20/23)
- Replace `IStrategy` / `ICommand` single-method hierarchies with templated policies or `std::function`/`std::move_only_function` callables; model **State** and **Double-Dispatch Visitor** via `std::variant` + multi-arg `std::visit`; make **Observer** dangling-proof with `std::vector<std::weak_ptr<Listener>>` + `std::erase_if`; and define **Pimpl** (`std::unique_ptr<Impl>`, `I.27`) destructors and move ops **out-of-line in `.cpp`** after `Impl` is complete!

## Build & Verification Commands

```sh
# Strict C++23 OOP diagnostics: init-order bugs, missing virtual dtors, hidden virtuals, slicing
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -Wreorder -Wnon-virtual-dtor -Woverloaded-virtual -Wsuggest-override main.cpp -o app

# Verify dynamic_cast / vptr integrity and memory safety under ASan + UBSan (-fsanitize=vptr)
clang++ -std=c++23 -g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -Wall -Wextra main.cpp -o app_san && ./app_san
```

## References
- [Class Invariants, Initialization Order, `explicit(bool)` & Hidden Friend Operators](./references/class-invariants-and-operator-overloading.md) — `struct` vs. `class`, `-Wreorder` defense, Hidden Friends, C++23 `operator[r, c]`, `this Self&&`, and out-of-line Pimpl.
- [Polymorphic Hierarchies, `std::variant`, Type Erasure & Modern GoF Patterns](./references/polymorphism-variants-and-modern-patterns.md) — Anti-slicing base template, 4-way polymorphism trade-off matrix, `Overloaded` state/visitor, `AnyDrawable` type erasure, and `weak_ptr` Observer.
