# Modern CMake (`3.28+`), `CMakePresets.json` & `vcpkg` Manifests

Distilled from **CMake `3.28+` / `4.x` manuals (`cmake-buildsystem(7)`, `cmake-presets(7)`)**, **Gakwaya's C++23 Project Templates**, and ***Modern C++ From Zero to Professional* (Ch. 48.6)**.

## 1. Legacy Directory CMake vs. Target-Centric Modern CMake

| Anti-Pattern (Banned) | Target-Centric Replacement (`CMake 3.28+`) | Why Legacy Fails |
| :--- | :--- | :--- |
| `include_directories(include)` | `target_include_directories(lib PUBLIC $<BUILD_INTERFACE:...>)` | Leaks include paths into unrelated sibling/test targets; breaks `install(EXPORT)`. |
| `add_compile_options(-Wall)` | `INTERFACE` target (`project_warnings`) linked `PRIVATE` | Bleeds strict flags (`-Wconversion`, `/W4`) into third-party `FetchContent` subprojects. |
| `add_definitions(-DFOO=1)` | `target_compile_definitions(lib PUBLIC FOO=1)` | Pollutes global command line; loses `PRIVATE` vs. `PUBLIC` transitive control. |
| `link_libraries(pthread)` | `target_link_libraries(lib PRIVATE Threads::Threads)` | Links every subsequent target indiscriminately; breaks static archive link order. |
| `set(CMAKE_CXX_STANDARD 23)` alone | `target_compile_features(lib PUBLIC cxx_std_23)` + `CXX_EXTENSIONS OFF` | Global variable is not exported to downstream `find_package()` consumers. |
| `file(GLOB SRCS "src/*.cpp")` | Explicit source list in `add_library()` / `target_sources()` | Adding/removing files without editing `CMakeLists.txt` leaves stale Ninja graphs in CI. |

### `PRIVATE` vs. `PUBLIC` vs. `INTERFACE` Transitive Matrix

| Keyword | Applies to Target `lib` Itself? | Propagates to Consumers Linking `lib`? | Canonical Use Case |
| :--- | :--- | :--- | :--- |
| **`PRIVATE`** | Yes | **No** | `.cpp` implementation dependencies, internal include dirs, `project_warnings`. |
| **`PUBLIC`** | Yes | **Yes** | Types/headers/macros appearing in `include/<pkg>/*.hpp` or `export module` interfaces. |
| **`INTERFACE`** | **No** | **Yes** | Header-only libraries (`add_library(hdr INTERFACE)`) and reusable compile-flag bundles. |

---

## 2. Production Root `CMakeLists.txt` (`3.28+`)

```cmake
cmake_minimum_required(VERSION 3.28)

# When using vcpkg outside CMakePresets.json, set CMAKE_TOOLCHAIN_FILE BEFORE project()!
project(telemetry
  VERSION 1.2.0
  DESCRIPTION "Low-overhead telemetry engine"
  LANGUAGES CXX
)

include(GNUInstallDirs)
include(CTest) # Defines option BUILD_TESTING (ON by default) and calls enable_testing()

# 1. Internal warning bundle (linked PRIVATE so warnings never leak to downstream consumers)
add_library(project_warnings INTERFACE)
target_compile_options(project_warnings INTERFACE
  $<$<COMPILE_LANG_AND_ID:CXX,Clang,AppleClang,GNU>:
    -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion
    -Wshadow -Wnon-virtual-dtor -Wold-style-cast -Woverloaded-virtual
    -Wnull-dereference -Wformat=2>
  $<$<COMPILE_LANG_AND_ID:CXX,MSVC>:
    /W4 /permissive- /Zc:__cplusplus /Zc:preprocessor /Zc:inline /EHsc /utf-8>
)

# 2. Optional sanitizer bundle toggled by cache option
option(TELEMETRY_ENABLE_SANITIZERS "Enable ASan + UBSan on supported compilers" OFF)
add_library(project_sanitizers INTERFACE)
if(TELEMETRY_ENABLE_SANITIZERS)
  target_compile_options(project_sanitizers INTERFACE
    $<$<COMPILE_LANG_AND_ID:CXX,Clang,AppleClang,GNU>:-fsanitize=address,undefined -fno-omit-frame-pointer>
    $<$<COMPILE_LANG_AND_ID:CXX,MSVC>:/fsanitize=address /Zi>
  )
  target_link_options(project_sanitizers INTERFACE
    $<$<COMPILE_LANG_AND_ID:CXX,Clang,AppleClang,GNU>:-fsanitize=address,undefined>
  )
endif()

# 3. Core library target + namespaced ALIAS
add_library(telemetry_core
  src/recorder.cpp
)
add_library(telemetry::core ALIAS telemetry_core)

target_compile_features(telemetry_core PUBLIC cxx_std_23)
set_target_properties(telemetry_core PROPERTIES
  CXX_EXTENSIONS OFF
  POSITION_INDEPENDENT_CODE ON
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON
)

target_include_directories(telemetry_core
  PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>
  PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_link_libraries(telemetry_core
  PRIVATE
    project_warnings
    project_sanitizers
)

# 4. Thin CLI executable
add_executable(telemetry_cli apps/main.cpp)
target_link_libraries(telemetry_cli PRIVATE telemetry::core project_warnings project_sanitizers)

# 5. Guard tests with PROJECT_IS_TOP_LEVEL + BUILD_TESTING
if(PROJECT_IS_TOP_LEVEL AND BUILD_TESTING)
  add_subdirectory(tests)
endif()
```

