#!/usr/bin/env python3
"""claim-lint.py [FILE]: flag count claims ("all 9 lanes", "none of the 12", "only 2") that carry no MEASURED label
and no source on the same line (or, for a line ending ":", in the list under it). Reads FILE or stdin; prints each offending line; exit 1 if any, else 0.

Why: unchecked count claims kept reaching the user, most of them a count built from one sample or a proxy ("all lanes
loaded" from one lane). A source is a link, a path, a PR or commit id, a code span or the word "source". Quoted lines
(">") are someone else's words and are skipped. A guard on outgoing messages can import problems() from here.
"""
import re
import sys

NUMBER = r"(?:\d+|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"  # no "one": "each one", "the only one"
CLAIM = re.compile(r"\b(?:all|every|each|none|only|both)\b(?:\s+(?:of|the|one|these|those|our|its))*\s+" + NUMBER + r"\b"
                   r"(?!\s*(?:s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|days?|weeks?|months?|years?)\b)",  # "every 15 min" is a rate
                   re.IGNORECASE)
LABEL = re.compile(r"\bMEASURED\b")
SOURCE = re.compile(r"https?://|~/|(?<!\w)/\w+/\w|#\d{2,}|`[^`]+`|\b[Ss]ource\b"
                    r"|\b(?=[0-9a-f]*[a-f])(?=[0-9a-f]*\d)[0-9a-f]{7,40}\b")


def problems(text):
    """(line number, line) for each count claim with no MEASURED label and no source on its line."""
    lines = text.splitlines()
    out = []
    for n, line in enumerate(lines, 1):
        if line.lstrip().startswith(">"):
            continue
        if CLAIM.search(line) and not LABEL.search(line) and not SOURCE.search(line + below(lines, n, line)):
            out.append((n, line.strip()))
    return out


def below(lines, n, line):
    """The lines under a claim that ends with ":" up to the first blank one: its list of sources."""
    if not line.rstrip().endswith(":"):
        return ""
    block = []
    for nxt in lines[n:]:
        if not nxt.strip():
            break
        block.append(nxt)
    return "\n" + "\n".join(block)


def main(argv):
    text = open(argv[1]).read() if len(argv) > 1 else sys.stdin.read()
    found = problems(text)
    for n, line in found:
        print(f"line {n}: a count claim with no MEASURED label or source: {line}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
