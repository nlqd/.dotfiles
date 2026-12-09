#!/usr/bin/env python3
"""guard-bus-pipe.py: PreToolUse hook for Bash. Refuses a `claude-bus send|send-path|dispatch|reply` piped into any
command, unless pipefail is set earlier in the same command or every later stage is a grep/rg that keeps the
'sent <id>' line. Nothing needs a send's output except a check for that line.

Why: a pipe's exit status is its last command's, so the bus refusal (exit 3/4) is lost, and tail can cut the refusal
text too. This kept recurring, and once several briefs were never delivered while the sender thought they were.
A grep that matches 'sent <id> -> <peer>' exits 1 when the send was refused, so it keeps the failure; an inverted
grep does not.

Tokenizing is guard-zsh.py's scan (GUARD_ZSH_PATH, default next to this file). Refusals append a row to
GUARD_BUS_PIPE_LOG (default ~/.cache/claude-bus/guard-bus-pipe.tsv). Exit 2 + stderr refuses; anything unexpected
allows: a broken guard never blocks a session.
"""
import importlib.util
import json
import os
import re
import sys
import time

SEND_VERBS = {"send", "send-path", "dispatch", "reply"}
GREPS = {"grep", "rg"}
SHELLS = {"bash", "sh", "zsh"}
PIPES = {"|", "|&"}
SENT_LINE = "sent 1790000000333333333-123456789 -> peer"
LOG = os.environ.get("GUARD_BUS_PIPE_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-bus-pipe.tsv")


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def command_words(stage, tok):
    """The stage's words from its command name on: env assignments and reserved words skipped."""
    words = [w.text for w in stage]
    i = 0
    while i < len(words) and (words[i] in tok.RESERVED or words[i] == "do" or tok.ASSIGNMENT.match(words[i])):
        i += 1
    return words[i:]


def is_send(words):
    if words and os.path.basename(words[0]) in SHELLS:
        words = words[1:]
    return len(words) >= 2 and os.path.basename(words[0]) == "claude-bus" and words[1] in SEND_VERBS


def sets_pipefail(words):
    if not words:
        return False
    if words[0] == "setopt":
        return any(w.lower().replace("_", "") == "pipefail" for w in words[1:])
    if words[0] == "set":
        return any(a.startswith("-") and "o" in a and b == "pipefail" for a, b in zip(words[1:], words[2:]))
    return False


def grep_pattern(args):
    """(pattern, inverted) of a grep's arguments, or (None, inverted) when it cannot be read."""
    pattern, inverted, i = None, False, 0
    while i < len(args):
        a = args[i]
        if a in ("-v", "--invert-match") or (re.fullmatch(r"-[A-Za-z]+", a) and "v" in a):
            inverted = True
        if a in ("-e", "--regexp"):
            return (args[i + 1] if i + 1 < len(args) else None), inverted
        if a.startswith("--regexp="):
            return a.split("=", 1)[1], inverted
        if not a.startswith("-") and pattern is None:
            pattern = a
        i += 1
    return pattern, inverted


def keeps_sent_line(words):
    pattern, inverted = grep_pattern(words[1:])
    if inverted or pattern is None:
        return False
    try:
        return re.search(pattern.replace(r"\|", "|"), SENT_LINE) is not None
    except re.error:
        return False


def without_redirect_amps(tokens):
    """guard-zsh scans the & of 2>&1 and &>file as an operator; here it is part of a redirect, not a pipeline end."""
    out = []
    for i, t in enumerate(tokens):
        if t == "&":
            before = out[-1] if out else None
            after = tokens[i + 1] if i + 1 < len(tokens) else None
            if not isinstance(before, str) and before is not None and before.text.endswith((">", "<")):
                continue
            if after is not None and not isinstance(after, str) and after.text.startswith(">"):
                continue
        out.append(t)
    return out


def pipelines(tokens):
    """The stages of each pipeline; any operator but a pipe, or a paren, ends one."""
    stages, cur = [], []
    for t in without_redirect_amps(tokens) + [";"]:
        if isinstance(t, str):
            stages.append(cur)
            cur = []
            if t not in PIPES:
                yield [s for s in stages if s]
                stages = []
        else:
            cur.append(t)


def hidden_send(command, tok):
    pipefail = False
    for stages in pipelines(tok.scan(command)):
        names = [command_words(s, tok) for s in stages]
        if len(names) == 1 and sets_pipefail(names[0]):
            pipefail = True
            continue
        sent_at = next((i for i, w in enumerate(names) if is_send(w)), None)
        if sent_at is None or pipefail:
            continue
        for words in names[sent_at + 1:]:
            name = os.path.basename(words[0]) if words else ""
            if not (name in GREPS and keeps_sent_line(words)):
                return name or "a command"
    return None


def main():
    payload = json.load(sys.stdin)
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or "claude-bus" not in command:
        return 0
    found = hidden_send(command, load_tokenizer())
    if found is None:
        return 0
    try:
        with open(LOG, "a") as log:
            log.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')}\t{os.environ.get('DBOX_LANE', '')}\t{found}\n")
    except OSError:
        pass
    sys.stderr.write(
        f"Refused by guard-bus-pipe: a claude-bus send piped into {found} loses its exit status, so a refusal "
        "(exit 3) looks like a delivery (briefs have been lost this way). Drop the pipe "
        "(claude-bus send ... >/dev/null && echo sent), put 'set -o pipefail;' first, or grep for the "
        "'sent <id>' line.\n")
    return 2


if __name__ == "__main__":
    try:
        code = main()
    except (Exception, SystemExit):
        code = 0
    sys.exit(code)
