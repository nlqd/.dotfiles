#!/usr/bin/env bash
# expect-duecap.test.sh: expect.sh add warns (never refuses) when a due is more than 60 min out, unless the ask says
# the worker is overcap. Why: agents move fast, so a due hours away is slack the coordinator never chases.
# Weekday-only, like the other expect suites (weekend dues are refused).
# Run: bash tests/expect-duecap.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY
mkdir "$t/circle"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
due_in() { date --date="+$1 min" '+%m-%d %H:%M'; }
add() { bash "$script" add "$@" </dev/null >"$t/out" 2>"$t/err"; }
[ "$(date --date="+120 min" +%u)" -le 5 ] && [ "$(date +%u)" -le 5 ] || { echo "SKIP: weekday-only suite"; exit 0; }

add build "$(due_in 120)" "a result"; rc=$?
ok "a due 2 h out still lands" '[ "$rc" = 0 ] && grep --quiet "^E[0-9]" "$t/out"'
ok "a due 2 h out warns" 'grep --quiet "more than 60 min" "$t/err"'
ok "the warning names the rule and the way out" 'grep --quiet "15-50 min" "$t/err" && grep --quiet overcap "$t/err"'
add w7 "$(due_in 30)" "another result"
ok "a due 30 min out is quiet" '[ ! -s "$t/err" ]'
add w2 "$(due_in 120)" "big job, w2 is overcap"
ok "an overcap ask 2 h out is quiet" '[ ! -s "$t/err" ]'
add w10 "$(due_in 120)" "Overcap: three open items"
ok "Overcap with a capital is quiet" '[ ! -s "$t/err" ]'
add w5 "$(due_in 120)" "worker is over capacity today"
ok "over capacity in words is quiet" '[ ! -s "$t/err" ]'
add --user lead "$(due_in 120)" "the user's own deadline"
ok "a user ask (--user) is quiet: the user set that due" '[ ! -s "$t/err" ]'
add w4 "$(due_in 120)" "first filing"; add w4 "$(due_in 120)" "same ask filed again"
ok "a repeat add that returns the existing row is quiet" '[ ! -s "$t/err" ]'
two=$(due_in 120); bash "$script" add build2 ${two% *} ${two#* } "two-word deadline" </dev/null >"$t/out" 2>"$t/err"
ok "a two-word MM-DD HH:MM deadline 2 h out warns" 'grep --quiet "more than 60 min" "$t/err"'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
