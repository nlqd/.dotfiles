#!/usr/bin/env bash
# guard-bus-merge-base.test.sh: pins guard-bus.py rule 19. A coordinator told a lane to merge the base branch into a
# PR four times though the rule says rebase. Quotes and negations of the rule must still pass.
# A temp bus root and config; the ledger and the rule log are temp files.
# Run: bash tests/guard-bus-merge-base.test.sh [--script FILE]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${GUARD_BUS_SCRIPT:-$here/../.claude/hooks/guard-bus.py}
[ "${1:-}" = --script ] && script=$2
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$here/../.claude/hooks/guard-zsh.py}
broot=$(mktemp --directory); trap 'rm --recursive --force "$broot"' EXIT
mkdir --parents "$broot/meta"
for lane in lead ci ci2; do printf '{"name":"%s"}\n' "$lane" > "$broot/meta/$lane.json"; done
printf '{"user_inbox": "boss", "merge_base": {"branch": "dev", "rule": "R1", "exempt": ["backport/"]}}\n' > "$broot/guard-bus.json"
export GUARD_BUS_ROOT=$broot GUARD_BUS_ERRORS=$broot/errors.tsv LOG_ERROR_LEDGER=$broot/belt.tsv
unset GUARD_BUS_CONFIG GUARD_BUS_WORKERS
cat > "$broot/log-error.sh" <<'SH'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
SH
export GUARD_BUS_LOG_ERROR=$broot/log-error.sh
export GUARD_BUS_MERGE_BASE_LOG=$broot/merge-base.log
# a real message id, so rule 4 (unknown reply id) stays out of the reply case
msgid=1793606078905682604-207273459
mkdir --parents "$broot/log/lead" && : > "$broot/log/lead/$msgid.from-ci.msg"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { DBOX_LANE=${LANE-lead} feed "$2"; check "refuse: $1" 2 "$rc"; }
allow() { DBOX_LANE=${LANE-lead} feed "$2"; check "allow: $1" 0 "$rc"; }

refuse "merge dev in" "claude-bus send ci lead 'G8 #29456 is unblocked: merge dev in, rerun checks, get 2 reviews'"
allow "never merge dev in" "claude-bus send ci lead 'Rebase onto last-green dev (never merge dev in), rerun CI'"
allow "No merging dev in" "claude-bus send ci lead 'No merging dev in. Rebase.'"
allow "merge dev into a base" "claude-bus send ci lead 'merge dev into main is the release flow'"
refuse "merge dev into the PR" "claude-bus send ci lead 'Merge dev into the G8 PR #29456 and push.'"
refuse "origin/dev" "claude-bus send ci2 lead 'please merge origin/dev into your branch, then rerun'"
allow "main is not the configured branch" "claude-bus send ci lead 'Merge main into #1138 first.'"
refuse "dev, any case" "claude-bus send ci lead 'MERGE DEV INTO the PR'"
allow "a release branch into a branch is not this rule's" "claude-bus send ci lead 'merge release-2030-01-01 into fix/x'"
refuse "upstream/dev" "claude-bus send ci lead 'merge upstream/dev into fix/x'"
refuse "merging, in a dispatch" "claude-bus dispatch ci lead 'Try merging the latest dev into #29491 to clear the conflict.'"
refuse "a reply" "claude-bus reply ci lead $msgid decision 'ok, merge dev into it'"
refuse "a later sentence" "claude-bus send ci lead 'Conflict on #29491. Merge dev into it and push.'"
LANE=ci refuse "any lane, not only the coordinator" "claude-bus send ci2 ci 'just merge dev into the PR'"
allow "reported speech in a report" "claude-bus send audit lead 'yesterday I told ci to merge dev into #29456'"
allow "a correction of the mistake" "claude-bus send ci lead 'My error on #29456: I said merge dev in; rule is never merge dev into a PR. Rebuild: rebase.'"
DBOX_LANE=lead feed "claude-bus send ci lead 'Merge dev into the G8 PR #29456.'"
check "the refusal names the rebase" 1 "$(grep --count 'git rebase origin/<base>' <<<"$err")"
check "the refusal names force-with-lease" 1 "$(grep --count 'push --force-with-lease' <<<"$err")"

allow "never" "claude-bus send ci lead 'Never merge dev into a PR; rebase onto origin/dev.'"
allow "do not" "claude-bus send ci lead 'Rebase #29491 on dev. Do not merge dev into it.'"
allow "don't" "claude-bus send ci lead \"don't merge origin/dev into the branch, rebase\""
allow "rather than" "claude-bus send ci lead 'rebase rather than merge dev into the PR'"
allow "a review that cites the rule id" "claude-bus send lead ci 'R1 says merge dev into a PR is out, I rebased.'"
allow "called wrong after" "claude-bus send ci lead 'my 13:40 merge dev into #29456 was wrong, rebase it'"
allow "the mistake in quotes" "claude-bus send ci lead 'the ledger row says \"merge dev into G8 PR\" twice'"
allow "dev into a release branch is base into base" "claude-bus send ci lead 'merge dev into release-2030-01-08'"
allow "master into a release branch" "claude-bus send ci lead 'merge master into release-2030-01-08'"
allow "an exempt backport/ branch" "claude-bus send lead ci 'Proposal: merge dev into backport/334cce6, take dev side'"
allow "is not after" "claude-bus send fixer lead 'rebase #27678 onto the fixed dev is allowed; merging dev into it is not.'"
refuse "go: merge dev into the PR" "claude-bus send tester lead 'Go: merge dev into #25562, rebuild, report READY'"
allow "past tense is a report" "claude-bus send lead ci 'ci2 merged dev into #29491, I rebased it at 16:20'"
allow "a rebase brief" "claude-bus send ci lead 'git fetch origin && git rebase origin/dev, then push --force-with-lease'"
allow "to the user's inbox" "claude-bus send boss lead 'lanes merge dev into PRs, guard drafted'"
allow "not a bus message" "echo merge dev into the PR"
allow "a send-path (an INSTALL may quote the rule)" "claude-bus send-path ci lead /nonexistent/INSTALL.md 'merge dev into it'"
GUARD_BUS_MERGE_BASE_REFUSE=0 allow "GUARD_BUS_MERGE_BASE_REFUSE=0 turns rule 19 off" "claude-bus send ci lead 'merge dev into it'"
check "the off switch still logs the hit" 1 "$(grep --count 'logged' "$GUARD_BUS_MERGE_BASE_LOG" 2>/dev/null || echo 0)"
printf '{"merge_base": {"branch": "main"}}\n' > "$broot/main.json"
GUARD_BUS_CONFIG=$broot/main.json refuse "the configured branch: main" "claude-bus send ci lead 'Merge main into #1138 first.'"
GUARD_BUS_CONFIG=$broot/none.json allow "no merge_base config: rule 19 is off" "claude-bus send ci lead 'merge dev into it'"

rm --force "$GUARD_BUS_ERRORS"
refuse "a rule 19 refusal for the ledger case" "claude-bus send ci lead 'merge dev into it'"
check "rule 19 rows carry their own label" "guard-bus refused: base-merge" \
      "$(tail --lines=+2 "$GUARD_BUS_ERRORS" 2>/dev/null | cut --fields=4)"
check "nothing reached the belt ledger" 0 "$([ -f "$LOG_ERROR_LEDGER" ] && echo 1 || echo 0)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
