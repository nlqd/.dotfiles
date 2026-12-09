#!/usr/bin/env python3
"""guard-rg-noignore.py: PreToolUse hook for Bash. Refuses an rg that turns off ignore files over a tree holding a
secrets file, unless the secrets file is globbed out or rg prints names only.

Why: `rg --no-ignore --line-number SMOKE_TEST_EMAIL .` from a repo root read a gitignored secrets file and printed
two production passwords into the transcript. guard-secret-read leaves recursive searches alone on purpose (every rg
over ~/dev would be refused); this guard covers only the --no-ignore case, where the ignore file was the one thing
keeping the secrets file out.

Refused: rg with --no-ignore, --no-ignore-vcs, --no-ignore-parent or -u/-uu/-uuu, when a search root (the cwd when
none is given) holds a secrets file within MAX_DEPTH levels: *.env, .env, .env.* (not .example/.sample/.template),
*curlrc*, .netrc, *.p8, and each name glob in GUARD_RG_NOIGNORE_NAMES (comma-separated).
Allowed: each such file matches a `--glob`/`-g`/`--iglob` exclusion (`!pattern`, tried on the base name and the path
from the root); rg prints names or counts only (-l, -c, -q, --files, --files-with-matches, --count, ...); the pipeline
goes on into wc or a masking filter named redact.py.
Not caught: rg inside bash -c or $(...), a root in a variable, grep -r. Exit 2 + stderr refuses; anything unexpected
allows (a walk over MAX_ENTRIES entries too).
"""
import fnmatch
import json
import os
import shlex
import sys

MAX_DEPTH = 3
MAX_ENTRIES = 50000
SKIP_DIRS = {".git", "node_modules", "target", ".venv", "__pycache__"}
SECRET_NAMES = ("*.env", ".env", ".env.*", "*curlrc*", ".netrc", "*.p8")
PLACEHOLDER_SUFFIXES = (".example", ".sample", ".template")
NO_IGNORE_LONG = {"--no-ignore", "--no-ignore-vcs", "--no-ignore-parent"}
NAMES_ONLY_LONG = {"--files-with-matches", "--files-without-match", "--count", "--count-matches", "--files",
                   "--quiet"}
NAMES_ONLY_SHORT = set("lcq")
GLOB_OPTIONS = {"--glob", "-g", "--iglob"}
VALUE_LONG = {"--regexp", "--file", "--max-count", "--after-context", "--before-context", "--context", "--type",
              "--type-not", "--type-add", "--max-depth", "--color", "--max-filesize", "--encoding", "--replace",
              "--sort", "--sortr", "--threads", "--path-separator", "--context-separator", "--field-match-separator"}
VALUE_SHORT = set("ABCmefgtTdEjrM")
SEPARATORS = {"|", "||", "&&", ";", "&", "|&"}


def is_secret(name):
    if name.endswith(PLACEHOLDER_SUFFIXES):
        return False
    extra = [p for p in os.environ.get("GUARD_RG_NOIGNORE_NAMES", "").split(",") if p]
    return any(fnmatch.fnmatch(name, pattern) for pattern in (*SECRET_NAMES, *extra))


def secret_files(root):
    """Paths (relative to root) of secrets files under root, depth-bounded. None when the walk is too big."""
    if os.path.isfile(root):
        return [os.path.basename(root)] if is_secret(os.path.basename(root)) else []
    found, seen = [], 0
    base_depth = root.rstrip(os.sep).count(os.sep)
    for path, dirs, files in os.walk(root):
        depth = path.rstrip(os.sep).count(os.sep) - base_depth
        dirs[:] = [] if depth + 1 >= MAX_DEPTH else [d for d in dirs if d not in SKIP_DIRS]
        seen += len(files) + len(dirs)
        if seen > MAX_ENTRIES:
            return None
        found += [os.path.relpath(os.path.join(path, f), root) for f in files if is_secret(f)]
    return found


def segments(command):
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    out, current = [], []
    for token in lexer:
        if token in SEPARATORS:
            out.append((current, token))
            current = []
        else:
            current.append(token)
    out.append((current, ""))
    return out


