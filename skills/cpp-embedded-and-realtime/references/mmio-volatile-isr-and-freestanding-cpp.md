# MMIO Registers, `P1152` `volatile`, Freestanding ABI & ISR Concurrency

## 1. C++20/23 `P1152` `volatile` Rules & Policy-Typed `MmioReg`

ISO C++20 (`P1152R4`) deprecated compound assignments (`|=`, `&=`, `^=`), pre/post-increment (`++`, `--`), and `volatile` parameters/return types (`-Wdeprecated-volatile`). Hardware registers require **explicit single-instruction loads and stores** separated from pure ALU bit manipulation, plus strict compile-time separation between read-modify-write control registers and **Write-1-to-Clear (`W1C`)** interrupt status registers:

| Policy Tag | Allowed Operations | Underlying Pointer | Hardware Hazard Prevented |
| :--- | :--- | :--- | :--- |
| `ReadOnly` | `read()` | `const volatile RegT*` | Accidental software writes to status/RX FIFO registers |
| `WriteOnly` | `write(v)` | `volatile RegT*` | Reading write-only TX FIFO / keyhole registers (bus fault / side effect) |
| `ReadWrite` | `read()`, `write(v)`, `modify(fn)` | `volatile RegT*` | Multiple intermediate bus glitches during multi-field updates |
| `Write1ToClear` | `read()`, `clear_w1c(mask)` | `volatile RegT*` | **`reg \|= FLAG` bug** that writes `1` back to *all* set IRQ bits and drops pending interrupts! |

### Zero-Overhead `MmioReg<Addr, RegT, Policy>` & Typed Bitmasks

```cpp
#include <concepts>
#include <cstdint>
#include <utility>

struct ReadOnly {};
struct WriteOnly {};
struct ReadWrite {};
struct Write1ToClear {};

template <typename P>
concept ReadablePolicy =
    std::same_as<P, ReadOnly> || std::same_as<P, ReadWrite> || std::same_as<P, Write1ToClear>;

template <typename P>
concept WritablePolicy = std::same_as<P, WriteOnly> || std::same_as<P, ReadWrite>;

template <std::uintptr_t Addr, std::unsigned_integral RegT, typename Policy = ReadWrite>
struct MmioReg {
    static volatile RegT* ptr() noexcept {
        return reinterpret_cast<volatile RegT*>(Addr);
    }
    static const volatile RegT* cptr() noexcept {
        return reinterpret_cast<const volatile RegT*>(Addr);
    }

    [[nodiscard]] static RegT read() noexcept requires ReadablePolicy<Policy> {
        return *cptr(); // Explicit single volatile load
    }

    static void write(RegT value) noexcept requires WritablePolicy<Policy> {
        *ptr() = value; // Explicit single volatile store (zero -Wdeprecated-volatile!)
    }

    template <typename Fn>
    static void modify(Fn&& fn) noexcept requires std::same_as<Policy, ReadWrite> {
        RegT tmp = *cptr();               // 1. One hardware bus read
        tmp = static_cast<RegT>(fn(tmp)); // 2. Pure GPR bit math (can combine multiple fields)
        *ptr() = tmp;                     // 3. One hardware bus write
    }

    static void clear_w1c(RegT mask) noexcept requires std::same_as<Policy, Write1ToClear> {
        *ptr() = mask; // Direct write of 1s ONLY to acknowledged flags; modify() is ill-formed!
    }
};

enum class UartCtrl : std::uint32_t {
    Enable   = 1u << 0u,
    TxEnable = 1u << 1u,
    RxIrqEn  = 1u << 2u,
    BaudMask = 0xFFu << 8u,
};

[[nodiscard]] constexpr std::uint32_t bits(UartCtrl f) noexcept {
    return std::to_underlying(f); // C++23 <utility>
}

// Peripheral map for UART0 at base 0x4000'C000
using Uart0Ctrl    = MmioReg<0x4000'C000u, std::uint32_t, ReadWrite>;
using Uart0Status  = MmioReg<0x4000'C004u, std::uint32_t, ReadOnly>;
using Uart0IrqStat = MmioReg<0x4000'C008u, std::uint32_t, Write1ToClear>;

inline void uart0_configure(std::uint8_t baud_div) noexcept {
    Uart0Ctrl::modify([baud_div](std::uint32_t r) noexcept {
        r &= ~bits(UartCtrl::BaudMask);
        r |= (static_cast<std::uint32_t>(baud_div) << 8u) & bits(UartCtrl::BaudMask);
        return r | bits(UartCtrl::Enable) | bits(UartCtrl::TxEnable);
    });
    Uart0IrqStat::clear_w1c(1u << 2u); // Ack RX IRQ safely without touching sibling flags
}
```

