# Canonical Workspace Layout, Pimpl Firewall & GoogleTest

Distilled from **Pitchfork Layout (PFL) conventions**, **C++ Core Guidelines (`SF`, `C.129`)**, **Microsoft Visual Studio C++ Testing Docs (`cpp-overview-msvc-180`)**, and ***Modern C++ From Zero to Professional* (Ch. 45, 48)**.

## 1. Canonical Multi-Target Repository Layout

```text
telemetry/
├── CMakeLists.txt                 # Root build graph, warning/sanitizer INTERFACE targets
├── CMakePresets.json              # Portable Ninja / MSVC / CI configure, build, test presets
├── vcpkg.json                     # Manifest dependencies pinned via builtin-baseline SHA
├── include/
│   └── telemetry/                 # PUBLIC headers ONLY (#include <telemetry/recorder.hpp>)
│       └── recorder.hpp           # Clean API surface; zero internal/vendor header leaks
├── src/                           # PRIVATE library sources, internal headers, or .cppm units
│   ├── recorder_internal.hpp      # Internal helpers (never installed, invisible to consumers)
│   └── recorder.cpp               # #include "telemetry/recorder.hpp" FIRST (SF.5)
├── apps/
│   └── main.cpp                   # Thin CLI entry point (parses args -> calls telemetry::core)
├── tests/
│   ├── CMakeLists.txt             # GoogleTest / CTest test targets
│   └── recorder_test.cpp          # Unit tests linking telemetry::core + GTest::gtest_main
└── benchmarks/
    └── recorder_bench.cpp         # Optional microbenchmarks (guarded by feature option)
```

### Physical Layering Invariants
- **Why `include/<pkg>/` is nested:** Placing public headers under `include/telemetry/` forces every internal and external `#include <telemetry/recorder.hpp>` to be namespace-prefixed, eliminating collisions with common names like `"config.h"`, `"types.hpp"`, or `"version.h"`.
- **Never test via `#include "../src/recorder.cpp"`:** Build core logic into a library target (`telemetry_core`) and link both `telemetry_cli` and `recorder_test` against `telemetry::core` so tests exercise the exact compiled symbols and visibility rules shipped to users.

---

## 2. Compile-Verified Pimpl Firewall (`std::unique_ptr<Impl>`)

Use the **Pointer-to-Implementation (Pimpl)** firewall when:
1. Private data members require heavy platform/SDK headers (`<windows.h>`, `<curl/curl.h>`, `<vulkan/vulkan.h>`) that would slow down every consumer TU or inject macros.
2. You ship a shared library (`.dll` / `.so` / `.dylib`) and need **binary ABI stability** when adding/reordering private fields across minor releases.

### Public Header (`include/telemetry/recorder.hpp`)
```cpp
#ifndef TELEMETRY_RECORDER_HPP
#define TELEMETRY_RECORDER_HPP

#include <cstddef>
#include <memory>
#include <string_view>

namespace telemetry {

class Recorder {
public:
    explicit Recorder(std::string_view channel);

    // CRITICAL: Destructor and move operations MUST be declared here and defined
    // out-of-line in recorder.cpp AFTER `struct Impl` is a complete type!
    ~Recorder();
    Recorder(Recorder&&) noexcept;
    Recorder& operator=(Recorder&&) noexcept;

    // Explicitly delete (or implement deep-copy out-of-line in .cpp) copy operations
    Recorder(const Recorder&) = delete;
    Recorder& operator=(const Recorder&) = delete;

    void record_sample(double value);
    [[nodiscard]] std::size_t sample_count() const noexcept;
    [[nodiscard]] double mean() const noexcept;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace telemetry

#endif // TELEMETRY_RECORDER_HPP
```

