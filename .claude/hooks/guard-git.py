#!/usr/bin/env python3
"""guard-git.py: PreToolUse hook for Bash. Refuses git shapes that lazy-fetch one pack per missing blob or per commit in
a blob:none clone: `git grep` over a revision of the whole tree, `git rev-list --objects`
without a non-fetching --missing=, pickaxe `git log -S/-G` without a pathspec, and, in a partial clone only
(remote.origin.promisor=true), `git blame`/`annotate` and `git log -L`.
Also refuses, when GUARD_GIT_PUSH_NO_ADD="<origin substring> <base> <dir>" is set, a `git push` in a repo whose
origin URL holds the substring and whose source adds files under <dir> against <base> (a removed dir must not come
back in a merge); GIT_NO_LAZY_FETCH does not opt out of that one.
Also refuses setting core.hooksPath (`git -c` or `git config`), which skips the repo's hooks like --no-verify. Known: an unquoted `echo git -c core.hooksPath=x` is refused too; env -S and
GIT_CONFIG_* pass (no lane does that by habit). Known miss: `cd <repo> && git push` from another
cwd (the cd is not followed).

Why: one lane's `rev-list --objects` and `git grep origin/dev` added hundreds of packs in a night. On a 20-blob test clone each added 20 packs; checkout batches into one. A lane-wide GIT_NO_LAZY_FETCH=1 was the
first idea, but it also fails checkout and diff of every freshly fetched branch.

`git grep` takes every word between the pattern and `--` as a tree (a path needs `--`); HEAD is checked out, so it is
allowed. A pathspec after `--` narrows the fetch to blobs that differ from the local ones, which is cheap: 67 such greps
in one session added no runaway. Every path must narrow: ".", ":" magic (excludes) and a glob as the first
character (`*.py`, `./?x`) leave the tree whole, even next to a narrow path. Allowed: GIT_NO_LAZY_FETCH=1 anywhere in the command (VAR=, export) or `git --no-lazy-fetch`, which fails fast
instead of fetching; host sessions (no DBOX_LANE). `bash -c '...'` is checked inside. Tokenizing is guard-zsh.py's
(GUARD_ZSH_PATH, default next to this file). Exit 2 + stderr refuses; errors allow.
"""
import importlib.util
import json
import os
import posixpath
import re
import subprocess
import sys

OPTED_OUT = {f"GIT_NO_LAZY_FETCH={v}" for v in ("1", "true", "yes", "on")} | {"--no-lazy-fetch"}
GIT_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--exec-path"}
GREP_VALUE_OPTS = {"-e", "-f", "-A", "-B", "-C", "-m", "--max-depth", "--threads", "--context", "--after-context",
                   "--before-context", "--max-count"}
NO_FETCH_MISSING = {"--missing=allow-promisor", "--missing=allow-any", "--missing=print"}
PICKAXE = re.compile(r"-[SG]|--pickaxe-regex$|--find-object=")
SHELLS = {"bash", "sh", "zsh"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
EXCLUDE = re.compile(r":(?:[!^]|\((?:[^)]*,)?exclude[,)])")


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def narrows(path):
    """A pathspec limits the tree when it has a literal prefix: not '.', not ':' magic, no glob as its first character."""
    path = posixpath.normpath(path)
    return path != "." and not path.startswith("..") and path[:1] not in ":*?["


def grep_trees(args):
    """Words git grep reads as whole trees: after the pattern, before `--`, when no pathspec narrows them."""
    paths = args[args.index("--") + 1:] if "--" in args else []
    # Every included path must narrow: one narrow path next to a root glob still reads the whole tree. Excludes only
    # remove, so they are skipped, but they cannot narrow on their own.
    included = [p for p in paths if not EXCLUDE.match(p)]
    if "--no-index" in args or "--untracked" in args or (included and all(narrows(p) for p in included)):
        return []
    positional, pattern_given, i = [], False, 0
    while i < len(args) and args[i] != "--":
        a = args[i]
        pattern_given |= a in ("-e", "-f")
        if a.startswith("-"):
            i += 2 if a in GREP_VALUE_OPTS else 1
            continue
        positional.append(a)
        i += 1
    return [a for a in positional[0 if pattern_given else 1:] if a != "HEAD"]


def shape(words):
    """The fetching shape of a segment, or None."""
    for k, w in enumerate(words):
        if os.path.basename(w) in SHELLS and k + 2 < len(words) and words[k + 1] == "-c":
            return shape_of(words[k + 2])
        if os.path.basename(w) == "git":
            break
    else:
        return None
    args = words[k + 1:]
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in GIT_VALUE_OPTS else 1
    sub, args = (args[i], args[i + 1:]) if i < len(args) else ("", [])
    if sub == "rev-list" and any(a.startswith("--objects") for a in args) and not NO_FETCH_MISSING & set(args):
        return "`git rev-list --objects` checks every blob"
    if sub == "grep" and ("xargs" in words[:k] or grep_trees(args)):
        return "`git grep` over a revision reads every blob of that tree"
    if sub == "log" and any(PICKAXE.match(a) for a in args) and "--" not in args:
        return "`git log -S/-G` reads the blobs of every commit"
    return None


def git_call(words, cwd):
    """(repo dir, subcommand, its args) when the segment's command word is git (after VAR= words), else None.
    A `cd X &&` before it is not followed: the repo is -C or the payload's cwd."""
    words = [w for w in words if not ASSIGNMENT.match(w)]
    if not words or os.path.basename(words[0]) != "git":
        return None
    args, i, cdir = words[1:], 0, None
    while i < len(args) and args[i].startswith("-"):
        if args[i] == "-C" and i + 1 < len(args):
            cdir = args[i + 1]
        i += 2 if args[i] in GIT_VALUE_OPTS else 1
    repo = os.path.join(cwd, os.path.expanduser(cdir)) if cdir else cwd
    return (repo, args[i], args[i + 1:]) if i < len(args) else None


def hooks_bypass(words):
    """`git -c core.hooksPath=X ...` or `git config core.hooksPath X`, also after timeout/env and inside bash -c."""
    for k, w in enumerate(words):
        if os.path.basename(w) in SHELLS and k + 2 < len(words) and words[k + 1] == "-c":
            tok = load_tokenizer()
            return any(hooks_bypass([x.text or "" for x in seg]) for seg in tok.segments(tok.scan(words[k + 2])))
        if os.path.basename(w) == "git":
            break
    else:
        return False
    args, i = words[k + 1:], 0
    while i < len(args) and args[i].startswith("-"):
        if args[i] == "-c" and i + 1 < len(args) and args[i + 1].lower().startswith("core.hookspath"):
            return True
        i += 2 if args[i] in GIT_VALUE_OPTS else 1
    rest = args[i + 1:] if i < len(args) and args[i] == "config" else []
    keys = [j for j, a in enumerate(rest) if a.lower() == "core.hookspath"]
    return bool(keys) and keys[0] + 1 < len(rest) and not {"--get", "--get-all", "--unset", "--unset-all"} & set(rest)


def git_out(repo, *args):
    # A hung git would hold every Bash call; on timeout the raise falls to main's catch-all, which allows.
    return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, timeout=10).stdout


