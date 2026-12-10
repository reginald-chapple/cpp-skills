#!/usr/bin/env bash
# run_concurrency_sanitizers.sh — macOS Bash 3.2-compatible multi-pass concurrency verifier
# Runs: (1) Clang Thread Safety Analysis, (2) ASan+UBSan, (3) TSan, (4) optional macOS leaks --atExit.
# Usage: run_concurrency_sanitizers.sh [--leaks] [--cxx clang++] <file.cpp> [-- extra compiler flags...]
set -euo pipefail

CXX_BIN="${CXX:-clang++}"
RUN_LEAKS=0
SRC=""
EXTRA_FLAGS=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --leaks) RUN_LEAKS=1; shift ;;
    --cxx) CXX_BIN="$2"; shift 2 ;;
    --) shift; EXTRA_FLAGS="$*"; break ;;
    -h|--help)
      echo "Usage: $0 [--leaks] [--cxx clang++] <file.cpp> [-- extra flags]"
      exit 0
      ;;
    *)
      if [ -z "$SRC" ]; then SRC="$1"; shift
      else EXTRA_FLAGS="${EXTRA_FLAGS} $1"; shift
      fi
      ;;
  esac
done

if [ -z "$SRC" ] || [ ! -f "$SRC" ]; then
  echo "error: source file required" >&2
  exit 2
fi

TMPDIR_WORK="$(mktemp -d "${TMPDIR:-/tmp}/conc_verify.XXXXXX")"
trap 'rm -rf "$TMPDIR_WORK"' EXIT

COMMON_FLAGS="-std=c++23 -O1 -g -Wall -Wextra -Wpedantic -Werror"

echo "==> [1/3] Clang Thread Safety Analysis & Dangling Check ($CXX_BIN)"
# shellcheck disable=SC2086
"$CXX_BIN" $COMMON_FLAGS -fsyntax-only -Wthread-safety -Wthread-safety-beta -Wdangling $EXTRA_FLAGS "$SRC"

echo "==> [2/3] AddressSanitizer + UndefinedBehaviorSanitizer"
# shellcheck disable=SC2086
"$CXX_BIN" $COMMON_FLAGS -fno-omit-frame-pointer -fsanitize=address,undefined $EXTRA_FLAGS "$SRC" -o "$TMPDIR_WORK/bin_asan"
ASAN_OPTIONS="quarantine_size_mb=64:detect_stack_use_after_return=1:strict_string_checks=1" "$TMPDIR_WORK/bin_asan"

echo "==> [3/3] ThreadSanitizer"
# shellcheck disable=SC2086
"$CXX_BIN" $COMMON_FLAGS -fsanitize=thread $EXTRA_FLAGS "$SRC" -o "$TMPDIR_WORK/bin_tsan"
TSAN_OPTIONS="halt_on_error=1 history_size=7" "$TMPDIR_WORK/bin_tsan"

if [ "$RUN_LEAKS" -eq 1 ] && [ "$(uname -s)" = "Darwin" ] && [ -x /usr/bin/leaks ]; then
  echo "==> [4/4] macOS /usr/bin/leaks --atExit"
  # shellcheck disable=SC2086
  "$CXX_BIN" $COMMON_FLAGS $EXTRA_FLAGS "$SRC" -o "$TMPDIR_WORK/bin_leaks"
  MallocStackLogging=1 /usr/bin/leaks --atExit -- "$TMPDIR_WORK/bin_leaks"
fi

echo "PASS: all concurrency sanitizer passes succeeded for $SRC"
