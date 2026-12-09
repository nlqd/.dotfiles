#!/usr/bin/env bash
# guard-git.test.sh: pins guard-git.py, which refuses git shapes that lazy-fetch one pack per missing object in a
# blob:none clone: `git grep` over a revision, `git rev-list --objects` without a non-fetching --missing=, and pickaxe
# `git log -S/-G` without a pathspec. Why: such commands pile up packs in a clone; on a small test clone grep and
# rev-list took one pack per blob, checkout took one in all.
# No side effects: the guard only reads stdin; the git repos are temp dirs.
# Run: bash tests/guard-git.test.sh [--script FILE]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-git.py
[ "${1:-}" = --script ] && script=$(realpath "$2")
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
run() { err=$(jq --null-input --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' \
              | DBOX_LANE="${LANE-ops}" python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refused() { run "$2"; check "refused: $1" 2 "$rc"; }
allowed() { run "$2"; check "allowed: $1" 0 "$rc"; }

refused "grep over a remote branch" "cd ~/dev/app && git grep -n 'run_checks' origin/dev"
refused "grep over a local branch" "git -C ~/dev/app grep --count foo fix-ci"
refused "grep -e then a tag" "git grep -e foo v1.0"
refused "grep over a command substitution" 'git grep foo $(git rev-list --all)'
refused "grep fed revisions by xargs" "git rev-list --all | xargs git grep foo"
refused "grep inside bash -c" "bash -c 'git grep foo origin/dev'"
refused "rev-list --objects behind timeout" "timeout 60 git rev-list --objects --all | wc -l"
refused "rev-list --objects-edge" "git rev-list --objects-edge origin/dev"
refused "rev-list --objects with --missing=error" "git rev-list --objects --missing=error --all"
refused "pickaxe over all history" "git log -S'run_checks' --all --oneline"
allowed "grep of the work tree" "git grep -n run_checks -- src"
allowed "grep of HEAD (checked out)" "git grep -n run_checks HEAD"
allowed "grep of HEAD over the whole tree but vendor" "git grep foo HEAD -- . ':!vendor'"
allowed "grep of a revision narrowed to a path" "git grep -n foo refs/review/pr123 -- src/lib/parse.rs"
refused "grep of a revision with only an exclude" "git grep foo origin/dev -- . ':!scripts/tests'"
refused "grep of a revision with a leading-* glob" "git grep foo origin/dev -- '*.rs'"
refused "one narrow path does not narrow the root globs" "git grep --files-with-matches 'needle' abc1234 -- '*.ps1' '*.sh' '*.py' '*.groovy' 'Jenkinsfile*'"
refused "a narrow path next to a ./ root glob" "git grep foo origin/dev -- src/a.rs './*.py'"
refused "a narrow path next to a ? glob at the root" "git grep foo origin/dev -- src '?akefile'"
refused "a narrow path next to a [ glob at the root" "git grep foo origin/dev -- src '[Mm]akefile'"
allowed "every path narrows, one with a glob after a literal prefix" "git grep foo origin/dev -- 'Jenkinsfile*' 'src/util/*.rs'"
allowed "an exclude next to a narrow path" "git grep foo origin/dev -- src ':!docs'"
allowed "a long-form exclude next to a narrow glob" "git grep foo origin/dev -- 'src/*.py' ':(exclude)src/gen'"
refused "only an exclude, no dot" "git grep foo origin/dev -- ':!docs'"
refused "an exclude does not narrow a root glob" "git grep foo origin/dev -- '*.py' ':^vendor'"
refused "glob magic next to a narrow path is no exclude" "git grep foo origin/dev -- src ':(glob)**/*.py'"
refused "an attr value named exclude is no exclude" "git grep foo origin/dev -- src ':(attr:exclude)'"
allowed "exclude combined with other magic" "git grep foo origin/dev -- src ':(icase,exclude)docs'"
refused "root spelled ././ next to a narrow path" "git grep foo origin/dev -- src ././"
refused "root spelled src/.." "git grep foo origin/dev -- src/.."
allowed "a pattern that looks like a ref, after an option value" "git grep -n -C 2 main"
allowed "grep --no-index" "git grep --no-index foo a.txt b.txt"
allowed "rev-list --objects --missing=allow-promisor" "git rev-list --objects --missing=allow-promisor origin/dev"
allowed "rev-list without --objects" "git rev-list --count origin/dev"
allowed "pickaxe with a pathspec" "git log -S'parse_args' origin/dev -- scripts/baseline.txt"
allowed "log --stat is no pickaxe" "git log --stat -3"
allowed "opted out on the line" "GIT_NO_LAZY_FETCH=1 git grep foo origin/dev"
allowed "opted out by an earlier export" "export GIT_NO_LAZY_FETCH=1; git grep foo origin/dev"
allowed "git --no-lazy-fetch" "git --no-lazy-fetch rev-list --objects --all"
allowed "words in a quoted string" "echo 'git grep foo origin/dev'"
refused "GIT_NO_LAZY_FETCH=0 is no opt-out" "GIT_NO_LAZY_FETCH=0 git grep foo origin/dev"
LANE= allowed "a host session" "git grep foo origin/dev"

# --- temp repos: repo is a partial clone (promisor=true) of app.git, other is a full clone whose origin is elsewhere ---
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=dev "$@" >/dev/null 2>&1; }
g init --bare "$t/app.git"; g clone "$t/app.git" "$t/repo"
echo a > "$t/repo/Jenkinsfile"; g -C "$t/repo" add Jenkinsfile; g -C "$t/repo" commit -m base; g -C "$t/repo" push origin dev
g -C "$t/repo" checkout -b readd; mkdir "$t/repo/.ci"; echo x > "$t/repo/.ci/config.yml"
g -C "$t/repo" add .ci; g -C "$t/repo" commit -m readd
g -C "$t/repo" checkout -b clean dev; echo b > "$t/repo/Jenkinsfile"; g -C "$t/repo" commit --all -m fix
g -C "$t/repo" checkout -b moved dev; mkdir "$t/repo/.ci"; g -C "$t/repo" mv Jenkinsfile .ci/config.yml
g -C "$t/repo" commit -m moved
g -C "$t/repo" checkout readd
cp --recursive "$t/repo" "$t/other"; g -C "$t/other" remote set-url origin "$t/elsewhere.git"
g -C "$t/repo" config remote.origin.promisor true
run_in() { err=$(jq --null-input --arg c "$2" --arg d "$1" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' \
                 | DBOX_LANE=ops python3 -I "$script" 2>&1 >/dev/null); rc=$?; }

# --- blame and log -L read a blob per commit, but only a partial clone fetches them ---
run_in "$t/repo" "git blame Jenkinsfile"; check "refused: blame in a partial clone" 2 "$rc"
run_in /tmp "git -C $t/repo blame -L 1,1 Jenkinsfile"; check "refused: blame via -C with a line range" 2 "$rc"
run_in "$t/repo" "git annotate Jenkinsfile"; check "refused: annotate" 2 "$rc"
run_in "$t/repo" "git log -L 1,1:Jenkinsfile"; check "refused: log -L range" 2 "$rc"
run_in "$t/repo" "git log -L :main:Jenkinsfile"; check "refused: log -L funcname" 2 "$rc"
run_in "$t/other" "git blame Jenkinsfile"; check "allowed: blame in a full clone" 0 "$rc"
run_in "$t/other" "git log -L 1,1:Jenkinsfile"; check "allowed: log -L in a full clone" 0 "$rc"
run_in "$t/repo" "git log --oneline -- Jenkinsfile"; check "allowed: log --oneline of a path" 0 "$rc"
run_in "$t/repo" "git show dev:Jenkinsfile"; check "allowed: show one rev's file" 0 "$rc"
run_in "$t/repo" "GIT_NO_LAZY_FETCH=1 git blame Jenkinsfile"; check "allowed: blame opted out" 0 "$rc"
run_in "$t/repo" "echo git blame Jenkinsfile"; check "allowed: git as an echo argument" 0 "$rc"

# --- GUARD_GIT_PUSH_NO_ADD: a push to app.git that adds .ci/ against origin/dev ---
export GUARD_GIT_PUSH_NO_ADD="app.git origin/dev .ci/"
run_in "$t/repo" "git push origin readd:refs/heads/readd"; check "refused: a push re-adding .ci/" 2 "$rc"
check "the refusal names the file" 1 "$(grep --count '.ci/config.yml' <<<"$err")"
run_in "$t/repo" "git push"; check "refused: a bare push from the re-adding branch" 2 "$rc"
run_in /tmp "git -C $t/repo push origin +readd:refs/heads/readd"; check "refused: via -C and a + refspec" 2 "$rc"
run_in "$t/repo" "GIT_NO_LAZY_FETCH=1 git push origin readd"; check "refused: the fetch opt-out does not cover it" 2 "$rc"
run_in "$t/repo" "git push origin moved"; check "refused: a rename into .ci/" 2 "$rc"
run_in "$t/repo" "git push origin clean:refs/heads/clean"; check "allowed: a push with no .ci/" 0 "$rc"
run_in "$t/repo" "git push origin :refs/heads/old"; check "allowed: a branch delete" 0 "$rc"
run_in "$t/repo" "git push origin --delete readd"; check "allowed: --delete of a re-adding branch" 0 "$rc"
run_in "$t/repo" "git push -d origin readd"; check "allowed: -d" 0 "$rc"
run_in "$t/repo" "echo git push origin readd"; check "allowed: git push as an echo argument" 0 "$rc"
run_in "$t/other" "git push origin readd"; check "allowed: a repo whose origin does not match" 0 "$rc"
GUARD_GIT_PUSH_NO_ADD= run_in "$t/repo" "git push origin readd"; check "allowed: the push rule is off when unset" 0 "$rc"
GUARD_GIT_PUSH_NO_ADD="app.git .ci/" run_in "$t/repo" "git push origin readd"; check "allowed: the push rule is off without all three fields" 0 "$rc"
GUARD_GIT_PUSH_NO_ADD="app.git origin/dev docs/" run_in "$t/repo" "git push origin readd"; check "allowed: a push that adds nothing under the rule's dir" 0 "$rc"

# core.hooksPath skips the repo's hooks, like --no-verify.
unset GUARD_GIT_PUSH_NO_ADD
refused "git -c core.hooksPath=" "git -c core.hooksPath= push --dry-run origin fix"
refused "core.hooksPath to /dev/null, any case, after -C" "git -C ~/dev/app -c CORE.HOOKSPATH=/dev/null commit -m x"
refused "behind timeout and the fetch opt-out" "GIT_NO_LAZY_FETCH=1 timeout 300 git -c core.hooksPath= push origin fix"
refused "inside bash -c" "bash -c 'git -c core.hooksPath= push origin fix'"
refused "git config sets it for good" "git config core.hooksPath /dev/null && git push origin fix"
allowed "another -c key" "git -c core.pager=cat log -3"
allowed "git config --get core.hooksPath" "git config --get core.hooksPath"
allowed "git config core.hooksPath with no value (a read)" "git config core.hooksPath"
allowed "git config --unset core.hooksPath" "git config --unset core.hooksPath"

run "git grep foo origin/dev"
case "$err" in *"-- <path>"*"--missing="*"GIT_NO_LAZY_FETCH=1"*) check "refusal names the fixes" yes yes ;; *) check "refusal names the fixes" yes "$err" ;; esac

echo "SUMMARY pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
