#!/usr/bin/env bash
# Multi-layer C++20/23 verification runner (macOS Bash 3.2+ & Linux compatible).
# Executes NOLINT hygiene, standalone header checks, Clang Sema/CFG contracts
# (Lifetime Safety, Safe Buffers, Thread Safety, Function Effects, ByteCode
# constexpr), -Xclang -verify negative tests, Clang Static Analyzer (--analyze),
# clang-tidy (with inline memory/lifetime fallback), and hardened ASan/UBSan +
# byte-exact LeakSanitizer (or macOS /usr/bin/leaks --atExit) dynamic execution.

set -euo pipefail

# Auto-discover keg-only Homebrew LLVM (clang++, clang-tidy, llvm-symbolizer) on macOS
for llvm_dir in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin; do
  if [ -d "$llvm_dir" ]; then
    PATH="$llvm_dir:$PATH"
  fi
done
export PATH

if [ -z "${ASAN_SYMBOLIZER_PATH:-}" ] && command -v llvm-symbolizer >/dev/null 2>&1; then
  export ASAN_SYMBOLIZER_PATH="$(command -v llvm-symbolizer)"
fi

MODE="all"
STD="c++23"
BUILD_DIR=""
SAFE_BUFFERS=0
RUN_SANITIZERS=0
RUN_TSAN=0
CXX_BIN="${CXX:-}"

EXTRA_CXXFLAGS=()
TARGETS=()

usage() {
  cat <<'EOF'
Usage: verify_cpp.sh [options] <file_or_dir...>

Options:
  --mode <all|nolint|headers|sema|verify|analyze|tidy>  Select verification gate (default: all)
  --std <c++20|c++23|c++26>                             ISO C++ standard (default: c++23)
  --build-dir <dir>                                     CMake build dir (compile_commands.json / CTest)
  -I, --include-dir <dir>                               Add header search path (repeatable)
  -D <macro[=val]>                                      Add preprocessor definition (repeatable)
  --safe-buffers                                        Enforce -Wunsafe-buffer-usage in Sema gate
  --run                                                 Compile & run .cpp targets with ASan+UBSan+Leak check
  --tsan                                                Also compile & run .cpp targets with ThreadSanitizer
  --cxx <compiler>                                      Override C++ compiler (default: $CXX, LLVM clang++, g++)
  -h, --help                                            Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)
      MODE="$2"; shift 2 ;;
    --std)
      STD="$2"; shift 2 ;;
    --build-dir)
      BUILD_DIR="$2"; shift 2 ;;
    -I|--include-dir)
      EXTRA_CXXFLAGS+=("-I$2"); shift 2 ;;
    -I*)
      EXTRA_CXXFLAGS+=("$1"); shift ;;
    -D)
      EXTRA_CXXFLAGS+=("-D$2"); shift 2 ;;
    -D*)
      EXTRA_CXXFLAGS+=("$1"); shift ;;
    --safe-buffers)
      SAFE_BUFFERS=1; shift ;;
    --run)
      RUN_SANITIZERS=1; shift ;;
    --tsan)
      RUN_TSAN=1; shift ;;
    --cxx)
      CXX_BIN="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift
      while [ $# -gt 0 ]; do TARGETS+=("$1"); shift; done ;;
    -*)
      echo "error: unknown option '$1'" >&2
      usage >&2
      exit 2 ;;
    *)
      TARGETS+=("$1"); shift ;;
  esac
done

if [ "${#TARGETS[@]}" -eq 0 ]; then
  echo "error: provide at least one C++ file or directory to verify." >&2
  usage >&2
  exit 2
fi

if [ -z "$CXX_BIN" ]; then
  if command -v clang++ >/dev/null 2>&1; then
    CXX_BIN="$(command -v clang++)"
  elif command -v g++ >/dev/null 2>&1; then
    CXX_BIN="$(command -v g++)"
  else
    echo "error: neither clang++ nor g++ found in PATH." >&2
    exit 2
  fi
fi

IS_CLANG=0
if printf '#ifdef __clang__\n1\n#endif\n' | "$CXX_BIN" -E -x c++ - 2>/dev/null | grep -q '^1$'; then
  IS_CLANG=1
fi

MACOS_SYSROOT_ARGS=()
if [ "$(uname -s)" = "Darwin" ] && command -v xcrun >/dev/null 2>&1; then
  SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
  if [ -n "$SDK_PATH" ]; then
    MACOS_SYSROOT_ARGS=("-isysroot" "$SDK_PATH")
  fi
fi

