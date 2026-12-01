---
name: cpp-embedded-and-realtime
description: >-
  Guides bare-metal firmware, microcontroller drivers, and hard real-time C++20/23
  systems: P1152-compliant type-safe MMIO registers (MmioReg, Write1ToClear safety,
  -Wdeprecated-volatile), freestanding/restricted toolchains (-ffreestanding,
  -fno-exceptions, -fno-rtti, -fno-threadsafe-statics, constinit, link-time operator
  new poisoning), deterministic zero-heap containers (StaticVector, std::pmr with
  null_memory_resource, consteval .rodata Flash LUTs, Concepts/deducing-this static
  polymorphism), and lock-free ISR/48kHz real-time SPSC concurrency (<atomic>,
  atomic_signal_fence). Use when writing MCU/SoC firmware, real-time audio/control
  loops, or safety-critical C++.
---

# Embedded, Bare-Metal & Real-Time Modern C++ (C++20 / C++23)

Hardware-near and deterministic C++20/23 engineering synthesized from **ISO C++20/23 Freestanding & `P1152` `volatile` specifications**, **MISRA C++:2023**, **Quantum Leaps `QL-C/C++:2022`**, and hard real-time audio/control design rules.

> **Scope Distinction:** Use **`cpp-embedded-and-realtime`** for MMIO hardware registers, ISRs, bare-metal `-fno-exceptions -fno-rtti` toolchains, Flash `.rodata` placement, and hard real-time audio/control loops. See **`cpp-concurrency-atomics-and-coroutines`** for OS thread pools/coroutines, **`cpp-performance-and-low-level-memory`** for desktop cache/arena tuning, and **`cpp-constexpr-and-compile-time-programming`** for general `constexpr` metaprogramming.

## Core Firmware & Real-Time Rules

### 1. Type-Safe MMIO & C++20/23 `volatile` Deprecation (`P1152`)
- **Never use compound assignment (`|=`, `&=`, `++`) on `volatile` registers:** ISO C++20 (`P1152`) deprecated compound assignments and pre/post-increment on `volatile` (`-Wdeprecated-volatile`) because `reg |= MASK;` hides separate load + store bus transactions and silently corrupts **Write-1-to-Clear (`W1C`)** interrupt status registers by writing `1` back to every active flag!
- **Wrap registers in zero-overhead `MmioReg<Addr, T, AccessPolicy>`:** Enforce `ReadOnly`, `WriteOnly`, `ReadWrite`, and `Write1ToClear` at compile time via `requires` clauses, performing explicit single `volatile` loads/stores and using `std::to_underlying` on scoped bitmask `enum class` flags—never implementation-defined C/C++ bit-fields.
- **`volatile` is neither atomic nor a CPU memory barrier:** Before writing a "start DMA" MMIO register after populating a non-`volatile` SRAM buffer on Cortex-M7/A or RISC-V, issue a hardware data barrier (`__DMB()` / `__DSB()`).

### 2. Freestanding & Restricted C++ (`-fno-exceptions -fno-rtti -fno-threadsafe-statics`)
- **Eliminate hidden `__cxa_guard_acquire` locks on local `static`s:** By default, function-local `static` initialization emits ABI guard atomics/mutex calls that bloat Flash or fail to link on bare metal. Mark static objects **`constinit`** (compile-time constant initialization) and pass `-fno-threadsafe-statics` when single-threaded init is guaranteed.
- **Enforce zero post-init heap at link time:** Override global `operator new` / `operator new[]` to call an intentionally undefined `extern "C" void undefined_dynamic_allocation_in_firmware() noexcept;` symbol and compile with `-ffunction-sections` + linker GC (`-Wl,--gc-sections` on ELF, `-Wl,-dead_strip` on Mach-O). Any accidental STL or driver heap call fails immediately at **link time** naming the exact caller!
- **Bound stack usage statically:** Compile with `-Wvla -fstack-usage` and ban unbounded recursion; MCUs without an MMU silently corrupt `.bss`/`.data` on stack overflow.

### 3. Deterministic Memory, `consteval` Flash (`.rodata`) Tables & Static Polymorphism
- **Fixed-capacity containers over heap STL:** Use `StaticVector<T, Capacity>` backed by `alignas(T) std::array<std::byte, sizeof(T) * Capacity>` with `std::construct_at` / `std::destroy_at` and non-throwing `try_emplace_back() -> T*`. When using `<memory_resource>` in RTOS/init code, always chain `std::pmr::monotonic_buffer_resource` to **`std::pmr::null_memory_resource()`** so arena exhaustion never silently falls back to `new_delete_resource()`.
- **Place lookup tables in Flash (`.rodata`), not scarce SRAM:** Generate CRC, calibration, and sine LUTs with `inline constexpr` + `consteval` lambdas so the linker keeps them in ROM with zero boot-time copy overhead.
- **Static polymorphism over heap virtual interfaces:** Bind HAL bus/sensor drivers at compile time using C++20 `concept`s and C++23 explicit object parameters (`this Self& self` CRTP mixins) for full inlining, zero `vptr` RAM cost, and `-fno-rtti` compatibility.

### 4. ISR Concurrency & Hard Real-Time Audio / Control Loops
- **Real-time thread & ISR commandments:** Inside an ISR, 10 kHz motor-control tick, or 48 kHz audio callback, **never** allocate/free memory (even `std::shared_ptr` refcount teardown if last owner!), lock `std::mutex`, perform `stdio`/logging Syscalls, spin unboundedly, or `throw`.
- **Lock-free SPSC communication:** Pass bytes, ADC samples, or parameter updates between ISR/UI and real-time loops via a power-of-two `SpscRing<T, Capacity>` (`std::has_single_bit(Capacity)`) guarded by `static_assert(std::atomic<size_t>::is_always_lock_free)` with `memory_order_acquire`/`release` index operations—or `std::atomic_signal_fence` for single-core compiler ordering against local ISRs.

## Build & Verification Commands

```sh
# Host verification of freestanding-safe firmware/RT modules (zero exceptions/RTTI/heap)
clang++ -std=c++23 -Os -Wall -Wextra -Wpedantic -Wconversion -Wvla \
  -fno-exceptions -fno-rtti -fno-threadsafe-statics \
  -ffunction-sections -Wl,-dead_strip firmware_test.cpp -o firmware_test

# Bare-metal ARM Cortex-M cross-build emitting stack usage (.su) and linker map
# arm-none-eabi-g++ -std=c++23 -Os -ffreestanding -fno-exceptions -fno-rtti \
#   -fno-threadsafe-statics -fstack-usage -ffunction-sections -fdata-sections \
#   -Wl,--gc-sections,-Map=firmware.map -c driver.cpp
```

## References
- [MMIO Registers, `P1152` `volatile`, Freestanding ABI & ISR Concurrency](./references/mmio-volatile-isr-and-freestanding-cpp.md) — Policy-typed `MmioReg`, `W1C` safety, link-time `operator new` poisoning, `constinit`, and lock-free `SpscRing` / `ScopedIrqLock`.
- [Deterministic Containers, `pmr` Arenas, Flash `.rodata` LUTs & Static Polymorphism](./references/deterministic-memory-no-rtti-and-rom-tables.md) — Exception-free `StaticVector`, `null_memory_resource` arenas, `consteval` CRC LUTs, C++23 `deducing this` HAL drivers, and safe-halt contracts.
