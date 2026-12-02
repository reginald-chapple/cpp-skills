#!/usr/bin/env python3
"""PreToolUse hook: blocks direct read_file/view_file on multi-MB PDFs (>5 MB)
so massive reference manuals (like refs/cpp-cpp-msvc-180.pdf) never overflow
the 1M-token context window; instructs the agent to use pdfcraft-cli instead."""

import json
import os
import sys

MAX_PDF_BYTES = 5 * 1024 * 1024  # 5 MiB


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        print(json.dumps({"decision": "allow"}))
        return

    tool_call = payload.get("toolCall") or {}
    args = tool_call.get("args") or {}
    raw_path = args.get("Path") or args.get("AbsolutePath") or args.get("path") or ""
    cwd = payload.get("cwd") or os.getcwd()
    workspaces = [os.path.abspath(p) for p in (payload.get("workspacePaths") or [cwd])]
    artifact_dir = payload.get("artifactDirectoryPath") or ""

    if not raw_path:
        print(json.dumps({"decision": "allow"}))
        return

    resolved = os.path.abspath(os.path.expanduser(raw_path) if os.path.isabs(os.path.expanduser(raw_path)) else os.path.join(cwd, raw_path))

    if resolved.lower().endswith(".pdf") and os.path.isfile(resolved):
        try:
            size_bytes = os.path.getsize(resolved)
        except OSError:
            size_bytes = 0
        if size_bytes > MAX_PDF_BYTES:
            mb = size_bytes / (1024 * 1024)
            print(json.dumps({
                "decision": "deny",
                "reason": (
                    f"Blocked direct read_file on {os.path.basename(resolved)} ({mb:.1f} MiB > 5.0 MiB limit) "
                    "because binary PDFs ignore line ranges and exceed the 1M-token context budget. "
                    "Query metadata, bookmarks, search hits, or individual pages via "
                    "`./apps/pdfcraft/pdfcraft-cli info <pdf>`, `./apps/pdfcraft/pdfcraft-cli text <pdf> --page N`, "
                    "or `./apps/pdfcraft/pdfcraft-cli run --script ...` (`bookmark_list`, `text_find`)."
                ),
            }))
            return

    allowed_roots = list(workspaces)
    if artifact_dir:
        allowed_roots.append(os.path.abspath(artifact_dir))
    builtin_dir = os.path.expanduser("~/.gemini")
    allowed_roots.append(os.path.abspath(builtin_dir))

    if any(resolved == r or resolved.startswith(r + os.sep) for r in allowed_roots):
        print(json.dumps({"decision": "allow"}))
    else:
        print(json.dumps({"decision": "ask"}))


if __name__ == "__main__":
    main()
