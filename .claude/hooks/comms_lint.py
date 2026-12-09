#!/usr/bin/env python3
"""comms_lint.py [FILE]: lint a chat post (Slack or alike) for brief, terse, verified, effective.

Effective = the reader gets the point from line 1 alone, knows what (if anything) they must do, and has
nothing to read that does not serve that. So:
- BRIEF: at most MAX_WORDS words (links and code spans not counted) and MAX_LINES non-empty lines.
- TERSE: no filler phrases (FILLER).
- VERIFIED: no hedges (likely, probably, seems, maybe, flake...): say it is checked, or say plainly what is not
  checked yet. A number with a unit names where it came from on its line (a link, #PR, a sha, "from Grafana"),
  or line 1 names the source for the whole post.
- ENCAPSULATED: our inner workings stay inside. No MEASURED/INFERRED/ESTIMATED labels, no agent or lane names,
  no internal tracker ids. Readers outside need the result, not how the agents run.
  The built-in words are the evidence labels plus claude-bus and subagent(s). Project words (lane names, agent
  names, board id shapes) come from the file named by COMMS_LINT_INTERNAL: one regex per line, matched as a
  whole word, case-sensitive; blank lines and lines starting with # are skipped. Unset or unreadable: built-ins only.
- EFFECTIVE: line 1 is the point, not a greeting or preamble; at most one question, and it is in the last line.
Quoted lines (">") are someone else's words and are skipped. Reads FILE or stdin; prints problems; exit 1 if any.
Imported by slack-post-guard.py.
"""
import os
import re
import sys

MAX_WORDS = 110
MAX_LINES = 7
MAX_FIRST_LINE_WORDS = 30

FILLER = re.compile(
    r"\b(?:just wanted to|i hope|hope this helps|please let me know|let me know if|feel free|happy to help"
    r"|as (?:mentioned|discussed|noted) (?:above|before|earlier)|it(?:'s| is) worth noting|in order to|basically"
    r"|great question|quick update|just a heads up|to be honest|i believe|i think|needless to say"
    r"|at the end of the day|going forward)\b",
    re.IGNORECASE)
BUILTIN_INTERNAL = [r"MEASURED", r"INFERRED", r"ESTIMATED", r"claude-bus", r"subagents?"]


def internal_words():
    path = os.environ.get("COMMS_LINT_INTERNAL", "")
    if not path:
        return []
    try:
        with open(os.path.expanduser(path)) as f:
            return [line.strip() for line in f if line.strip() and not line.lstrip().startswith("#")]
    except OSError:
        return []


INTERNAL = re.compile(r"\b(?:" + "|".join(f"(?:{w})" for w in BUILTIN_INTERNAL + internal_words()) + r")\b")
HEDGE = re.compile(r"\b(?:likely|probably|possibly|seems?|apparently|maybe|perhaps|might|should be fine|flaky|flakes?|flaked)\b", re.IGNORECASE)
OPENER = re.compile(r"^\W*(?:hi|hey|hello|update|quick|so|here(?:'s| is| are)|fyi|just)\b", re.IGNORECASE)
NUMBER_UNIT = re.compile(r"\b\d+(?:\.\d+)?\s?(?:%|gi|gib|gb|mi|mib|mb|ti|tib|ms|s|sec|min|mins|h|hrs?|hours?|days?|x)\b"
                         r"|\b\d+\s?of\s?\d+\b|\b\d+/\d+\s+(?:passed|failed|green|red|tests?|checks?|runs?|builds?|pods?)\b",
                         re.IGNORECASE)  # "11/20" alone is a date, not a count
SOURCE = re.compile(r"https?://|#\d{2,}|\bsource\b|\b(?=[0-9a-f]*[a-f])(?=[0-9a-f]*\d)[0-9a-f]{7,40}\b"
                    r"|\b(?:from|per|in|via|by)\s+(?:the\s+)?(?:console|logs?|prometheus|grafana|jenkins|git|github|ci|test reports?"
                    r"|circleci|kubectl|the pod|the run|the build)\b", re.IGNORECASE)
LINK_OR_CODE = re.compile(r"https?://\S+|`[^`]*`|<[^>]+>")


QUOTED = re.compile(r'"[^"]*"|“[^”]*”')


def own_lines(text):
    """Our own prose lines: no quotes (">"), no code-block lines, curly apostrophes made straight."""
    out, in_code = [], False
    for n, line in enumerate(text.replace("’", "'").splitlines(), 1):
        if line.lstrip().startswith("```"):
            in_code = not in_code
            continue
        if in_code or not line.strip() or line.lstrip().startswith(">"):
            continue
        out.append((n, line))
    return out


def labelled(lines, n):
    """A source on the line, or on line 1 (which then covers the post)."""
    return bool(SOURCE.search(dict(lines)[n]) or (lines and SOURCE.search(lines[0][1])))


def has_source(line):
    return bool(SOURCE.search(line))


def problems(text):
    lines = own_lines(text)
    out = []
    words = len(LINK_OR_CODE.sub(" ", " ".join(line for _, line in lines)).split())
    if words > MAX_WORDS:
        out.append(f"brief: {words} words, max {MAX_WORDS}; cut to the outcome, the evidence that carries it, and the ask")
    if len(lines) > MAX_LINES:
        out.append(f"brief: {len(lines)} lines, max {MAX_LINES}; fold or drop the least needed")
    for n, line in lines:
        m = FILLER.search(line)
        if m:
            out.append(f"terse: line {n} has filler '{m.group(0)}'")
        m = INTERNAL.search(line)
        if m:
            out.append(f"encapsulated: line {n} has internal '{m.group(0)}'; say the result, not how we work")
        m = HEDGE.search(line)
        if m:
            out.append(f"verified: line {n} hedges with '{m.group(0)}'; check it, or say plainly it is not checked yet")
        elif NUMBER_UNIT.search(line) and not labelled(lines, n):
            out.append(f"verified: line {n} has a number with no source (a link, #PR, sha, or 'from Grafana')")
    if lines:
        first = lines[0][1]
        if OPENER.search(first):
            out.append("effective: line 1 opens with a greeting or preamble; start with the point")
        if len(LINK_OR_CODE.sub(" ", first).split()) > MAX_FIRST_LINE_WORDS:
            out.append(f"effective: line 1 is over {MAX_FIRST_LINE_WORDS} words; it should carry the point alone")
    questions = [n for n, line in lines if "?" in QUOTED.sub(" ", LINK_OR_CODE.sub(" ", line))]
    if len(questions) > 1:
        out.append(f"effective: {len(questions)} questions (lines {questions}); ask one")
    elif questions and questions[0] != lines[-1][0]:
        out.append(f"effective: the question is on line {questions[0]}; put the ask in the last line")
    return out


def main():
    text = open(sys.argv[1]).read() if len(sys.argv) > 1 else sys.stdin.read()
    found = problems(text)
    for p in found:
        print(p)
    sys.exit(1 if found else 0)


if __name__ == "__main__":
    main()