### DMA & Out-of-Order Bus Ordering Trap
`volatile` orders accesses **only relative to other `volatile` accesses** in the abstract machine. On ARM Cortex-M7, Cortex-A, or superscalar RISC-V cores, normal SRAM writes into a `uint8_t dma_tx_buf[64]` can remain buffered in the store buffer or L1 D-cache *after* `DmaCtrl::write(START)` reaches the peripheral!
1. Place DMA descriptors/buffers in non-cacheable TCM/SRAM (or clean/invalidate cache lines explicitly aligned to cache-line size, e.g., `alignas(32)` on Cortex-M7).
2. Execute a hardware data memory barrier (`__DMB()` / `__DSB()`) after writing the SRAM buffer and **before** writing the MMIO trigger register.

---

## 2. Freestanding ABI Traps & Link-Time Heap Poisoning

| Compiler / Linker Flag | Runtime Hazard Eliminated |
| :--- | :--- |
| `-fno-exceptions` | Eliminates `.eh_frame` / `.ARM.exidx` unwind tables (often 10–40 KiB Flash) and non-deterministic stack unwinding latency |
| `-fno-rtti` | Strips `typeinfo` strings and `dynamic_cast` metadata from Flash `.rodata` |
| `-fno-threadsafe-statics` | Suppresses hidden `__cxa_guard_acquire` / `__cxa_guard_release` locks around function-local `static` init |
| `-ffunction-sections -fdata-sections` + `-Wl,--gc-sections` | Strips unreferenced functions/tables and enables **link-time heap poisoning** |
| `-Wvla -fstack-usage` | Rejects variable-length stack arrays and emits `.su` per-function stack-frame bounds |

### Prefer `constinit` Over Function-Local Lazy `static`
Even with `-fno-threadsafe-statics`, lazy function-local `static` objects emit hidden branch-on-first-call state bytes in `.bss` and run constructors unpredictably mid-mission. Declare global/module state **`constinit`** so C++20 enforces compile-time constant initialization in `.data`/`.bss` before `main()` with zero guard branches!

### Link-Time Zero-Heap Enforcement (`operator new` Poison Symbol)
Instead of discovering an accidental `std::function` or `std::vector` heap allocation via a runtime `malloc` failure in the field, override all replaceable `operator new` overloads to call an intentionally **undefined** symbol and enable linker dead-stripping (`-Wl,--gc-sections` on GNU/LLVM ELF, `-Wl,-dead_strip` on macOS Mach-O):

```cpp
#include <cstddef>
#include <new>

// Intentionally NOT defined anywhere: any surviving reference breaks the build at link time
// and prints the exact offending translation unit & function in linker diagnostics!
extern "C" [[noreturn]] void undefined_dynamic_allocation_in_firmware() noexcept;

void* operator new(std::size_t) { undefined_dynamic_allocation_in_firmware(); }
void* operator new[](std::size_t) { undefined_dynamic_allocation_in_firmware(); }
void* operator new(std::size_t, std::align_val_t) { undefined_dynamic_allocation_in_firmware(); }
void* operator new[](std::size_t, std::align_val_t) { undefined_dynamic_allocation_in_firmware(); }

// Non-allocating delete stubs satisfy compiler-generated deleting destructors
void operator delete(void*) noexcept {}
void operator delete[](void*) noexcept {}
void operator delete(void*, std::size_t) noexcept {}
void operator delete[](void*, std::size_t) noexcept {}
void operator delete(void*, std::align_val_t) noexcept {}
void operator delete[](void*, std::align_val_t) noexcept {}
```

