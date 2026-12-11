#!/usr/bin/env bash
# board-sweep-needs.test.sh: the coordinator gets the Needs-you items nobody re-read in 24 h once a day from 09:00
# (nothing when none), hears once when a past due is moved twice, and info items expire at their due unless checked
# after it. Why: text on Needs you is trusted for one day, and a past due moved twice is a snooze, not a plan.
# The real board CLI on a temp board, a fake bus; never the real board or bus.
# Run: bash tests/board-sweep-needs.test.sh   (SWEEP_SCRIPT=<path>, BOARD_SCRIPT=<path> test other copies)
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
cat > "$W/bus" <<'SH'
#!/usr/bin/env bash
echo "bus $*" >> "$STUB_LOG"
exit 0
SH
chmod +x "$W/bus" "$W/metrics.sh"
mkdir -p "$W/inbox/alpha" "$W/inbox/lead"
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_INBOX_ROOT SWEEP_BOARD; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it (it would use the real bus)"; exit 1; }
done

S='"created": "2026-11-20T10:00:00+07:00", "updated": "2026-11-20T10:00:00+07:00", "owner": "alpha", "core": "host"'
OLD='"checked": {"at": "2026-11-20T10:00:00+07:00", "by": "lead", "evidence": "x"}'
board() {  # board stale|fresh
  if [ "$1" = stale ]; then
    cat > "$W/items.jsonl" <<EOF
{"id": "A1", "text": "old ask, pick: yes/no", "state": "needs_user", "text_at": "2026-11-20T10:00:00+07:00", $OLD, $S}
{"id": "A2", "text": "reread ask, pick: yes/no", "state": "needs_user", "text_at": "2026-11-20T10:00:00+07:00", "checked": {"at": "2026-11-26T08:00:00+07:00", "by": "lead", "evidence": "reread: holds"}, $S}
{"id": "A3", "text": "twice moved", "state": "executing", "snoozes": 2, "due": "2026-11-30T10:00:00+07:00", $OLD, $S}
{"id": "A4", "text": "once moved", "state": "executing", "snoozes": 1, "due": "2026-11-30T10:00:00+07:00", $OLD, $S}
{"id": "A5", "text": "old fyi", "state": "info", "due": "2026-11-26T08:00:00+07:00", $OLD, $S}
{"id": "A6", "text": "checked fyi", "state": "info", "due": "2026-11-26T08:00:00+07:00", "checked": {"at": "2026-11-26T08:30:00+07:00", "by": "lead", "evidence": "still true"}, $S}
{"id": "A7", "text": "later fyi", "state": "info", "due": "2026-12-03T10:00:00+07:00", $OLD, $S}
EOF
  else
    echo "{\"id\": \"A1\", \"text\": \"new ask, pick: yes/no\", \"state\": \"needs_user\", \"text_at\": \"2026-11-26T08:00:00+07:00\", $OLD, $S}" > "$W/items.jsonl"
  fi
  rm -f "$W/.stale-needs-day" "$W/.snoozes-told" "$W/.info-expired-pending"
}
run_at() {  # run_at HHMM [YYYY-MM-DD]: one sweep at that clock; calls land in $W/log
  local day=${2:-2026-11-26}
  : > "$W/log"; touch "$W/.probe.heartbeat"
  ( BOARD_NOW="${day}T${1:0:2}:${1:2:2}:00+07:00" \
      SWEEP_NOW_EPOCH="$(date --date="${day}T${1:0:2}:${1:2:2}:00+07:00" +%s)" \
      CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" \
      SWEEP_BOARD="$BOARD_CLI" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" \
      SWEEP_STALE_BINDS="$W/stale-binds-stub.py" SWEEP_INBOX_ROOT="$W/inbox" \
      AGENT_CIRCLE_ROSTER="$W/inbox-none" BOARD_PEOPLE="$W/people-none" bash "$SWEEP" --once ) >/dev/null 2>&1
}
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
stale_sent() { grep --quiet '^bus send-path lead board-sweep .*stale-needs-.* stale Needs you: 1 to re-read' "$W/log"; }
export W
state_of() { python3 -I -c 'import json,sys; print(next(i["state"] for i in map(json.loads, open(sys.argv[1])) if i["id"] == sys.argv[2]))' "$W/items.jsonl" "$1"; }
export -f state_of

board stale; run_at 0859
check "no stale list before 09:00" bash -c "! grep --quiet 'stale Needs you' '$W/log'"
run_at 0900
check "the stale list goes to lead at 09:00, one item" stale_sent
check "the list holds the stale item, not the reread one" bash -c "grep --quiet '^A1' '$W'/out/stale-needs-*.txt && ! grep --quiet '^A2' '$W'/out/stale-needs-*.txt"
run_at 0930
check "the stale list goes once a day" bash -c "! grep --quiet 'stale Needs you' '$W/log'"
run_at 0900 2026-11-27
# A2's reread is 25 h old by then, so it is stale too.
check "the next day it goes again" grep --quiet 'stale Needs you: 2 to re-read' "$W/log"

board fresh; run_at 0900
check "an empty list sends nothing" bash -c "! grep --quiet 'stale Needs you' '$W/log'"

board stale; run_at 1100
check "snoozed twice is told to lead" grep --quiet '^bus send lead board-sweep snoozed twice or more .*A3 2' "$W/log"
check "snoozed once is not told" bash -c "! grep --quiet 'snoozed.*A4' '$W/log'"
run_at 1130
check "the same snooze count is told once" bash -c "! grep --quiet 'snoozed' '$W/log'"

board stale; run_at 1100
check "an info item past its due with no later check is closed" bash -c "[ \"\$(state_of A5)\" = done ]"
check "an info item checked after its due stays" bash -c "[ \"\$(state_of A6)\" = info ]"
check "an info item not yet due stays" bash -c "[ \"\$(state_of A7)\" = info ]"
export -f state_of
check "the digest names the expired item" bash -c "grep --quiet 'INFO EXPIRED.*A5' '$W'/out/digest-*.txt"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
