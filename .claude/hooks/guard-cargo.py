#!/usr/bin/env python3
"""guard-cargo.py: PreToolUse hook for Bash. Refuses a compiling cargo command inside a sandbox lane.

Why: an agent ran `cargo --jobs 8` in its memory-capped sandbox and was OOM-stopped twice. "No cargo in the sandbox"
lived only in memory and in briefs, and a restart brief dropped it. Builds run on CI.

Refused: cargo at command position (after `cd ... &&`, `;`, `|`, a subshell, braces, VAR=, env, timeout, nice, nohup, time,
or `bash guarded-build.sh --`, which guards disk, not memory) with a subcommand that compiles, when DBOX_LANE is
set and not listed in CARGO_GUARD_ALLOW_LANES (comma-separated). Allowed: read-only cargo (metadata, tree, fmt, fetch, update,
--version ...), cargo inside a quoted string (a host `tmux new-window '...'`, `podman run ... cargo` arguments), comments,
heredoc bodies, `systemd-run --scope ...` (its own memory-capped scope), `--version`/`--help` of a compiling
subcommand, host sessions (no DBOX_LANE).
No capped-build form: an earlier allow path for --jobs<=2 plus a target dir on disk is gone, because local builds
and full clones also filled the host's disk. No builds on this host at all; builds go to CI.
Tokenizing is guard-zsh.py's scan/segments (GUARD_ZSH_PATH, default next to this file). Exit 2 + stderr refuses; anything
unexpected (bad stdin, missing module, unterminated quote) allows: a broken guard never blocks a session.
"""
import importlib.util
import json
import os
import re
import sys

COMPILES = {"build", "b", "check", "c", "clippy", "test", "t", "run", "r", "bench", "doc", "d", "rustc", "rustdoc", "fix",
            "install", "nextest", "miri", "llvm-cov", "tarpaulin", "udeps", "hack", "mutants", "xtask", "make", "expand",
            "fuzz", "criterion"}
# cargo options that take the next word as their value (when not written --opt=value or -j8)
CARGO_VALUE_OPTS = {"-Z", "--config", "-C", "--color", "-j", "--jobs", "--target-dir", "--manifest-path", "--explain"}
WRAPPERS = {"env", "timeout", "nice", "ionice", "nohup", "time", "stdbuf", "command", "exec"}
# systemd-run is deliberately NOT a wrapper: `systemd-run --scope -p MemoryMax=24G cargo ...` gives the build its own
# memory-capped scope outside the sandbox's cap, so cargo behind it is an argument, not judged.
INFO_ONLY = {"--version", "-V", "--help", "-h"}
WRAPPER_VALUE_OPTS = {"-n", "-c", "-p", "-u", "-s", "-k", "-o", "-e", "-i", "--unit", "--property", "--signal",
                      "--kill-after", "--adjustment", "--class", "--classdata"}
# per-wrapper options that take a value; env -i and exec -c take none (the generic set would swallow `cargo`)
OWN_VALUE_OPTS = {"env": {"-u", "--unset", "-C", "--chdir", "-S", "--split-string"}, "exec": {"-a"}}
SHELLS = {"bash", "sh", "zsh"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
DURATION = re.compile(r"\d+(?:\.\d+)?[smhd]?$")


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def plain(word):
    """The word as the shell runs it: quotes do not stop `"cargo" build` from running cargo. Data in quotes never reaches
    command position anyway (a host `tmux new-window '...'` command is one argument of tmux)."""
    return word.text


def skip_wrapper_options(words, i, wrapper):
    while i < len(words):
        t = plain(words[i]) or ""
        if wrapper == "env" and ASSIGNMENT.match(t):
            i += 1
        elif t.startswith("-"):
            value_opts = OWN_VALUE_OPTS.get(wrapper, WRAPPER_VALUE_OPTS)
            i += 2 if (t in value_opts and "=" not in t) else 1
        elif wrapper == "timeout" and DURATION.match(t):
            return i + 1
        else:
            return i
    return i


def command_index(words, reserved):
    """Index of the word that runs, after reserved words, assignments and wrappers; None when none."""
    i = 0
    while i < len(words):
        t = plain(words[i])
        if t is None:
            return i
        name = os.path.basename(t)
        if t in reserved or ASSIGNMENT.match(t):
            i += 1
        elif name in WRAPPERS:
            i = skip_wrapper_options(words, i + 1, name)
        elif name in SHELLS and i + 1 < len(words) and os.path.basename(plain(words[i + 1]) or "") == "guarded-build.sh":
            i += 1
        elif name == "guarded-build.sh":
            i += 1
            while i < len(words) and (plain(words[i]) or "") != "--":
                i += 1
            i += 1
        else:
            return i
    return None


def cargo_subcommand(args):
    """The subcommand word after cargo's own flags and +toolchain, or None."""
    i = 0
    while i < len(args):
        t = plain(args[i]) or ""
        if t.startswith("+"):
            i += 1
        elif t.startswith("-"):
            i += 2 if t in CARGO_VALUE_OPTS else 1
        else:
            return t
    return None


def check(command, lane, tok):
    for seg in tok.segments(tok.scan(command)):
        i = command_index(seg, tok.RESERVED)
        if i is None or os.path.basename(plain(seg[i]) or "") != "cargo":
            continue
        sub = cargo_subcommand(seg[i + 1:])
        rest = [plain(w) or "" for w in seg[i + 1:]]
        if sub in COMPILES and not (set(rest[rest.index(sub) + 1:]) and set(rest[rest.index(sub) + 1:]) <= INFO_ONLY):
            return (f"Refused by guard-cargo: `cargo {sub}` would compile in the {lane} sandbox. No builds on this host, use "
                    f"CI: push the branch and let its pipeline build and test it (local builds and full clones on this host "
                    f"twice put its node under disk pressure, and an agent was OOM-stopped twice). "
                    f"Read-only cargo (metadata, tree, fmt, fetch, update, --version) is fine here.")
    return None


def main():
    lane = os.environ.get("DBOX_LANE", "")
    if not lane:
        return 0
    allowed = {x.strip() for x in os.environ.get("CARGO_GUARD_ALLOW_LANES", "").split(",") if x.strip()}
    if lane in allowed:
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or "cargo" not in command:
        return 0
    reason = check(command, lane, load_tokenizer())   # any error here falls to the catch-all below: allow
    if reason:
        sys.stderr.write(reason + "\n")
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
