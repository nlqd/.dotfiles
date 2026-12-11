#!/usr/bin/env bash
# board-sweep-overdue.test.sh: each owner is told once when an item passes its due, the user is never mailed, owners
# with no inbox go to the coordinator, a failed send is retried, and the coordinator gets one overdue count a day
# from 10:00. The real board CLI on a synthetic board, a fake bus; never the real board or bus.
# Run: bash tests/board-sweep-overdue.test.sh   (SWEEP_SCRIPT=<path>, BOARD_SCRIPT=<path> test other copies)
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
# The fake bus logs every call and fails a send to the owner named in $FAIL_TO.
cat > "$W/bus" <<'SH'
#!/usr/bin/env bash
echo "bus $*" >> "$STUB_LOG"
[ -n "${FAIL_TO:-}" ] && [ "$2" = "$FAIL_TO" ] && exit 1
exit 0
SH
chmod +x "$W/bus" "$W/metrics.sh"
# A real inbox root can have a dir for the user, so routing must not lean on its absence.
mkdir -p "$W/inbox/alpha" "$W/inbox/lead" "$W/inbox/user"
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_INBOX_ROOT SWEEP_BOARD; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it (it would use the real bus)"; exit 1; }
done

S='"created": "2026-11-20T10:00:00+07:00", "updated": "2026-11-20T10:00:00+07:00", "checked": {"at": "2026-11-20T10:00:00+07:00", "by": "lead", "evidence": "x"}'
board() {
  cat > "$W/items.jsonl" <<EOF
{"id": "A1", "text": "lane item", "state": "executing", "owner": "alpha", "due": "2026-11-26T09:00:00+07:00", $S}
{"id": "A2", "text": "user item", "state": "executing", "owner": "user", "due": "2026-11-26T09:00:00+07:00", $S}
{"id": "A3", "text": "person item", "state": "asked", "owner": "Sam", "due": "2026-11-26T09:00:00+07:00", $S}
{"id": "A4", "text": "later item", "state": "executing", "owner": "alpha", "due": "2026-11-27T10:00:00+07:00", $S}
{"id": "A5", "text": "no owner item", "state": "executing", "due": "2026-11-26T09:00:00+07:00", $S}
{"id": "A6", "text": "spaced owner item", "state": "executing", "owner": "Some Person", "due": "2026-11-26T09:00:00+07:00", $S}
EOF
  rm -f "$W/.overdue-day"
}
run_at() {  # run_at HHMM: one sweep at that clock; calls land in $W/log
  : > "$W/log"; touch "$W/.probe.heartbeat"
  ( BOARD_NOW="2026-11-26T${1:0:2}:${1:2:2}:00+07:00" \
      CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" \
      SWEEP_BOARD="${RUN_BOARD:-$BOARD_CLI}" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" \
      SWEEP_STALE_BINDS="$W/stale-binds-stub.py" SWEEP_INBOX_ROOT="$W/inbox" bash "$SWEEP" --once ) >/dev/null 2>&1
}
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
told() { grep --quiet "^bus send-path $1 board-sweep .* overdue ($2): .*$3" "$W/log"; }

board; run_at 0930
check "the owner with an inbox is told" told alpha alpha A1
check "a user item goes to lead" told lead user A2
check "an owner with no inbox goes to lead" told lead Sam A3
check "user is never mailed" bash -c "! grep --quiet '^bus send[a-z-]* user ' '$W/log'"
check "an item not yet due is not told" bash -c "! grep --quiet 'overdue (alpha): .*A4' '$W/log'"
check "an item with no owner goes to lead" told lead "no owner" A5
check "an owner name with a space goes to lead" told lead "Some Person" A6
run_at 0940
check "the next sweep does not tell again" bash -c "! grep --quiet 'overdue (' '$W/log'"

board; FAIL_TO=alpha; export FAIL_TO; run_at 0930; unset FAIL_TO
check "one failed send does not stop the other owners" told lead user A2
run_at 0940
check "a failed send is retried next sweep" told alpha alpha A1
check "a failed send leaves the others marked" bash -c "! grep --quiet 'overdue (user)' '$W/log'"

# 23:30: past the 09:00 dues, inside the 23:00-07:30 quiet hours.
board; run_at 2330
check "no overdue mail in quiet hours" bash -c "! grep --quiet 'overdue' '$W/log'"

board; run_at 0930
check "no daily count before 10:00" bash -c "! grep --quiet 'overdue today' '$W/log'"
run_at 1000
check "the daily count goes to lead from 10:00" grep --quiet '^bus send lead board-sweep board overdue today: 5 items, 5 owners' "$W/log"
run_at 1030
check "the daily count goes once a day" bash -c "! grep --quiet 'overdue today' '$W/log'"

# A board CLI that prints nothing must not send the coordinator an empty count.
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/board-silent"; chmod +x "$W/board-silent"
board; RUN_BOARD=$W/board-silent run_at 1000
check "an empty count is not sent" bash -c "! grep --quiet 'overdue today' '$W/log'"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
