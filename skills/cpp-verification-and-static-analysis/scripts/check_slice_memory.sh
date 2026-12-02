#!/usr/bin/env bash
# Unified End-of-Slice Memory Leak & Safety Checker for ISO C++20/23,
# Cross-Platform .NET 8/10+ ([LibraryImport] / SafeHandle / NativeAOT), and
# Windows MSVC v180 C++/CLI (/clr).
#
# Designed to be run both manually at the end of every vertical slice AND
# automatically by the Antigravity `Stop` lifecycle hook (.agents/hooks.json)
# so a slice cannot be marked complete with leaks or memory-safety hazards.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIFY_CPP="$SCRIPT_DIR/verify_cpp.sh"

for extra_bin in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin "$HOME/.dotnet/tools" /usr/local/share/dotnet; do
  if [ -d "$extra_bin" ]; then
    PATH="$extra_bin:$PATH"
  fi
done
export PATH

CHANGED_ONLY=0
USE_STAMP_CACHE=0
WORKSPACE=""
STAMP_FILE=""
STD="c++23"
BUILD_DIR=""
CXX_BIN="${CXX:-}"
EXTRA_ARGS=()
TARGETS=()

usage() {
  cat <<'EOF'
Usage: check_slice_memory.sh [options] [file_or_dir...]

Options:
  --changed             Check git-modified / untracked C++, C++/CLI & C# slice files
  --workspace <dir>     Workspace root (default: git root or current directory)
  --stamp-file <path>   Pass-stamp file path (default: <workspace>/.cache/slice_memory_check.stamp)
  --use-stamp           Skip re-execution if <stamp-file> already matches current SHA-256 fingerprint
  --std <c++20|c++23>   C++ standard forwarded to verify_cpp.sh (default: c++23)
  --build-dir <dir>     CMake build directory forwarded to verify_cpp.sh / CTest
  --cxx <compiler>      C++ compiler override forwarded to verify_cpp.sh
  -I <dir> / -D <def>   Header search path / macro forwarded to verify_cpp.sh
  -h, --help            Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --changed)
      CHANGED_ONLY=1; shift ;;
    --workspace)
      WORKSPACE="$2"; shift 2 ;;
    --stamp-file)
      STAMP_FILE="$2"; shift 2 ;;
    --use-stamp)
      USE_STAMP_CACHE=1; shift ;;
    --std)
      STD="$2"; shift 2 ;;
    --build-dir)
      BUILD_DIR="$2"; shift 2 ;;
    --cxx)
      CXX_BIN="$2"; shift 2 ;;
    -I|--include-dir)
      EXTRA_ARGS+=("-I$2"); shift 2 ;;
    -I*|-D*)
      EXTRA_ARGS+=("$1"); shift ;;
    -D)
      EXTRA_ARGS+=("-D$2"); shift 2 ;;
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

if [ -z "$WORKSPACE" ]; then
  if git rev-parse --show-toplevel >/dev/null 2>&1; then
    WORKSPACE="$(git rev-parse --show-toplevel)"
  else
    WORKSPACE="$(pwd)"
  fi
fi
WORKSPACE="$(cd "$WORKSPACE" && pwd)"

if [ -z "$STAMP_FILE" ]; then
  STAMP_FILE="$WORKSPACE/.cache/slice_memory_check.stamp"
fi

# Collect candidate files (either git --changed or explicit paths)
CANDIDATES_FILE="$(mktemp "${TMPDIR:-/tmp}/slice_candidates.XXXXXX")"
PARTITION_JSON="$(mktemp "${TMPDIR:-/tmp}/slice_partition.XXXXXX")"
trap 'rm -f "$CANDIDATES_FILE" "$PARTITION_JSON"' EXIT

if [ "$CHANGED_ONLY" -eq 1 ] && [ "${#TARGETS[@]}" -eq 0 ]; then
  if git -C "$WORKSPACE" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    {
      git -C "$WORKSPACE" diff --name-only --diff-filter=ACMRTUXB HEAD 2>/dev/null || true
      git -C "$WORKSPACE" diff --cached --name-only --diff-filter=ACMRTUXB 2>/dev/null || true
      git -C "$WORKSPACE" ls-files --others --exclude-standard 2>/dev/null || true
    } | sed '/^$/d' | sort -u | while IFS= read -r rel; do
      full="$WORKSPACE/$rel"
      if [ -f "$full" ]; then
        printf '%s\n' "$full"
      fi
    done > "$CANDIDATES_FILE"
  fi
