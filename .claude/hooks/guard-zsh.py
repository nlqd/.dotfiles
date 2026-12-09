#!/usr/bin/env python3
"""PreToolUse hook for Bash: refuse five shell pitfalls before they cost a round trip.

1. zsh expands an unquoted word that starts with = to a command path (EQUALS option), so
   `echo =====` fails with "= not found". Quoted words are not expanded.
2. Assigning to a zsh special variable (path is tied to PATH, status is read-only, ...) breaks
   the shell or the command. Upper-case PATH, FPATH etc. are normal variables.
3. An unbraced `$name:X` is a history modifier (:t, :s, :r, :a ...), unquoted or inside double quotes, so
   `ls $r:src/main.rs` mangles the path. Single quotes, `${name}:` and heredoc bodies are not checked.
   Positional `$1:t` is a modifier too but is not refused.
4. `for x in $NAME` is one item when NAME is a scalar: zsh does not split words. Refused only when
   the same command sets NAME as a scalar, since an array splits fine.
5. An unquoted heredoc (<<EOF) runs a backtick or $( in its body as a command, so a backticked command in a
   note really runs. Quoted delimiters, escapes, $(( )) and a plain $(date ...) pass.

Reads the hook JSON on stdin. Exit 2 with the reason on stderr refuses the call; exit 0 allows it.
Any doubt (garbage stdin, unterminated quote, unknown shape) allows. No state.
Optional ledger: when GUARD_ZSH_LOG_ERROR names a script and the refused session is a claude-bus lane
(DBOX_LANE with a bus meta file), the hook runs `script LANE process WHAT WHY` with LOG_ERROR_LEDGER set to
GUARD_ZSH_ERRORS. That is its only subprocess.
Gap: `for path in ...` and `local path` (no assignment) are not handled.
"""
import json
import os
import re
import sys
import time

LOG_ERROR = os.environ.get("GUARD_ZSH_LOG_ERROR", "")
ERRORS = os.environ.get("GUARD_ZSH_ERRORS", "")
BUS = os.environ.get("GUARD_ZSH_BUS_ROOT") or os.path.expanduser("~/.cache/claude-bus")
SPECIAL = {"path", "status", "pipestatus", "argv", "cdpath", "fpath", "manpath", "mailpath",
           "module_path", "watch"}
DECLARERS = {"export", "local", "typeset", "declare", "readonly"}
RESERVED = {"{", "!", "if", "then", "elif", "else", "while", "until", "do", "time", "coproc"}
ASSIGNMENT = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\+?=")
EQUALS_WORD = re.compile(r"=[=A-Za-z0-9_.+/-]+$")  # =x and ===== ; not =, =(cmd), =*
OPERATOR_CHARS = ";&|"
MODIFIER = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*):(?:[aAcehlqQrstuxP&]|[fFwWg][aAcehlqQrstuxP&])")
PARAMETER = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?$")


class Word:
    def __init__(self, chars):
        self.chars = chars  # [(char, quote)], quote is False, "\\", "'" or '"'
        self.text = "".join(c for c, _ in chars)
        self.head = ""  # the leading unquoted run
        for c, quoted in chars:
            if quoted:
                break
            self.head += c
        self.starts_with_unquoted_equals = bool(chars) and chars[0] == ("=", False)


