#!/usr/bin/env bash
# slack-post-guard.test.sh: pins slack-post-guard.py (Slack posts an agent makes under the user's account): thread
# replies only, one per thread per 15 min, no count claim without a source, and the comms lint on thread replies.
# Temp state; no Slack call is made. The two lints load from next to the hook unless CLAIM_LINT/COMMS_LINT say otherwise.
# Run: bash tests/slack-post-guard.test.sh                  .claude/hooks/slack-post-guard.py
#      bash tests/slack-post-guard.test.sh --script FILE    another copy (SLACK_POST_GUARD_HOOK=FILE works too)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${SLACK_POST_GUARD_HOOK:-$here/../.claude/hooks/slack-post-guard.py}
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
cd "$t"   # a hook runs in any directory; the lints must load from the guard's own dir
export SLACK_GUARD_STATE=$t/state.tsv SLACK_GUARD_NOW=1000000 SLACK_GUARD_SELF_ID=UME12345 COMMS_LINT_INTERNAL=
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
post() { err=$(jq --null-input --compact-output --arg c "$1" --arg th "$2" --arg m "$3" \
  '{tool_name:"mcp__claude_ai_Slack__slack_send_message",tool_input:({channel_id:$c,message:$m} + (if $th == "" then {} else {thread_ts:$th} end))}' \
  | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }

post C1 "" "hello"; check "a top-level channel post: refused" 2 "$rc"
post C1 111.1 "All checks green on #941."; check "a thread reply with a sourced claim: allowed" 0 "$rc"
SLACK_GUARD_NOW=1000060 post C1 111.1 "second"; check "a second reply within 15 min: refused" 2 "$rc"
SLACK_GUARD_NOW=1000960 post C1 111.1 "third"; check "a reply after the window: allowed" 0 "$rc"
post C1 222.2 "all 7 shards are loaded"; check "a thread reply with a bare count claim: refused" 2 "$rc"
check "the claim refusal quotes the line" 1 "$(grep --count --fixed-strings 'line 1: all 7 shards are loaded' <<<"$err")"
check "the claim refusal asks for a source, never an internal label (outward text)" 0 "$(grep --count 'MEASURED' <<<"$err")"
post C1 222.2 "all 7 shards passed, from the Jenkins test reports"; check "the same claim with a plain-words source: allowed" 0 "$rc"
post UME12345 "" "none of the 12 PRs touched it"; check "a self DM with a bare count claim: refused" 2 "$rc"
post UME12345 "" "morning, nothing new"; check "a self DM with no claim: allowed" 0 "$rc"
SLACK_GUARD_SELF_ID= post UME12345 "" "morning, nothing new"; check "no self id set: a top-level DM is refused like a channel post" 2 "$rc"
CLAIM_LINT=$t/missing.py post C1 333.3 "all 7 shards are loaded"; check "a missing claim-lint: allowed (fails open)" 0 "$rc"
check "and says the lint did not run" 1 "$(grep --count "claim-lint not run" <<<"$err")"
err=$(jq --null-input --compact-output '{tool_input:{channel_id:"C1",thread_ts:"444.4",text:"only 3 passed"}}' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "a 'text' field is linted too" 2 "$rc"
err=$(jq --null-input --compact-output '{tool_input:{channel_id:"C1",thread_ts:"999.9",message:"Done.",reply_broadcast:true}}' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "a reply_broadcast reply: refused" 2 "$rc"

post C1 555.5 "Hi Sam, quick update: the stage likely passed."; check "a post with a greeting, filler and a bare hedge: refused (comms-lint)" 2 "$rc"
check "the comms refusal names the rule" 1 "$(grep --count "not brief/terse/verified/effective" <<<"$err")"
post C1 666.6 "Stage passed, peak 8.8 GiB from Prometheus."; check "a brief sourced reply: allowed" 0 "$rc"
post C1 888.8 "Stage passed, peak 8.8 GiB (MEASURED)."; check "an internal label in a thread reply: refused (encapsulation)" 2 "$rc"
COMMS_LINT=$t/missing.py post C1 777.7 "Hi, it likely passed."; check "a missing comms-lint: allowed (fails open)" 0 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