else
  if [ "${#TARGETS[@]}" -eq 0 ]; then
    echo "error: specify <file_or_dir...> or pass --changed." >&2
    usage >&2
    exit 2
  fi
  for t in "${TARGETS[@]}"; do
    if [ -f "$t" ]; then
      printf '%s/%s\n' "$(cd "$(dirname "$t")" && pwd)" "$(basename "$t")" >> "$CANDIDATES_FILE"
    elif [ -d "$t" ]; then
      t_abs="$(cd "$t" && pwd)"
      find "$t_abs" \
        \( -name .git -o -name 'build*' -o -name 'cmake-build*' -o -name bin -o -name obj -o -name vcpkg_installed -o -name refs -o -name apps -o -name .cache -o -name .agents \) -prune \
        -o -type f \( -name '*.h' -o -name '*.hpp' -o -name '*.hh' -o -name '*.hxx' -o -name '*.cpp' -o -name '*.cc' -o -name '*.cxx' -o -name '*.cs' -o -name '*.csproj' \) -print >> "$CANDIDATES_FILE"
    else
      echo "error: path not found: $t" >&2
      exit 2
    fi
  done
  sort -u "$CANDIDATES_FILE" -o "$CANDIDATES_FILE"
fi

# Run Python 3 classifier, SHA-256 fingerprinter & static interop/lifetime hazard scanner
python3 - "$WORKSPACE" "$CANDIDATES_FILE" "$PARTITION_JSON" <<'PY'
import hashlib
import json
import os
import re
import sys

workspace, cand_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
EXCLUDED_SEGMENTS = {".git", "refs", "apps", "bin", "obj", "vcpkg_installed", ".cache", ".agents"}
CODE_EXTS = {".h", ".hpp", ".hh", ".hxx", ".cpp", ".cc", ".cxx", ".cs", ".csproj"}

with open(cand_path, "r", encoding="utf-8") as fh:
    raw_files = [line.strip() for line in fh if line.strip()]

slice_files = []
for f in raw_files:
    rel = os.path.relpath(f, workspace)
    parts = set(rel.split(os.sep))
    if parts & EXCLUDED_SEGMENTS or any(p.startswith(("build", "cmake-build")) for p in parts):
        continue
    _, ext = os.path.splitext(f)
    if ext.lower() in CODE_EXTS and os.path.isfile(f):
        slice_files.append(os.path.abspath(f))

slice_files = sorted(set(slice_files))

# Also include sibling .csproj or header directories when a .cs / .cpp inside a slice changed
cs_projects = set()
include_dirs = set()
for f in list(slice_files):
    ext = os.path.splitext(f)[1].lower()
    d = os.path.dirname(f)
    if ext == ".csproj":
        cs_projects.add(f)
    elif ext == ".cs":
        cur = d
        while cur.startswith(workspace):
            found_proj = [os.path.join(cur, x) for x in os.listdir(cur) if x.endswith(".csproj")]
            if found_proj:
                for p in found_proj:
                    cs_projects.add(os.path.abspath(p))
                break
            parent = os.path.dirname(cur)
            if parent == cur:
                break
            cur = parent
    elif ext in {".h", ".hpp", ".hh", ".hxx", ".cpp", ".cc", ".cxx"}:
        include_dirs.add(d)
        parent_inc = os.path.join(os.path.dirname(d), "include")
        local_inc = os.path.join(d, "include")
        for inc in (local_inc, parent_inc):
            if os.path.isdir(inc):
                include_dirs.add(os.path.abspath(inc))

all_hashed = sorted(set(slice_files) | cs_projects)
hasher = hashlib.sha256()
for path in all_hashed:
    hasher.update(path.encode("utf-8") + b"\0")
    with open(path, "rb") as bf:
        hasher.update(hashlib.sha256(bf.read()).digest())
fingerprint = hasher.hexdigest() if all_hashed else ""

iso_cpp_files = []
clr_cpp_files = []
cs_files = []
hazards = []

CLR_RE = re.compile(r"(?:\b(?:public|private|internal)?\s*ref\s+(?:class|struct)\b|\bgcnew\b|\bcli::pin_ptr\b|\bmsclr::|^\s*#using\s*<)", re.M)
COMMENT_BLOCK_RE = re.compile(r"/\*.*?\*/", re.S)
COMMENT_LINE_RE = re.compile(r"//[^\n]*")

def strip_comments(src: str) -> str:
    s = COMMENT_BLOCK_RE.sub(lambda m: "\n" * m.group(0).count("\n"), src)
    return COMMENT_LINE_RE.sub("", s)

