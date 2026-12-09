#!/usr/bin/env python3
"""stop-bus-watch.py: Stop hook for bus lanes. Refuses to end a turn while no bus watch is alive for the lane.

Why: a lane that ends its turn with no watch is deaf until someone types into its pane, and a supervisor ended up
typing drain nudges by hand many times a day into lanes whose Monitor had expired or died.

A watch is a process whose argv is `[bash] .../claude-bus/bus-watch.sh <lane>` or `[bash] .../claude-bus wait <lane>`,
read from /proc (PROC_ROOT for tests); inside a sandbox that is the lane's own process table.
Not told apart: a backgrounded Bash running bus-watch.sh (same argv as a Monitor; it wakes the agent only
with BUS_WATCH_ONCE=1, which exits on the first mail), and a stopped or orphaned watch. Not judged: host sessions (no
DBOX_LANE), a lane with no inbox, a parked lane (its mark $PARK_DIR/.parked-<lane>, PARK_DIR defaulting to the bus
root), and a Stop that follows a refusal (stop_hook_active), so a lane that cannot arm is never looped.
It also refuses once per drained message that asked something (a file, a question or a due time), is 10 to 60 min
old, and got nothing back from the lane.
Each refusal appends time and lane to $CLAUDE_BUS_ROOT/log/stop-bus-watch.tsv. Exit 2 + stderr refuses; anything
unexpected allows: a broken hook never traps a session.
Config:
  PARK_DIR        where park marks live (default: the bus root).
  SBW_ONCE_WATCH  a TSV of lane<TAB>once-watch command, for lanes whose watch is not the stock bus-watch.sh.
                  Unset or unreadable: every lane gets BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh.
  SBW_LOG_ERROR   optional ledger writer, run as `script LANE process WHAT WHY` with LOG_ERROR_LEDGER set to
                  SBW_ERRORS (when set). Unset: no ledger row.
"""
import json
import os
import re
import sys
import time

SHELLS = {"bash", "sh", "zsh", "dash"}
# bus-watch.sh waits GRACE (10 s) before it emits; past 30 s the agent has had its wake-up.
MAIL_AGE = 30
ERRORS = os.environ.get("SBW_ERRORS", "")
LOG_ERROR = os.environ.get("SBW_LOG_ERROR", "")
ACK = re.compile(r'"kind": *"(ack|fyi)"')  # fyi: claude-bus send --fyi, no wake
# A 30-min Monitor costs an expiry wake every 30 min. A background once-watch has no expiry and wakes the session by
# exiting on the first real mail, so it must be re-armed after each drain.


def once_watches():
    try:
        with open(os.environ.get("SBW_ONCE_WATCH", "")) as f:
            rows = [line.rstrip("\n").split("\t", 1) for line in f if "\t" in line and not line.startswith("#")]
    except (OSError, ValueError):
        return {}
    return {lane.strip(): command.strip() for lane, command in rows}


def arm_text(lane):
    # Every lane gets the once-watch; the Monitor stays named as the fallback.
    once = once_watches().get(lane) or f"BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh {lane}"
    return (f"the once-watch: Bash(command: '{once}', run_in_background: true), re-armed right after each drain "
            f"(fallback: the Monitor, command: 'bash ~/.claude/skills/claude-bus/bus-watch.sh {lane}', timeout_ms: 1800000)")


def is_watch(argv, lane):
    if argv and os.path.basename(argv[0]) in SHELLS:
        argv = argv[1:]
        while argv and argv[0].startswith("-"):   # bash -x, sh -e, bash --
            argv = argv[1:]
    if not argv or os.path.basename(os.path.dirname(argv[0])) not in ("claude-bus", "bin", ""):
        return False
    name = os.path.basename(argv[0])
    if name == "bus-watch.sh":
        return argv[1:] == [lane]
    return name == "claude-bus" and argv[1:] == ["wait", lane]


def watch_alive(proc_root, lane):
    for pid in os.listdir(proc_root):   # an unreadable table raises: caught in __main__, the turn ends
        if not pid.isdigit():
            continue
        try:
            with open(os.path.join(proc_root, pid, "cmdline"), "rb") as f:
                argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
        except OSError:
            continue
        if is_watch(argv, lane):
            return True
    return False


