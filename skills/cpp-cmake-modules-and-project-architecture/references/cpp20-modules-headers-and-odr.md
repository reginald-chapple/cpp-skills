# C++20/23 Modules, Header Hygiene & ODR Rules (`SF`)

Distilled from **C++ Core Guidelines (`SF.1`–`SF.22`)**, **ISO/IEC 14882 `[module]` & `[basic.def.odr]`**, **CMake `cmake-cxxmodules(7)` (`3.28+`)**, and ***Modern C++ From Zero to Professional* (Ch. 3, 39)**, verified against Clang 21 and CMake 4.4.

## 1. Header Hygiene & One-Definition Rule (`SF`) Matrix

| Entity Kind | In `.hpp` Header File | In `.cpp` Implementation File | ODR / Linkage Consequence |
| :--- | :--- | :--- | :--- |
| **Compile-time constant** | `inline constexpr int kMax = 64;` | `constexpr int kLocal = 64;` | Plain `constexpr` at namespace scope in a `.hpp` has internal linkage per TU; `inline constexpr` guarantees a single address across all TUs! |
| **Mutable/runtime global (avoid)** | `extern Counter g_cnt;` (declaration only) | `Counter g_cnt{};` | Putting `Counter g_cnt{};` in `.hpp` violates `SF.2` (multiple-definition linker error). |
| **Small non-template function** | `inline int clamp0(int x) noexcept { ... }` | `namespace { int helper(int x) { ... } }` | Non-`inline` function body in `.hpp` fails at link time when included by 2+ TUs (`SF.2`). |
| **Class `static` data member** | `static inline int instances_ = 0;` (`C++17+`) | *(no out-of-line definition needed for `inline`)* | Eliminates legacy out-of-line `int Foo::instances_ = 0;` boilerplate and `LNK2019` errors. |
| **TU-private helper struct / enum / fn** | **FORBIDDEN** (`SF.21`) | `namespace { struct Entry { ... }; }` (`SF.22`) | C `static` cannot apply to `struct`/`class`/templates; unnamed `namespace` gives **internal linkage** to types *and* functions in `.cpp`! |
| **`using namespace ...;`** | **FORBIDDEN at global scope** (`SF.7`) | Allowed inside `.cpp` or function scope (`SF.6`) | Global `using namespace std;` in `.hpp` hijacks overload resolution (`std::copy`, `std::byte`, `std::data`) in every downstream file. |

### Include Order Discipline (`SF.4`, `SF.5`, `SF.12`, `SF.13`)
Order `#include` groups in every `.cpp` file from **most specific to most general**, separated by blank lines so missing headers fail immediately in the culprit module:
1. **The `.cpp` file's own interface header first (`SF.5`):** `#include "telemetry/recorder.hpp"`
2. **Same-project headers:** `#include <telemetry/clock.hpp>` (forward slashes `/` only, exact case `SF.13`)
3. **Third-party library headers:** `#include <fmt/core.h>`
4. **C++ Standard Library headers (`SF.10`):** `#include <cstdint>`, `#include <string_view>`, `#include <vector>`

---

## 2. C++20/23 Named Modules: Anatomy & Unit Types

### Exact Ordering Inside a Module Unit
```cpp
// 1. Global Module Fragment (OPTIONAL — MUST come first if legacy #includes are needed!)
module;
#include <cmath>     // Preprocessor macros stay confined here; NEVER leaked to importers
#include <cstdint>

// 2. Module Purview Starts Here (`export module` or `module`)
export module pkg.geometry;

// 3. Module Imports (MUST appear at top of purview before any declarations!)
export import :types; // Re-exports interface partition `pkg.geometry:types`

// 4. Declarations in Module Purview
namespace pkg {
export [[nodiscard]] double length(Vec2 v) noexcept; // Visible + reachable to importers

// Non-exported entities in module purview have MODULE LINKAGE (visible inside `pkg.geometry`
// units, invisible to external `import pkg.geometry;` consumers).
constexpr double kEpsilon = 1e-12;
} // namespace pkg
```

### The Four Module Unit Roles & Critical ISO Rules

| Unit Role | Opening Declaration | Exported? | Crucial ISO C++20 / Clang / MSVC Rule |
| :--- | :--- | :--- | :--- |
| **Primary Module Interface** | `export module M;` | Yes (via `export`) | Exactly **one** primary interface unit per named module `M`. |
| **Module Interface Partition** | `export module M:part;` | Must be re-exported | Primary interface **must** write `export import :part;` (`[module.unit]/3`). |
| **Internal Partition** | `module M:detail;` | **No** | Import (`import :detail;`) inside `.cpp` `module M;` implementation units—**not** inside `export module M;` (Clang warns `-Wimport-implementation-partition-unit-in-interface-unit`). |
| **Module Implementation Unit** | `module M;` | **No** | Implicitly imports `M`; compiles independently without invalidating `M`'s BMI when edited! |

