#!/usr/bin/env python3
"""PreToolUse hook for Bash: preview and confirm before a kill-by-pattern runs.

Why: on 10-20 a test ran `pkill -f ""` on the host and SIGTERMed every process of the user.
pkill is useful, so it is not banned. For pkill -f/--full, killall, and pgrep -f piped or
substituted into kill, the hook runs the read-only match itself, drops the caller and its
ancestors, refuses once and prints "would terminate N: ...". The caller re-runs the same
command with PKILL_CONFIRM=N (or a trailing `# pkill-confirm:N`); it passes only if N is the
count the hook sees now.

Never confirmable (the kill would hit the caller):
  - an empty or missing pattern (matches every process),
  - a match on the caller or one of its ancestors,
  - a -f pattern that also matches this very command line, i.e. the shell that runs it.

Reads the hook JSON on stdin. Exit 2 with the reason on stderr refuses the call; exit 0
allows it. Never executes anything from the command; only runs `pgrep` (GUARD_PGREP overrides
the binary, GUARD_ANCESTORS="pid,pid" overrides the /proc walk, both for tests).
GUARD_PKILL_HINT, if set, names a safer kill command that each refusal suggests.
"""
import json
import os
import re
import shlex
import subprocess
import sys

PREFIXES = {"sudo", "env", "nohup", "timeout", "nice", "time", "command", "exec", "xargs", "doas"}
SHOW_MAX = 20

LONG_WITH_VALUE = {"--signal", "--euid", "--uid", "--gid", "--pgroup", "--parent",
                   "--session", "--terminal", "--ns", "--nslist", "--delimiter"}
SHORT_WITH_VALUE = set("sPgGuUtnoNdPq")
SIGNAL_FLAG = re.compile(r"^-(\d+|[A-Z][A-Z0-9+-]+)$")  # -9, -TERM; a lone -U or -P is a flag


class Trigger:
    """One kill-by-pattern command: how to preview it, and what it matches against."""

    def __init__(self, tool, pgrep_args, patterns, full):
        self.tool, self.pgrep_args, self.patterns, self.full = tool, pgrep_args, patterns, full


def tokens(text):
    lex = shlex.shlex(text, posix=True, punctuation_chars=True)
    lex.whitespace_split = False
    lex.commenters = ""
    return list(lex)


def is_separator(t):
    return set(t) <= set(";&|()")


def strip_prefixes(seg):
    i = 0
    while i < len(seg):
        t = seg[i]
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t):
            i += 1
        elif t.rsplit("/", 1)[-1] in PREFIXES:
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 1
        else:
            break
    return seg[i:]


def command_word(seg):
    s = strip_prefixes(seg)
    return s[0].rsplit("/", 1)[-1] if s else ""


def has_full_flag(args):
    for a in args:
        if a == "--full":
            return True
        if a.startswith("-") and not a.startswith("--") and "f" in a[1:] and not a[1:].isdigit():
            return True
    return False


def patterns(args):
    """Positional args after flags (the match patterns / process names)."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            out.extend(args[i + 1:])
            break
        if a.startswith("--"):
            i += 1 if "=" in a else (2 if a in LONG_WITH_VALUE else 1)
            continue
        if a.startswith("-") and len(a) > 1:
            letters = a[1:]
            i += 2 if letters[-1] in SHORT_WITH_VALUE and not letters.isdigit() else 1
            continue
        out.append(a)
        i += 1
    return out


def match_flags(args):
    """The pkill args that decide WHAT matches: everything but the signal and the patterns."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            break
        if a == "--signal":
            i += 2
        elif a.startswith("--signal=") or a in ("-e", "--echo") or SIGNAL_FLAG.match(a):
            i += 1
        elif a.startswith("--"):
            out.append(a)
            if "=" not in a and a in LONG_WITH_VALUE and i + 1 < len(args):
                out.append(args[i + 1])
                i += 1
            i += 1
        elif a.startswith("-") and len(a) > 1:
            out.append(a)
            if a[-1] in SHORT_WITH_VALUE and not a[1:].isdigit() and i + 1 < len(args):
                out.append(args[i + 1])
                i += 1
            i += 1
        else:
            i += 1
    return out


def triggers_in_segment(seg):
    s = strip_prefixes(seg)
    if not s:
        return []
    cmd, args = s[0].rsplit("/", 1)[-1], s[1:]
    pats = patterns(args)
    if cmd == "pkill" and (not pats or has_full_flag(args)):
        return [Trigger("pkill", match_flags(args) + pats, pats, has_full_flag(args))]
    if cmd == "killall":
        return [Trigger("killall", ["-x"] + pats, pats, False)]
    return []


def pgrep_trigger(args):
    if not has_full_flag(args):
        return None
    pats = patterns(args)
    return Trigger("pgrep -f into kill", match_flags(args) + pats, pats, True)


