# Cache Locality, Data-Oriented Design, `std::pmr` Arenas & Benchmarking

Distilled from **C++ Core Guidelines (`Per.1`–`Per.30`)**, **ISO C++ `<memory_resource>` (`std::pmr`)**, and **Google Benchmark documentation**, verified on Clang 21 (`-std=c++23`).

## 1. Memory Hierarchy Costs & Container Layout Selection

| Operation / Structure | Typical Latency (Order of Magnitude) | Cache & Allocator Behavior | Preferred Modern C++20/23 Choice |
| :--- | :--- | :--- | :--- |
| **L1 Data Cache hit** (`32`–`128 KB`) | ~`1 ns` (`3`–`4` cycles) | Sequential hardware prefetcher streams `64 B` (`128 B` Apple Silicon) lines effortlessly. | `std::array<T, N>`, `std::span<T>`, small `std::vector<T>`. |
| **L2 Cache hit** (`256 KB`–`4 MB`) | ~`3`–`5 ns` (`12`–`16` cycles) | Tolerates working sets of compact structs (`sizeof(T) <= 64`). | Hot/Cold split `std::vector<OrderHot>`, `std::flat_map`. |
| **L3 / LLC hit** (`8`–`64+ MB`) | ~`12`–`25 ns` (`40`–`80` cycles) | Streaming SoA arrays saturate memory bandwidth; pointer-chasing stalls OoO window. | Structure-of-Arrays (`SoA`) contiguous buffers. |
| **Main DRAM miss** (`std::list` / `std::map`) | ~`60`–`100+ ns` (`250+` cycles) | Every `node->next` or tree hop triggers an unpredictable cache + TLB miss. | **Avoid `std::list`/`std::map` on hot paths!** |
| **`malloc` / `new` + `free` / `delete`** | ~`15`–`80+ ns` (worse under contention) | Thread-cache metadata, atomic free-list traffic, heap fragmentation. | `reserve()`, SBO, or `std::pmr::monotonic_buffer_resource`. |

---

## 2. Data-Oriented Design: Padding, Hot/Cold Splitting & SoA

### Rule A: Eliminate Internal Struct Padding (`Per.16`, `Per.18`)
Order fields by **alignment descending** (`8-byte` pointers/`double`/`int64_t` -> `4-byte` `int32_t`/`float` -> `2-byte` `uint16_t` -> `1-byte` `uint8_t`/`bool`), and verify layout invariants with `static_assert`:
```cpp
// BAD: 24 bytes (10 bytes wasted to internal/tail alignment padding!)
struct PaddedTick {
    bool is_trade;       // 1B + 7B padding
    double price;        // 8B
    std::uint16_t venue; // 2B + 6B tail padding
};
static_assert(sizeof(PaddedTick) == 24);

// GOOD: 16 bytes (33% smaller -> 50% more elements per 64B cache line!)
struct CompactTick {
    double price;        // 8B
    std::uint16_t venue; // 2B
    bool is_trade;       // 1B (+ 5B tail)
};
static_assert(sizeof(CompactTick) == 16);
```

### Rule B: Split Hot Fields from Cold Metadata (`Per.17`, `Per.18`)
Never embed `128`-byte audit strings, error descriptions, or cold configuration blobs inside structs scanned in tight inner loops:
```cpp
#include <cstdint>

struct OrderColdInfo {
    char client_order_id[64];
    char compliance_tag[64];
};

// Exactly 32 bytes: 2 hot orders fit per 64-byte cache line during book matching!
struct alignas(32) OrderHot {
    std::int64_t price_ticks;
    std::int64_t qty_lots;
    std::uint32_t instrument_id;
    std::uint32_t cold_idx; // Index into `std::vector<OrderColdInfo>` (chased ONLY on fill/audit!)
    std::uint8_t side;
    std::uint8_t active;
};
static_assert(sizeof(OrderHot) == 32);
```

### Rule C: Array-of-Structs (AoS) vs. Structure-of-Arrays (SoA)
When an update loop touches only position/velocity (`x, y, z, vx, vy, vz`) while ignoring mass, color, or mesh IDs, **SoA** loads 100% useful floats into SIMD lanes (`AVX2`/`NEON`) without strided gather penalties:
```cpp
#include <cstddef>
#include <vector>

struct ParticleSoA {
    std::vector<float> x, y, z;
    std::vector<float> vx, vy, vz;

    void reserve(std::size_t n) {
        x.reserve(n); y.reserve(n); z.reserve(n);
        vx.reserve(n); vy.reserve(n); vz.reserve(n);
    }

    // Auto-vectorizes cleanly under `-O3`: unit-stride contiguous loads & stores!
    void integrate(float dt) noexcept {
        const std::size_t n = x.size();
        for (std::size_t i = 0; i < n; ++i) {
            x[i] += vx[i] * dt;
            y[i] += vy[i] * dt;
            z[i] += vz[i] * dt;
        }
    }
};
```