def parse_rg(words):
    """(no_ignore, names_only, exclusions, roots) for an rg argv without the leading 'rg'."""
    no_ignore = names_only = False
    exclusions, operands, pattern_given = [], [], False
    i = 0
    while i < len(words):
        word = words[i]
        if word == "--":
            operands += words[i + 1:]
            break
        if word.startswith("--"):
            name, _, inline = word.partition("=")
            no_ignore |= name in NO_IGNORE_LONG
            names_only |= name in NAMES_ONLY_LONG
            if name in GLOB_OPTIONS or name in VALUE_LONG:
                value = inline if inline else (words[i + 1] if i + 1 < len(words) else "")
                if name in GLOB_OPTIONS and value.startswith("!"):
                    exclusions.append(value[1:])
                pattern_given |= name in {"--regexp", "--file"}
                i += 1 if inline else 2
                continue
        elif word.startswith("-") and len(word) > 1:
            for k, letter in enumerate(word[1:], start=1):
                if letter == "u":
                    no_ignore = True
                elif letter in NAMES_ONLY_SHORT:
                    names_only = True
                elif letter in VALUE_SHORT:
                    rest = word[k + 1:]
                    value = rest if rest else (words[i + 1] if i + 1 < len(words) else "")
                    if letter == "g" and value.startswith("!"):
                        exclusions.append(value[1:])
                    pattern_given |= letter in "ef"
                    i += 0 if rest else 1
                    break
        else:
            operands.append(word)
        i += 1
    roots = operands if pattern_given else operands[1:]
    return no_ignore, names_only, exclusions, roots


def excluded(relpath, exclusions):
    base = os.path.basename(relpath)
    return any(fnmatch.fnmatch(base, pattern) or fnmatch.fnmatch(relpath, pattern) for pattern in exclusions)


WRAPPERS = {"timeout", "env", "nice", "command"}
FILTERS = ("redact.py",)


def strip_wrappers(words):
    """Drop leading VAR=value words and timeout/env/nice/command wrappers (and timeout's duration)."""
    while words and (words[0] in WRAPPERS or ("=" in words[0] and not words[0].startswith("-"))):
        words = words[2:] if words[0] == "timeout" else words[1:]
    return words


def piped_to_a_filter(parts, index):
    """True when a later stage of this pipeline is redact.py or wc."""
    while parts[index][1] in {"|", "|&"} and index + 1 < len(parts):
        index += 1
        stage = strip_wrappers(parts[index][0])
        if any(f in word for word in stage[:3] for f in FILTERS) or (stage and os.path.basename(stage[0]) == "wc"):
            return True
    return False


def problems(command, cwd):
    out = []
    parts = segments(command)
    for index, (words, _) in enumerate(parts):
        words = strip_wrappers(words)
        if words[:1] == ["cd"] and len(words) > 1:
            cwd = os.path.join(cwd, os.path.expanduser(words[1]))
            continue
        if not words or os.path.basename(words[0]) != "rg":
            continue
        no_ignore, names_only, exclusions, roots = parse_rg(words[1:])
        if not no_ignore or names_only:
            continue
        if piped_to_a_filter(parts, index):
            continue
        for root in roots or ["."]:
            path = os.path.join(cwd, os.path.expanduser(root))
            found = secret_files(path)
            if found is None:
                continue
            for relpath in found:
                if not excluded(relpath, exclusions):
                    out.append((root, relpath))
    return out


def main():
    try:
        payload = json.load(sys.stdin)
        if payload.get("tool_name") != "Bash":
            return 0
        command = payload.get("tool_input", {}).get("command", "")
        if "rg" not in command:
            return 0
        found = problems(command, payload.get("cwd") or os.getcwd())
    except Exception:
        return 0
    if not found:
        return 0
    root, relpath = found[0]
    pattern = os.path.basename(relpath)
    print(f"Refused by guard-rg-noignore: rg with --no-ignore over {root} would read {relpath} (secrets file, "
          f"{len(found)} in all). Add --glob '!{pattern}' (or a wider !glob), or print names only with "
          f"--files-with-matches.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