CONFIRM_COMMENT = re.compile(r"\s+#\s*pkill-confirm:\d+\s*$")


def find_triggers(command):
    try:
        toks = tokens(CONFIRM_COMMENT.sub("", command))
    except ValueError:
        return []
    found, segs, cur = [], [], []
    for t in toks + [";"]:
        if is_separator(t):
            if cur:
                segs.append((cur, t))
            cur = []
        else:
            cur.append(t)
    for seg, _ in segs:
        found += triggers_in_segment(seg)
    for (seg, sep), (nxt, _) in zip(segs, segs[1:]):
        if sep in ("|", "|&") and command_word(seg) == "pgrep" and command_word(nxt) == "kill":
            t = pgrep_trigger(strip_prefixes(seg)[1:])
            if t:
                found.append(t)
    for m in re.finditer(r"\$\(\s*(pgrep\b[^)]*)\)|`\s*(pgrep\b[^`]*)`", command):
        before = re.split(r"[;&|\n]", command[: m.start()])[-1]
        if not re.search(r"(^|\s)(sudo\s+)?kill(\s|$)", before):
            continue
        try:
            t = pgrep_trigger(shlex.split(m.group(1) or m.group(2))[1:])
        except ValueError:
            t = Trigger("pgrep -f into kill", [], [], True)
        if t:
            found.append(t)
    return found


def ancestors():
    override = os.environ.get("GUARD_ANCESTORS")
    if override is not None:
        return {int(p) for p in override.split(",") if p}
    pids, pid = set(), os.getpid()
    while pid > 1:
        pids.add(pid)
        try:
            with open(f"/proc/{pid}/stat") as f:
                pid = int(f.read().rsplit(")", 1)[1].split()[1])
        except (OSError, ValueError, IndexError):
            break
    return pids


def preview(trigger):
    """[(pid, cmdline)] the real command would match, or None if it cannot be previewed."""
    exe = os.environ.get("GUARD_PGREP", "pgrep")
    try:
        p = subprocess.run([exe, "--list-full", *trigger.pgrep_args], capture_output=True,
                           text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if p.returncode not in (0, 1):
        return None
    rows = []
    for line in p.stdout.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        if pid.isdigit():
            rows.append((int(pid), cmd))
    return rows


def matches_own_command(trigger, command):
    if not trigger.full:
        return False
    for p in trigger.patterns:
        try:
            if re.search(p, command):
                return True
        except re.error:
            if p in command:
                return True
    return False


def confirmed_count(command):
    m = re.search(r"\bPKILL_CONFIRM=(\d+)\b", command) or re.search(r"#\s*pkill-confirm:(\d+)\s*$", command)
    return int(m.group(1)) if m else None


def listing(rows):
    shown = [f"  {pid} {cmd[:100]}" for pid, cmd in rows[:SHOW_MAX]]
    if len(rows) > SHOW_MAX:
        shown.append(f"  ... and {len(rows) - SHOW_MAX} more")
    return "\n".join(shown)


def safer():
    hint = os.environ.get("GUARD_PKILL_HINT", "")
    return f" Or use: {hint}" if hint else ""


def judge(trigger, command):
    """None to allow, else the refusal text."""
    if not trigger.patterns:
        return (f"{trigger.tool} with an empty or missing pattern matches every process of the user, "
                f"yours included. Name what you mean to stop.{safer()}")
    rows = preview(trigger)
    if rows is None:
        return f"{trigger.tool}: could not run the read-only preview (pgrep failed), so I cannot show what it would kill."
    mine = ancestors()
    hit = [r for r in rows if r[0] in mine]
    if hit:
        return (f"{trigger.tool} would kill YOU: it matches your own process chain ({', '.join(str(p) for p, _ in hit)}: "
                f"{hit[0][1][:60]}). Narrow the pattern, or kill the PIDs you started.{safer()}")
    if matches_own_command(trigger, command):
        return (f"{trigger.tool}: the pattern also matches this command line, so it would kill the shell that runs it "
                f"(your tool call dies with exit 144). Bracket the first letter (jupyter -> [j]upyter).{safer()}")
    n = len(rows)
    want = confirmed_count(command)
    if want is not None and want == n and n > 0:
        return None
    body = listing(rows) if rows else "  (nothing matches, so there is nothing to kill)"
    if want is not None and n > 0:
        head = f"{trigger.tool}: you confirmed {want}, but now it would terminate {n}:"
    else:
        head = f"{trigger.tool}: would terminate {n}:"
    tail = (f"\nIf that is right, re-run the same command with PKILL_CONFIRM={n} in front "
            f"(or a trailing `# pkill-confirm:{n}`)." if n else "")
    return f"{head}\n{body}{tail}"


def check(command):
    for trigger in find_triggers(command):
        why = judge(trigger, command)
        if why:
            return why
    return None


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command", "")
    why = check(command)
    if why:
        sys.stderr.write(f"Refused by guard-pkill: {why}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
