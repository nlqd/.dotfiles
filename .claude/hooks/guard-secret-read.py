#!/usr/bin/env python3
"""guard-secret-read.py: PreToolUse hook for Bash. Refuses printing a secrets file to the session.

Why: a masking sed on a hosts password file assumed ":" or "=" separators.
The file used spaces, so 15 host passwords reached the transcript. A mask that fails open is worse than no mask.

Refused: cat, sed, awk, grep, rg, head, tail, cut, diff, nl, tac, less, more, base64 or python on a secrets file, when the
output of that pipeline reaches the session. Secrets files: *.env, .env and .env.* (not .example/.sample/.template),
*curlrc*, .netrc, *.p8, a file holding a PEM private key, and each path or glob in GUARD_SECRET_READ_LIST (default:
secret-files.txt next to this file, one per line, # for comments).
The first word after the options of grep, rg, sed and awk is their pattern or script, not a file (grep .env .gitignore).
Allowed: the pipeline goes on into wc or a masking filter named redact.py (GUARD_REDACT, the command each refusal
suggests); grep/rg with -q, -c or -l; sed -i; stdout redirected to a file;
a read inside $(...) (the value goes into a variable, not the screen).
Found after cd/;/&&/wrappers and inside bash -c. Relative paths resolve against the payload cwd (a leading cd on the
same line is followed); ~, $HOME and ${HOME} are expanded.
Not caught: ssh.com SSH2 and PuTTY .ppk keys, the Read tool, ssh/kubectl exec (the file is remote), grep -r or rg over a directory (every
rg over ~/dev would be refused), a path in another variable, find -exec and xargs, a heredoc
fed to a shell (python heredocs too), xxd/od/source, echo "$(cat x.env)", and the next step's cat of a file the secret was written to.
Each refusal appends one line (time, lane, reader, full file path, escaped; never the command, which can hold a secret) to GUARD_SECRET_READ_LOG, default
~/.cache/claude-bus/guard-secret-read.log. Exit 2 + stderr refuses; anything unexpected allows.
"""
import fnmatch
import importlib.util
import os
import re
import sys
import time
import json

READERS = {"cat", "sed", "awk", "grep", "rg", "head", "tail", "cut", "diff", "nl", "tac", "less", "more", "base64"}
# python reads its operands and the paths quoted in its -c code. An operand with a space is a text argument
# (todo add "... .env"), not a path.
PYTHON = re.compile(r"^python3?(?:\.\d+)?$")
QUOTED = re.compile(r"[\"']([^\"'\s*]+)[\"']")
CODE_FLAG = re.compile(r"^-[A-Za-z]*c$")
# grep, rg, sed and awk take a pattern or script first; it names no file unless -e/-f moved it.
PATTERN_FIRST = {"grep", "rg", "sed", "awk"}
PATTERN_OPTION = re.compile(r"^-[A-Za-z]*[ef]|^--(?:regexp|expression|file)(?:=|$)")
# Options that take a value, for the pattern-first readers only: a value word taken as the pattern makes the real
# pattern (process.env) look like a file (rg -A 3 process.env src). Elsewhere a missed value is harmless.
SHORT_VALUE = {"grep": "ABCmef", "rg": "ABCmefgtd", "awk": "Fvf"}
LONG_VALUE = {
    "grep": {"--regexp", "--file", "--max-count", "--after-context", "--before-context", "--context", "--include",
             "--exclude", "--exclude-dir", "--exclude-from", "--binary-files", "--group-separator"},
    "rg": {"--regexp", "--file", "--max-count", "--after-context", "--before-context", "--context", "--glob", "--iglob",
           "--type", "--type-not", "--type-add", "--max-depth", "--color", "--max-filesize"},
    "awk": {"--field-separator", "--assign", "--file"},
}
# Names a grep/rg include glob is tried against.
SECRET_SAMPLES = (".env", "x.env", ".env.local", ".curlrc", "x.curlrc", ".netrc")
PREFILTER = re.compile(r"\b(?:cat|sed|awk|grep|rg|head|tail|cut|diff|nl|tac|less|more|base64|python3?)\b")
SECRET_NAMES = ("*.env", ".env", ".env.*", "*curlrc*", ".netrc", "*.p8")
PLACEHOLDER_SUFFIXES = (".example", ".sample", ".template")
QUIET_GREP = re.compile(r"^-[A-Za-z]*[qcl]|^--(?:quiet|silent|count|files-with-matches|files-without-match)$")
IN_PLACE_SED = re.compile(r"^-[A-Za-z]*i|^--in-place")
SCREENS = {"/dev/stdout", "/dev/stderr", "/dev/tty"}
KEY_MARKER = re.compile(rb'^(?:\xef\xbb\xbf)?[ \t]*-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----'
                        rb'|"private_key"\s*:\s*"-----BEGIN ', re.M)