---

## 3. Cross-Platform `CMakePresets.json` (`version: 6`)

Keep personal machine paths in `CMakeUserPresets.json` (git-ignored) and commit portable presets in `CMakePresets.json`:

```json
{
  "version": 6,
  "cmakeMinimumRequired": { "major": 3, "minor": 28, "patch": 0 },
  "configurePresets": [
    {
      "name": "base",
      "hidden": true,
      "generator": "Ninja",
      "binaryDir": "${sourceDir}/build/${presetName}",
      "installDir": "${sourceDir}/install/${presetName}",
      "cacheVariables": {
        "CMAKE_EXPORT_COMPILE_COMMANDS": "ON",
        "CMAKE_COLOR_DIAGNOSTICS": "ON"
      }
    },
    {
      "name": "vcpkg-base",
      "hidden": true,
      "toolchainFile": "$env{VCPKG_ROOT}/scripts/buildsystems/vcpkg.cmake"
    },
    {
      "name": "dev-asan",
      "displayName": "Debug + ASan/UBSan (Clang/GCC)",
      "inherits": ["base"],
      "condition": { "type": "notEquals", "lhs": "${hostSystemName}", "rhs": "Windows" },
      "cacheVariables": {
        "CMAKE_BUILD_TYPE": "Debug",
        "TELEMETRY_ENABLE_SANITIZERS": "ON",
        "BUILD_TESTING": "ON"
      }
    },
    {
      "name": "ci-release",
      "displayName": "Release + Warnings-as-Errors",
      "inherits": ["base"],
      "cacheVariables": {
        "CMAKE_BUILD_TYPE": "Release",
        "CMAKE_COMPILE_WARNING_AS_ERROR": "ON"
      }
    },
    {
      "name": "windows-msvc",
      "displayName": "Windows x64 MSVC (cl.exe)",
      "inherits": ["base", "vcpkg-base"],
      "architecture": { "value": "x64", "strategy": "external" },
      "toolset": { "value": "host=x64", "strategy": "external" },
      "condition": { "type": "equals", "lhs": "${hostSystemName}", "rhs": "Windows" },
      "cacheVariables": {
        "CMAKE_CXX_COMPILER": "cl.exe",
        "CMAKE_BUILD_TYPE": "RelWithDebInfo",
        "VCPKG_TARGET_TRIPLET": "x64-windows"
      }
    }
  ],
  "buildPresets": [
    { "name": "dev-asan", "configurePreset": "dev-asan" },
    { "name": "ci-release", "configurePreset": "ci-release" },
    { "name": "windows-msvc", "configurePreset": "windows-msvc" }
  ],
  "testPresets": [
    {
      "name": "dev-asan",
      "configurePreset": "dev-asan",
      "output": { "outputOnFailure": true },
      "execution": { "noTestsAction": "error", "jobs": 4 }
    }
  ]
}
```

---

## 4. `vcpkg.json` Manifest Mode & Dependency Pinning

Never rely on global `vcpkg install <pkg>` state. Place `vcpkg.json` at the repository root with `"builtin-baseline"` pinned to an exact commit SHA from the `microsoft/vcpkg` repository (`git -C "$VCPKG_ROOT" rev-parse HEAD` or `vcpkg x-update-baseline --add-initial-baseline`):

```json
{
  "name": "telemetry",
  "version-semver": "1.2.0",
  "builtin-baseline": "4e08971f3ddc13018ca858a692efe92d3b6b9fce",
  "dependencies": [
    { "name": "fmt", "version>=": "10.2.1" },
    {
      "name": "gtest",
      "host": false
    }
  ],
  "features": {
    "benchmarks": {
      "description": "Build Google Benchmark suites",
      "dependencies": ["benchmark"]
    }
  }
}
```

### Key `vcpkg` + `find_package` Rules
- **Prefer `CONFIG` mode (`find_package(fmt CONFIG REQUIRED)`):** Bypass legacy CMake `Find<Pkg>.cmake` heuristics when consuming `vcpkg` or Conan packages so exact imported targets (`fmt::fmt`, `GTest::gtest_main`) are guaranteed.
- **Avoid `FetchContent` for heavy transitive graphs:** Reserve `FetchContent_Declare(... SYSTEM FIND_PACKAGE_ARGS)` for small leaf dependencies (e.g., `googletest` when offline/no package manager), passing `FIND_PACKAGE_ARGS` (CMake `3.24+`) so system/`vcpkg` packages automatically take precedence without network fetches.