STDLIB_HARDEN_DEBUG=()
STDLIB_HARDEN_FAST=()
if printf '#include <version>\n#ifdef _LIBCPP_VERSION\n1\n#endif\n' | "$CXX_BIN" -std="$STD" -E -x c++ - 2>/dev/null | grep -q '^1$'; then
  STDLIB_HARDEN_FAST=("-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST")
  STDLIB_HARDEN_DEBUG=("-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG")
elif printf '#include <version>\n#ifdef __GLIBCXX__\n1\n#endif\n' | "$CXX_BIN" -std="$STD" -E -x c++ - 2>/dev/null | grep -q '^1$'; then
  STDLIB_HARDEN_FAST=("-D_GLIBCXX_ASSERTIONS")
  STDLIB_HARDEN_DEBUG=("-D_GLIBCXX_DEBUG")
fi

probe_flags() {
  printf 'int main() { return 0; }\n' | "$CXX_BIN" -std="$STD" -Werror "$@" -x c++ - -fsyntax-only >/dev/null 2>&1
}

probe_link_flag() {
  local tmp_probe="${TMPDIR:-/tmp}/cpp_probe_$$"
  local ok=1
  if printf 'int main() { return 0; }\n' | "$CXX_BIN" -std="$STD" "$@" -x c++ - -o "$tmp_probe" >/dev/null 2>&1; then
    ok=0
  fi
  rm -rf "$tmp_probe" "${tmp_probe}.dSYM"
  return "$ok"
}

probe_asan_lsan() {
  local tmp_probe="${TMPDIR:-/tmp}/cpp_lsan_probe_$$"
  local ok=1
  if printf 'int main() { return 0; }\n' | "$CXX_BIN" -std="$STD" -fsanitize=address -x c++ - -o "$tmp_probe" >/dev/null 2>&1; then
    if (ASAN_OPTIONS="detect_leaks=1" "$tmp_probe") >/dev/null 2>&1; then
      ok=0
    fi
  fi
  rm -rf "$tmp_probe" "${tmp_probe}.dSYM"
  return "$ok"
}

BASE_WARN=(
  "-std=$STD"
  "-Wall" "-Wextra" "-Wpedantic" "-Werror"
  "-Wconversion" "-Wsign-conversion" "-Wshadow"
  "-Wnon-virtual-dtor" "-Wold-style-cast" "-Woverloaded-virtual"
  "-Wnull-dereference" "-Wformat=2"
)

CLANG_CONTRACT_FLAGS=()
if [ "$IS_CLANG" -eq 1 ]; then
  if probe_flags -flifetime-safety -Wlifetime-safety-permissive; then
    CLANG_CONTRACT_FLAGS+=("-flifetime-safety" "-Wlifetime-safety-permissive")
  elif probe_flags -Xclang -flifetime-safety -Wlifetime-safety-permissive; then
    CLANG_CONTRACT_FLAGS+=("-Xclang" "-flifetime-safety" "-Wlifetime-safety-permissive")
  fi
  for wf in \
    "-Wlifetime-safety-validations" \
    "-Wlifetime-safety-experimental-invalidation" \
    "-Wdangling" \
    "-Wdangling-gsl" \
    "-Wreturn-stack-address" \
    "-Wthread-safety" \
    "-Wthread-safety-negative" \
    "-Wfunction-effects" \
    "-Wperf-constraint-implies-noexcept" \
    "-fexperimental-new-constant-interpreter"; do
    if probe_flags -Werror=unknown-warning-option "$wf"; then
      CLANG_CONTRACT_FLAGS+=("$wf")
    fi
  done
  if [ "$SAFE_BUFFERS" -eq 1 ] && probe_flags -Werror=unknown-warning-option -Wunsafe-buffer-usage; then
    CLANG_CONTRACT_FLAGS+=("-Wunsafe-buffer-usage")
  fi
fi

HEADERS=()
VERIFY_SRCS=()
NORMAL_SRCS=()
ALL_FILES=()

classify_file() {
  local f="$1"
  ALL_FILES+=("$f")
  case "$f" in
    *.verify.cpp|*.verify.cc|*.verify.cxx)
      VERIFY_SRCS+=("$f") ;;
    *.h|*.hpp|*.hh|*.hxx)
      HEADERS+=("$f") ;;
    *.cpp|*.cc|*.cxx)
      NORMAL_SRCS+=("$f") ;;
  esac
}

