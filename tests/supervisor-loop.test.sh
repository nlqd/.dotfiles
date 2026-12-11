#!/usr/bin/env bash
# supervisor-loop.test.sh: pins supervisor-loop.sh: it logs its start and re-runs launch-monitors.sh from
# AGENT_CIRCLE_DIR every interval, so a dead monitor is back within one interval.
# launch-monitors.sh here is a stand-in that counts its runs; the loop is stopped by timeout.
# Run: bash tests/supervisor-loop.test.sh                  .claude/skills/agent-circle/scripts/supervisor-loop.sh
#      bash tests/supervisor-loop.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/supervisor-loop.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/supervisor-loop.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force -- "$t"' EXIT
mkdir "$t/inst"
printf 'echo run >> %s/runs\n' "$t" > "$t/inst/launch-monitors.sh"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

AGENT_CIRCLE_DIR=$t/inst AGENT_CIRCLE_STATE=$t/state SUPERVISOR_LOOP_INTERVAL=0.2 timeout 1.1 bash "$script"; rc=$?
runs=$(cat "$t/runs" 2>/dev/null | wc --lines)
check "it runs until stopped (timeout ends it)" 124 "$rc"
check "it ran launch-monitors.sh from AGENT_CIRCLE_DIR more than once" yes "$([ "$runs" -ge 3 ] && echo yes || echo "no ($runs)")"
check "it logs one START line with the interval" 1 "$(grep --count 'supervisor-loop START (interval 0.2s)' "$t/state/supervisor-loop.log")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