def load(env, name):
    path = os.environ.get(env) or os.path.join(os.path.dirname(os.path.abspath(__file__)), name)
    spec = importlib.util.spec_from_file_location(name.replace("-", "_")[:-3], path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def listed_paths():
    path = os.environ.get("GUARD_SECRET_READ_LIST") or os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                                    "secret-files.txt")
    try:
        with open(path) as f:
            lines = [line.strip() for line in f]
    except OSError:
        return []
    return [os.path.expanduser(line) for line in lines if line and not line.startswith("#")]


def is_secret_file(path, listed):
    # By name, existing or not: a file can be written and printed in one call.
    if os.path.isdir(path):
        return False
    name = os.path.basename(path)
    if any(fnmatch.fnmatch(name, p) for p in SECRET_NAMES) and not name.endswith(PLACEHOLDER_SUFFIXES):
        return True
    real = os.path.realpath(path)
    return any(fnmatch.fnmatch(real, os.path.realpath(p)) for p in listed) or holds_private_key(real)


def holds_private_key(path):
    # Key files go by any name (AuthKey_X, id_ed25519), so look at the bytes. Regular files only: opening a fifo
    # blocks. Line-anchored, so code that names the marker (redact.py) is not a key file.
    if not os.path.isfile(path):
        return False
    try:
        with open(path, "rb") as f:
            return bool(KEY_MARKER.search(f.read(1 << 20)))
    except OSError:
        return False


def resolve(word, cwd):
    home = os.path.expanduser("~")
    word = word.replace("${HOME}", home).replace("$HOME", home)
    return os.path.join(cwd, os.path.expanduser(word))


def stdout_to_file(words):
    """True when the words (Word objects; a quoted > is text) redirect stdout to a file that is not the screen."""
    for k, w in enumerate(words):
        m = re.match(r"1?>>?", w.head)
        if not m:
            continue
        target = w.text[m.end():] or (words[k + 1].text if k + 1 < len(words) else "")
        if target and not target.startswith("&") and target not in SCREENS:
            return True
    return False


def sink(words):
    """True when this command keeps its input off the screen."""
    texts = [w.text for w in words]
    name = os.path.basename(texts[0])
    # redact.py must be the program (or python's script), not a reader's argument: cat x.env redact.py prints x.env.
    redacts = name == "redact.py" or (name.startswith("python") and any(t.endswith("redact.py") for t in texts[1:]))
    if stdout_to_file(words) or name == "wc" or redacts:
        return True
    if name in ("grep", "rg"):
        return any(QUIET_GREP.match(t) for t in texts[1:])
    return name == "sed" and any(IN_PLACE_SED.match(t) for t in texts[1:])


def operands(name, args):
    """The words of args that are not options or option values."""
    short, long_value = SHORT_VALUE.get(name, ""), LONG_VALUE.get(name, set())
    found, k = [], 0
    while k < len(args):
        w = args[k]
        if w.startswith("--"):
            k += 1 if "=" not in w and w in long_value else 0
        elif w.startswith("-") and len(w) > 1:
            for j, letter in enumerate(w[1:], start=1):
                if letter in short:
                    k += 1 if j == len(w) - 1 else 0
                    break
        else:
            found.append(w)
        k += 1
    return found


