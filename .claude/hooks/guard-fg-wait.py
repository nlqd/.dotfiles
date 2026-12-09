#!/usr/bin/env python3
"""guard-fg-wait.py: PreToolUse hook for Bash. Refuses a foreground call with a timeout over 240 s inside a lane.

Why: while a lane sits in a long foreground call it cannot drain its claude-bus inbox, and the bus backstop fires at
about 250 s of silence. A lane in a run of such calls takes backstop after backstop; a Stop hook runs only at turn end
and never sees them. A background call (or Monitor with an until-loop) wakes the lane when it ends instead.

Refused: tool_input.timeout above 240000 ms without run_in_background, when DBOX_LANE is set. Subagents (agent_id in
the payload) are exempt: they do not hold the lane's turn open in the background, and in the foreground the parent's
Agent call already does. Each refusal appends one line (time, lane, seconds asked; never the command) to
GUARD_FG_WAIT_LOG, default ~/.cache/claude-bus/guard-fg-wait.log.
Exit 2 + stderr refuses; anything unexpected allows.
"""
import json
import os
import sys
import time

LIMIT_MS = 240000  # under the backstop's ~250 s trigger (seen at 249 to 298 s)


def main():
    lane = os.environ.get("DBOX_LANE", "")
    if not lane:
        return 0
    payload = json.load(sys.stdin)
    if payload.get("tool_name") != "Bash" or payload.get("agent_id"):
        return 0
    tool_input = payload.get("tool_input") or {}
    timeout_ms = float(tool_input.get("timeout") or 0)
    if timeout_ms <= LIMIT_MS or tool_input.get("run_in_background") is True:
        return 0
    asked, allowed = int(timeout_ms // 1000), LIMIT_MS // 1000
    log = os.environ.get("GUARD_FG_WAIT_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-fg-wait.log")
    try:
        with open(log, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\t{lane}\t{asked}\n")
    except OSError:
        pass  # the log only counts refusals; losing a line must not let the call through
    sys.stderr.write(
        f"Refused by guard-fg-wait: a {asked} s foreground call keeps {lane} deaf to the bus (the backstop fires near "
        f"250 s; limit {allowed} s). Rerun it with run_in_background: true (you are woken when it exits), or wait on a "
        f"condition with Monitor and an until-loop.\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
