---
name: cpp-performance-and-low-level-memory
description: >-
  Guides C++20/23 performance engineering, CPU cache locality, Data-Oriented
  Design (SoA vs AoS, hot/cold struct splitting, flat_map, SBO/SSO), arena and
  pool allocation with <memory_resource> (std::pmr::monotonic_buffer_resource,
  unsynchronized_pool_resource, polymorphic_allocator), strict-aliasing rules
  (-fstrict-aliasing), zero-cost type punning (std::bit_cast, std::memcpy,
  std::as_bytes), explicit object lifetime (std::construct_at, std::launder,
  std::start_lifetime_as), volatile vs std::atomic, and Google Benchmark
  profiling (Per.1-Per.30). Use when optimizing latency/throughput, eliminating
  heap churn with pmr arenas, or writing UB-free binary serialization/memory code.
---

# C++20/23 Performance, Cache Locality, `std::pmr` & Low-Level Memory

Hardware-sympathetic C++ optimization and object-lifetime mechanics distilled from the **C++ Core Guidelines (`Per: Performance`)**, **ISO/IEC 14882 `[basic.life]`, `[basic.lval]` & `<memory_resource>`**, and **Google Benchmark idioms**, verified on Clang 21 (`-std=c++23`).

> **Scope Distinction:** Use **`cpp-performance-and-low-level-memory`** for CPU cache layout (SoA, hot/cold splitting), `<memory_resource>` (`std::pmr`) arenas/pools, strict aliasing, `std::bit_cast`, explicit object lifetime (`std::launder`, `std::construct_at`), and microbenchmarking. Use **`cpp-raii-move-semantics-and-smart-pointers`** for standard RAII ownership; **`cpp-concurrency-atomics-and-coroutines`** for `std::atomic` memory orders and lock-free queues; **`cpp-simd-and-linear-algebra`** for SIMD vectorization/`mdspan`; and **`cpp-embedded-and-realtime`** for bare-metal MMIO and deterministic WCET.

## Performance & Low-Level Memory Rules

### 1. Measure First & Optimize for the Memory Hierarchy (`Per.1`–`Per.7`, `Per.16`–`Per.19`)
- **Never guess (`Per.1`–`Per.6`):** Profile real workloads with hardware counters (`perf stat` on Linux, `xcrun xctrace` / Instruments on macOS, VS Profiler / VTune on Windows) and isolate kernels in **Google Benchmark** using `benchmark::DoNotOptimize(...)` and `benchmark::ClobberMemory()` so `-O3` dead-code elimination does not fake 0 ns loops.
- **Default to contiguous memory (`Per.16`, `Per.19`):** Prefer `std::vector<T>`, `std::array<T, N>`, and sorted `std::vector` / C++23 `std::flat_map` over pointer-chasing `std::list`, `std::map`, or `std::vector<std::unique_ptr<Base>>`. An L1 hit costs ~1 ns (~4 cycles); an LLC miss chasing a random heap node costs ~60–100 ns (~250+ cycles).
- **Split Hot/Cold fields & favor SoA for streaming kernels (`Per.17`, `Per.18`):** Order struct members from largest alignment to smallest to eliminate internal padding, move rarely touched diagnostic/string metadata out of hot structs into a cold side table, and use **Structure-of-Arrays (SoA)** when inner loops stream a subset of fields across thousands of elements.
- **Respect Small Buffer Optimization (SBO/SSO) & `reserve()` (`Per.14`, `Per.15`):** Pre-size vectors with `reserve(n)` before loops. Remember `std::string` (15–22 bytes SSO) and `std::function` (~16–32 bytes SBO) silently heap-allocate once captures or strings exceed inline capacity!

