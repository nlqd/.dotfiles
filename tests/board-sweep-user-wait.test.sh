#!/usr/bin/env bash
# board-sweep-user-wait.test.sh: the subject of the digest to the coordinator leads with the count of items that wait
# on the user outside Needs you. Why: in the LINT block of the digest the count once went unread for a day.
# Stubs only: a fake board CLI and a fake bus in a temp dir.
# Run: bash tests/board-sweep-user-wait.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
: > "$W/stale-binds-stub.py"
cat > "$W/board" <<'SH'
#!/usr/bin/env bash
echo "board $*" >> "$STUB_LOG"
case "$1" in
  due) printf 'A1\texecuting\tlead\tchecked never\tan item\n' ;;
  lint) [ -n "$STUB_LINT" ] && printf '%s\n' "$STUB_LINT" ;;
  load) printf 'lead\t3\n' ;;
esac
SH
cat > "$W/bus" <<'SH'
#!/usr/bin/env bash
echo "bus $*" >> "$STUB_LOG"
SH
: > "$W/items.jsonl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/metrics.sh"
chmod +x "$W/board" "$W/bus" "$W/metrics.sh"
# Safety first: without these seams the sweep would use the REAL bus and mail the coordinator fake digests.
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_STALE_BINDS; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it"; exit 1; }
done
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1 (wanted '$2', got '$3')"; fail=$((fail + 1)); fi; }
subject_with_lint() {  # prints the subject of the one digest send for this lint output
  : > "$W/log"; touch "$W/.probe.heartbeat"; rm -f "$W/.last-digest-ids" "$W/.probe.stale-told" "$W/.sent-digest-keys"  # each case is a fresh digest, not a resend
  ( STUB_LINT="$1" CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_BOARD="$W/board" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM=0900 SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
  grep '^bus send-path lead board-sweep' "$W/log" | sed 's/^bus send-path lead board-sweep [^ ]* //'
}
waits='3 items wait on the user outside Needs you: A10 A11 A12
2 active items wait on a closed gate: A20 A21
A10: waits on user (pick:) but state is asked; set state=needs_user with a pick, or reword it once user has answered'
check "the user-wait count leads the subject" "board sweep: 3 wait on the user; due A1 , plus lint" "$(subject_with_lint "$waits")"
check "lint with no user wait: the subject is as before" "board sweep: due A1 , plus lint" "$(subject_with_lint '2 active items wait on a closed gate: A20 A21')"
check "no lint: the subject is as before" "board sweep: due A1 " "$(subject_with_lint '')"
check "a per-item line that quotes the phrase is not the count" "board sweep: due A1 , plus lint" "$(subject_with_lint 'A7: note says 4 items wait on the user outside Needs you')"
check "a two-digit count is kept whole" "board sweep: 12 wait on the user; due A1 , plus lint" "$(subject_with_lint '12 items wait on the user outside Needs you: A1 A2')"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
