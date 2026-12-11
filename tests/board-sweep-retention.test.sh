#!/usr/bin/env bash
# board-sweep-retention.test.sh: the outbox once held about 2000 files, never pruned. Each sweep drops outbox .txt
# files over 7 days old and keeps younger ones and anything that is not a .txt file.
# The real board CLI on an empty board, a fake bus; never the real board or bus.
# Run: bash tests/board-sweep-retention.test.sh   (SWEEP_SCRIPT=<path>, BOARD_SCRIPT=<path> test other copies)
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
: > "$W/stale-binds-stub.py"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/metrics.sh"
printf '#!/usr/bin/env bash\necho "bus $*" >> "$STUB_LOG"\nexit 0\n' > "$W/bus"
chmod +x "$W/bus" "$W/metrics.sh"
mkdir -p "$W/inbox/lead" "$W/out"
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_INBOX_ROOT SWEEP_BOARD; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it (it would use the real bus)"; exit 1; }
done
: > "$W/items.jsonl"
for f in digest-old.txt overdue-old.txt keep-old.md; do touch --date='8 days ago' "$W/out/$f"; done
touch --date='6 days ago' "$W/out/digest-young.txt"
: > "$W/log"; touch "$W/.probe.heartbeat"
( CLAUDE_BUS_ROOT="$W/busroot" \
    SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_BOARD="$BOARD_CLI" STUB_LOG="$W/log" \
    SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM=1200 SWEEP_STALE_BINDS="$W/stale-binds-stub.py" \
    SWEEP_INBOX_ROOT="$W/inbox" bash "$SWEEP" --once ) >/dev/null 2>&1
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
check "a digest over 7 days old is dropped" test ! -e "$W/out/digest-old.txt"
check "an overdue file over 7 days old is dropped" test ! -e "$W/out/overdue-old.txt"
check "a digest under 7 days old is kept" test -e "$W/out/digest-young.txt"
check "a file that is not .txt is kept" test -e "$W/out/keep-old.md"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
