#!/usr/bin/env bash
# guard-fg-wait.test.sh: pins guard-fg-wait.py, the PreToolUse hook that refuses a long foreground Bash call inside a lane.
# Why: a lane's bus wait went down 17 times in a day while it sat in 152 foreground calls of 120 s or more;
# the Stop hook only runs at turn end, so it never saw them.
# No side effects: the hook reads stdin; GUARD_FG_WAIT_LOG goes to a temp file.
# Run: bash tests/guard-fg-wait.test.sh                  .claude/hooks/guard-fg-wait.py
#      bash tests/guard-fg-wait.test.sh --script FILE    another copy (a mutant)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-fg-wait.py
[ "${1:-}" = --script ] && script=$2
log=$(mktemp); trap 'rm --force "$log"' EXIT
export GUARD_FG_WAIT_LOG=$log
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
# feed <tool_input json>
feed() { err=$(jq --null-input --argjson i "$1" '{hook_event_name:"PreToolUse",tool_name:(env.TOOL // "Bash"),tool_input:$i} + (if env.AGENT then {agent_id:env.AGENT} else {} end)' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { DBOX_LANE=${LANE-ops} feed "$2"; check "refuse: $1" 2 "$rc"; }   # LANE= (empty) means a host session
allow() { DBOX_LANE=${LANE-ops} feed "$2"; check "allow: $1" 0 "$rc"; }

refuse "1200 s foreground" '{"command":"kubectl wait","timeout":1200000}'
refuse "just over the line" '{"command":"x","timeout":240001}'
refuse "timeout as a string" '{"command":"x","timeout":"600000"}'
allow "exactly 240 s" '{"command":"x","timeout":240000}'
allow "long but in the background" '{"command":"x","timeout":1200000,"run_in_background":true}'
LANE= allow "host session, no lane" '{"command":"x","timeout":1200000}'
AGENT=a1b2 allow "a subagent of the lane" '{"command":"x","timeout":1200000}'
TOOL=Monitor allow "not Bash" '{"command":"x","timeout":1800000}'

DBOX_LANE=ops feed '{"command":"x","timeout":300000}'
case "$err" in *run_in_background*Monitor*) check "refusal names the fix" yes yes ;; *) check "refusal names the fix" yes "$err" ;; esac
case "$err" in *300*240*) check "refusal names the asked and allowed seconds" yes yes ;; *) check "refusal names the asked and allowed seconds" yes "$err" ;; esac
check "one log line per refusal, never the command" "4 0" "$(wc --lines <"$log" | tr --delete ' ') $(grep --count 'kubectl' "$log")"
check "log line holds the lane" yes "$(grep --quiet --perl-regexp '\tops\t' "$log" && echo yes)"

GUARD_FG_WAIT_LOG=$log.missing/dir/log refuse "log path unwritable, still refused" '{"command":"x","timeout":300000}'

echo "SUMMARY pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
