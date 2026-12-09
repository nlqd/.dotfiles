#!/usr/bin/env python3
"""typed-time-hook.py: PreToolUse hook on Write/Edit/MultiEdit/Bash. Refuses a clock stamp ahead of the clock in files
under the shared roots: in the text written (same rule as claude-bus lint-clock) and in a -YYYYMMDD-HHMM file name.

Why: agents type the time instead of reading it. In one day about a dozen typed stamps landed in shared files across
several lanes, such as a resume file named 1605 at 16:02 and "Follow-up 16:55" written at 16:53. The bus lint caught
none of these because they were files, not messages.
Only lines the call adds are judged (a rewrite carries yesterday's rows), and only stamps up to MAX_AHEAD_MIN ahead:
a typed stamp is a few minutes off, a plan in a report is further out.
Bash: a heredoc body sent with > or >> to a file under a root is judged the same way, its lines the file does not
already have. A $VAR path resolves when the command sets VAR to a literal before the heredoc (F=/x/y.md; cat >> "$F").
A path still holding a $ (F=$(new-file.sh ...)) cannot be placed, so its whole body is judged: a stamp 1-15 min ahead
is wrong in any file.
Not seen: echo/printf, tee, &> and 1>, a second heredoc on the same line, and a relative path after a cd earlier in
the same command.
A path counts when its real form is under a root's real form, so a lane dir that is a link into another root is judged.
Stamps the bus lint cannot read are judged here too: a rough HH:Mx by its first minute, and an exact HH:MM only when
the local UTC offset follows it (14:05 +02, 14:05+0200), which marks it as a now-stamp.
Exit 2 + stderr refuses; anything unexpected allows, so a broken hook never blocks a write.

Config (env):
  TYPED_TIME_ROOTS  colon-separated dirs whose files are judged. Unset: nothing is judged.
  CLAUDE_BUS_BIN    the claude-bus script for lint-clock (default ~/.claude/skills/claude-bus/claude-bus).
  CLAUDE_BUS_NOW    the clock as epoch seconds (a test seam).
"""
import datetime
import json
import os
import re
import subprocess
import sys

ROOTS = [os.path.realpath(os.path.expanduser(r)) for r in os.environ.get("TYPED_TIME_ROOTS", "").split(":") if r]
HEREDOC = re.compile(r"(?<!<)<<(?!<)(-?)\s*\\?(['\"]?)([A-Za-z_][\w.-]*)\2")  # not <<< (a here-string)
TARGET = re.compile(r"(?<![<>0-9&])>>?\s*(['\"]?)([^\s'\";&|<>()]+)\1")
ANY_ASSIGN = re.compile(r"(?:^|(?<=[\s;&|(]))([A-Za-z_]\w*)=", re.MULTILINE)
LITERAL = re.compile(r"(['\"]?)([^\s'\";&|<>()`]*)\1(?=[\s;&|)]|$)")
VAR = re.compile(r"\$\{([A-Za-z_]\w*)\}|\$([A-Za-z_]\w*)")
UNPLACED = "(a $ path)"
BUS = os.environ.get("CLAUDE_BUS_BIN") or os.path.expanduser("~/.claude/skills/claude-bus/claude-bus")
NAME_STAMP = re.compile(r"(\d{8})-([01]\d|2[0-3])([0-5]\d)(?!\d)")
ROUGH_STAMP = re.compile(r"(?<![\d:])([01]\d|2[0-3]):([0-5])x(?![\w:])")
PLAN_BEFORE = re.compile(r"(?i:\b(?:at|by|until|till|due|for|from|after|before|around|eta|deadline|next|was|expires|expected"
                         r"|tomorrow|tonight|(?:mon|tue|wed|thu|fri|sat|sun)\w*)\b)[^,;.\n]{0,16}$")
# A MM-DD date within a few characters of the time says which day it is; another day's time is a quote, not a stamp.
NEAR_DATE = re.compile(r"(?<!\d)(?:\d{4}-)?(\d{2}-\d{2})(?![\d-])")
NEAR_CHARS = 12
MARGIN_MIN = 1
MAX_AHEAD_MIN = 15


def now():
    stamp = os.environ.get("CLAUDE_BUS_NOW")
    return datetime.datetime.fromtimestamp(int(stamp)) if stamp else datetime.datetime.now()


def zone_stamp(at):
    """HH:MM followed by the local UTC offset at `at`: +02, +0200 or +02:00 for +0200."""
    z = at.astimezone().strftime("%z")
    hours, minutes = re.escape(z[:3]), z[3:]
    tail = f"(?::?{minutes})?" if minutes == "00" else f":?{minutes}"
    return re.compile(rf"(?<![\d:])([01]\d|2[0-3]):([0-5]\d)(?![\d:])\s?{hours}{tail}(?!\d)")


def added(new, old):
    seen = set(old.splitlines())
    return "\n".join(line for line in new.splitlines() if line not in seen)


def written_text(tool, args, path):
    if tool == "Write":
        return added(args.get("content", ""), read(path))
    if tool == "Edit":
        return added(args.get("new_string", ""), args.get("old_string", ""))
    if tool == "MultiEdit":
        return "\n".join(added(e.get("new_string", ""), e.get("old_string", "")) for e in args.get("edits", []))
    return ""


