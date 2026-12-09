#!/usr/bin/env bash
# guard-merge.test.sh: pins guard-merge.py, the PreToolUse hook that lets no agent lane merge a PR directly; one merger
# lane merges, and only through its merge script.
# Why: two worker lanes once merged PRs against the "only the merger merges" rule; the rule lived in briefs and memory,
# and nothing stopped `gh pr merge` in a worker lane.
# No side effects: the hook only reads its stdin; the tests feed it the JSON Claude Code would send.
# Run: bash tests/guard-merge.test.sh                  .claude/hooks/guard-merge.py
#      bash tests/guard-merge.test.sh --script FILE    another copy (GUARD_MERGE_HOOK=FILE works too)
#      bash tests/guard-merge.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(LANE=\S* )?(refuse|allow) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_MERGE_HOOK:-$here/../.claude/hooks/guard-merge.py}
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$(dirname "$script")/guard-zsh.py}
export GUARD_MERGE_MERGER=merger GUARD_MERGE_SCRIPT=/opt/merge-gate/safe-merge.sh
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { DBOX_LANE=${LANE-worker1} feed "$2"; check "refuse: $1" 2 "$rc"; }   # LANE= (empty) means a host session
allow() { DBOX_LANE=${LANE-worker1} feed "$2"; check "allow: $1" 0 "$rc"; }

# --- merges from a worker lane ---
refuse "gh pr merge" 'gh pr merge 101 --squash'
refuse "gh pr merge with --auto" 'gh pr merge 102 --auto --merge'
refuse "gh pr merge with --admin" 'gh pr merge 103 --admin --squash --repo o/app'
refuse "gh pr merge with no number (current branch)" 'gh pr merge --squash --delete-branch'
refuse "after cd &&" 'cd ~/dev/app && gh pr merge 1 --squash'
refuse "after a semicolon" 'echo go; gh pr merge 1'
refuse "after env and variables" 'env GH_REPO=o/web gh pr merge 1'
refuse "after VAR= only" 'GH_PROMPT_DISABLED=1 gh pr merge 1'
refuse "after timeout" 'timeout 60 gh pr merge 1'
refuse "a full path to gh" '/usr/bin/gh pr merge 1'
refuse "inside a subshell" '( cd x && gh pr merge 1 )'
refuse "on the second line" $'gh pr checks 1\ngh pr merge 1'
refuse "after if ... then" 'if gh pr checks 1; then gh pr merge 1; fi'
refuse "REST merge with -X PUT" 'gh api -X PUT repos/o/web/pulls/925/merge -f merge_method=squash'
refuse "REST merge with --method PUT" 'gh api --method PUT /repos/o/web/pulls/925/merge'
refuse "REST merge with --method=PUT" 'gh api --method=PUT repos/o/r/pulls/9/merge'
refuse "REST merge with -XPUT" 'gh api -XPUT repos/o/r/pulls/9/merge'
refuse "GraphQL mergePullRequest" 'gh api graphql -f query='"'"'mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'"'"
refuse "REST merge with the PR number in a variable" 'gh api -X PUT repos/o/r/pulls/$PR/merge -f merge_method=squash'
refuse "REST merge with a braced variable in quotes" 'gh api -X PUT "repos/o/web/pulls/${pr}/merge"'
refuse "REST merge with a trailing slash" 'gh api -X PUT repos/o/r/pulls/9/merge/'
refuse "REST merge with a query string" 'gh api -X PUT "repos/o/r/pulls/9/merge?merge_method=squash"'
refuse "via xargs" 'echo 925 | xargs gh pr merge --squash'
refuse "via xargs -I" 'echo 925 | xargs -I{} gh pr merge {} --squash'
refuse "via xargs with -n value" 'echo 925 926 | xargs -n 1 gh pr merge --squash'
refuse "via xargs with -P value" 'echo 925 926 | xargs -P 4 gh pr merge --squash'
refuse "inside bash -c" "bash -c 'gh pr merge 925 --squash'"
refuse "inside sh -c after cd" 'sh -c "cd ~/dev/x && gh pr merge 925"'
refuse "inside zsh -lc" "zsh -lc 'gh pr merge 1'"
refuse "--repo before merge" 'gh pr --repo o/r merge 1'
refuse "-R before pr" 'gh -R o/r pr merge 1'
refuse "--repo= before merge" 'gh pr --repo=o/r merge 1'
refuse "GraphQL enqueuePullRequest (merge queue)" 'gh api graphql -f query='"'"'mutation { enqueuePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'"'"
refuse "GraphQL enablePullRequestAutoMerge" 'gh api graphql -f query='"'"'mutation { enablePullRequestAutoMerge(input: {pullRequestId: "x"}) { clientMutationId } }'"'"