### 2. Arena & Pool Allocation with `<memory_resource>` (`std::pmr`)
- **Stack-backed wink-out arenas:** Back `std::pmr::monotonic_buffer_resource` with a fixed `alignas(std::max_align_t) std::array<std::byte, N>` stack/member buffer for per-frame or per-request scratch work—individual `deallocate()` calls become no-ops and the entire arena reclaims in `O(1)` on scope exit.
- **Propagate `polymorphic_allocator` cleanly:** Declare nested containers as `std::pmr::vector<std::pmr::string> items{&arena};` so `uses-allocator` construction automatically routes every inner string allocation into `arena`.
- **Two deadly `std::pmr` traps:**
  1. **Lifetime inversion:** Never return or store a `std::pmr` container that outlives its backing `monotonic_buffer_resource`!
  2. **Non-propagating move assignment (`O(N)` surprise):** `polymorphic_allocator` defines `propagate_on_container_move_assignment = std::false_type`. Moving `pmr_vec_a = std::move(pmr_vec_b)` across *different* memory resources performs an **`O(N)` element-by-element copy**, not an `O(1)` pointer swap!

### 3. Strict Aliasing & Zero-Cost Type Punning (`std::bit_cast`, `std::memcpy`)
- **Ban pointer-cast and `union` type punning:** Dereferencing `reinterpret_cast<std::uint32_t*>(&my_float)` or reading an inactive `union` member (allowed in C, **Undefined Behavior in ISO C++** `[class.union]`) violates `-fstrict-aliasing` TBAA and silently miscompiles under `-O2`/`-O3`.
- **Use `std::bit_cast<To>(from)` (`<bit>`, C++20):** Compiles to a zero-cost register move (and works in `constexpr`!) while statically enforcing `sizeof(To) == sizeof(From)` and `is_trivially_copyable_v` on both types.
- **Use `std::memcpy` for unaligned wire/network buffers:** Casting a `const std::byte*` packet buffer directly to `const Header*` causes `SIGBUS` or UBSan misaligned-pointer UB if unaligned. `Header h; std::memcpy(&h, buf, sizeof(h));` is 100% UB-free and folds into a single load instruction. Only `char`, `unsigned char`, and `std::byte` (`std::as_bytes` / `std::as_writable_bytes`) may alias arbitrary live objects (`[basic.lval]`).

### 4. Explicit Object Lifetime (`std::construct_at`, `std::launder`, `volatile` Myth)
- **Raw storage lifecycle:** Manage custom slots in `alignas(T) std::byte raw[sizeof(T)]` with `std::construct_at` and `std::destroy_at`. Use `std::launder(reinterpret_cast<T*>(raw))` when accessing a newly constructed object containing `const`/reference members or a new polymorphic type through storage pointers. Guard C++23 `std::start_lifetime_as` with `#if defined(__cpp_lib_start_lifetime_as) && __cpp_lib_start_lifetime_as >= 202207L` (not yet implemented in `AppleClang 21` `libc++`!).
- **`volatile` is NOT atomic:** In ISO C++, `volatile` provides **zero** thread safety, atomicity, or CPU memory barriers (and C++20 deprecated `volatile` compound `+=`/`++`!). Reserve `volatile` strictly for MMIO registers and `sig_atomic_t`; use `std::atomic<T>` or `std::atomic_ref<T>` for concurrency.

## Build & Verification Commands

```sh
# Release + frame-pointers build for accurate CPU sampling & microbenchmarking
clang++ -std=c++23 -O3 -g -fno-omit-frame-pointer -Wall -Wextra -Wpedantic bench.cpp -lbenchmark -o bench

# Verify strict-aliasing & alignment safety under UBSan + ASan
clang++ -std=c++23 -O2 -g -fstrict-aliasing -fsanitize=address,undefined -fno-omit-frame-pointer mem_test.cpp -o mem_test

# Hardware counter & profiler sampling (macOS Instruments CLI / Linux perf)
xcrun xctrace record --template "Time Profiler" --launch -- ./bench   # Linux: perf stat -d ./bench
```

## References
- [Cache Locality, Data-Oriented Design, `std::pmr` Arenas & Benchmarking](./references/cache-locality-pmr-and-arenas.md) — AoS vs. SoA, hot/cold struct splitting, false-sharing alignment, `monotonic_buffer_resource`/pool patterns, and Google Benchmark anti-elision idioms.
- [Strict Aliasing, `std::bit_cast`, Explicit Lifetime & `volatile` Myth](./references/bit-cast-aliasing-and-object-lifetime.md) — UB-free byte punning, unaligned wire decoding, `std::construct_at`/`std::launder`/`std::start_lifetime_as` patterns, and `volatile` vs. `std::atomic_ref`.
