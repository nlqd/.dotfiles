#!/usr/bin/env python3
"""heartbeat-watch.py: mail the coordinator when a watcher heartbeat in the table goes stale or missing, and when it
clears.

Why: a watcher once crashed on every run for about a day while its loop kept touching a heartbeat that no script
read. One table, one reader, one mail per change of state (latched in files, so a restart does not re-page a known
state).

Table rows: name<TAB>heartbeat path<TAB>max age in seconds<TAB>owner lane. '#' starts a comment.
Run: python3 -I heartbeat-watch.py [--once] [--no-mail]

Env:
  AGENT_CIRCLE_COORDINATOR  the lane that gets the mail; unset: exits 2 unless --no-mail
  AGENT_CIRCLE_DIR          where the scripts and their config live (default: this file's dir)
  AGENT_CIRCLE_STATE        runtime files (default: $CLAUDE_BUS_ROOT/agent-circle)
  CLAUDE_BUS_ROOT           default ~/.cache/claude-bus
  CLAUDE_BUS                the bus CLI (default ~/.claude/skills/claude-bus/claude-bus)
  HB_TABLE                  the table (default $AGENT_CIRCLE_DIR/heartbeat-watch.tsv)
  HB_STATE_DIR              latched states (default $AGENT_CIRCLE_STATE/heartbeat-watch.state)
  HB_OWN_HEARTBEAT          this watcher's own heartbeat (default $AGENT_CIRCLE_STATE/heartbeat-watch.heartbeat)
  HB_BUS                    overrides CLAUDE_BUS for this script
"""
import os
import subprocess
import sys
import time

DIR = os.environ.get("AGENT_CIRCLE_DIR") or os.path.dirname(os.path.abspath(__file__))
BUS_ROOT = os.environ.get("CLAUDE_BUS_ROOT") or os.path.expanduser("~/.cache/claude-bus")
STATE = os.environ.get("AGENT_CIRCLE_STATE") or os.path.join(BUS_ROOT, "agent-circle")
TABLE = os.environ.get("HB_TABLE") or os.path.join(DIR, "heartbeat-watch.tsv")
STATE_DIR = os.environ.get("HB_STATE_DIR") or os.path.join(STATE, "heartbeat-watch.state")
BUS = (os.environ.get("HB_BUS") or os.environ.get("CLAUDE_BUS")
       or os.path.expanduser("~/.claude/skills/claude-bus/claude-bus"))
OWN_HEARTBEAT = os.environ.get("HB_OWN_HEARTBEAT") or os.path.join(STATE, "heartbeat-watch.heartbeat")
COORDINATOR = os.environ.get("AGENT_CIRCLE_COORDINATOR", "")
POLL_S = 60


def parse_table(text):
    """Returns (rows, bad): rows are (name, path, max_age, owner); bad are the raw lines that do not parse."""
    rows, bad = [], []
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) != 4 or not cols[2].isdigit() or not cols[0]:
            bad.append(line)
            continue
        rows.append((cols[0], cols[1], int(cols[2]), cols[3]))
    return rows, bad


def judge(rows, now, mtime_of):
    """Returns {name: (state, age or None, row)}; state is OK, STALE or MISSING. mtime_of(path) is None when absent."""
    out = {}
    for row in rows:
        name, path, max_age, _owner = row
        mtime = mtime_of(path)
        if mtime is None:
            out[name] = ("MISSING", None, row)
            continue
        age = int(now - mtime)
        out[name] = ("STALE" if age > max_age else "OK", age, row)
    return out


def message(name, state, age, row):
    _name, path, max_age, owner = row
    if state == "MISSING":
        return f"HEARTBEAT MISSING: {name} ({path}) does not exist. Its loop window may never have started. Owner {owner}."
    if state == "STALE":
        return (f"HEARTBEAT STALE: {name} is {age}s old (max {max_age}s, {path}). Its loop may be crashing or hung; "
                f"read the window's output. Owner {owner}.")
    return f"HEARTBEAT CLEARED: {name} is fresh again ({age}s old). Owner {owner}."


def mtime_or_none(path):
    try:
        return os.stat(path).st_mtime
    except FileNotFoundError:
        return None


def latched(name):
    try:
        with open(os.path.join(STATE_DIR, name), encoding="utf-8") as f:
            return f.read().strip()
    except FileNotFoundError:
        return "OK"


def latch(name, state):
    path = os.path.join(STATE_DIR, name)
    if state == "OK":
        if os.path.exists(path):
            os.remove(path)
        return
    with open(path, "w", encoding="utf-8") as f:
        f.write(state)


def send(text, mail):
    print(text, flush=True)
    if mail:
        subprocess.run([BUS, "send", COORDINATOR, "heartbeat-watch", text], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_once(mail):
    os.makedirs(STATE_DIR, exist_ok=True)
    try:
        with open(TABLE, encoding="utf-8") as f:
            rows, bad = parse_table(f.read())
    except FileNotFoundError:
        rows, bad = [], [f"(no table at {TABLE})"]
    bad_state = "BAD" if bad else "OK"
    if bad_state != latched("_table"):
        send(f"HEARTBEAT TABLE BAD: {TABLE}: {bad[0]!r}" if bad else f"HEARTBEAT TABLE fixed: {TABLE}", mail)
        latch("_table", bad_state)
    for name, (state, age, row) in judge(rows, time.time(), mtime_or_none).items():
        if state != latched(name):
            send(message(name, state, age, row), mail)
            latch(name, state)
    os.makedirs(os.path.dirname(OWN_HEARTBEAT) or ".", exist_ok=True)
    with open(OWN_HEARTBEAT, "w", encoding="utf-8") as f:
        f.write(f"{int(time.time())}\n")


def main(argv):
    mail = "--no-mail" not in argv
    if mail and not COORDINATOR:
        print("heartbeat-watch: set AGENT_CIRCLE_COORDINATOR to the lane that gets the mail, or pass --no-mail",
              file=sys.stderr)
        return 2
    if "--once" in argv:
        run_once(mail)
        return 0
    while True:
        run_once(mail)
        time.sleep(POLL_S)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