---

## 3. Lock-Free ISR & 48 kHz Audio Concurrency (`SpscRing` & Fences)

### Single-Producer / Single-Consumer (`SPSC`) Ring Buffer
When a UART/ADC ISR (or UI thread) pushes events and a main superloop (or 48 kHz real-time audio callback) pops them, a power-of-two ring buffer with monotonic indices requires **zero interrupt masking** and **zero RMW `fetch_add` instructions**—only `relaxed` loads on the owned index, `acquire` loads on the peer index, and `release` stores:

```cpp
#include <array>
#include <atomic>
#include <bit>
#include <cstddef>
#include <type_traits>

template <typename T, std::size_t Capacity>
    requires (Capacity >= 2 && std::has_single_bit(Capacity) && std::is_trivially_copyable_v<T>)
class SpscRing {
    static_assert(std::atomic<std::size_t>::is_always_lock_free,
                  "Target MCU lacks native lock-free word atomics; use ScopedIrqLock instead");
    static constexpr std::size_t kMask = Capacity - 1u;

    std::array<T, Capacity> buf_{};
    // On multi-core SoCs / desktop RT audio, add `alignas(64)` to head_ and tail_ to prevent false sharing
    std::atomic<std::size_t> head_{0}; // Written ONLY by producer (ISR / UI thread)
    std::atomic<std::size_t> tail_{0}; // Written ONLY by consumer (main loop / RT audio callback)

public:
    [[nodiscard]] bool try_push(const T& item) noexcept {
        const std::size_t head = head_.load(std::memory_order_relaxed);
        const std::size_t tail = tail_.load(std::memory_order_acquire);
        if ((head - tail) == Capacity) {
            return false; // Full: drop deterministically and increment atomic overrun counter
        }
        buf_[head & kMask] = item;
        head_.store(head + 1u, std::memory_order_release);
        return true;
    }

    [[nodiscard]] bool try_pop(T& out) noexcept {
        const std::size_t tail = tail_.load(std::memory_order_relaxed);
        const std::size_t head = head_.load(std::memory_order_acquire);
        if (tail == head) {
            return false; // Empty
        }
        out = buf_[tail & kMask];
        tail_.store(tail + 1u, std::memory_order_release);
        return true;
    }
};
```

### `atomic_signal_fence` vs. Multi-Word Critical Sections
- **Single-core MCU ISR ordering (`std::atomic_signal_fence`):** On single-core Cortex-M0+ where full hardware `dmb` (`atomic_thread_fence`) costs unnecessary cycles, `std::atomic_signal_fence(std::memory_order_acq_rel)` prevents the compiler from reordering memory operations across an interrupt point on the *same* CPU core without emitting a multi-core bus barrier instruction.
- **Nested Interrupt-Mask RAII (`ScopedIrqLock`):** When reading/updating a multi-word struct or 64-bit counter shared with an ISR on a 32-bit MCU, **never** call `__enable_irq()` unconditionally at scope exit (which breaks nested critical sections!). Capture `uint32_t primask = __get_PRIMASK(); __disable_irq();` in the constructor and call `__set_PRIMASK(primask);` in `~ScopedIrqLock() noexcept`.
- **Hidden RT audio deallocation trap:** Passing a `std::shared_ptr<FilterGraph>` into a 48 kHz audio callback is safe **only** if a background garbage-collector thread retains a reference so the reference count never hits `0` (and triggers `delete`!) inside the real-time audio thread.
