#!/usr/bin/env python3
"""guard-ask.py: PreToolUse hook (matcher AskUserQuestion). In a coordinating lane it refuses the question dialog
and points at an asynchronous channel instead.

Why: the dialog blocks the coordinator until the user answers, so every lane behind it waits too. A question filed
where the user answers later reaches them the same way and the coordinator keeps working.
Config:
  GUARD_ASK_LANES  comma-separated DBOX_LANE names whose dialog is refused (exact match). Unset: the hook does nothing.
  GUARD_ASK_HINT   how to file the question instead, quoted in the reason (for example your board's "new item"
                   command). Unset: a generic hint.
Other lanes and host sessions are not touched. Exit 2 + stderr refuses; anything unexpected (bad stdin) allows.
"""
import json
import os
import sys

DEFAULT_HINT = ("a board item or a message to the user's inbox, with the options spelled out: "
                "\"<question>, pick: <option A> / <option B>\"")


def main():
    lane = os.environ.get("DBOX_LANE", "")
    lanes = {name.strip() for name in os.environ.get("GUARD_ASK_LANES", "").split(",") if name.strip()}
    if not lane or lane not in lanes:
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "AskUserQuestion":
        return 0
    hint = os.environ.get("GUARD_ASK_HINT") or DEFAULT_HINT
    sys.stderr.write(f"Refused by guard-ask: in the {lane} lane a question dialog blocks you until the user answers. "
                     f"File it where the user answers later instead and keep working: {hint}\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
