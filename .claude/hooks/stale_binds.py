#!/usr/bin/env python3
"""stale_binds.py: find bus lanes whose sandbox still sees an old copy of a single-file bind (settings.json, CLAUDE.md).

Why: a sandbox (dbox) bind-mounts single files from the dotfiles .claude dir. A host save by atomic rename (an editor,
or Claude Code itself saving settings) gives the host a new inode while every running sandbox keeps the old one
(nlink 0) and its old hook list until relaunched with -r. Only the lane itself can see that, so a hook every lane runs
calls check(); a periodic sweep calls report() and sends the one line to whoever relaunches lanes.

  check   (from deadline-hook.py, every PostToolUse/Stop in every registered lane): one marker per lane+file+inode in
          MARKERS while the file shows nlink 0; the lane's markers for a file go away once it sees nlink >= 1 again.
  report  (from the sweep): prints one line naming the stale lanes when the marker set changed since the last ack.
  ack     (from the sweep, after the send worked, with the sent line): remember it as reported.

Config (env): STALE_BINDS_SRC_DIR, the dir the bound files come from (default: the parent of this file's real dir,
the .claude dir this hook ships in). STALE_BINDS_FILES (colon-separated paths) replaces the whole file list.
Env seams for tests: STALE_BINDS_DIR (markers + report state), STALE_BINDS_FILES,
STALE_BINDS_BUS_ROOT (where meta/<lane>.json says a lane is registered; default CLAUDE_BUS_ROOT).
"""
import contextlib
import os
import sys

HOME = os.path.expanduser("~")
# Defaults follow CLAUDE_BUS_ROOT, so a test bus never writes markers into the live one.
BUS_ROOT = os.environ.get("STALE_BINDS_BUS_ROOT") or os.environ.get("CLAUDE_BUS_ROOT") \
    or os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache"), "claude-bus")
MARKERS = os.environ.get("STALE_BINDS_DIR", os.path.join(BUS_ROOT, "stale-binds"))
BOUND = ["settings.json", "settings.local.json", "CLAUDE.md", "statusline-command.sh", "MY_WORKFLOW.md"]
SRC_DIR = os.environ.get("STALE_BINDS_SRC_DIR") or os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
FILES = os.environ.get("STALE_BINDS_FILES", "").split(":") if os.environ.get("STALE_BINDS_FILES") \
    else [os.path.join(SRC_DIR, f) for f in BOUND]
REPORTED = os.path.join(MARKERS, ".reported")


def is_registered(lane):
    return bool(lane) and os.path.isfile(os.path.join(BUS_ROOT, "meta", lane + ".json"))


def registered_lane():
    lane = os.environ.get("DBOX_LANE", "")
    return lane if is_registered(lane) else None


def marker_prefix(lane, path):
    return f"{lane}.{os.path.basename(path)}."


def check():
    lane = registered_lane()
    if not lane:
        return
    os.makedirs(MARKERS, exist_ok=True)
    for path in FILES:
        try:
            st = os.stat(path)
        except OSError:
            continue
        prefix = marker_prefix(lane, path)
        if st.st_nlink == 0:
            marker = os.path.join(MARKERS, f"{prefix}{st.st_ino}")
            if not os.path.exists(marker):
                with open(marker, "w") as f:
                    f.write(f"{int(st.st_mtime)}\n")
        else:
            for name in os.listdir(MARKERS):
                if name.startswith(prefix):
                    # Two hooks of one lane can clear the same marker at once.
                    with contextlib.suppress(FileNotFoundError):
                        os.remove(os.path.join(MARKERS, name))


def parse_marker(name):
    """(lane, file) from "<lane>.<file>.<inode>", matching on the bound file names; None for anything else."""
    for base in sorted({os.path.basename(f) for f in FILES}, key=len, reverse=True):
        lane, sep, inode = name.rpartition(f".{base}.")
        if sep and lane and inode.isdigit():
            return lane, base
    return None


def stale_lanes():
    """{lane: [file, ...]} from the markers of lanes still registered; a lane that is gone needs no -r."""
    lanes = {}
    try:
        names = sorted(os.listdir(MARKERS))
    except FileNotFoundError:
        return lanes
    for name in names:
        parsed = parse_marker(name)
        if parsed and is_registered(parsed[0]):
            lanes.setdefault(parsed[0], []).append(parsed[1])
    return lanes


def current_line():
    lanes = stale_lanes()
    if not lanes:
        return ""
    summary = "; ".join(f"{lane} ({', '.join(files)})" for lane, files in sorted(lanes.items()))
    return f"stale settings view (old inode, nlink 0) in: {summary}; relaunch those lanes with -r"


def last_line():
    try:
        with open(REPORTED) as f:
            return f.read()
    except FileNotFoundError:
        return ""


def ack(line):
    """Remember the line that was SENT (not the set now): a marker written during the send is then still reported next time."""
    os.makedirs(MARKERS, exist_ok=True)
    with open(REPORTED, "w") as f:
        f.write(line)


def report():
    line = current_line()
    if line == last_line():
        return
    if not line:
        ack("")
        return
    print(line)


if __name__ == "__main__":
    if sys.argv[1] == "ack":
        ack(sys.argv[2])
    else:
        {"check": check, "report": report}[sys.argv[1]]()