def extract_brace_body(text: str, open_brace_idx: int) -> str:
    depth = 0
    for i in range(open_brace_idx, len(text)):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[open_brace_idx:i + 1]
    return text[open_brace_idx:]

for f in slice_files:
    ext = os.path.splitext(f)[1].lower()
    with open(f, "r", encoding="utf-8", errors="replace") as tf:
        raw = tf.read()
    clean = strip_comments(raw)

    if ext in {".h", ".hpp", ".hh", ".hxx", ".cpp", ".cc", ".cxx"}:
        if CLR_RE.search(clean):
            clr_cpp_files.append(f)
            # Static C++/CLI (/clr) memory-safety checks (MSVC v180)
            if re.search(r"/clr:(?:pure|safe)\b", raw):
                hazards.append(f"{f}: [BLOCKER][C++/CLI] /clr:pure and /clr:safe are removed in MSVC v180; use /clr:netcore or [LibraryImport].")
            if re.search(r"\b__ptr32\b", clean):
                hazards.append(f"{f}: [BLOCKER][MSVC] __ptr32 truncates 64-bit heap addresses above 4 GB (cpp-cpp-msvc-180 p.145).")
            for m in re.finditer(r"\bref\s+(?:class|struct)\s+([A-Za-z_]\w*)[^{]*\{", clean):
                cls_name = m.group(1)
                cls_body = extract_brace_body(clean, m.end() - 1)
                has_dtor = re.search(rf"~\s*{re.escape(cls_name)}\s*\(", cls_body) is not None
                has_fin = re.search(rf"!\s*{re.escape(cls_name)}\s*\(", cls_body) is not None
                if has_dtor and not has_fin:
                    hazards.append(f"{f}: [BLOCKER][C++/CLI] ref class '{cls_name}' defines ~{cls_name}() (Dispose) without !{cls_name}() (Finalizer), leaking native C++ memory when C# callers omit `using`.")
        else:
            iso_cpp_files.append(f)
            if re.search(r"\b__ptr32\b", clean):
                hazards.append(f"{f}: [BLOCKER][MSVC] __ptr32 truncates 64-bit addresses above 4 GB (cpp-cpp-msvc-180 p.145).")
            if re.search(r"#\s*include\s*[<\"][^>\"]*Eigen/", clean):
                for idx, line in enumerate(clean.splitlines(), 1):
                    if re.search(r"\bauto\s+[A-Za-z_]\w*\s*=\s*[^;]*[\*\+\-][^;]*;", line) and ".eval()" not in line:
                        hazards.append(f"{f}:{idx}: [HIGH][Eigen] Potential `auto` lazy expression-template dangling proxy; materialize concrete Matrix/Vector type or call `.eval()`.")
    elif ext == ".cs":
        cs_files.append(f)
        has_interop = bool(re.search(r"\b(?:LibraryImport|DllImport|UnmanagedCallersOnly)\b", clean))
        if has_interop or re.search(r"\b(?:IntPtr|nint)\b", clean):
            # 1. Raw IntPtr/nint field + Finalizer ~ClassName() inside the SAME class without SafeHandle
            for m in re.finditer(r"\bclass\s+([A-Za-z_]\w*)\s*(?::\s*([^{]+))?\{", clean):
                cls_name, bases = m.group(1), (m.group(2) or "")
                cls_body = extract_brace_body(clean, m.end() - 1)
                if "SafeHandle" not in bases and re.search(rf"~\s*{re.escape(cls_name)}\s*\(", cls_body):
                    if re.search(r"\b(?:IntPtr|nint)\s+[A-Za-z_]\w*\s*(?:;|=|\{)", cls_body):
                        hazards.append(
                            f"{f}: [BLOCKER][.NET Interop] Class '{cls_name}' pairs raw IntPtr/nint field with finalizer ~{cls_name}() instead of SafeHandleZeroOrMinusOneIsInvalid (risks concurrent JIT finalization UAF mid-P/Invoke)."
                        )
            # 2. [UnmanagedCallersOnly] without try/catch exception firewall
            for m in re.finditer(r"\[UnmanagedCallersOnly[^\]]*\]\s*(?:public|private|internal|static|unsafe|\s)+[^\(\{]+\([^\)]*\)\s*\{", clean):
                fn_body = extract_brace_body(clean, m.end() - 1)
                if not re.search(r"\btry\b", fn_body):
                    line_no = clean[:m.start()].count("\n") + 1
                    hazards.append(
                        f"{f}:{line_no}: [BLOCKER][.NET Interop] [UnmanagedCallersOnly] callback lacks a `try/catch` firewall (unhandled managed exceptions across native callbacks fail-fast/corrupt native stack)."
                    )
            # 3. [DllImport] bare `bool` without MarshalAs(UnmanagedType.U1)
            for m in re.finditer(r"\[DllImport[^\]]*\]\s*([^\n;]+;)", clean):
                sig = m.group(1)
                if re.search(r"\bbool\b", sig) and "UnmanagedType.U1" not in sig and "UnmanagedType.I1" not in sig:
                    line_no = clean[:m.start()].count("\n") + 1
                    hazards.append(
                        f"{f}:{line_no}: [HIGH][.NET Interop] [DllImport] uses bare `bool` (marshals as 4-byte Win32 BOOL vs. 1-byte C++ bool/uint8_t); migrate to [LibraryImport] with `byte` or `[MarshalAs(UnmanagedType.U1)]`."
                    )
            # 4. Cross-heap FreeHGlobal / FreeCoTaskMem warning unless explicitly justified
            for idx, raw_line in enumerate(raw.splitlines(), 1):
                if re.search(r"\bMarshal\.Free(?:HGlobal|CoTaskMem)\s*\(", raw_line) and "ALLOW_MARSHAL_FREE" not in raw_line:
                    if not re.search(r"\bMarshal\.Alloc(?:HGlobal|CoTaskMem)\b", clean):
                        hazards.append(
                            f"{f}:{idx}: [HIGH][.NET Interop] Marshal.FreeHGlobal/FreeCoTaskMem called without matching Marshal.Alloc* in file; never free C++ `new`/`malloc` memory on the Marshal heap (expose a paired `extern \"C\"` destroy function)."
                        )

