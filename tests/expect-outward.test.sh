#!/usr/bin/env bash
# expect-outward.test.sh: a row that owes a person outside the circle ("teammate ask ..." or "holding reply to ...",
# filed by a relay script) pages the secretary once when it is 15 min past due and still not closed.
# Why: two such rows once ran hours late; the OVERDUE mail went only to a coordinator with hundreds of sends that day.
# A second reader at +15 min catches it. Temp ledger, stub bus, never a board.
# Run: bash tests/expect-outward.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
# The stub bus fails while $t/bus-down exists, as a dead bus would.
printf '#!/usr/bin/env bash\n[ -f %s/bus-down ] && exit 1\necho "$*" >> %s/sent\n' "$t" "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER
mkdir "$t/circle" "$t/log"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export AGENT_CIRCLE_SECRETARY=w8 EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_LOG=$t/log
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
now=$(date +%s)
row() { printf '%s\tlead\t%s\t%s\t%s\t%s\t\n' "$1" "$2" "$3" "$4" "${5:-$((now - 7200))}" >> "$EXPECT_FILE"; }
to_desk() { grep --count "^send w8 expect OUTWARD-LATE $1:" "$t/sent" 2>/dev/null || true; }
HOLD="holding reply to pat 11:19 in a DM: post a short holding line if the answer waits"
reset() { printf 'id\tworker\tdue_epoch\twhat\tstate\n' > "$EXPECT_FILE"; : > "$t/sent"; rm --force "$EXPECT_FILE.paged"; }

reset
row E1 $((now - 1200)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
ok "a holding reply 20 min past due pages the secretary" '[ "$(to_desk E1)" = 1 ]'
bash "$script" check >/dev/null 2>&1
ok "it pages once, not on every check" '[ "$(to_desk E1)" = 1 ]'

reset
row E2 $((now - 1200)) "teammate ask sam 13:42 in the team chat: act or answer, close with --ref <PR URL | file>" open
bash "$script" check >/dev/null 2>&1
ok "a teammate ask 20 min past due pages the secretary, even before the coordinator's mail" '[ "$(to_desk E2)" = 1 ]'
ok "the coordinator's OVERDUE mail still goes" '[ "$(grep --count "^send lead expect OVERDUE E2" "$t/sent")" = 1 ]'

reset
row E3 $((now - 300)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
ok "5 min past due is the coordinator's alone: no page" '[ "$(to_desk E3)" = 0 ]'

reset
row E4 $((now - 1200)) "photo export PR 2 status" mailed
bash "$script" check >/dev/null 2>&1
ok "an inner row 20 min past due does not page" '[ "$(to_desk E4)" = 0 ]'

reset
row E12 $((now - 1200)) "check that the holding reply to pat landed" mailed
bash "$script" check >/dev/null 2>&1
ok "the outward words mid-line do not make an outward row" '[ "$(to_desk E12)" = 0 ]'

reset
row E5 $((now - 1200)) "$HOLD" done
bash "$script" check >/dev/null 2>&1
ok "a closed outward row does not page" '[ "$(to_desk E5)" = 0 ]'

reset
row E6 $((now - 850)) "$HOLD" mailed
row E7 $((now - 920)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
ok "850 s past due is too soon to page" '[ "$(to_desk E6)" = 0 ]'
ok "920 s past due pages" '[ "$(to_desk E7)" = 1 ]'

reset
touch "$t/bus-down"
row E8 $((now - 1200)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
rm "$t/bus-down"
bash "$script" check >/dev/null 2>&1
ok "a page the bus refused goes on the next check" '[ "$(to_desk E8)" = 1 ]'

reset
row E1 $((now - 1200)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
row E10 $((now - 1200)) "$HOLD" mailed
bash "$script" check >/dev/null 2>&1
ok "E1 paged does not hide E10" '[ "$(to_desk E10)" = 1 ]'

reset
row E9 $((now - 1200)) "$HOLD" mailed $((now - 7200))
bash "$script" check >/dev/null 2>&1
printf 'id\tworker\tdue_epoch\twhat\tstate\n' > "$EXPECT_FILE"
row E9 $((now - 1200)) "$HOLD" mailed $((now - 3600))
bash "$script" check >/dev/null 2>&1
ok "a reused id on a new row pages again" '[ "$(to_desk E9)" = 2 ]'

reset
row E11 'now-1200' "$HOLD" mailed
ok "a non-number due fails no check and pages nothing" 'bash "$script" check >/dev/null 2>&1; [ "$(to_desk E11)" = 0 ]'

reset
row E13 $((now - 1200)) "$HOLD" mailed
AGENT_CIRCLE_SECRETARY= bash "$script" check >/dev/null 2>&1
ok "no secretary set: no page, and no send to an empty name" '[ ! -s "$t/sent" ]'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
