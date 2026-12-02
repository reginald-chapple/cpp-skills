#!/usr/bin/env python3
"""Stop lifecycle hook: enforces the End-of-Slice Memory & Safety Checker
before the agent is allowed to finish a turn when C++, C++/CLI, or C# (.NET)
slice files have been created or modified."""

import json
import os
import subprocess
import sys

MAX_FORCED_CONTINUATIONS = 3
MAX_DIAG_CHARS = 2800


def find_checker_script(hook_dir: str, workspace: str) -> str:
    candidates = [
        os.path.join(workspace, "skills", "cpp-verification-and-static-analysis", "scripts", "check_slice_memory.sh"),
        os.path.join(workspace, ".agents", "skills", "cpp-verification-and-static-analysis", "scripts", "check_slice_memory.sh"),
        os.path.abspath(os.path.join(hook_dir, "..", "..", "skills", "cpp-verification-and-static-analysis", "scripts", "check_slice_memory.sh")),
        os.path.expanduser("~/.gemini/config/skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh"),
    ]
    for path in candidates:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return ""


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        print(json.dumps({"decision": "stop"}))
        return

    term_reason = payload.get("terminationReason") or ""
    exec_num = int(payload.get("executionNum") or 0)

    # Only gate normal completion turns; never block user cancels, errors, or budget caps.
    if term_reason != "NO_TOOL_CALL" or exec_num >= MAX_FORCED_CONTINUATIONS:
        print(json.dumps({"decision": "stop"}))
        return

    hook_dir = os.path.dirname(os.path.abspath(__file__))
    workspaces = payload.get("workspacePaths") or []
    workspace = os.path.abspath(workspaces[0] if workspaces else (payload.get("cwd") or os.path.join(hook_dir, "..", "..")))

    checker = find_checker_script(hook_dir, workspace)
    if not checker:
        print(json.dumps({"decision": "stop"}))
        return

    try:
        proc = subprocess.run(
            [checker, "--changed", "--use-stamp", "--workspace", workspace],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=50,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        partial = (exc.stdout or "")[-MAX_DIAG_CHARS:]
        print(json.dumps({
            "decision": "continue",
            "reason": (
                "End-of-Slice Memory & Safety Checker timed out (>50s) on modified slice files. "
                "Run `./skills/cpp-verification-and-static-analysis/scripts/check_slice_memory.sh --changed` "
                f"directly, resolve any hanging test or infinite loop, and verify a clean stamp before completing:\n\n{partial}"
            ),
        }))
        return

    if proc.returncode == 0:
        print(json.dumps({"decision": "stop"}))
        return

    diag = (proc.stdout or "").strip()
    if len(diag) > MAX_DIAG_CHARS:
        diag = "...(truncated)...\n" + diag[-MAX_DIAG_CHARS:]

    print(json.dumps({
        "decision": "continue",
        "reason": (
            "Slice completion blocked by End-of-Slice Memory & Safety Gate (`check_slice_memory.sh`). "
            "Fix all reported leaks, sanitizer/static-analysis errors, or .NET/C++ boundary hazards, "
            "re-run `check_slice_memory.sh --changed` until it passes cleanly, and only then conclude:\n\n"
            f"{diag}"
        ),
    }))


if __name__ == "__main__":
    main()
