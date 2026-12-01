# Deterministic Containers, `pmr` Arenas, Flash `.rodata` LUTs & Static Polymorphism

## 1. Deterministic Memory Strategy Selection

| Mechanism | Backing Storage | `-fno-exceptions` Safe? | Best Fit |
| :--- | :--- | :---: | :--- |
| **`StaticVector<T, N>`** | Inline `alignas(T) std::byte[sizeof(T)*N]` | **Yes** (`try_emplace_back` -> `T*`) | Hard-RT control loops, packet/frame assembly, small bounded queues |
| **Fixed Block Pool** | Static array of fixed-size `union` slots + freelist | **Yes** ($O(1)$ alloc/free, zero fragmentation) | RTOS message buffers, CAN/Ethernet packet descriptors |
| **`pmr::monotonic_buffer_resource`** | Stack or `.bss` byte array + `null_memory_resource()` | **Caution** (throws `bad_alloc` or `abort`s on overflow!) | Per-request / per-frame scratch arenas on hosted RTOS or audio init |
| **Global Heap (`new` / `malloc`)** | Unbounded heap | **Forbidden post-init** | Boot-time one-shot setup only (or poisoned completely at link time) |

---

## 2. Exception-Free `StaticVector<T, Capacity>` (Zero Heap, Non-Default-Constructible Safe)

Unlike `std::array<T, Capacity>`, raw aligned `std::byte` storage avoids eagerly default-constructing all `Capacity` elements and works cleanly under `-fno-exceptions -fno-rtti`:

```cpp
#include <array>
#include <cstddef>
#include <memory>
#include <new>
#include <type_traits>
#include <utility>

template <typename T, std::size_t Capacity>
class StaticVector {
    alignas(T) std::array<std::byte, sizeof(T) * Capacity> storage_;
    std::size_t size_{0};

    [[nodiscard]] T* slot(std::size_t idx) noexcept {
        return std::launder(reinterpret_cast<T*>(storage_.data() + idx * sizeof(T)));
    }
    [[nodiscard]] const T* slot(std::size_t idx) const noexcept {
        return std::launder(reinterpret_cast<const T*>(storage_.data() + idx * sizeof(T)));
    }

public:
    constexpr StaticVector() noexcept = default;
    StaticVector(const StaticVector&) = delete;
    StaticVector& operator=(const StaticVector&) = delete;
    ~StaticVector() noexcept { clear(); }

    template <typename... Args>
        requires std::is_nothrow_constructible_v<T, Args...>
    [[nodiscard]] T* try_emplace_back(Args&&... args) noexcept {
        if (size_ >= Capacity) {
            return nullptr; // Deterministic capacity check — never allocates or throws!
        }
        T* elem = std::construct_at(
            reinterpret_cast<T*>(storage_.data() + size_ * sizeof(T)),
            std::forward<Args>(args)...);
        ++size_;
        return elem;
    }

    void pop_back() noexcept {
        if (size_ > 0) {
            --size_;
            std::destroy_at(slot(size_));
        }
    }

    void clear() noexcept {
        while (size_ > 0) {
            pop_back();
        }
    }

    [[nodiscard]] std::size_t size() const noexcept { return size_; }
    [[nodiscard]] static constexpr std::size_t capacity() noexcept { return Capacity; }
    [[nodiscard]] T* begin() noexcept { return size_ ? slot(0) : nullptr; }
    [[nodiscard]] T* end() noexcept { return size_ ? (slot(0) + size_) : nullptr; }
    [[nodiscard]] T& operator[](std::size_t idx) noexcept { return *slot(idx); }
    [[nodiscard]] const T& operator[](std::size_t idx) const noexcept { return *slot(idx); }
};
```

---

## 3. Bounded `std::pmr` Scratch Arenas Without Silent Heap Fallback

**Critical `std::pmr` trap:** Constructing `std::pmr::monotonic_buffer_resource arena{buf.data(), buf.size()};` with the **default** upstream argument sets the upstream allocator to `std::pmr::get_default_resource()` (`new_delete_resource()`)! The moment `buf` fills by 1 byte, `pmr` **silently calls `::operator new` on the heap**! Always pass **`std::pmr::null_memory_resource()`** explicitly:

```cpp
#include <array>
#include <cstddef>
#include <cstdint>
#include <memory_resource>
#include <vector>

std::size_t format_telemetry_frame() {
    alignas(std::max_align_t) std::array<std::byte, 1024> stack_buf{};
    std::pmr::monotonic_buffer_resource arena{
        stack_buf.data(), stack_buf.size(),
        std::pmr::null_memory_resource() // Hard cap: NEVER falls back to global heap!
    };

    std::pmr::vector<std::uint32_t> can_ids{&arena};
    can_ids.reserve(32); // Single bump-pointer advance inside stack_buf
    can_ids.push_back(0x18FF50E5u);
    return can_ids.size();
}
```
*Note on `-fno-exceptions`:* When `null_memory_resource()` runs out of space, standard library containers call `do_allocate`, which attempts `throw std::bad_alloc{}` (translating to `std::terminate` / `abort` under `-fno-exceptions`). Size the arena worst-case up front and `reserve()` deterministically, or prefer `StaticVector` when recoverable full-buffer status is required.

---

## 4. `consteval` Flash (`.rodata`) Lookup & Command Tables

On microcontrollers (e.g., 512 KiB Flash vs. 32 KiB SRAM), non-`const` or runtime-initialized tables occupy **both** Flash (initial image) and `.data` SRAM! Using `inline constexpr` initialized by an immediately-invoked **`consteval` lambda** guarantees compile-time generation and places the table strictly into read-only `.rodata` Flash:

```cpp
#include <array>
#include <cstdint>
#include <string_view>

// Placed directly in Flash (.rodata): 1 KiB Flash, 0 bytes SRAM, 0 boot CPU cycles!
inline constexpr auto kCrc32Table = []() consteval {
    std::array<std::uint32_t, 256> lut{};
    for (std::uint32_t i = 0; i < 256u; ++i) {
        std::uint32_t crc = i;
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc & 1u) ? ((crc >> 1u) ^ 0xEDB88320u) : (crc >> 1u);
        }
        lut[i] = crc;
    }
    return lut;
}();

static_assert(kCrc32Table[1] == 0x77073096u);

// ROM CLI / Protocol Command Table: string_view literals + function pointers stay in Flash
struct RomCommand {
    std::string_view name;
    bool (*handler)(std::uint32_t arg) noexcept;
};

constexpr bool cmd_ping(std::uint32_t) noexcept { return true; }
constexpr bool cmd_reset(std::uint32_t) noexcept { return false; }

inline constexpr std::array<RomCommand, 2> kCommandTable{{
    {"PING", &cmd_ping},
    {"RST",  &cmd_reset},
}};
```

---

## 5. Static Polymorphism (`concept` + C++23 `deducing this`) & Safe-Halt Contracts

Virtual interfaces (`virtual bool transfer(...) = 0;`) add a `vptr` per instance, block cross-call constant propagation into MMIO registers, and trigger `-Wnon-virtual-dtor` / deleting-destructor `operator delete` references. Constrain hardware buses with C++20 `concept`s and share driver protocol logic via C++23 **explicit object parameter (`this Self&`)** mixins:

```cpp
#include <array>
#include <concepts>
#include <cstddef>
#include <cstdint>

template <typename B>
concept SpiBus = requires(B& bus, const std::uint8_t* tx, std::size_t len) {
    { bus.transfer_blocking(tx, len) } noexcept -> std::same_as<bool>;
};

struct RegisterDeviceMixin {
    // C++23 deducing `this`: clean CRTP without `static_cast<Derived*>(this)` boilerplate!
    template <typename Self>
    [[nodiscard]] bool write_reg8(this Self& self, std::uint8_t reg, std::uint8_t val) noexcept {
        const std::array<std::uint8_t, 2> frame{reg, val};
        return self.bus().transfer_blocking(frame.data(), frame.size());
    }
};

template <SpiBus Bus>
class ImuSensor : public RegisterDeviceMixin {
    Bus& bus_;
public:
    explicit constexpr ImuSensor(Bus& bus) noexcept : bus_(bus) {}
    [[nodiscard]] Bus& bus() noexcept { return bus_; }
};

// Bare-metal Design by Contract: NEVER use desktop <cassert> (pulls in stdio fprintf + abort
// while leaving PWM/heaters energized!). Route invariant failures to a board safe-state hook:
extern "C" [[noreturn]] void fw_fault_safe_halt(std::uint16_t module_id, int line) noexcept;

inline constexpr void fw_require(bool cond, std::uint16_t module_id, int line) noexcept {
    if (!cond) [[unlikely]] {
        fw_fault_safe_halt(module_id, line); // Disables actuators/PWM, logs NVRAM, resets MCU
    }
}
```
