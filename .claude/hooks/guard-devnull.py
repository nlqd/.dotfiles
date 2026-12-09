#!/usr/bin/env python3
"""guard-devnull.py: PreToolUse hook (Bash, Monitor, Write, Edit, MultiEdit). In a lane named in GUARD_DEVNULL_LANES
(comma-separated DBOX_LANE values; unset means off) it refuses throwing stderr away: in a command, or in a .sh file
written under that lane's claude-bus dir (.../lanes/<lane>/).

Why: one lane hid stderr 4 times in two days against a standing rule, and a hidden error is a failure nobody sees.
Quoted text is NOT skipped: the redirection is as real inside "$(...)", ssh '...' or bash -c '...' as outside, and a
review showed quote-stripping let those through. The cost is that a note merely mentioning it is refused too; reword it.
stdout alone to /dev/null is fine, stderr stays visible. Exit 2 + stderr refuses; anything unexpected allows.
"""
import json
import os
import re
import sys

HIDES_STDERR = re.compile(
    r"(?:\b2|&)>>?\s*\"?/dev/null"              # 2>/dev/null, 2>>, &>/dev/null, &>>, 2>"/dev/null"
    r"|>&\s*/dev/null"                          # >&/dev/null: both streams
    r"|\b2>&-"                                  # closes stderr
    r"|>>?\s*/dev/null\b[^|;&\n]*2>&1"          # >/dev/null [<x] 2>&1: stderr follows stdout, same command
)
REASON = ("Refused by guard-devnull: this throws stderr away (to /dev/null or closed), so an error would be hidden. "
          "Send it to the run's .out or .err file instead (2> <file>.err, or 2>&1 into the log). "
          "stdout alone to /dev/null is allowed. Only writing about it in a note? Say 'stderr to null' instead.")


def checked_text(payload, lane):
    """The text the hook judges for this tool call, or None when the call is not in scope."""
    tool = payload.get("tool_name")
    args = payload.get("tool_input") or {}
    if tool in ("Bash", "Monitor"):
        return args.get("command")
    if not re.search(rf"/lanes/{re.escape(lane)}/.*\.(?:sh|bash)$", args.get("file_path") or ""):
        return None
    if tool == "Write":
        return args.get("content")
    if tool == "Edit":
        return args.get("new_string")
    if tool == "MultiEdit":
        return "\n".join(edit.get("new_string") or "" for edit in args.get("edits") or [])
    return None


def main():
    lane = os.environ.get("DBOX_LANE", "")
    if not lane or lane not in os.environ.get("GUARD_DEVNULL_LANES", "").split(","):
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    text = checked_text(payload, lane)
    if isinstance(text, str) and HIDES_STDERR.search(text):
        sys.stderr.write(REASON + "\n")
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
