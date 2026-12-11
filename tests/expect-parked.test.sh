#!/usr/bin/env bash
# expect-parked.test.sh: expect.sh add refuses a due on a parked lane that wakes after the due, and names the unpark
# command. Why: a due once went to a lane parked until the next morning; a parked lane has no bus watch and the ask
# sat unread. Weekday-only, like the other expect suites (weekend dues are refused before the park check).
# Run: bash tests/expect-parked.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY
mkdir "$t/circle" "$t/park"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_PARK_DIR=$t/park
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
due_in() { date --date="+$1 min" '+%m-%d %H:%M'; }
at_min() { echo $(( $(date +%s) + $1 * 60 )); }
add() { bash "$script" add "$@" </dev/null >"$t/out" 2>"$t/err"; }
rows() { tail --lines=+2 "$EXPECT_FILE" 2>/dev/null | wc --lines; }
[ "$(date --date="+40 min" +%u)" -le 5 ] && [ "$(date +%u)" -le 5 ] || { echo "SKIP: weekday-only suite"; exit 0; }

at_min 600 > "$t/park/.parked-w6"
add w6 "$(due_in 30)" "a result"; rc=$?
ok "a due before the lane wakes is refused" '[ "$rc" = 2 ]'
ok "the refused due writes no row, refused for the park" '[ "$(rows)" = 0 ] && grep --quiet "parked" "$t/err"'
ok "the refusal names the lane as parked" 'grep --quiet "w6 is parked until" "$t/err"'
ok "the refusal names the wake command" 'grep --quiet "park-workers.sh unpark w6" "$t/err"'

at_min 20 > "$t/park/.parked-w5"
add w5 "$(due_in 40)" "after it wakes"; rc=$?
ok "a due after the lane wakes lands" '[ "$rc" = 0 ] && grep --quiet "^E[0-9]" "$t/out"'

add build "$(due_in 30)" "not parked"; rc=$?
ok "a lane with no mark lands" '[ "$rc" = 0 ]'

# The park watcher runs every 300 s, so a lane must be awake 5 min before the due.
due=$(due_in 30); due_s=$(date --date="$(date +%Y)-$due" +%s)
echo $(( due_s - 300 )) > "$t/park/.parked-w2"
add w2 "$due" "wakes exactly 5 min before"; rc=$?
ok "a lane waking exactly 5 min before the due is refused" '[ "$rc" = 2 ] && grep --quiet "w2 is parked" "$t/err"'
echo $(( due_s - 301 )) > "$t/park/.parked-w2"
add w2 "$due" "wakes just over 5 min before"; rc=$?
ok "a lane waking just over 5 min before the due lands" '[ "$rc" = 0 ]'

add w7 "$due" "first filing"; first=$(cat "$t/out")
at_min 600 > "$t/park/.parked-w7"
add w7 "$due" "same ask again"; rc=$?
ok "a re-add of an ask made before the park returns its id" '[ "$rc" = 0 ] && [ "$(cat "$t/out")" = "$first" ]'

echo 12345678901234567890123 > "$t/park/.parked-build"
add build "$(due_in 35)" "huge mark"; rc=$?
ok "a mark too big for shell arithmetic is treated as parked" '[ "$rc" = 2 ] && grep --quiet "unreadable time" "$t/err"'

echo garbage > "$t/park/.parked-w4"
add w4 "$(due_in 30)" "unreadable mark"; rc=$?
ok "a mark with no wake time is treated as parked" '[ "$rc" = 2 ] && grep --quiet "w4 is parked" "$t/err"'

at_min 600 > "$t/park/.parked-build2"
add --user build2 "$(due_in 30)" "the user asked for it"; rc=$?
ok "a user ask on a parked lane is refused too" '[ "$rc" = 2 ]'

echo 0 > "$t/park/.parked-w3"
add w3 "$(due_in 30)" "zero mark"; rc=$?
ok "a zero or leading-zero mark is no wake time" '[ "$rc" = 2 ] && grep --quiet "unreadable time" "$t/err"'

: > "$t/park/.parked-w1"
add w1 "$(due_in 30)" "empty mark"; rc=$?
ok "an empty mark is treated as parked" '[ "$rc" = 2 ]'

unset EXPECT_PARK_DIR
add w6 "$(due_in 30)" "test ledger, default marks ignored"; rc=$?
ok "a non-default ledger without EXPECT_PARK_DIR ignores park marks" '[ "$rc" = 0 ]'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