def secret_glob(args):
    """A grep/rg include glob that selects secrets files (rg TOKEN -g '*.env'), else None."""
    for k, w in enumerate(args):
        option, eq, value = w.partition("=")
        if option in ("-g", "--glob", "--iglob", "--include"):
            value = value if eq else (args[k + 1] if k + 1 < len(args) else "")
        elif w.startswith("-g") and not w.startswith("--"):
            value = w[2:]
        else:
            continue
        if any(fnmatch.fnmatch(sample, value.lower()) for sample in SECRET_SAMPLES):
            return value
    return None


def secret_read(words, cwd, listed):
    """The secrets file a reader command opens, else None."""
    name = os.path.basename(words[0])
    glob = secret_glob(words[1:]) if name in ("grep", "rg") else None
    if glob:
        return glob
    found = operands(name, words[1:])
    if PYTHON.match(name):
        code = [words[k + 1] for k, w in enumerate(words[:-1]) if CODE_FLAG.match(w)]
        found = [w for w in found if " " not in w] + [q for c in code for q in QUOTED.findall(c)]
    if name in PATTERN_FIRST and not any(PATTERN_OPTION.match(w) for w in words[1:]):
        found = found[1:]
    for w in found:
        if w == "<":
            continue
        path = resolve(w[1:] if w.startswith("<") else w, cwd)
        if is_secret_file(path, listed):
            return path
    return None


def pipelines(tokens):
    """Lists of commands (word-text lists) joined by |; any other operator ends a pipeline."""
    lines, pipe, cur = [], [], []
    for t in tokens:
        if isinstance(t, str):
            if cur:
                pipe.append(cur)
            cur = []
            if t not in ("|", "|&"):
                if pipe:
                    lines.append(pipe)
                pipe = []
        else:
            cur.append(t)
    if cur:
        pipe.append(cur)
    if pipe:
        lines.append(pipe)
    return lines


def check(command, cwd, tok, ht, listed):
    """(reader, path) for the first secrets file the command prints, else None."""
    flat = ht.SUBSTITUTION.sub(" substitution ", command)
    for pipe in pipelines(tok.scan(flat)):
        commands = []
        for seg in pipe:
            i = ht.command_index(seg, tok.RESERVED)
            commands.append(seg[i:] if i is not None else [])
        for k, word_objects in enumerate(commands):
            if not word_objects:
                continue
            words = [w.text for w in word_objects]
            name = os.path.basename(words[0])
            if name == "cd" and len(words) > 1 and k == 0 and not words[1].startswith("-"):
                cwd = resolve(words[1], cwd)
            elif name in ht.SHELLS:
                script = ht.shell_script(words[1:])
                found = check(script, cwd, tok, ht, listed) if script else None
                if found:
                    return found
            elif name in READERS or PYTHON.match(name):
                path = secret_read(words, cwd, listed)
                if path and not any(sink(c) for c in commands[k:] if c):
                    return name, path
    return None


def log_refusal(lane, reader, path):
    log = os.environ.get("GUARD_SECRET_READ_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-secret-read.log")
    try:
        with open(log, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')}\t{lane or 'host'}\t{reader}\t{path.encode('unicode_escape').decode()}\n")
    except OSError:
        pass


def main():
    payload = json.load(sys.stdin)
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or not PREFILTER.search(command):
        return 0
    tok, ht = load("GUARD_ZSH_PATH", "guard-zsh.py"), load("GUARD_HEADER_TOKEN_PATH", "guard-header-token.py")
    found = check(command, payload.get("cwd") or os.getcwd(), tok, ht, listed_paths())
    if not found:
        return 0
    reader, path = found
    log_refusal(os.environ.get("DBOX_LANE", ""), reader, path)
    redact = os.environ.get("GUARD_REDACT") or "redact.py"
    sys.stderr.write(
        f"Refused by guard-secret-read: {reader} on {os.path.basename(path)} prints a secrets file into the session "
        f"(a failed mask once printed 15 host passwords). Pipe it through {redact} (a masking filter), count with grep --count or wc, or "
        f"write the part you need to a 0600 file and print only its line count.\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