def under_roots(path):
    try:
        real = os.path.realpath(path)
    except ValueError:  # a NUL byte: no file can have that name
        return False
    return any(real == root or real.startswith(root + os.sep) for root in ROOTS)


def resolve(word, env=None):
    word = word.replace("${HOME}", "~").replace("$HOME", "~")
    word = VAR.sub(lambda m: (env or {}).get(m.group(1) or m.group(2), m.group(0)), word)
    return None if "$" in word else os.path.expanduser(word)


def assignments(text):
    """VAR -> path for each VAR=literal in text, the last one winning; a value that is not a plain path is skipped."""
    env = {}
    for m in ANY_ASSIGN.finditer(text):
        value = LITERAL.match(text, m.end())   # F=$(...), F=`...` and F=a$b are no literal: F becomes unknown
        path = resolve(value.group(2), env) if value else None
        if path:
            env[m.group(1)] = path
        else:
            env.pop(m.group(1), None)
    return env


def heredoc_writes(command):
    """(path, added text) for each heredoc body the command sends to a file with > or >>."""
    lines, i, shell = command.split("\n"), 0, []  # shell: the lines outside heredoc bodies (a body is file text)
    while i < len(lines):
        m = HEREDOC.search(lines[i])
        if not m:
            shell.append(lines[i])
            i += 1
            continue
        strip_tabs, delim = bool(m.group(1)), m.group(3)
        end = i + 1
        while end < len(lines) and (lines[end].lstrip("\t") if strip_tabs else lines[end]) != delim:
            end += 1
        body = "\n".join(lines[i + 1:end])
        env = assignments("\n".join(shell + [lines[i][:m.start()]]))
        for t in TARGET.finditer(lines[i]):
            path = resolve(t.group(2), env)
            if path is None and "$" in t.group(2):
                yield UNPLACED, body
            elif path and under_roots(path):
                yield path, added(body, read(path))
        shell.append(lines[i])
        i = end + 1


def read(path):
    if not os.path.isfile(path):  # a fifo would block the read
        return ""
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def name_ahead(path, at):
    """The HH:MM of a today-dated -YYYYMMDD-HHMM name that is more than MARGIN_MIN ahead of the clock, else None."""
    for day, hh, mm in NAME_STAMP.findall(os.path.basename(path)):
        if day != at.strftime("%Y%m%d"):
            continue
        ahead = int(hh) * 60 + int(mm) - (at.hour * 60 + at.minute)
        if MARGIN_MIN < ahead <= MAX_AHEAD_MIN:
            return f"{hh}:{mm}"
    return None


def stamp_ahead(text, at):
    """The first rough HH:Mx or HH:MM <offset> stamp in text that is MARGIN_MIN..MAX_AHEAD_MIN ahead of the clock, else None."""
    now_min, today = at.hour * 60 + at.minute, at.strftime("%m-%d")
    for line in text.splitlines():
        for regex, tens in ((ROUGH_STAMP, 10), (zone_stamp(at), 1)):
            for m in regex.finditer(line):
                if PLAN_BEFORE.search(line[:m.start()]):
                    continue
                near = line[max(0, m.start() - NEAR_CHARS):m.end() + NEAR_CHARS]
                if any(day != today for day in NEAR_DATE.findall(near)):
                    continue
                ahead = (int(m.group(1)) * 60 + int(m.group(2)) * tens - now_min) % 1440
                if MARGIN_MIN < ahead <= MAX_AHEAD_MIN:
                    return m.group(0)
    return None


def writes(payload):
    """(path, added text) for each file under the roots that this tool call writes."""
    tool = payload.get("tool_name", "")
    args = payload.get("tool_input") or {}
    if tool == "Bash" and "<<" in (args.get("command") or ""):
        return list(heredoc_writes(args["command"]))
    path = args.get("file_path", "")
    if tool not in ("Write", "Edit", "MultiEdit") or not path or not under_roots(path):
        return []
    return [(path, written_text(tool, args, os.path.realpath(path)))]


def main():
    if not ROOTS:
        return 0
    at = now()
    for path, text in writes(json.load(sys.stdin)):
        stamp = name_ahead(path, at)
        if stamp:
            sys.stderr.write(f"Refused by typed-time-hook: the file name stamp {stamp} is ahead of the clock "
                             f"(now {at:%H:%M}). Name it from date: $(date +%Y%m%d-%H%M).\n")
            return 2
        stamp = stamp_ahead(text, at)
        if stamp:
            sys.stderr.write(f"Refused by typed-time-hook: the stamp {stamp} is ahead of the clock (now {at:%H:%M}). "
                             "Copy the time from date in the same command that writes the file; a plan reads "
                             f"\"due {stamp}\".\n")
            return 2
        lint = subprocess.run([BUS, "lint-clock", "--max-ahead", str(MAX_AHEAD_MIN)], input=text,
                              capture_output=True, text=True, errors="replace", timeout=10)
        if lint.returncode == 3:
            sys.stderr.write(f"Refused by typed-time-hook: {lint.stdout.strip()}\n")
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
