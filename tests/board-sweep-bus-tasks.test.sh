#!/usr/bin/env bash
# board-sweep-bus-tasks.test.sh: bus-task items (expect.sh files one per task handed out, about 100 a day in a busy
# circle) leave the Done section 24 h after they close, by moving to cleaned; other done items 120 h after; anything
# else on the board is left alone.
# Stubs only: a fake board CLI, a fake bus and a fake metrics script in a temp dir, a temp board file.
# Run: bash tests/board-sweep-bus-tasks.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
: > "$W/stale-binds-stub.py"
cat > "$W/board-stub" <<'SH'
#!/usr/bin/env bash
{ printf 'board'; printf ' [%s]' "$@"; echo; } >> "$STUB_LOG"
case "$1" in
  set) [ -z "${STUB_FAIL_SET:-}" ] || { echo "stub: set refused" >&2; exit 1; } ;;
  load) printf 'lead\t3\n' ;;
esac
SH
printf '#!/usr/bin/env bash\necho "bus $*" >> "$STUB_LOG"\n' > "$W/bus"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/metrics.sh"
chmod +x "$W/board-stub" "$W/bus" "$W/metrics.sh"

# Safety first: without every seam the copy would use the REAL bus or board. Refuse to run it at all.
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_ITEMS SWEEP_BOARD SWEEP_NOW_EPOCH SWEEP_PROMISE_METRICS SWEEP_STALE_BINDS; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it"; exit 1; }
done

NOW=1792000000
ITEMS_FILE="$W/board/items.jsonl"
mkdir "$W/board"
GROUP="Bus tasks (auto-filed from expect.sh)"
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
iso() { date --date="@$1" --iso-8601=seconds; }
# item ID STATE GROUP CLOSED_MIN_AGO: created two days ago, last updated CLOSED_MIN_AGO minutes before NOW
item() {
  printf '{"id": "%s", "text": "a task (E1, due 23:59)", "state": "%s", "owner": "alpha", %s"created": "%s", "updated": "%s"}\n' \
    "$1" "$2" "${3:+\"group\": \"$3\", }" "$(iso $((NOW - 2880 * 60)))" "$(iso $((NOW - $4 * 60)))" >> "$ITEMS_FILE"
}
run() {  # run HHMM
  : > "$W/log"; touch "$W/.probe.heartbeat"; rm -f "$W/.last-digest-ids" "$W/.probe.stale-told" "$W/sweep.err"; rm -rf "$W/out"
  ( CLAUDE_BUS_ROOT="$W/busroot" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" SWEEP_NOW_EPOCH=$NOW \
      SWEEP_ITEMS="$ITEMS_FILE" SWEEP_BOARD="$W/board-stub" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
}
cleaned() { grep --quiet --fixed-strings "board [set] [$1] [state=cleaned]" "$W/log"; }
fresh() { : > "$ITEMS_FILE"; }

fresh; item D25 done "$GROUP" 1500; item D23 done "$GROUP" 1380; item D24 done "$GROUP" 1440; run 1000
check "a bus task done 25 h ago is moved to cleaned" cleaned D25
check "exactly 24 h is moved too" cleaned D24
check "a bus task done 23 h ago stays in Done" bash -c "! grep --quiet '\[D23\]' '$W/log'"
# Each negative run carries a positive control (CTRL), so a crashed cleaner cannot pass them.
fresh; item CTRL done "$GROUP" 1500; item OTHER done "" 3000; item AUTO done "auto-filed" 3000; run 1000
check "a done item outside the bus-task group is left alone" bash -c "grep --quiet '\[CTRL\]' '$W/log' && ! grep --quiet '\[OTHER\]' '$W/log'"
check "a done item of another group is left alone" bash -c "grep --quiet '\[CTRL\]' '$W/log' && ! grep --quiet '\[AUTO\]' '$W/log'"
fresh; item CTRL done "$GROUP" 1500; item OPEN asked "$GROUP" 3000; item MAILED executing "$GROUP" 3000; run 1000
check "an open bus task is never cleaned, however old" bash -c "grep --quiet '\[CTRL\]' '$W/log' && ! grep --quiet '\[OPEN\]\|\[MAILED\]' '$W/log'"
fresh; item NIGHT done "$GROUP" 1500; run 0300
check "cleaning runs in quiet hours too (no digest needed)" cleaned NIGHT
fresh; item FAILS done "$GROUP" 1500
STUB_FAIL_SET=1 run 1000
check "a refused set is logged in sweep.err" grep --quiet 'FAILS' "$W/sweep.err"
fresh; printf 'not json\n' >> "$ITEMS_FILE"; item AFTER done "$GROUP" 1500; run 1000
check "a broken board line is skipped, the rest still cleaned" cleaned AFTER

# Every other done item leaves Done 120 h after its last write; footers stay.
fresh; item O121 done "" 7260; item O119 done "" 7140; item G121 done "auto-filed" 7260; run 1000
check "a non-bus done item 121 h after its close is moved to cleaned" cleaned O121
check "a done item of another group 121 h after its close is moved too" cleaned G121
check "a non-bus done item 119 h after its close stays in Done" bash -c "grep --quiet '\\[O121\\]' '$W/log' && ! grep --quiet '\\[O119\\]' '$W/log'"
fresh; item CTRL done "" 7260
printf '{"id": "F1", "kind": "footer", "text": "footer", "state": "done", "created": "%s", "updated": "%s"}\n' "$(iso $((NOW - 9000 * 60)))" "$(iso $((NOW - 9000 * 60)))" >> "$ITEMS_FILE"
run 1000
check "a done footer is never cleaned" bash -c "grep --quiet '\\[CTRL\\]' '$W/log' && ! grep --quiet '\\[F1\\]' '$W/log'"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