def stale_senders(bus, lane, now):
    """Senders of real mail older than MAIL_AGE seconds: not an ack, not a quiet sender (the rules of bus-watch.sh)."""
    box = os.path.join(bus, "inbox", lane)
    try:
        with open(os.path.join(bus, "quiet-senders", lane)) as f:
            quiet = {line.strip() for line in f if line.strip()}
    except OSError:
        quiet = set()
    try:
        names = sorted(os.listdir(box))
    except OSError:
        return []
    senders = []
    for name in names:
        if not name.endswith(".msg") or ".from-" not in name:
            continue
        sender = name[name.index(".from-") + 6:-4]
        path = os.path.join(box, name)
        try:
            if now - os.stat(path).st_mtime <= MAIL_AGE or sender in quiet:
                continue
            with open(path) as f:
                if ACK.search(f.read()):
                    continue
        except OSError:
            continue
        senders.append(sender)
    return senders


# A lane once drained an ask and read it 40 min later. Drained real mail that is 10 to 60 min old, is not itself an
# answer (no ref), and got nothing back from this lane (an ack is automatic, so it does not count) refuses the Stop
# once per message. A reply or `claude-bus send <peer> <lane> --fyi "noted"` clears it.
UNANSWERED_AGE = 600
UNANSWERED_WINDOW = 3600
# Only mail that asks: a file (send-path) or a question or a due time. Reports, notices and FYIs need no answer, and
# host scripts carry no session.
ASKS = re.compile(r"\?|\b(?:due|by)\s+(?:\d{2}-\d{2}\s+)?\d{1,2}:\d{2}", re.I)
FYI = re.compile(r"\bFYI\b")


def msg_epoch(name):
    try:
        return int(name.split("-", 1)[0]) / 1e9
    except ValueError:
        return 0


def sent_since(bus, lane, peer, since):
    """True when this lane sent peer anything but an ack after `since` (in the peer's inbox or its drained log)."""
    tail = f".from-{lane}.msg"
    for box in ("inbox", "log"):
        try:
            names = os.listdir(os.path.join(bus, box, peer))
        except OSError:
            continue
        for name in names:
            if not name.endswith(tail) or msg_epoch(name) <= since:
                continue
            try:
                with open(os.path.join(bus, box, peer, name)) as f:
                    if json.load(f).get("kind") != "ack":
                        return True
            except (OSError, ValueError):
                continue
    return False