# --- not a merge, or not a lane ---
allow "gh pr view" 'gh pr view 101 --json state'
allow "gh pr checks" 'gh pr checks 101'
allow "gh pr create" 'gh pr create --base dev --title x --body y'
allow "gh pr merge --help" 'gh pr merge --help'
allow "cancel auto-merge (--disable-auto) is not a merge" 'gh pr merge 102 --disable-auto'
allow "REST GET on /merge only reads merged state" 'gh api repos/o/r/pulls/9/merge'
allow "REST PUT on another path" 'gh api -X PUT repos/o/r/pulls/9/requested_reviewers'
allow "GraphQL query that is not a merge" 'gh api graphql -f query='"'"'{ repository(owner:"o", name:"r") { pullRequest(number: 9) { merged } } }'"'"
allow "a code search for the word is not a merge" 'gh api search/code -f q=mergePullRequest'
allow "bash -c with something else" "bash -c 'gh pr view 1'"
allow "xargs with something else" 'echo 1 | xargs gh pr view'
allow "the words in a quoted string" 'echo "do not gh pr merge 1"'
allow "a commit message mentioning it" 'git commit --message "docs: only the merger runs gh pr merge"'
allow "a comment" '# gh pr merge 1'
allow "a heredoc body" $'cat <<\'EOF\'\ngh pr merge 1\nEOF'
allow "git merge of dev into a branch" 'git merge --no-edit dev'
# The merger lane once merged by hand seconds after a check first posted; its merge script is the only merge path.
LANE=merger refuse "the merger's direct gh pr merge" 'gh pr merge 204 --merge --repo o/app'
LANE=merger refuse "the merger's direct merge in another repo" 'cd ~/dev/other && gh pr merge 12 --squash'
LANE=merger refuse "the merger's REST merge" 'gh api -X PUT repos/o/app/pulls/204/merge'
LANE=merger allow "the merger merging through its merge script" 'bash /opt/merge-gate/safe-merge.sh ~/dev/app 204 dev /tmp/body.md'
LANE=merger allow "the merger cancelling an auto-merge" 'gh pr merge 204 --disable-auto'
LANE=merger allow "the merger reading a PR" 'gh pr view 204 --json state'
LANE= allow "a host session (no lane) is not judged" 'gh pr merge 101 --squash'

# --- the reason ---
DBOX_LANE=worker1 feed 'gh pr merge 102 --squash'
check "the reason names the lane and the next step" "1|1" "$(grep -c 'worker1' <<<"$err")|$(grep -c 'send merger the gate evidence' <<<"$err")"
check "the reason gives the claude-bus hand-off" 1 "$(grep -c "claude-bus send merger worker1" <<<"$err")"
DBOX_LANE=merger feed 'gh pr merge 204 --merge'
check "the merger's reason gives the merge script path" 1 "$(grep -c '/opt/merge-gate/safe-merge.sh' <<<"$err")"
GUARD_MERGE_MERGER= GUARD_MERGE_SCRIPT= DBOX_LANE=worker1 feed 'gh pr merge 102 --squash'
check "no merger configured: still refused" 2 "$rc"
check "no merger configured: the reason says to hand the evidence to whoever merges" 1 "$(grep -c 'to whoever merges' <<<"$err")"
GUARD_MERGE_MERGER= DBOX_LANE=merger feed 'gh pr merge 204 --merge'
check "no merger configured: a lane of any name is refused" 2 "$rc"
GUARD_MERGE_SCRIPT= DBOX_LANE=merger feed 'gh pr merge 204 --merge'
check "the merger with no script configured is told to set one" 1 "$(grep -c 'GUARD_MERGE_SCRIPT' <<<"$err")"

err=$(jq --null-input '{tool_name:"Read",tool_input:{command:"gh pr merge 1"}}' \
      | DBOX_LANE=worker1 python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: a tool other than Bash" 0 "$rc"

# --- a broken guard never blocks a session ---
err=$(printf 'not json' | DBOX_LANE=worker1 python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: bad stdin" 0 "$rc"
err=$(jq --null-input '{tool_name:"Bash",tool_input:{command:"gh pr merge 1"}}' \
      | DBOX_LANE=worker1 GUARD_ZSH_PATH=/nonexistent python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: tokenizer missing" 0 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
