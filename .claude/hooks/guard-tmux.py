#!/usr/bin/env python3
"""PreToolUse hook for Bash: refuse tmux calls aimed at a pane we are not meant to drive.

Why: an agent once ran `tmux send-keys` into the user's own pane while it was running vim, and
`tmux capture-pane` of an editor pane, which pulled a credentials note into the model's context.

For send-keys/send, pipe-pane/pipep and capture-pane/capturep with a literal -t target, the hook asks
tmux (one read-only display-message) which pane that is and what runs in it, then decides:
  - send-keys, pipe-pane: allowed for a roster pane or a pane running a shell.
  - capture-pane: refused when the pane runs an editor or a pager, even a roster pane.
  - send-keys C-c (not -l) into a window named *-watch: refused, it kills the long watch running there (an agent
    once did it twice in a day to reuse the window). Probes go to their own window.
A caller whose own pane ($TMUX_PANE) sits in the owner session is the user, never an agent: allowed.
Targets in that session stay protected from everyone else.
No -t (the caller's own pane), a target holding $ or a backtick (cannot judge), a pane that does not
exist, a failing tmux: all allowed. This guard must never be the reason a legitimate call dies.

Reads the hook JSON on stdin. Exit 2 with the reason on stderr refuses; exit 0 allows.
Config:
  GUARD_ROSTER              a TSV of panes agents may drive: column 1 a name, column 2 session:window or
                            session:window.pane; lines starting with # are skipped. Unset or unreadable: no roster,
                            so only shell panes take send-keys and pipe-pane.
  GUARD_TMUX_OWNER_SESSION  the tmux session the user works in; a caller there is never refused. Unset: no one is exempt.
  GUARD_TMUX_LOG            refusal count log, one line per refusal (default ~/.cache/claude-bus/guard-tmux.log).
  GUARD_TMUX                the tmux binary (default tmux), a seam for tests.
Gaps: commands inside `ssh host '...'`, xargs, eval, and functions or aliases are not looked into;
only bash/sh/zsh -c strings are.
"""
import json
import os
import re
import subprocess
import sys
import time

SHELLS = {"zsh", "bash", "sh", "dash", "fish"}
EDITORS = {"vim", "nvim", "vi", "view", "nano", "emacs", "micro", "hx", "helix", "pico", "ed"}
PAGERS = {"less", "more", "man"}
FORMAT = "#{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{window_name}"
# Ctrl-C as tmux key names; with -l the same words are typed as literal text
CTRL_C = {"C-c", "c-c", "^C", "^c"}

SEND, CAPTURE, PIPE = "send-keys", "capture-pane", "pipe-pane"
CANONICAL = {"send-keys": SEND, "send": SEND, "capture-pane": CAPTURE, "capturep": CAPTURE,
             "pipe-pane": PIPE, "pipep": PIPE}