for target in "${TARGETS[@]}"; do
  if [ -f "$target" ]; then
    classify_file "$target"
  elif [ -d "$target" ]; then
    while IFS= read -r -d '' found; do
      classify_file "$found"
    done < <(find "$target" \
      \( -name .git -o -name 'build*' -o -name 'cmake-build*' -o -name bin -o -name obj -o -name vcpkg_installed -o -name refs -o -name apps -o -name .cache \) -prune \
      -o -type f \( -name '*.h' -o -name '*.hpp' -o -name '*.hh' -o -name '*.hxx' -o -name '*.cpp' -o -name '*.cc' -o -name '*.cxx' \) -print0 | sort -z)
  else
    echo "error: path not found: $target" >&2
    exit 2
  fi
done

has_clang_tidy_config() {
  local dir
  dir="$(cd "$(dirname "$1")" && pwd)"
  while true; do
    if [ -f "$dir/.clang-tidy" ] || [ -f "$dir/_clang-tidy" ]; then
      return 0
    fi
    if [ "$dir" = "/" ]; then
      return 1
    fi
    dir="$(dirname "$dir")"
  done
}

# Default high-signal memory, lifetime & ownership checks when no .clang-tidy file exists
DEFAULT_TIDY_CHECKS="-*,clang-analyzer-*,bugprone-dangling-handle,bugprone-use-after-move,bugprone-unchecked-optional-access,bugprone-sizeof-expression,bugprone-unused-return-value,bugprone-standalone-empty,cppcoreguidelines-owning-memory,cppcoreguidelines-no-malloc,cppcoreguidelines-special-member-functions,cppcoreguidelines-rvalue-reference-param-not-moved,cppcoreguidelines-slicing,misc-uniqueptr-reset-release,performance-move-const-arg"

FAILURES=0
PASSES=0

run_gate() {
  local label="$1"
  shift
  printf '==> %s\n' "$label"
  if "$@"; then
    PASSES=$((PASSES + 1))
  else
    echo "    [FAIL] $label" >&2
    FAILURES=$((FAILURES + 1))
  fi
}

should_run() {
  [ "$MODE" = "all" ] || [ "$MODE" = "$1" ]
}

echo "Compiler: $CXX_BIN (Clang=$IS_CLANG, std=$STD)"
echo "Inputs:   ${#HEADERS[@]} header(s), ${#NORMAL_SRCS[@]} source(s), ${#VERIFY_SRCS[@]} .verify test(s)"

# Gate 1: NOLINT suppression audit
if should_run "nolint" && [ "${#ALL_FILES[@]}" -gt 0 ]; then
  check_nolint() {
    local bad=0
    local f
    for f in "${ALL_FILES[@]}"; do
      if grep -nE 'NOLINT(NEXTLINE|BEGIN)?([[:space:]]*($|//|--)|[[:space:]]*\([[:space:]]*\*[[:space:]]*\)|[[:space:]]*\([a-z0-9_-]+-\*\))' "$f"; then
        echo "    error: bare or wildcard NOLINT in $f (specify exact check ID and rationale)" >&2
        bad=1
      fi
    done
    return "$bad"
  }
  run_gate "Gate 1: NOLINT suppression governance" check_nolint
fi

# Gate 2: Self-contained header check
if should_run "headers" && [ "${#HEADERS[@]}" -gt 0 ]; then
  for h in "${HEADERS[@]}"; do
    run_gate "Gate 2: Standalone header ($h)" \
      "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} \
      ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
      ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
      ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
      -x c++-header -fsyntax-only "$h"
  done
fi

# Gate 3: Strict Sema + CFG contracts + ByteCode constexpr interpreter
if should_run "sema" && [ "${#NORMAL_SRCS[@]}" -gt 0 ]; then
  for src in "${NORMAL_SRCS[@]}"; do
    run_gate "Gate 3: Strict Sema & CFG contracts ($src)" \
      "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} \
      ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
      ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
      ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
      -fsyntax-only "$src"
  done
fi

# Gate 4: Negative compile-fail diagnostic suite (*.verify.cpp)
if should_run "verify" && [ "${#VERIFY_SRCS[@]}" -gt 0 ]; then
  if [ "$IS_CLANG" -eq 1 ]; then
    for vsrc in "${VERIFY_SRCS[@]}"; do
      run_gate "Gate 4: Clang -verify negative contract suite ($vsrc)" \
        "$CXX_BIN" "-std=$STD" \
        ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
        ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
        ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
        -fsyntax-only -Xclang -verify "$vsrc"
    done
  else
    echo "==> Gate 4: Skipped *.verify.cpp (requires clang++ -Xclang -verify)"
  fi
fi