result = {
    "fingerprint": fingerprint,
    "all_files": all_hashed,
    "iso_cpp_files": iso_cpp_files,
    "clr_cpp_files": clr_cpp_files,
    "cs_files": cs_files,
    "cs_projects": sorted(cs_projects),
    "include_dirs": sorted(include_dirs),
    "hazards": hazards,
}
with open(out_path, "w", encoding="utf-8") as out_f:
    json.dump(result, out_f, indent=2)
PY

FINGERPRINT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["fingerprint"])' "$PARTITION_JSON")"

if [ -z "$FINGERPRINT" ]; then
  echo "Slice Memory Checker: No C++, C++/CLI, or C# slice files to check."
  exit 0
fi

if [ "$USE_STAMP_CACHE" -eq 1 ] && [ -f "$STAMP_FILE" ]; then
  RECORDED_HASH="$(head -n 1 "$STAMP_FILE" 2>/dev/null | awk '{print $1}' || true)"
  if [ "$RECORDED_HASH" = "$FINGERPRINT" ]; then
    echo "Slice Memory Checker: Cached PASS verified ($FINGERPRINT)."
    exit 0
  fi
fi

echo "========================================================"
echo "Slice Memory & Safety Checker (SHA256: ${FINGERPRINT:0:16}...)"
echo "========================================================"

STAGE_FAILURES=0

# Stage 1: Static Interop, C++/CLI & Math-View Hazard Audit
echo "==> Stage 1: Static C++/CLI, MSVC v180, Eigen & .NET Interop Boundary Audit"
if python3 - "$PARTITION_JSON" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
print(f"    Audited: {len(data['iso_cpp_files'])} ISO C++ file(s), {len(data['clr_cpp_files'])} C++/CLI file(s), {len(data['cs_files'])} C# file(s), {len(data['cs_projects'])} .csproj(s)")
if data["hazards"]:
    for h in data["hazards"]:
        print("    " + h, file=sys.stderr)
    sys.exit(1)
PY
then
  echo "    [PASS] Stage 1 clean."
else
  echo "    [FAIL] Stage 1 reported memory/ABI boundary hazards." >&2
  STAGE_FAILURES=$((STAGE_FAILURES + 1))
fi