def unanswered(bus, lane, now, quiet):
    """(sender, age in min, id) of each drained message still owed a reply that this hook has not refused on yet."""
    seen_path = os.path.join(bus, "log", f"stop-bus-watch-unanswered-{lane}")
    try:
        with open(seen_path) as f:
            seen = {line.strip() for line in f}
    except OSError:
        seen = set()
    try:
        names = os.listdir(os.path.join(bus, "log", lane))
    except OSError:
        return [], seen_path
    owed = []
    for name in names:
        if not name.endswith(".msg") or ".from-" not in name:
            continue
        age = now - msg_epoch(name)
        msg_id = name[:name.index(".from-")]
        if not UNANSWERED_AGE < age <= UNANSWERED_WINDOW or msg_id in seen:
            continue
        try:
            with open(os.path.join(bus, "log", lane, name)) as f:
                env = json.load(f)
        except (OSError, ValueError):
            continue
        sender = env.get("from", "")
        if env.get("kind") not in ("msg", "path") or env.get("ref") or sender in quiet or sender == lane:
            continue
        body = env.get("body", "")
        if "session" not in env or FYI.search(body) or not (env.get("kind") == "path" or ASKS.search(body)):
            continue
        if not os.path.isdir(os.path.join(bus, "inbox", sender)):
            continue
        if not sent_since(bus, lane, sender, msg_epoch(name)):
            owed.append((sender, int(age // 60), msg_id))
    return sorted(owed), seen_path


def quiet_senders(bus, lane):
    try:
        with open(os.path.join(bus, "quiet-senders", lane)) as f:
            return {line.strip() for line in f if line.strip()}
    except OSError:
        return set()


def rule_label(reason):
    """A fixed label per rule, so a ledger writer's dedupe stays stable."""
    for start, label in RULE_LABELS:
        if reason.startswith(start):
            return label
    return "other"


def ledger_row(lane, reason):
    """One row through the SBW_LOG_ERROR script, so refusals are counted without a lane having to log them.
    Never raises: a refusal must still refuse."""
    import subprocess  # here, not at the top: the common path needs no subprocess
    env = {**os.environ, "LOG_ERROR_LEDGER": ERRORS} if ERRORS else None
    try:
        r = subprocess.run(["bash", LOG_ERROR, lane, "process", f"stop-bus-watch refused: {rule_label(reason)}",
                            "caught by the stop-bus-watch hook"],
                           capture_output=True, timeout=2, stdin=subprocess.DEVNULL, env=env)
        note = "" if r.returncode in (0, 3) else f"rc={r.returncode}"  # 3: the writer's dedupe skipped the row
    except Exception as e:
        note = type(e).__name__
    if note:
        try:
            with open(os.path.join(os.path.dirname(ERRORS or LOG_ERROR), "hook-ledger-row.log"), "a") as f:
                f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\tstop-bus-watch\t{lane}\t{note}\n")
        except OSError:
            pass


RULE_LABELS = [("mail", "mail"), ("no-watch", "no-watch"), ("unanswered", "unanswered")]


def refuse(bus, lane, reason, text):
    try:
        os.makedirs(os.path.join(bus, "log"), exist_ok=True)
        with open(os.path.join(bus, "log", "stop-bus-watch.tsv"), "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')}\t{lane}\t{reason}\n")
    except OSError:
        pass
    if LOG_ERROR:
        ledger_row(lane, reason)
    sys.stderr.write(text)
    return 2


def main():
    lane = os.environ.get("DBOX_LANE", "")
    if not lane:
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("stop_hook_active"):
        return 0
    bus = os.environ.get("CLAUDE_BUS_ROOT") or os.path.expanduser("~/.cache/claude-bus")
    park_dir = os.environ.get("PARK_DIR") or bus
    if not os.path.isdir(os.path.join(bus, "inbox", lane)) or os.path.exists(os.path.join(park_dir, ".parked-" + lane)):
        return 0
    senders = stale_senders(bus, lane, time.time())
    alive = watch_alive(os.environ.get("PROC_ROOT", "/proc"), lane)
    # The Monitor hint rides on the mail refusal too: the Stop after it is let through (stop_hook_active), so a lane
    # with no watch would otherwise end deaf.
    arm = "" if alive else f" No bus watch is alive either: arm {arm_text(lane)}."
    if senders:
        return refuse(bus, lane, "mail",
            f"Refused by stop-bus-watch: claude-bus drain {lane} now. Real mail from {', '.join(senders)} has waited "
            f"over {MAIL_AGE} s; a live watch does not help once its one line was missed. Act on it, then end the turn."
            f"{arm}\n")
    owed, seen_path = unanswered(bus, lane, time.time(), quiet_senders(bus, lane))
    if owed:
        try:
            with open(seen_path, "a") as f:
                f.writelines(m + "\n" for _, _, m in owed)
        except OSError:
            pass
        listed = ", ".join(f"{who} ({age} min, {m})" for who, age, m in owed)
        return refuse(bus, lane, "unanswered",
            f"Refused by stop-bus-watch: drained mail with no reply from {lane}: {listed}. Act on it and reply, or if "
            f"none is owed send exactly: claude-bus send <peer> {lane} --fyi \"noted\". An fyi wakes no one, so news or a "
            f"question goes in a normal send. Send only that; this refuses once per message.{arm}\n")
    if alive:
        return 0
    return refuse(bus, lane, "no-watch",
        f"Refused by stop-bus-watch: no bus watch is alive for {lane}, so mail would sit unread until someone types "
        f"into this pane. Drain first (claude-bus drain {lane}), then arm {arm_text(lane)}. "
        f"Told to park? The park mark is {park_dir}/.parked-{lane}; ask whoever parked you if it is missing.\n")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