def history_read(words, cwd):
    """blame/annotate and log -L, only in a partial clone: in a full clone they fetch nothing."""
    call = git_call(words, cwd)
    if not call:
        return None
    repo, sub, args = call
    if sub in ("blame", "annotate"):
        found = f"`git {sub}` reads the file's blob at every commit that touched it"
    elif sub == "log" and any(a.startswith("-L") for a in args):
        found = "`git log -L` reads the file's blob at every commit that touched it"
    else:
        return None
    return found if git_out(repo, "config", "--get", "remote.origin.promisor").strip() == "true" else None


def push_adds(words, cwd, rule):
    """Files under the rule's dir that a `git push` source adds against its base, in a repo whose origin matches.
    Only adds: a branch cut from a release that still has the dir is fine."""
    origin, base, folder = rule
    call = git_call(words, cwd)
    if not call or call[1] != "push" or {"--delete", "-d"} & set(call[2]):
        return []
    repo, _, args = call
    if origin not in git_out(repo, "remote", "get-url", "origin"):
        return []
    added = []
    for spec in [a for a in args if not a.startswith("-")][1:] or ["HEAD"]:
        src = spec.lstrip("+").split(":")[0]
        if src:   # an empty source deletes a branch
            # --no-renames: rename detection reads blobs, and a rename into the dir would show as R, not A.
            added += git_out(repo, "diff", "--name-only", "--no-renames", "--diff-filter=A", f"{base}...{src}",
                             "--", folder).split()
    return added


def shape_of(command):
    tok = load_tokenizer()
    tokens = tok.scan(command)
    if OPTED_OUT & {t.text for t in tokens if isinstance(t, tok.Word)}:
        return None
    for seg in tok.segments(tokens):
        found = shape([w.text or "" for w in seg])
        if found:
            return found
    return None


def refuse_lazy_fetch(found):
    sys.stderr.write(f"Refused by guard-git: {found}, and in a blob:none clone each missing object is fetched as "
                     f"its own pack (hundreds of packs in one night, once). Instead: "
                     f"grep the checked-out tree (`git grep <pat> -- <path>`), add --missing=allow-promisor to "
                     f"rev-list, give log -S a pathspec (`-- <path>`), or prefix GIT_NO_LAZY_FETCH=1 to run it as is "
                     f"and fail fast if objects are missing. For a file's history, `git log --oneline -- <path>` "
                     f"then `git show <rev>:<path>` fetches one blob per rev you pick.\n")
    return 2


def main():
    if not os.environ.get("DBOX_LANE"):
        return 0
    payload = json.load(sys.stdin)
    command = (payload.get("tool_input") or {}).get("command") or ""
    if payload.get("tool_name") != "Bash" or "git" not in command:
        return 0
    found = shape_of(command)
    if found:
        return refuse_lazy_fetch(found)
    tok = load_tokenizer()
    tokens = tok.scan(command)
    opted_out = OPTED_OUT & {t.text for t in tokens if isinstance(t, tok.Word)}
    cwd = payload.get("cwd") or os.getcwd()
    rule = os.environ.get("GUARD_GIT_PUSH_NO_ADD", "").split()
    for seg in tok.segments(tokens):
        words = [w.text or "" for w in seg]
        if hooks_bypass(words):
            sys.stderr.write("Refused by guard-git: setting core.hooksPath skips the repo's hooks, the same as "
                             "--no-verify, which is never allowed. Run the git command without it; if a hook is wrong "
                             "or too slow, report it instead.\n")
            return 2
        found = None if opted_out else history_read(words, cwd)
        if found:
            return refuse_lazy_fetch(found)
        added = push_adds(words, cwd, rule) if len(rule) == 3 else []
        if added:
            origin, base, folder = rule
            sys.stderr.write(f"Refused by guard-git: this push adds {', '.join(added[:5])} under {folder} against "
                             f"{base}. {folder} is gone from {origin} and must not come back in a merge. Drop those "
                             f"files from the branch (git rm -r --cached {folder} after a merge) and push again.\n")
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
