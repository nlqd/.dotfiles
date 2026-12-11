#!/usr/bin/env bash
# launch-monitors.test.sh: pins launch-monitors.sh: it starts each configured monitor once, never a second copy, keeps
# a paused one down (stopping it), and brings it back when the pause file goes.
# Why: supervisor-loop.sh re-runs it every minute, so a second start or an ignored pause would pile up or spam.
# The monitors are stand-in sleeps in a temp install dir; this test stops them on exit.
# Run: bash tests/launch-monitors.test.sh                  .claude/skills/agent-circle/scripts/launch-monitors.sh
#      bash tests/launch-monitors.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/launch-monitors.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/launch-monitors.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory)
trap 'pkill --full "$t/inst/" 2>/dev/null; rm --recursive --force -- "$t"' EXIT
mkdir "$t/inst"
printf 'while true; do sleep 1; done\n' > "$t/inst/m1.sh"
printf 'import time\nwhile True:\n    time.sleep(1)\n' > "$t/inst/m2.py"
export AGENT_CIRCLE_DIR=$t/inst AGENT_CIRCLE_STATE=$t/state LAUNCH_MONITORS="m1.sh m2.py gone.sh"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
procs() { pgrep --full "$t/inst/$1" | wc --lines; }
out() { grep --count --fixed-strings -- "$1" "$t/state/launch-monitors.out"; }
run() { bash "$script" > /dev/null 2>&1; rc=$?; sleep 0.3; }

run
check "first run: exit 0" 0 "$rc"
check "first run: the bash monitor started" "1 1" "$(out 'started: m1.sh') $(procs m1.sh)"
check "first run: the python monitor started under python3 -I" "1 1" "$(out 'started: m2.py') $(pgrep --full "python3 -I $t/inst/m2.py" | wc --lines)"
check "a monitor that is not installed is named, not started" 1 "$(out "missing: $t/inst/gone.sh")"
check "the report lists what runs" 1 "$(out '--- now running ---')"
run
check "second run: already running, no second copy" "1 1 1 1" "$(out 'already running: m1.sh') $(out 'already running: m2.py') $(procs m1.sh) $(procs m2.py)"
touch "$t/state/m1.sh.pause"; run
check "paused: it says so and stops the monitor" "1 0" "$(out 'paused (sentinel): m1.sh') $(procs m1.sh)"
check "paused: the other monitor keeps running" 1 "$(procs m2.py)"
run
check "still paused: it stays down" 0 "$(procs m1.sh)"
rm -- "$t/state/m1.sh.pause"; run
check "pause removed: started again" "1 1" "$(out 'started: m1.sh') $(procs m1.sh)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
