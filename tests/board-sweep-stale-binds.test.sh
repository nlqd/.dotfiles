#!/usr/bin/env bash
# board-sweep-stale-binds.test.sh: when stale_binds.py report prints a line, mail it to the coordinator and ack it
# only after the send worked; quiet at night.
# Stubs only: a fake board CLI, a fake bus and a fake stale_binds.py in a temp dir.
# Run: bash tests/board-sweep-stale-binds.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
printf '#!/usr/bin/env bash\necho "board $*" >> "$STUB_LOG"\n' > "$W/board-stub"
cat > "$W/bus" <<'SH'
#!/usr/bin/env bash
echo "bus $*" >> "$STUB_LOG"
[ -z "${STUB_BUS_FAIL:-}" ] || exit 1
SH
cat > "$W/stale-stub.py" <<'PY'
import os, sys
open(os.environ["STUB_LOG"], "a").write("stale " + " ".join(sys.argv[1:]) + "\n")
if sys.argv[1] == "report":
    if os.environ.get("STUB_REPORT_CRASH"):
        sys.exit(1)
    if os.environ.get("STUB_LINE"):
        print(os.environ["STUB_LINE"])
PY
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/metrics.sh"
chmod +x "$W/board-stub" "$W/bus" "$W/metrics.sh"

for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_ITEMS SWEEP_BOARD SWEEP_NOW_EPOCH SWEEP_PROMISE_METRICS SWEEP_STALE_BINDS; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it"; exit 1; }
done

pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
: > "$W/items.jsonl"
run() {  # run HHMM, with STUB_* from the caller's env
  : > "$W/log"; touch "$W/.probe.heartbeat"; rm -f "$W/.last-digest-ids" "$W/.probe.stale-told" "$W/sweep.err"; rm -rf "$W/out"
  ( CLAUDE_BUS_ROOT="$W/busroot" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" SWEEP_NOW_EPOCH=1792000000 \
      SWEEP_ITEMS="$W/items.jsonl" SWEEP_BOARD="$W/board-stub" SWEEP_PROMISE_METRICS="$W/metrics.sh" \
      SWEEP_STALE_BINDS="$W/stale-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
}
LINE="stale settings view (old inode, nlink 0) in: alpha (settings.json); relaunch those lanes with -r"

STUB_LINE="$LINE" run 1000
check "a stale line is mailed to lead from board-sweep" grep --quiet --fixed-strings "bus send lead board-sweep $LINE" "$W/log"
check "the ack carries the sent line" grep --quiet --fixed-strings "stale ack $LINE" "$W/log"
check "it is acked after the send" bash -c "grep --line-number . '$W/log' | awk '/bus send lead board-sweep stale/{s=NR} /stale ack/{a=NR} END{exit !(s && a > s)}'"

run 1000
check "no line: nothing mailed about stale views" bash -c "! grep --quiet 'stale settings' '$W/log'"
check "no line: no ack" bash -c "! grep --quiet 'stale ack' '$W/log'"

STUB_LINE="$LINE" STUB_BUS_FAIL=1 run 1000
check "a failed send is not acked (the next sweep retries)" bash -c "! grep --quiet 'stale ack' '$W/log'"
check "a failed send is logged to sweep.err" grep --quiet "stale-binds send failed" "$W/sweep.err"

STUB_LINE="$LINE" run 0200
check "quiet hours: report is not even asked" bash -c "! grep --quiet 'stale report' '$W/log'"

STUB_REPORT_CRASH=1 STUB_LINE="$LINE" run 1000
check "a crashing report sends nothing" bash -c "! grep --quiet 'stale settings' '$W/log'"
check "a crashing report does not stop the digest" grep --quiet "board due" "$W/log"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
