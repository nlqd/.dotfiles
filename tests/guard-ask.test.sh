#!/usr/bin/env bash
# guard-ask.test.sh: pins guard-ask.py, the PreToolUse hook that refuses AskUserQuestion in a coordinating lane.
# Why: a question dialog blocks the coordinator until the user answers; an item filed for later does not.
# No side effects: the hook only reads stdin.
# Run: bash tests/guard-ask.test.sh                  .claude/hooks/guard-ask.py
#      bash tests/guard-ask.test.sh --script FILE    another copy
#      bash tests/guard-ask.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^check "\K[^"]+' "$0"; exit 0; }
script=${GUARD_ASK_SCRIPT:-$here/../.claude/hooks/guard-ask.py}
[ "${1:-}" = --script ] && script=$2
export GUARD_ASK_LANES=lead,coord
unset GUARD_ASK_HINT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
ask_json() { jq --null-input '{hook_event_name:"PreToolUse",tool_name:"AskUserQuestion",tool_input:{questions:[{question:"Merge #1?",header:"Merge",options:[{label:"yes",description:"y"},{label:"no",description:"n"}],multiSelect:false}]}}'; }
run() { err=$(DBOX_LANE=$1 python3 -I "$script" 2>&1 >/dev/null <<<"$2"); rc=$?; }

run lead "$(ask_json)"
check "AskUserQuestion in a listed lane is refused" 2 "$rc"
check "the reason starts with the guard name" 1 "$(grep --count 'Refused by guard-ask: ' <<<"$err")"
check "the reason gives the generic hint" 1 "$(grep --count 'pick: <option A> / <option B>' <<<"$err")"
check "and says to keep working" 1 "$(grep --count 'keep working' <<<"$err")"
run coord "$(ask_json)"
check "the second listed lane is refused too" 2 "$rc"
err=$(DBOX_LANE=lead GUARD_ASK_HINT='board new --state needs-user "<question>"' python3 -I "$script" 2>&1 >/dev/null <<<"$(ask_json)")
check "GUARD_ASK_HINT replaces the hint" 1 "$(grep --count --fixed-strings 'board new --state needs-user' <<<"$err")"
run worker "$(ask_json)"
check "another lane may still ask" 0 "$rc"
run "" "$(ask_json)"
check "a host session (no lane) may still ask" 0 "$rc"
run lead "$(jq --null-input '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"ls"}}')"
check "other tools in a listed lane are not touched" 0 "$rc"
run lead "not json"
check "garbage stdin allows (a broken guard never blocks)" 0 "$rc"
run leadx "$(ask_json)"
check "the lane must match a listed name exactly" 0 "$rc"
err=$(env --unset=GUARD_ASK_LANES DBOX_LANE=lead python3 -I "$script" 2>&1 >/dev/null <<<"$(ask_json)"); rc=$?
check "GUARD_ASK_LANES unset: no lane is refused" 0 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