# Gate 5: Clang Static Analyzer path-sensitive symbolic execution
if should_run "analyze" && [ "${#NORMAL_SRCS[@]}" -gt 0 ]; then
  if [ "$IS_CLANG" -eq 1 ]; then
    for src in "${NORMAL_SRCS[@]}"; do
      run_gate "Gate 5: Clang Static Analyzer symbolic execution ($src)" \
        "$CXX_BIN" "-std=$STD" --analyze -Werror -Xanalyzer -analyzer-werror \
        ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
        ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
        -Xanalyzer -analyzer-checker=core,cplusplus,optin.cplusplus,security.ArrayBound,unix \
        -Xanalyzer -analyzer-config -Xanalyzer optin.cplusplus.UninitializedObject:Pedantic=true \
        -Xanalyzer -analyzer-config -Xanalyzer cplusplus.Move:WarnOn=All \
        -Xanalyzer -analyzer-output=text "$src" -o /dev/null
    done
  elif probe_flags -fanalyzer; then
    for src in "${NORMAL_SRCS[@]}"; do
      run_gate "Gate 5: GCC -fanalyzer ($src)" \
        "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -fanalyzer \
        ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} -fsyntax-only "$src"
    done
  fi
fi

# Gate 6: clang-tidy (uses project .clang-tidy if present, else memory/lifetime baseline)
if should_run "tidy" && [ "${#NORMAL_SRCS[@]}" -gt 0 ]; then
  if command -v clang-tidy >/dev/null 2>&1; then
    TIDY_DB_ARGS=()
    if [ -n "$BUILD_DIR" ] && [ -f "$BUILD_DIR/compile_commands.json" ]; then
      TIDY_DB_ARGS+=("-p" "$BUILD_DIR")
    fi
    for src in "${NORMAL_SRCS[@]}"; do
      TIDY_CHECK_ARGS=()
      if ! has_clang_tidy_config "$src"; then
        TIDY_CHECK_ARGS+=("-checks=$DEFAULT_TIDY_CHECKS" "-warnings-as-errors=*")
      fi
      if [ "${#TIDY_DB_ARGS[@]}" -gt 0 ]; then
        run_gate "Gate 6: clang-tidy memory & lifetime checks ($src)" \
          clang-tidy ${TIDY_DB_ARGS[@]+"${TIDY_DB_ARGS[@]}"} \
          ${TIDY_CHECK_ARGS[@]+"${TIDY_CHECK_ARGS[@]}"} "$src"
      else
        run_gate "Gate 6: clang-tidy memory & lifetime checks ($src)" \
          clang-tidy ${TIDY_CHECK_ARGS[@]+"${TIDY_CHECK_ARGS[@]}"} "$src" -- \
          "-std=$STD" ${MACOS_SYSROOT_ARGS[@]+"${MACOS_SYSROOT_ARGS[@]}"} \
          ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
          ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"}
      fi
    done
  elif [ "$MODE" = "tidy" ]; then
    echo "error: clang-tidy not found in PATH." >&2
    FAILURES=$((FAILURES + 1))
  fi
fi

