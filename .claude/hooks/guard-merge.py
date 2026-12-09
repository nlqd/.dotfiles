#!/usr/bin/env python3
"""guard-merge.py: PreToolUse hook for Bash. In an agent lane it refuses merging a PR; one merger lane merges, and only
through its merge script.

Why: two worker lanes once merged PRs on the same morning. "Only the merger merges" lived in briefs and memory, and a
"merge order approved" message was read as merge authority.

Refused when DBOX_LANE is set (the merger lane too: it once merged by hand seconds after a check first posted, so it
merges only through a merge script whose gh calls this hook never sees): `gh [-R repo] pr merge` at command position
(after `cd ... &&`, `;`, a subshell, VAR=, env, timeout, xargs, sudo, or inside `bash/sh/zsh -c '...'`), `gh api` with
PUT on .../pulls/<N or $var>/merge, and `gh api graphql` carrying a merge, auto-merge or merge-queue mutation. Allowed:
`gh pr merge --help` and `--disable-auto` (cancels, does not merge), GET on /merge (reads merged state), the words
inside quotes, comments or heredoc bodies, host sessions (no DBOX_LANE).
Config, both optional and only used in the reason: GUARD_MERGE_MERGER names the lane that merges (a worker is told to
send it the gate evidence over claude-bus), GUARD_MERGE_SCRIPT the merge script that lane must use.
Not caught (judged unlikely or out of reach of a command-line guard): a merge in a heredoc fed to a shell, curl to the
REST API, a query read from a file (-F query=@f, --input), `$(...)`/backticks, python subprocess, and `git push` to a
base branch (branch protection is the guard for that).
Tokenizing is guard-zsh.py's scan/segments (GUARD_ZSH_PATH, default next to this file). Exit 2 + stderr refuses; anything
unexpected (bad stdin, missing module, unterminated quote) allows: a broken guard never blocks a session.
"""
import importlib.util
import json
import os
import re
import sys

WRAPPERS = {"env", "timeout", "nice", "nohup", "time", "command", "exec", "xargs", "sudo"}
# wrapper options that take the next word as their value (xargs -n 1, env -C dir, timeout -s KILL ...)
WRAPPER_VALUE_OPTS = {"-n", "-s", "-k", "-u", "-C", "--chdir", "--signal", "--kill-after", "-I", "-L", "-P", "-d", "-E", "-a"}
SHELLS = {"bash", "sh", "zsh", "dash"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
DURATION = re.compile(r"\d+(?:\.\d+)?[smhd]?$")
# The PR part may be a variable ($PR, ${pr}); a trailing slash or a query string still merges.
MERGE_PATH = re.compile(r"(^|/)pulls/[^/?]+/merge/?(\?.*)?$")
MERGE_MUTATIONS = ("mergePullRequest", "enablePullRequestAutoMerge", "enqueuePullRequest")
NOT_A_MERGE = {"--help", "-h", "--disable-auto"}
REPO_OPTS = {"-R", "--repo"}


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def command_index(words, reserved):
    """Index of the word that runs, after reserved words, assignments and wrappers; None when none."""
    i = 0
    while i < len(words):
        t = words[i].text
        name = os.path.basename(t)
        if t in reserved or ASSIGNMENT.match(t):
            i += 1
        elif name in WRAPPERS:
            i += 1
            while i < len(words) and (words[i].text.startswith("-") or ASSIGNMENT.match(words[i].text)
                                      or (name == "timeout" and DURATION.match(words[i].text))):
                i += 2 if words[i].text in WRAPPER_VALUE_OPTS else 1
        else:
            return i
    return None


def api_method(args):
    for k, a in enumerate(args):
        if a in ("-X", "--method") and k + 1 < len(args):
            return args[k + 1].upper()
        if a.startswith("--method="):
            return a.split("=", 1)[1].upper()
        if a.startswith("-X") and len(a) > 2:
            return a[2:].upper()
    return "GET"


def without_repo(args):
    """args with -R/--repo and its value dropped: `gh -R o/r pr merge 1` is `gh pr merge 1`."""
    out, k = [], 0
    while k < len(args):
        if args[k] in REPO_OPTS:
            k += 2
        elif args[k].startswith("--repo="):
            k += 1
        else:
            out.append(args[k])
            k += 1
    return out


def merges(args):
    """True when `gh <args>` merges (or queues a merge of) a PR."""
    args = without_repo(args)
    if args[:2] == ["pr", "merge"]:
        return not (set(args[2:]) & NOT_A_MERGE)
    if args[:2] == ["api", "graphql"]:
        return any(m in a for a in args for m in MERGE_MUTATIONS)
    if args[:1] == ["api"]:
        return api_method(args) == "PUT" and any(MERGE_PATH.search(a) for a in args)
    return False


def shell_script(args):
    """The script of `bash -c '<script>'` (also -lc, -ec ...), or None."""
    for k, a in enumerate(args):
        if a.startswith("-") and not a.startswith("--") and "c" in a[1:] and k + 1 < len(args):
            return args[k + 1]
    return None


def refusal(lane):
    merger = os.environ.get("GUARD_MERGE_MERGER", "")
    script = os.environ.get("GUARD_MERGE_SCRIPT", "")
    if merger and lane == merger:
        return (f"Refused by guard-merge: the {lane} lane merges only through "
                f"{script or 'its merge script (GUARD_MERGE_SCRIPT)'}, never by a direct gh merge.")
    gate = "the gate evidence (PR, head sha, reviews, the failing-test proof, checks green)"
    if merger:
        handoff = f"send {merger} {gate}: claude-bus send {merger} {lane} '<PR> ready to merge: ...'."
    else:
        handoff = f"send {gate} to whoever merges."
    return (f"Refused by guard-merge: only {merger or 'the merger'} merges PRs, and this is the {lane} lane. An approval "
            f"of the merge order is not merge authority. Instead, {handoff}")


def check(command, lane, tok):
    for seg in tok.segments(tok.scan(command)):
        i = command_index(seg, tok.RESERVED)
        if i is None:
            continue
        name = os.path.basename(seg[i].text)
        if name in SHELLS:
            script = shell_script([w.text for w in seg[i + 1:]])
            reason = check(script, lane, tok) if script else None
            if reason:
                return reason
            continue
        if name != "gh":
            continue
        if merges([w.text for w in seg[i + 1:]]):
            return refusal(lane)
    return None


def main():
    lane = os.environ.get("DBOX_LANE", "")
    if not lane:
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or "gh" not in command:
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