def scan(s, bodies=None):
    """Words (Word) and operators (str) of the command; quotes, comments and heredoc bodies dropped.
    The body of each heredoc whose delimiter is unquoted goes to `bodies` when it is a list.
    Raises ValueError on an unterminated quote."""
    tokens, cur, heredocs = [], [], []
    i, n = 0, len(s)

    def flush():
        nonlocal cur
        if cur:
            tokens.append(Word(cur))
            cur = []

    while i < n:
        c = s[i]
        if c == "\n":
            flush()
            tokens.append("\n")
            i += 1
            for delim, strip_tabs, quoted in heredocs:
                body = []
                while i < n:
                    end = s.find("\n", i)
                    end = n if end == -1 else end
                    line = s[i:end]
                    i = min(end + 1, n)
                    if (line.lstrip("\t") if strip_tabs else line) == delim:
                        break
                    body.append(line)
                if bodies is not None and not quoted:
                    bodies.append("\n".join(body))
            heredocs = []
        elif c in " \t":
            flush()
            i += 1
        elif c == "\\":
            if i + 1 < n and s[i + 1] != "\n":
                cur.append((s[i + 1], "\\"))
            i += 2
        elif c == "'":
            end = s.find("'", i + 1)
            if end == -1:
                raise ValueError("unterminated single quote")
            cur.append(("", "'"))
            cur.extend((ch, "'") for ch in s[i + 1:end])
            i = end + 1
        elif c == '"':
            cur.append(("", '"'))
            i += 1
            while True:
                if i >= n:
                    raise ValueError("unterminated double quote")
                if s[i] == '"':
                    i += 1
                    break
                q = '"'
                if s[i] == "\\" and i + 1 < n:
                    i, q = i + 1, "\\"
                cur.append((s[i], q))
                i += 1
        elif c == "#" and not cur:
            while i < n and s[i] != "\n":
                i += 1
        elif c in OPERATOR_CHARS:
            flush()
            j = i
            while j < n and s[j] in OPERATOR_CHARS:
                j += 1
            tokens.append(s[i:j])
            i = j
        elif c in "()":
            flush()
            tokens.append(c)
            i += 1
        elif s.startswith("<<<", i):
            # A here-string, not a heredoc: skipping only its first < let the next two open a heredoc (11-02).
            cur.extend(("<", False) for _ in range(3))
            i += 3
        elif s.startswith("<<", i):
            flush()
            i += 2
            strip_tabs = s.startswith("-", i)
            i += strip_tabs
            while i < n and s[i] in " \t":
                i += 1
            delim, quoted = "", False
            while i < n and s[i] not in " \t\n;&|()<>":
                if s[i] in "'\"\\":
                    quoted = True
                else:
                    delim += s[i]
                i += 1
            heredocs.append((delim, strip_tabs, quoted))
        else:
            cur.append((c, False))
            i += 1
    flush()
    return tokens


def segments(tokens):
    cur = []
    for t in tokens:
        if isinstance(t, str):
            if cur:
                yield cur
            cur = []
        else:
            cur.append(t)
    if cur:
        yield cur


def special_assignment(word):
    m = ASSIGNMENT.match(word.head)
    return m.group(1) if m and m.group(1) in SPECIAL else None


def is_assignment(word):
    return ASSIGNMENT.match(word.head) is not None


def refuse_assignment(name):
    return (f"assigning to '{name}' breaks zsh (path is tied to PATH, status is read-only; same for "
            f"pipestatus argv cdpath fpath manpath mailpath module_path watch). "
            f"Fix: use a different variable name such as p or target.")


def refuse_equals(word):
    return (f"zsh expands the unquoted word '{word.text}' (starts with =) to a command path and fails "
            f"with 'not found'. Fix: quote the word, or use printf '%s\\n' '=====' for a separator line.")


def check_segment(seg, in_double_bracket):
    """(refusal or None, still inside [[ ... ]])."""
    if in_double_bracket:
        return None, not any(w.text == "]]" for w in seg)
    i = 0
    while i < len(seg) and seg[i].text in RESERVED:
        i += 1
    while i < len(seg) and is_assignment(seg[i]):
        name = special_assignment(seg[i])
        if name:
            return refuse_assignment(name), False
        i += 1
    if i >= len(seg):
        return None, False
    cmd, rest = seg[i].text, seg[i + 1:]
    if cmd == "[[":
        return None, not any(w.text == "]]" for w in rest)
    if cmd in ("[", "test"):
        return None, False
    if cmd in DECLARERS:
        for w in rest:
            name = special_assignment(w)
            if name:
                return refuse_assignment(name), False
    for w in rest:
        if w.starts_with_unquoted_equals and EQUALS_WORD.match(w.text):
            return refuse_equals(w), False
    return None, False


def expanded(word):
    """What zsh expands in the word: single-quoted and escaped chars are blanked, and a blank marks each quote
    boundary, since a closing quote ends a parameter name ("$f":t is no modifier)."""
    out, prev = [], None
    for c, q in word.chars:
        if prev is not None and q != prev:
            out.append(" ")
        out.append(c if q in (False, '"') else " ")
        prev = q
    return "".join(out)


def refuse_modifier(name):
    return (f"zsh reads ':' after the unbraced ${name} as a modifier (:s, :t, :r ...), so the rest of the word is "
            f"mangled. Fix: write ${{{name}}}: for the literal, or ${{{name}:t}} if you meant the modifier.")