### False-Sharing Mitigation Across Cores
When independent threads mutate adjacent counters, pad each thread's hot writer state to a full cache line so MESI invalidations do not ping-pong across cores:
- **Portable constant:** Use `inline constexpr std::size_t kCacheLine = 64;` (or `128` when targeting Apple Silicon M-series ARM64 coherency lines!) rather than exposing `std::hardware_destructive_interference_size` directly in public ABI headers (GCC warns `-Winterference-size` because its value can change across `-mtune` flags!).

---

## 3. `<memory_resource>` (`std::pmr`) Arenas, Pools & Allocator Traps

### Pattern 1: Stack-Backed "Wink-Out" Arena (`monotonic_buffer_resource`)
Eliminates heap traffic completely on hot paths while keeping standard STL containers (`std::pmr::vector`, `std::pmr::string`):
```cpp
#include <array>
#include <cstddef>
#include <memory_resource>
#include <span>
#include <string>
#include <string_view>
#include <vector>

[[nodiscard]] std::size_t count_unique_prefixes(std::span<const std::string_view> raw_tokens) {
    // 1. 8 KB stack buffer — zero syscalls, hot in L1 cache!
    alignas(std::max_align_t) std::array<std::byte, 8192> stack_buf;

    // 2. Fallback to heap if >8 KB (pass `std::pmr::null_memory_resource()` instead if
    //    heap overflow MUST throw `std::bad_alloc` in strict real-time code!)
    std::pmr::monotonic_buffer_resource arena{
        stack_buf.data(), stack_buf.size(), std::pmr::new_delete_resource()
    };

    // 3. `uses-allocator` construction propagates `&arena` into every inner `pmr::string`!
    std::pmr::vector<std::pmr::string> normalized{&arena};
    normalized.reserve(raw_tokens.size());
    for (std::string_view tok : raw_tokens) {
        normalized.emplace_back(tok.substr(0, 24)); // Even >22B non-SSO strings allocate in `arena`!
    }

    return normalized.size();
    // 4. Scope exit: `~monotonic_buffer_resource()` reclaims the entire arena in O(1)!
}
```

### Pattern 2: Choosing the Right `std::pmr::memory_resource`

| Resource Type | Thread-Safe? | Individual `deallocate()` Reuses Memory? | Best Use Case |
| :--- | :--- | :--- | :--- |
| **`monotonic_buffer_resource`** | No | **No** (bump pointer only; `release()` resets all) | Per-request, per-frame, or AST/parse-tree lifetimes that die together. |
| **`unsynchronized_pool_resource`** | No | **Yes** (size-segregated free-lists, zero locks) | Single-threaded long-lived graphs, ECS churn, hash-map node recycling. |
| **`synchronized_pool_resource`** | **Yes** | **Yes** | Multi-threaded object pools shared across worker threads. |
| **`null_memory_resource()`** | **Yes** | N/A (`allocate()` always throws `bad_alloc`) | Upstream sentinel behind `monotonic_buffer_resource` to prove zero heap fallback! |

### Over-Aligned SIMD / Cache-Line Allocations (`64`-Byte Alignment)
`std::pmr::memory_resource::allocate(bytes, alignment)` natively accepts power-of-two alignments (`arena.allocate(n * sizeof(float), 64)`), whereas raw `new` uses `::operator new(bytes, std::align_val_t{64})` paired with `::operator delete(ptr, std::align_val_t{64})`.

### Three `std::pmr` Pitfalls to Reject in Code Review
1. **`std::pmr::vector<std::string>` (Wrong inner string type!):** Inner `std::string` uses `std::allocator<char>` and still hits the global heap! Always write **`std::pmr::vector<std::pmr::string>`**.
2. **Cross-arena move assignment (`vec_a = std::move(vec_b)`):** Because `polymorphic_allocator` does *not* propagate on move/copy/swap, moving between two different arenas silently falls back to an **`O(N)` deep copy**. Construct directly in the target arena instead.
3. **Dangling arena reference:** Never store a `std::pmr` container in a class member if its `monotonic_buffer_resource` was a local variable on a caller's stack!

---

## 4. Disciplined Microbenchmarking with Google Benchmark (`Per.6`)

```cpp
#include <benchmark/benchmark.h>
#include <numeric>
#include <vector>

static void BM_VectorAccumulate(benchmark::State& state) {
    const auto n = static_cast<std::size_t>(state.range(0));
    std::vector<double> data(n, 1.25);

    for (auto _ : state) {
        double sum = std::accumulate(data.begin(), data.end(), 0.0);
        benchmark::DoNotOptimize(sum); // Prevents compiler from deleting dead `sum` loop!
        benchmark::ClobberMemory();    // Forces pending memory writes to materialize
    }
    state.SetBytesProcessed(state.iterations() * static_cast<std::int64_t>(n * sizeof(double)));
}
BENCHMARK(BM_VectorAccumulate)->RangeMultiplier(8)->Range(256, 1 << 20);
BENCHMARK_MAIN();
```
- **Always benchmark `Release` / `RelWithDebInfo` (`-O2` / `-O3`), never `-O0` Debug!** Disable CPU frequency scaling boost noise when comparing sub-5% changes, and inspect assembly (`objdump -d -C -M intel` / Compiler Explorer) alongside cache-miss counters (`perf stat -e cycles,instructions,cache-references,cache-misses`).
