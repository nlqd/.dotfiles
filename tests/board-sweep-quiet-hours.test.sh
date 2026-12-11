#!/usr/bin/env bash
# board-sweep-quiet-hours.test.sh: no digest to the coordinator between 23:00 and 07:30 local time (nobody reads it,
# and it spends quota), a digest otherwise, and the digest asks the board for open items only.
# Stubs only: a fake board CLI and a fake bus in a temp dir.
# Run: bash tests/board-sweep-quiet-hours.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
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
  lint) ;;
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
# Safety first: the copy must take the bus, the outbox and the clock from the environment. Without those seams it would
# use the REAL bus and mail the coordinator fake digests (that happened once), so refuse to run it at all.
missing=0
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_STALE_BINDS; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it (it would use the real bus)"; missing=1; }
done
if [ "$missing" = 1 ]; then echo "SUMMARY pass=0 fail=1 total=1"; exit 1; fi
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
run_at() {  # run_at HHMM -> runs one sweep with that wall-clock time; the log is left in $W/log
  : > "$W/log"; touch "$W/.probe.heartbeat"; rm -f "$W/.last-digest-ids" "$W/.probe.stale-told" "$W/.sent-digest-keys"  # each run is a fresh time of day, not a repeat
  ( CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_BOARD="$W/board" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
}
sent() { grep --quiet '^bus send-path lead board-sweep' "$W/log"; }
for hm in 0000 0200 0729 2300 2359; do run_at $hm; check "no digest at $hm" bash -c "! grep --quiet '^bus send-path' '$W/log'"; done
for hm in 0730 0900 1800 2259; do run_at $hm; check "digest at $hm" sent; done
run_at 0900; check "the digest asks for open items only" grep --quiet 'board due --open-only' "$W/log"
# the mutual-watch alert is not part of the digest: a dead probe watcher is still reported at night
: > "$W/log"; touch --date='2 hours ago' "$W/.probe.heartbeat"; rm -f "$W/.probe.stale-told"
( CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_BOARD="$W/board" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM=0200 SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
check "a dead probe watcher is still reported at 02:00" grep --quiet 'NUDGER DOWN' "$W/log"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