def scalar_names(tokens):
    """Names the command assigns as scalars (NAME=... but not NAME=(...))."""
    names = set()
    for k, t in enumerate(tokens):
        m = isinstance(t, Word) and ASSIGNMENT.match(t.head)
        if m and not (t.text.endswith("=") and k + 1 < len(tokens) and tokens[k + 1] == "("):
            names.add(m.group(1))
    return names


def refuse_for_scalar(name):
    return (f"zsh does not split ${name} into words, so `for x in ${name}` runs once with the whole string. "
            f"Fix: for x in ${{={name}}} (split on spaces), or set it as an array: {name}=(a b c).")


# A plain $(date ...) is the one substitution a note wants on purpose.
DATE_SUBST = re.compile(r"\$\(date(?: [^()`$;&|<>]*)?\)")


def substitution(body):
    """The first command substitution the shell runs in an unquoted heredoc body, or None: a backtick, or $( that is
    not $(( arithmetic or a plain $(date ...). A backslash escapes the next character, as in the shell."""
    i, n = 0, len(body)
    while i < n:
        c = body[i]
        if c == "\\":
            i += 2
            continue
        if c == "`":
            return body[i:i + 40]
        if body.startswith("$(", i) and not body.startswith("$((", i):
            m = DATE_SUBST.match(body, i)
            if not m:
                return body[i:i + 40]
            i = m.end()
            continue
        i += 1
    return None


def refuse_heredoc(found):
    return (f"an unquoted heredoc runs `...` and $(...) in its body as commands, here '{found.splitlines()[0]}'. "
            f"Fix: quote the delimiter (<<'EOF'), escape it (\\` or \\$(), or write the file with the Write tool. "
            f"$(date ...) alone is allowed.")


def check(command):
    bodies = []
    try:
        tokens = scan(command, bodies)
    except ValueError:
        return None
    for body in bodies:
        found = substitution(body)
        if found:
            return refuse_heredoc(found)
    for w in tokens:
        m = isinstance(w, Word) and MODIFIER.search(expanded(w))
        if m:
            return refuse_modifier(m.group(1))
    scalars = scalar_names(tokens)
    for seg in segments(tokens):
        p = len(seg) == 4 and seg[0].text == "for" and seg[2].text == "in" and PARAMETER.match(seg[3].head)
        if p and p.group(1) in scalars:
            return refuse_for_scalar(p.group(1))
    inside = False
    for seg in segments(tokens):
        why, inside = check_segment(seg, inside)
        if why:
            return why
    return None



def rule_label(reason):
    """A fixed label per rule: the reason quotes the command, which may hold a secret, and a fixed text keeps a
    ledger writer's dedupe stable."""
    for start, label in RULE_LABELS:
        if reason.startswith(start):
            return label
    return "other"


def ledger_row(lane, reason):
    """One row through the GUARD_ZSH_LOG_ERROR script. Never raises: a refusal must still refuse."""
    import subprocess  # here, not at the top: this module loads on every Bash call (+3 ms)
    env = {**os.environ, "LOG_ERROR_LEDGER": ERRORS} if ERRORS else None
    try:
        r = subprocess.run(["bash", LOG_ERROR, lane, "process", f"guard-zsh refused: {rule_label(reason)}",
                            "caught by the guard-zsh hook"],
                           capture_output=True, timeout=2, stdin=subprocess.DEVNULL, env=env)
        note = "" if r.returncode in (0, 3) else f"rc={r.returncode}"  # 3: the writer's dedupe skipped the row
    except Exception as e:
        note = type(e).__name__
    if note:
        try:
            with open(os.path.join(os.path.dirname(ERRORS or LOG_ERROR), "hook-ledger-row.log"), "a") as f:
                f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\tguard-zsh\t{lane}\t{note}\n")
        except OSError:
            pass


RULE_LABELS = [
    ("assigning to '", "special-variable"), ("zsh expands the unquoted word", "equals-word"),
    ("zsh reads ':' after", "history-modifier"), ("zsh does not split", "scalar-for"),
    ("an unquoted heredoc runs", "heredoc-substitution"),
]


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
    if why:
        lane = os.environ.get("DBOX_LANE", "")
        if LOG_ERROR and lane and os.path.isfile(os.path.join(BUS, "meta", lane + ".json")):
            ledger_row(lane, why)
        sys.stderr.write(f"Refused by guard-zsh: {why}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