# Flags that take a value, per subcommand (tmux 3.x); everything else is a switch.
VALUE_FLAGS = {SEND: "tNc", CAPTURE: "bEStc", PIPE: "t"}
GLOBAL_VALUE_FLAGS = "LSfcT"
PREFIXES = {"sudo", "env", "command", "exec", "nohup", "time", "doas"}
PREFIX_VALUE_FLAGS = {"sudo": "ug", "doas": "u"}
SHELL_CMDS = {"bash", "sh", "zsh", "dash"}
RESERVED = {"{", "!", "if", "then", "elif", "else", "while", "until", "do"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
PANE = re.compile(r"^\S+:\d+(\.\d+)?$")
OPERATOR_CHARS = ";&|"


def scan(s):
    """Segments (lists of words) split at ; & | ( ) and newlines. Quotes are folded into their word,
    comments and heredoc bodies dropped. Raises ValueError on an unterminated quote."""
    segs, words, cur, heredocs = [], [], [], []
    i, n = 0, len(s)

    def flush():
        nonlocal cur
        if cur:
            words.append("".join(cur))
            cur = []

    def cut():
        nonlocal words
        flush()
        if words:
            segs.append(words)
        words = []

    while i < n:
        c = s[i]
        if c == "\n":
            cut()
            i += 1
            for delim, strip_tabs in heredocs:
                while i < n:
                    end = s.find("\n", i)
                    end = n if end == -1 else end
                    line = s[i:end]
                    i = min(end + 1, n)
                    if (line.lstrip("\t") if strip_tabs else line) == delim:
                        break
            heredocs = []
        elif c in " \t":
            flush()
            i += 1
        elif c == "\\":
            if i + 1 < n and s[i + 1] != "\n":
                cur.append(s[i + 1])
            i += 2
        elif c == "'":
            end = s.find("'", i + 1)
            if end == -1:
                raise ValueError("unterminated single quote")
            cur.append("")
            cur.append(s[i + 1:end])
            i = end + 1
        elif c == '"':
            cur.append("")
            i += 1
            while True:
                if i >= n:
                    raise ValueError("unterminated double quote")
                if s[i] == '"':
                    i += 1
                    break
                if s[i] == "\\" and i + 1 < n and s[i + 1] in '"\\$`':
                    i += 1
                cur.append(s[i])
                i += 1
        elif c == "#" and not cur:
            while i < n and s[i] != "\n":
                i += 1
        elif c in OPERATOR_CHARS or c in "()":
            cut()
            i += 1
        elif s.startswith("<<", i) and not s.startswith("<<<", i):
            flush()
            i += 2
            strip_tabs = s.startswith("-", i)
            i += strip_tabs
            while i < n and s[i] in " \t":
                i += 1
            delim = ""
            while i < n and s[i] not in " \t\n;&|()<>":
                if s[i] not in "'\"\\":
                    delim += s[i]
                i += 1
            heredocs.append((delim, strip_tabs))
        else:
            cur.append(c)
            i += 1
    cut()
    return segs


def base(word):
    return word.rsplit("/", 1)[-1]


def strip_prefixes(seg):
    i = 0
    while i < len(seg):
        w = seg[i]
        if ASSIGNMENT.match(w) or w in RESERVED:
            i += 1
        elif base(w) in PREFIXES:
            values = PREFIX_VALUE_FLAGS.get(base(w), "")
            i += 1
            while i < len(seg) and seg[i].startswith("-") and len(seg[i]) > 1:
                takes_value = len(seg[i]) == 2 and seg[i][1] in values
                i += 2 if takes_value else 1
            while i < len(seg) and ASSIGNMENT.match(seg[i]):
                i += 1
        else:
            break
    return seg[i:]


def parse_tmux(args):
    """(canonical subcommand, target or None, server flags, words after the subcommand) of a tmux argument list,
    or None if the subcommand is out of scope. Server flags are the -L/-S ones, which pick the server to ask."""
    i, glob = 0, []
    while i < len(args) and args[i].startswith("-") and len(args[i]) > 1:
        flag = args[i]
        glued = flag[2:]
        value = glued
        if flag[1] in GLOBAL_VALUE_FLAGS and not glued and i + 1 < len(args):
            value = args[i + 1]
            i += 1
        if flag[1] in "LS":
            glob += [flag[:2], value]
        i += 1
    if i >= len(args) or args[i] not in CANONICAL:
        return None
    sub = CANONICAL[args[i]]
    rest, target = args[i + 1:], None
    j = 0
    while j < len(rest) and target is None:
        w = rest[j]
        if w.startswith("-") and len(w) > 1 and not w.startswith("--"):
            for k, ch in enumerate(w[1:], start=1):
                if ch in VALUE_FLAGS[sub]:
                    glued = w[k + 1:]
                    value = glued if glued else (rest[j + 1] if j + 1 < len(rest) else "")
                    if ch == "t":
                        target = value
                    elif not glued:
                        j += 1
                    break
        j += 1
    return sub, target, glob, rest


def load_roster():
    path = os.environ.get("GUARD_ROSTER")
    entries = []
    if not path:
        return entries
    try:
        with open(path) as f:
            for line in f:
                if line.startswith("#"):
                    continue
                cols = line.rstrip("\n").split("\t")
                if len(cols) > 1 and PANE.match(cols[1].strip()):
                    entries.append(cols[1].strip())
    except OSError:
        pass
    return entries


def in_roster(resolved, roster):
    window = resolved.rsplit(".", 1)[0]
    return any(e == resolved or ("." not in e.split(":", 1)[1] and e == window) for e in roster)


def resolve(target, glob):
    tmux = os.environ.get("GUARD_TMUX", "tmux")
    try:
        done = subprocess.run([tmux, *glob, "display-message", "-p", "-t", target, FORMAT],
                              capture_output=True, text=True, timeout=5, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return None
    line = done.stdout.strip()
    if done.returncode != 0 or "|" not in line:
        return None
    resolved, cmd, window = (line.split("|", 2) + [""])[:3]
    return resolved, cmd, window


def caller_session():
    pane = os.environ.get("TMUX_PANE")
    if not pane:
        return None
    tmux = os.environ.get("GUARD_TMUX", "tmux")
    try:
        done = subprocess.run([tmux, "display-message", "-p", "-t", pane, "#{session_name}"],
                              capture_output=True, text=True, timeout=5, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout.strip() if done.returncode == 0 else None


def bare_name(target):
    """A target with no colon that spells a name (session or window), else None."""
    if ":" in target:
        return None
    name = re.sub(r"\.\d+$", "", target).removeprefix("=")
    if not name or name.isdigit() or name[0] in "@%{!+-^$":
        return None
    return name


def asked_names(target):
    """The session and window NAMES a session:window[.pane] target spells out; None where it gives an index, an id,
    a special token or nothing. A leading '=' is tmux's exact-match form."""
    if ":" not in target:
        return None, None
    session, rest = target.split(":", 1)
    window = re.sub(r"\.\d+$", "", rest).removeprefix("=")
    session = session.removeprefix("=")
    if not window or window.isdigit() or window[0] in "@%{!+-^$":
        window = None
    if not session or session[0] in "$%@":
        session = None
    return session, window


def judge(sub, target, glob, keys=()):
    if not target or "$" in target or "`" in target:
        return None
    found = resolve(target, glob)
    if found is None:
        return None
    resolved, cmd, window = found
    # tmux matches a session or window name by prefix (and glob) when no name is exact, so a mistyped name
    # still sends keys, into another window (measured on tmux: a target in session "w" hit session "w-other").
    asked_session, asked_window = asked_names(target)
    if sub in (SEND, PIPE):
        bare = bare_name(target)
        if bare is not None and bare not in (resolved.split(":", 1)[0], window):
            return (f"{sub} to {target}: tmux resolved it to {resolved}, window '{window}', and neither the session "
                    f"nor the window is named '{bare}'. tmux matches a name by prefix, so the keys would land in "
                    f"another pane. Use session:window with exact names, or a pane id (%N).")
        if asked_session is not None and asked_session != resolved.split(":", 1)[0]:
            return (f"{sub} to {target}: tmux resolved it to {resolved}, not a session named '{asked_session}'. "
                    f"tmux matches a session name by prefix, so the keys would land in another session. Use the "
                    f"exact session name (tmux list-sessions -F '#S').")
        if asked_window is not None and asked_window != window:
            return (f"{sub} to {target}: tmux resolved it to {resolved}, window '{window}', not a window named "
                    f"'{asked_window}'. tmux matches a window name by prefix, so the keys would land in another "
                    f"window. Use the exact window name (tmux list-windows -t <session> -F '#W') or the index.")
    if sub == SEND and window.endswith("-watch") and "-l" not in keys and CTRL_C & set(keys):
        return (f"send-keys C-c to {target} ({resolved}, window '{window}'): a *-watch window holds a long-running "
                f"watch and C-c kills it. Run the probe in its own window instead: tmux new-window -d -n <probe> "
                f"'<command>', or send it to your probe window. To restart the watch on purpose: tmux respawn-window -k -t "
                f"{target} '<watch command>'.")
    if sub == CAPTURE:
        if cmd in EDITORS or cmd in PAGERS:
            return (f"capture-pane of {target} ({resolved}) which runs '{cmd}': an editor or pager, its "
                    f"screen may hold private text. If this is the user's pane, do not read it; ask.")
        return None
    if cmd in SHELLS or in_roster(resolved, load_roster()):
        return None
    return (f"{sub} to {target} ({resolved}) which runs '{cmd}': not a shell and not a roster pane. "
            f"If this is the user's pane, do not type into it; ask.")


def check_segments(segs, depth=0):
    for seg in segs:
        seg = strip_prefixes(seg)
        if not seg:
            continue
        if base(seg[0]) == "tmux":
            parsed = parse_tmux(seg[1:])
            if parsed:
                sub, target, glob, rest = parsed
                why = judge(sub, target, glob, keys=tuple(rest))
                if why:
                    return why
        elif base(seg[0]) in SHELL_CMDS and depth < 3:
            for k, w in enumerate(seg[1:-1], start=1):
                if re.match(r"^-[A-Za-z]*c$", w):
                    why = check(seg[k + 1], depth + 1)
                    if why:
                        return why
    return None


def check(command, depth=0):
    try:
        segs = scan(command)
    except ValueError:
        return None
    return check_segments(segs, depth)


def log_refusal(why):
    """One line per refusal (time, lane, first words of the reason), never the command: so refusals can be counted."""
    log = os.environ.get("GUARD_TMUX_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-tmux.log")
    try:
        with open(log, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\t{os.environ.get('DBOX_LANE', '')}\t{why[:40]}\n")
    except OSError:
        pass  # the log only counts refusals; losing a line must not change the decision


def main():
    try:
        payload = json.load(sys.stdin)
        if payload.get("tool_name") != "Bash":
            return 0
        command = (payload.get("tool_input") or {}).get("command", "")
        if not isinstance(command, str):
            return 0
    except (ValueError, AttributeError):
        return 0
    why = check(command)
    owner = os.environ.get("GUARD_TMUX_OWNER_SESSION")
    # Asked only after a refusal, so the common allowed call costs no extra tmux round trip.
    if why and not (owner and caller_session() == owner):
        log_refusal(why)
        sys.stderr.write(f"Refused by guard-tmux: {why}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