### Single-File Private Module Fragment (`module :private;`) Trap
```cpp
module;
#include <cstdint>
#include <string_view>
export module pkg.hash;

namespace pkg {
export [[nodiscard]] std::uint64_t fnv1a_64(std::string_view sv) noexcept;
} // namespace pkg

module :private; // [module.private.frag]/1: ONLY valid if this is the SOLE unit of `pkg.hash`!
std::uint64_t pkg::fnv1a_64(std::string_view sv) noexcept {
    std::uint64_t h = 14695981039346656037ull;
    for (unsigned char c : sv) {
        h ^= c;
        h *= 1099511628211ull;
    }
    return h;
}
```
- **IFNDR Trap:** Under ISO C++20 `[module.private.frag]/1`, a module containing `module :private;` **must be the only module unit of that module**. Never combine `module :private;` with partitions (`:part`) or separate `module pkg.hash;` `.cpp` files!

---

## 3. Multi-File Module Blueprint + CMake `3.28+` `FILE_SET CXX_MODULES`

```cpp
// src/geometry-types.cppm — Interface partition
export module pkg.geometry:types;
namespace pkg {
export struct Vec2 { double x{}; double y{}; };
} // namespace pkg

// src/geometry-detail.cppm — Internal partition (not exported)
module;
#include <cmath>
module pkg.geometry:detail;
import :types;
namespace pkg::detail {
[[nodiscard]] double norm_sq(Vec2 v) noexcept { return std::fma(v.x, v.x, v.y * v.y); }
} // namespace pkg::detail

// src/geometry.cppm — Primary module interface
export module pkg.geometry;
export import :types;
namespace pkg {
export [[nodiscard]] double length(Vec2 v) noexcept;
} // namespace pkg

// src/geometry_impl.cpp — Module implementation unit (NOT in FILE_SET CXX_MODULES!)
module;
#include <cmath>
module pkg.geometry;
import :detail;
double pkg::length(pkg::Vec2 v) noexcept {
    return std::sqrt(pkg::detail::norm_sq(v));
}
```

### CMake `3.28+` Configuration (Requires `Ninja >= 1.11` or VS `17.4+`)
```cmake
cmake_minimum_required(VERSION 3.28)
project(GeometryMod VERSION 1.0.0 LANGUAGES CXX)

add_library(pkg_geometry)
target_compile_features(pkg_geometry PUBLIC cxx_std_23)
set_target_properties(pkg_geometry PROPERTIES CXX_EXTENSIONS OFF)

# Put ALL units producing a BMI (primary interface + interface/internal partitions) in CXX_MODULES.
# Put pure `module pkg.geometry;` implementation `.cpp` files in ordinary PRIVATE sources!
target_sources(pkg_geometry
  PUBLIC
    FILE_SET CXX_MODULES FILES
      src/geometry.cppm
      src/geometry-types.cppm
  PRIVATE
    FILE_SET internal_parts TYPE CXX_MODULES FILES
      src/geometry-detail.cppm
  PRIVATE
    src/geometry_impl.cpp
)

add_executable(geo_app apps/main.cpp)
target_link_libraries(geo_app PRIVATE pkg_geometry)
```

---

## 4. Real-World Toolchain Support & macOS `AppleClang` Gotcha

CMake builds C++20 modules by running a `P1689R5` dependency scanner during the build phase to dynamically topologically sort BMI (`.pcm` / `.ifc` / `.gcm`) generation (`cmake-cxxmodules(7)`):

| Toolchain | Minimum Version for CMake `CXX_MODULES` | Scanner Mechanism & Platform Notes |
| :--- | :--- | :--- |
| **LLVM Clang** | Clang `16.0+` (`18.1.2+` for `import std;`) | Uses `clang-scan-deps` (`clang-cl 19.1+` supported in CMake `4.4+` with Ninja). |
| **MSVC (`cl.exe`)** | Toolset `14.34+` (VS 2022 `17.4+`; `17.6+` for `import std;`) | Uses `cl /scanDependencies`; recognizes `.ixx` and `.cppm`. |
| **GCC (`g++`)** | GCC `14+` (`15+` for `import std;`) | Native P1689 scanning via `-fdeps-format=p1689r5`. |
| **Xcode `AppleClang`** | **Unsupported in CMake (`<= 21.0`)!** | **Fails at CMake Generate!** Xcode omits `clang-scan-deps` and defaults to `-fno-cxx-modules`. |

### Fixing the macOS `AppleClang` CMake Error
Running `cmake -G Ninja` on macOS with `/usr/bin/clang++` (`AppleClang 21.0`) produces:
> `CMake Error: The target named "pkg_geometry" has C++ sources that may use modules, but the compiler does not provide a way to discover the import graph dependencies.`

- **Fix on macOS for CMake module builds:** Install upstream Homebrew LLVM (`brew install llvm ninja`) so `clang-scan-deps` is alongside `clang++`, and configure with:
  ```sh
  cmake -S . -B build -G Ninja \
    -DCMAKE_CXX_COMPILER="/opt/homebrew/opt/llvm/bin/clang++"
  ```
- **Direct CLI module precompilation on `AppleClang` (sandbox/ad-hoc tests only):** Pass `-Xclang -fcxx-modules -x c++-module --precompile file.cppm -o pkg.pcm` and consume via `-fmodule-file=pkg=pkg.pcm`.