### Private Implementation (`src/recorder.cpp`)
```cpp
#include "telemetry/recorder.hpp"

#include <numeric>
#include <string>
#include <vector>

namespace telemetry {

namespace {
// SF.22: Internal helper has internal linkage; invisible to linker outside recorder.cpp
[[nodiscard]] constexpr double clamp_non_negative(double v) noexcept {
    return v < 0.0 ? 0.0 : v;
}
} // namespace

struct Recorder::Impl {
    std::string channel_name;
    std::vector<double> samples;
};

Recorder::Recorder(std::string_view channel)
    : impl_(std::make_unique<Impl>(Impl{std::string{channel}, {}})) {}

// `Recorder::Impl` is now complete, so `std::default_delete<Impl>` compiles cleanly:
Recorder::~Recorder() = default;
Recorder::Recorder(Recorder&&) noexcept = default;
Recorder& Recorder::operator=(Recorder&&) noexcept = default;

void Recorder::record_sample(double value) {
    impl_->samples.push_back(clamp_non_negative(value));
}

std::size_t Recorder::sample_count() const noexcept {
    return impl_->samples.size();
}

double Recorder::mean() const noexcept {
    if (impl_->samples.empty()) {
        return 0.0;
    }
    const double total = std::accumulate(impl_->samples.begin(), impl_->samples.end(), 0.0);
    return total / static_cast<double>(impl_->samples.size());
}

} // namespace telemetry
```

### Why Omitting `~Recorder();` Fails to Compile
If `~Recorder()` or `operator=(Recorder&&)` is omitted (or `= default` inside `.hpp`), the compiler implicitly synthesizes it at the caller's call site where `Recorder::Impl` is still an incomplete forward declaration, triggering:
> `error: invalid application of 'sizeof' to an incomplete type 'telemetry::Recorder::Impl'` inside `std::default_delete<Impl>::operator()`.

*(Note: Never use Pimpl on tiny hot-loop value types like `Vec3` or `OrderHot`—pointer indirection and heap allocation defeat CPU cache locality; see `cpp-performance-and-low-level-memory`.)*

---

## 3. `CTest` & `GoogleTest` (`gtest_discover_tests`) Integration

### `tests/CMakeLists.txt`
```cmake
find_package(GTest CONFIG REQUIRED)
include(GoogleTest)

add_executable(telemetry_tests
  recorder_test.cpp
)

target_link_libraries(telemetry_tests
  PRIVATE
    telemetry::core
    GTest::gtest
    GTest::gtest_main
    project_warnings
    project_sanitizers
)

# Queries compiled test binary at post-build / test time to register each TEST() case in CTest!
gtest_discover_tests(telemetry_tests
  DISCOVERY_MODE PRE_TEST
  PROPERTIES TIMEOUT 30
)
```

### `tests/recorder_test.cpp`
```cpp
#include <telemetry/recorder.hpp>
#include <gtest/gtest.h>
#include <utility>

namespace telemetry {
namespace {

TEST(RecorderTest, ClampsNegativeSamplesAndComputesMean) {
    Recorder rec{"sensor_a"};
    rec.record_sample(-4.0);
    rec.record_sample(10.0);

    EXPECT_EQ(rec.sample_count(), 2u);
    EXPECT_DOUBLE_EQ(rec.mean(), 5.0);
}

TEST(RecorderTest, SupportsNoexceptMoveSemantics) {
    static_assert(std::is_nothrow_move_constructible_v<Recorder>);
    static_assert(std::is_nothrow_move_assignable_v<Recorder>);

    Recorder src{"net_rx"};
    src.record_sample(8.0);
    Recorder dst = std::move(src);
    EXPECT_EQ(dst.sample_count(), 1u);
}

} // namespace
} // namespace telemetry
```

### Key `CTest` & `gtest_discover_tests` Operational Tips
- **`DISCOVERY_MODE PRE_TEST` (CMake `3.18+`):** Defers running `telemetry_tests --gtest_list_tests` from link time to `ctest` invocation time—prevents cross-compiling or Windows DLL `PATH`/sanitizer runtime issues from breaking the build step!
- **Never run bare `ctest` silently in CI:** Always pass `--output-on-failure` (or `"outputOnFailure": true` in `testPresets`) and `-j` parallel jobs (`ctest --preset dev-asan` or `ctest --test-dir build/dev-asan --output-on-failure -j4`).
- **Filter tests cleanly:** Run a subset of suites via `ctest --test-dir build/dev-asan -R "^RecorderTest\\." -V`.
