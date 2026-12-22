#!/usr/bin/env python3
"""Claude Code status line: shows when this session is relaying to an offload worker.

Reads the status-line JSON on stdin and prints one line, or nothing when offload is off.
Local reads only, no network, no lock taken: it runs on every refresh and must never slow the UI
or make chat.py believe a turn is running.
"""
import json
import os
import sys


def main():
    try:
        sid = json.load(sys.stdin).get("session_id") or ""
    except ValueError:
        return
    base = os.environ.get("CLAUDE_OFFLOAD_STATE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "claude-offload")
    path = os.path.join(base, "chat", f"{sid}.json")
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except (OSError, ValueError):
        state = None

    # The lock file names the launcher that last held it; a live chat.py with that pid means a turn
    # is running. Read, never flocked.
    running = False
    try:
        with open(path + ".lock", encoding="utf-8") as f:
            pid = int(f.read().split()[1].rstrip(","))
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            running = b"chat.py" in f.read()
    except (OSError, ValueError, IndexError):
        pass

    if not state and not running:
        return
    state = state or {}
    model = state.get("resolved_model") or state.get("model") or "default"
    parts = ["⇄ offload", model.removeprefix("claude-"), state.get("effort") or "default"]
    turns = state.get("turns", 0)
    parts.append(f"lượt {turns}" if turns else "chưa gửi")
    line = " · ".join(parts) + (" · đang chạy…" if running else "")
    print(f"\033[38;5;209m{line}\033[0m")


if __name__ == "__main__":
    main()
