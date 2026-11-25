#!/usr/bin/env python3
"""UserPromptSubmit hook: while offload relay mode is on, remind the session to route the message.

Relay mode lives in the conversation, and a long conversation or a compaction erodes it: the
session starts answering messages itself and the company account stops doing the work. This hook
re-states the routing rule on every user message of a session whose offload state exists, so the
decision does not depend on the model remembering. Prints nothing when offload is off.
"""
import json
import os
import sys

REMINDER = (
    "OFFLOAD RELAY IS ON in this session (/offload). Before doing anything with this message, route "
    "it by /offload §2: by default it goes to the worker through chat.sh, verbatim, with any "
    "hand-off note. Keep it here only for a §2 reason (a person needed during the turn, this "
    "account's connectors or artifacts, an interview skill, something only this session can see), "
    "or when it is about the relay itself (its status, progress, cost, stopping it). 'It is quick', "
    "'I already know the answer' and 'the last message was handled here' are not reasons. If you "
    "keep it here, the reply starts with: Làm ở session này (không qua worker): <lý do>."
)


def main():
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return
    if str(event.get("prompt", "")).lstrip().startswith("/offload"):
        return  # the skill itself is running and routes on its own
    sid = event.get("session_id") or ""
    base = os.environ.get("CLAUDE_OFFLOAD_STATE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "claude-offload")
    if not os.path.isfile(os.path.join(base, "chat", f"{sid}.json")):
        return
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit",
                                             "additionalContext": REMINDER}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
