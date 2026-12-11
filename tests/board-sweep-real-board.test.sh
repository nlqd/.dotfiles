#!/usr/bin/env bash
# board-sweep-real-board.test.sh: the sweep's 72 h auto-close lands on a REAL board and carries its why. The other
# sweep tests use a stub board, which accepts any argv, so they cannot see the board refuse a close with no evidence.
# Also: the sweep refuses to run (exit 2) without a coordinator to mail.
# The real board CLI on a temp board, a fake bus; never the real board or bus.
# Run: bash tests/board-sweep-real-board.test.sh   (SWEEP_SCRIPT=<path>, BOARD_SCRIPT=<path> test other copies)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
BOARD_CLI=${BOARD_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board}
[ -f "$BOARD_CLI" ] || { echo "no such script: $BOARD_CLI (set BOARD_SCRIPT)"; exit 1; }
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
why_of() { python3 -I -c 'import json,sys
for l in open(sys.argv[1]):
    i = json.loads(l)
    if i["id"] == sys.argv[2]:
        print(i.get("state"), (i.get("checked") or {}).get("evidence", ""))' "$W/items.jsonl" "$1"; }
export -f why_of
export W
mkdir --parents "$W/inbox/lead"
printf '#!/usr/bin/env bash\necho "bus $*" >> "%s/log"\n' "$W" > "$W/bus"
chmod +x "$W/bus"
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_ITEMS SWEEP_BOARD SWEEP_NOW_EPOCH SWEEP_INBOX_ROOT; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it"; exit 1; }
done
NOW=2026-11-26T10:00:00+07:00
FILED=2026-11-23T09:00:00+07:00
echo "{\"id\": \"A1\", \"text\": \"auto: promised thing [ph:abcd1234]\", \"state\": \"blocked\", \"owner\": \"lead\", \"created\": \"$FILED\", \"updated\": \"$FILED\", \"checked\": {\"at\": \"$FILED\", \"by\": \"lead\", \"evidence\": \"created\"}}" > "$W/items.jsonl"
sweep() {
  BOARD_NOW=$NOW SWEEP_NOW_EPOCH="$(date --date=$NOW +%s)" SWEEP_NOW_HHMM=1000 SWEEP_ITEMS="$W/items.jsonl" \
    SWEEP_BOARD="$BOARD_CLI" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_INBOX_ROOT="$W/inbox" \
    AGENT_CIRCLE_ROSTER="$W/roster-none" BOARD_PEOPLE="$W/people-none" bash "$SWEEP" --once
}
sweep >/dev/null 2>&1
check "a 73 h unclaimed auto item is dropped, with the 72 h rule as its why" bash -c "why_of A1 | grep --quiet '^dropped .*unclaimed for 73 h'"
check "no failed close in sweep.err" bash -c "! grep --quiet 'failed' '$W/sweep.err'"
check "the digest names the close" grep --quiet 'AUTO-CLOSED (1): A1' "$W"/out/digest-*.txt
: > "$W/log"
( unset AGENT_CIRCLE_COORDINATOR; sweep >/dev/null 2>"$W/no-coord.err"; echo $? > "$W/no-coord.rc" )
check "no coordinator: exit 2" test "$(cat "$W/no-coord.rc")" = 2
check "no coordinator: it says what to set" grep --quiet AGENT_CIRCLE_COORDINATOR "$W/no-coord.err"
check "no coordinator: nothing is mailed" test ! -s "$W/log"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
