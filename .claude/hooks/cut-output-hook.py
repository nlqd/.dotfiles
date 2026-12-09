#!/usr/bin/env python3
"""cut-output-hook.py: Claude Code hook that warns when `grep|rg|find ... | head -n N` returned exactly N lines.

Why: a recurring mistake is `git grep ... | head --lines=12` whose output was silently CUT at the limit, followed by a
claim ("only config.yml calls X", "no other caller") that rests on the cut output. The warning comes at the moment the
cut happens. It stays silent unless the cut really happened (stdout has exactly N
non-empty lines), which keeps the noise near zero.

Event (hook JSON on stdin): PostToolUse Bash. Fires only when a pipeline has a search producer directly followed by
`| head` or `| tail` with a numeric limit, that head/tail is the LAST stage, and the command's stdout has exactly N
non-empty lines. Several pipelines in one command (&&, ;, ||, newline) are split; only a pipeline that holds the probe is
judged, but the line count is the whole command's stdout, so a command that prints more than the probe pipeline stays silent.
Output: {"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "..."}}.
Never fails the session: any error is logged to $TRACKER_DIR/errors and exits 0.
Env seam for tests: TRACKER_DIR.
"""
import json
import os
import re
import shlex
import sys
import traceback

STATE_DIR = os.environ.get("TRACKER_DIR", os.path.expanduser("~/.cache/cut-output-hook"))

PRODUCERS = {"grep", "egrep", "fgrep", "rg", "find", "fd", "ag", "ack"}
# words that only wrap the real command
PREFIXES = {"env", "sudo", "command", "time", "nice", "nohup", "exec"}
PIPES = {"|", "|&"}
# Ends a pipeline. Redirections (>, >>, >&, <) are NOT here: they stay inside their segment.
SEPARATORS = {"&&", "||", ";", ";;", "&", "(", ")"}
ASSIGN_RE = re.compile(r"[A-Za-z_]\w*=")
GLUED_LIMIT_RE = re.compile(r"-n(\d+)|-(\d+)|--lines=(\d+)")


def response_stdout(payload):
    """What the command printed on stdout. A dict's stderr is left out: it does not pass through `head`."""
    r = payload.get("tool_response", "")
    if isinstance(r, dict):
        return "\n".join(str(r.get(k) or "") for k in ("stdout", "output", "content"))
    return str(r)


HEREDOC_RE = re.compile(r"(?<!<)<<(?!<)(-?)\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")


def strip_heredocs(command):
    """The command without its heredoc bodies: the body is text for the program, not shell, so a `rg x | head -3` inside it is no probe.

    The line that opens a heredoc stays (a pipeline can continue on it); the body and its terminator go. <<- allows a tab-indented
    terminator. A here-string (<<<) is not a heredoc.
    """
    kept, ends = [], []
    for line in command.split("\n"):
        if ends:
            word, dash = ends[0]
            if (line.lstrip("\t") if dash else line) == word:
                ends.pop(0)
            continue
        kept.append(line)
        ends = [(m.group(3), m.group(1) == "-") for m in HEREDOC_RE.finditer(line)]
    return "\n".join(kept)


def newlines_to_semicolons(command):
    """A newline outside quotes ends a command like `;` does. shlex would treat it as a space."""
    out = []
    quote = None
    escaped = False
    for ch in command:
        if escaped:
            escaped = False
        elif ch == "\\" and quote != "'":
            escaped = True
        elif quote:
            if ch == quote:
                quote = None
        elif ch in "'\"":
            quote = ch
        elif ch == "\n":
            ch = " ; "
        out.append(ch)
    return "".join(out)


def pipelines(command):
    """Each pipeline of the command as a list of segments, each segment a list of raw tokens.

    posix=False keeps the quotes on a token, so a quoted '|' is never mistaken for the operator.
    Raises ValueError on an unbalanced quote.
    """
    lex = shlex.shlex(newlines_to_semicolons(command), posix=False, punctuation_chars=True)
    lex.whitespace_split = True
    result, pipeline, segment = [], [], []
    for tok in lex:
        if tok in PIPES:
            pipeline.append(segment)
            segment = []
        elif tok in SEPARATORS:
            pipeline.append(segment)
            result.append(pipeline)
            pipeline, segment = [], []
        else:
            segment.append(tok)
    pipeline.append(segment)
    result.append(pipeline)
    return result


def unquote(tok):
    return tok[1:-1] if len(tok) >= 2 and tok[0] == tok[-1] and tok[0] in "'\"" else tok


def command_words(segment):
    """The segment's words without quotes, past env/sudo-style prefixes and VAR=value assignments."""
    words = [unquote(t) for t in segment]
    i = 0
    while i < len(words) and (words[i] in PREFIXES or ASSIGN_RE.match(words[i])):
        i += 1
    return words[i:]


def producer_of(segment):
    """"grep", "git grep", ... or None."""
    words = command_words(segment)
    if not words:
        return None
    name = os.path.basename(words[0])
    if name in PRODUCERS:
        return name
    if name == "git":
        rest = iter(words[1:])
        for w in rest:
            if w in ("-C", "-c"):
                next(rest, None)
            elif not w.startswith("-"):
                return "git grep" if w == "grep" else None
    return None


def limiter_of(segment):
    """("head" | "tail", N) for a head/tail with a numeric line limit, else None."""
    words = command_words(segment)
    if not words or os.path.basename(words[0]) not in ("head", "tail"):
        return None
    args = words[1:]
    for i, w in enumerate(args):
        glued = GLUED_LIMIT_RE.fullmatch(w)
        if glued:
            n = next(g for g in glued.groups() if g)
        elif w in ("-n", "--lines"):
            # `head -n -5` (all but the last 5) and `tail -n +5` (from line 5) are not limits
            if i + 1 >= len(args) or not args[i + 1].isdigit():
                return None
            n = args[i + 1]
        else:
            continue
        return os.path.basename(words[0]), int(n)
    return None


def cuts_of(command):
    """[(producer, head|tail, N)] for every probe piped straight into a last-stage head/tail with a limit."""
    found = []
    for pipeline in pipelines(strip_heredocs(command)):
        for i, segment in enumerate(pipeline[:-1]):
            producer = producer_of(segment)
            limit = limiter_of(pipeline[i + 1])
            if producer and limit and i + 1 == len(pipeline) - 1:
                found.append((producer, *limit))
    return found


def warning(producer, which, n):
    return (f"cut-output: {producer} piped to {which} {n} returned exactly {n} lines, so more matches may exist; "
            "do not use this output for an absence claim ('only X', 'no other'): list all matches or count them first.")


def on_bash(payload):
    tool_input = payload.get("tool_input")
    command = tool_input.get("command") if isinstance(tool_input, dict) else None
    if not isinstance(command, str):
        return []
    try:
        cuts = cuts_of(command)
    except ValueError:
        return []
    shown = len([line for line in response_stdout(payload).splitlines() if line.strip()])
    return [warning(*cut) for cut in cuts if cut[2] >= 1 and cut[2] == shown][:1]


def log_error():
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(os.path.join(STATE_DIR, "errors"), "a") as f:
        f.write(traceback.format_exc() + "\n")


def main():
    payload = json.load(sys.stdin)
    if not isinstance(payload, dict):
        return
    if payload.get("hook_event_name") != "PostToolUse" or payload.get("tool_name") != "Bash":
        return
    lines = on_bash(payload)
    if lines:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "\n".join(lines)}}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        try:
            log_error()
        except OSError:
            pass
    sys.exit(0)