# Stage 2: ISO C++20/23 Multi-Layer Static + Sanitizer + Leak Verification
ISO_COUNT="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["iso_cpp_files"]))' "$PARTITION_JSON")"
if [ "$ISO_COUNT" -gt 0 ]; then
  echo "==> Stage 2: ISO C++23 Static Analyzer, Lifetime, clang-tidy & ASan/UBSan/Leak Gate"
  CPP_CMD=("$VERIFY_CPP" "--std" "$STD" "--safe-buffers" "--run")
  if [ -n "$BUILD_DIR" ]; then
    CPP_CMD+=("--build-dir" "$BUILD_DIR")
  fi
  if [ -n "$CXX_BIN" ]; then
    CPP_CMD+=("--cxx" "$CXX_BIN")
  fi
  while IFS= read -r inc_dir; do
    [ -n "$inc_dir" ] && CPP_CMD+=("-I$inc_dir")
  done < <(python3 -c 'import json,sys; [print(d) for d in json.load(open(sys.argv[1]))["include_dirs"]]' "$PARTITION_JSON")
  if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then
    CPP_CMD+=("${EXTRA_ARGS[@]}")
  fi
  CPP_CMD+=("--")
  while IFS= read -r cpp_file; do
    [ -n "$cpp_file" ] && CPP_CMD+=("$cpp_file")
  done < <(python3 -c 'import json,sys; [print(f) for f in json.load(open(sys.argv[1]))["iso_cpp_files"]]' "$PARTITION_JSON")

  if "${CPP_CMD[@]}"; then
    echo "    [PASS] Stage 2 ISO C++23 verification clean."
  else
    echo "    [FAIL] Stage 2 ISO C++23 verification failed." >&2
    STAGE_FAILURES=$((STAGE_FAILURES + 1))
  fi
fi

# Stage 3: .NET 8/10+ Build & Interop Zero-Leak Execution Gate (`dotnet test` / `dotnet build`)
CSPROJ_COUNT="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["cs_projects"]))' "$PARTITION_JSON")"
if [ "$CSPROJ_COUNT" -gt 0 ]; then
  echo "==> Stage 3: .NET Native Interop Build & Zero-Leak Test Gate"
  if ! command -v dotnet >/dev/null 2>&1; then
    echo "    [FAIL] Stage 3 requires 'dotnet' CLI in PATH to verify .csproj targets." >&2
    STAGE_FAILURES=$((STAGE_FAILURES + 1))
  else
    while IFS= read -r proj; do
      [ -z "$proj" ] && continue
      proj_dir="$(dirname "$proj")"
      export DYLD_LIBRARY_PATH="${proj_dir}:${DYLD_LIBRARY_PATH:-}"
      export LD_LIBRARY_PATH="${proj_dir}:${LD_LIBRARY_PATH:-}"
      if grep -Eiq 'Microsoft\.NET\.Test\.Sdk|<IsTestProject>[[:space:]]*true|xunit|nunit|MSTest' "$proj"; then
        printf '    Running: dotnet test %s\n' "$proj"
        if dotnet test "$proj" --nologo --verbosity minimal; then
          echo "    [PASS] dotnet test ($proj)"
        else
          echo "    [FAIL] dotnet test ($proj)" >&2
          STAGE_FAILURES=$((STAGE_FAILURES + 1))
        fi
      elif grep -Eiq '<OutputType>[[:space:]]*Exe[[:space:]]*</OutputType>' "$proj" && grep -Eiq 'live_allocations|live_bytes|SafeHandle' "$proj_dir"/*.cs 2>/dev/null; then
        printf '    Running: dotnet run --project %s\n' "$proj"
        if dotnet build "$proj" --nologo -warnaserror --verbosity quiet && dotnet run --project "$proj" --no-build; then
          echo "    [PASS] dotnet build + interop self-check ($proj)"
        else
          echo "    [FAIL] dotnet build + interop self-check ($proj)" >&2
          STAGE_FAILURES=$((STAGE_FAILURES + 1))
        fi
      else
        printf '    Running: dotnet build %s -warnaserror\n' "$proj"
        if dotnet build "$proj" --nologo -warnaserror --verbosity minimal; then
          echo "    [PASS] dotnet build ($proj)"
        else
          echo "    [FAIL] dotnet build ($proj)" >&2
          STAGE_FAILURES=$((STAGE_FAILURES + 1))
        fi
      fi
    done < <(python3 -c 'import json,sys; [print(p) for p in json.load(open(sys.argv[1]))["cs_projects"]]' "$PARTITION_JSON")
  fi
fi

echo "========================================================"
if [ "$STAGE_FAILURES" -eq 0 ]; then
  mkdir -p "$(dirname "$STAMP_FILE")"
  printf '%s %s PASS\n' "$FINGERPRINT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STAMP_FILE"
  echo "Slice Memory & Safety Checker: ALL STAGES PASSED (stamp updated)."
  exit 0
else
  rm -f "$STAMP_FILE" 2>/dev/null || true
  echo "Slice Memory & Safety Checker: FAILED ($STAGE_FAILURES stage(s) failed)." >&2
  exit 1
fi