# Gate 7: Dynamic Sanitizer + Byte-Exact Leak Execution (--run / --tsan)
if [ "$RUN_SANITIZERS" -eq 1 ] || [ "$RUN_TSAN" -eq 1 ]; then
  TMP_BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cpp_verify.XXXXXX")"
  trap 'rm -rf "$TMP_BIN_DIR"' EXIT

  SAN_CHECKS="address,undefined"
  for extra_san in "nullability" "implicit-integer-truncation" "implicit-integer-sign-change" "local-bounds" "float-divide-by-zero"; do
    if probe_link_flag "-fsanitize=$SAN_CHECKS,$extra_san"; then
      SAN_CHECKS="$SAN_CHECKS,$extra_san"
    fi
  done

  HAS_NATIVE_LSAN=0
  if [ "$RUN_SANITIZERS" -eq 1 ] && probe_asan_lsan; then
    HAS_NATIVE_LSAN=1
  fi

  MAIN_SRCS=()
  LIB_SRCS=()
  if [ "${#NORMAL_SRCS[@]}" -gt 0 ]; then
    for src in "${NORMAL_SRCS[@]}"; do
      if grep -Eq '^[[:space:]]*(int|auto)[[:space:]]+main[[:space:]]*\(' "$src"; then
        MAIN_SRCS+=("$src")
      else
        LIB_SRCS+=("$src")
      fi
    done
  fi

  idx=0
  if [ "${#MAIN_SRCS[@]}" -gt 0 ]; then
    for src in "${MAIN_SRCS[@]}"; do
      idx=$((idx + 1))
      if [ "$RUN_SANITIZERS" -eq 1 ]; then
        bin_asan="$TMP_BIN_DIR/asan_$idx"
        run_asan_target() {
          local asan_opts="detect_stack_use_after_return=1:strict_string_checks=1:check_initialization_order=1:strict_init_order=1"
          if [ "$HAS_NATIVE_LSAN" -eq 1 ]; then
            asan_opts="$asan_opts:detect_leaks=1"
          fi
          if [ "${#LIB_SRCS[@]}" -gt 0 ]; then
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer -fno-optimize-sibling-calls \
              ${STDLIB_HARDEN_DEBUG[@]+"${STDLIB_HARDEN_DEBUG[@]}"} \
              ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              "-fsanitize=$SAN_CHECKS" "$src" "${LIB_SRCS[@]}" -o "$bin_asan" || \
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer -fno-optimize-sibling-calls \
              ${STDLIB_HARDEN_DEBUG[@]+"${STDLIB_HARDEN_DEBUG[@]}"} \
              ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              "-fsanitize=$SAN_CHECKS" "$src" -o "$bin_asan"
          else
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer -fno-optimize-sibling-calls \
              ${STDLIB_HARDEN_DEBUG[@]+"${STDLIB_HARDEN_DEBUG[@]}"} \
              ${CLANG_CONTRACT_FLAGS[@]+"${CLANG_CONTRACT_FLAGS[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              "-fsanitize=$SAN_CHECKS" "$src" -o "$bin_asan"
          fi
          ASAN_OPTIONS="$asan_opts" UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1" "$bin_asan"
        }
        if [ "$HAS_NATIVE_LSAN" -eq 1 ]; then
          run_gate "Gate 7a: Hardened ASan+UBSan+LSan execution ($src)" run_asan_target
        else
          run_gate "Gate 7a: Hardened ASan+UBSan execution ($src)" run_asan_target
          if [ "$(uname -s)" = "Darwin" ] && [ -x /usr/bin/leaks ]; then
            bin_leaks="$TMP_BIN_DIR/leaks_$idx"
            run_macos_leaks_target() {
              if [ "${#LIB_SRCS[@]}" -gt 0 ]; then
                "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
                  ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
                  ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
                  "$src" "${LIB_SRCS[@]}" -o "$bin_leaks" || \
                "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
                  ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
                  ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
                  "$src" -o "$bin_leaks"
              else
                "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
                  ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
                  ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
                  "$src" -o "$bin_leaks"
              fi
              MallocStackLogging=1 /usr/bin/leaks --atExit -- "$bin_leaks"
            }
            run_gate "Gate 7a-macOS: /usr/bin/leaks --atExit byte-leak check ($src)" run_macos_leaks_target
          fi
        fi
      fi

      if [ "$RUN_TSAN" -eq 1 ]; then
        bin_tsan="$TMP_BIN_DIR/tsan_$idx"
        run_tsan_target() {
          if [ "${#LIB_SRCS[@]}" -gt 0 ]; then
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
              ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              -fsanitize=thread "$src" "${LIB_SRCS[@]}" -o "$bin_tsan" || \
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
              ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              -fsanitize=thread "$src" -o "$bin_tsan"
          else
            "$CXX_BIN" ${BASE_WARN[@]+"${BASE_WARN[@]}"} -O1 -g -fno-omit-frame-pointer \
              ${STDLIB_HARDEN_FAST[@]+"${STDLIB_HARDEN_FAST[@]}"} \
              ${EXTRA_CXXFLAGS[@]+"${EXTRA_CXXFLAGS[@]}"} \
              -fsanitize=thread "$src" -o "$bin_tsan"
          fi
          TSAN_OPTIONS="halt_on_error=1:second_deadlock_stack=1" "$bin_tsan"
        }
        run_gate "Gate 7b: ThreadSanitizer execution ($src)" run_tsan_target
      fi
    done
  fi

  if [ -n "$BUILD_DIR" ] && [ -f "$BUILD_DIR/CTestTestfile.cmake" ] && command -v ctest >/dev/null 2>&1; then
    CTEST_ASAN_OPTS="detect_stack_use_after_return=1:strict_string_checks=1:check_initialization_order=1"
    if [ "$HAS_NATIVE_LSAN" -eq 1 ]; then
      CTEST_ASAN_OPTS="$CTEST_ASAN_OPTS:detect_leaks=1"
    fi
    run_gate "Gate 7c: CTest suite ($BUILD_DIR)" \
      env ASAN_OPTIONS="$CTEST_ASAN_OPTS" \
          UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1" \
          TSAN_OPTIONS="halt_on_error=1:second_deadlock_stack=1" \
      ctest --test-dir "$BUILD_DIR" --output-on-failure
  fi
fi

echo "----------------------------------------"
echo "Verification summary: $PASSES passed, $FAILURES failed."
[ "$FAILURES" -eq 0 ]
