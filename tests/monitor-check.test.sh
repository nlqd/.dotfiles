#!/usr/bin/env bash
# monitor-check.test.sh: pins monitor-check.sh: a lane with no inbox watch on two checks in a row gets its pane poked
# once and the coordinator one summary; one miss, a live watch, a parked or logged-out lane, and the coordinator itself
# get nothing.
# Why: a lane's watch once lapsed and only the unread-mail symptom caught it, much later.
# Stand-ins: pgrep prints a fixture process list, tmux and the bus append to files. The roster and state are temp.
# Run: bash tests/monitor-check.test.sh                  .claude/skills/agent-circle/scripts/monitor-check.sh
#      bash tests/monitor-check.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/monitor-check.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/monitor-check.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
for seam in MONITOR_CHECK_PGREP MONITOR_CHECK_TMUX MONITOR_CHECK_BUS; do
  grep --quiet "$seam" "$script" || { echo "REFUSING: $script has no $seam seam, a run would poke live panes"; exit 3; }
done
t=$(mktemp --directory); trap 'rm --recursive --force -- "$t"' EXIT
printf '#!/bin/sh\ncat %s/procs 2>/dev/null\n' "$t" > "$t/pgrep"
printf '#!/bin/sh\necho "$*" >> %s/tmux.log\n' "$t" > "$t/tmux"
printf '#!/bin/sh\necho "$*" >> %s/bus.log\n' "$t" > "$t/claude-bus"
chmod +x "$t/pgrep" "$t/tmux" "$t/claude-bus"
printf '# lane\tpane\tkind\tlauncher\tsession\tcwd\ncoord\tc:1.1\tlong\tclaude\t-\t-\nhelper\tc:2.1\tlong\tclaude\t-\t-\nw1\tc:4.1\ttask\tclaude\t-\t-\nw10\tc:5.1\ttask\tclaude\t-\t-\n#w2\tc:6.1\ttask\tclaude\t-\t-\n' > "$t/roster.tsv"
export MONITOR_CHECK_PGREP=$t/pgrep MONITOR_CHECK_TMUX=$t/tmux MONITOR_CHECK_BUS=$t/claude-bus MONITOR_CHECK_KEY_GAP_S=0
export AGENT_CIRCLE_ROSTER=$t/roster.tsv AGENT_CIRCLE_STATE=$t/state AGENT_CIRCLE_COORDINATOR=coord
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
count() { cat "$t/$1" 2>/dev/null | grep --count -- "$2"; }
fresh() { rm --recursive --force -- "$t/state" "$t/tmux.log" "$t/bus.log"; }
run() { bash "$script" --once > /dev/null 2>&1; }
watching() { printf '%s\n' "$@" > "$t/procs"; }

fresh; watching "11 bash /x/bus-watch.sh helper" "12 claude-bus wait w10"
run
check "one miss: no poke" 0 "$(count tmux.log .)"
check "one miss: no mail" 0 "$(count bus.log .)"
run
check "two misses: the lane's pane gets the text" 1 "$(count tmux.log '^send-keys -t c:4.1 -l monitor-check: you have no bus watch running')"
check "the text names the lane's inbox in the watch command" 1 "$(count tmux.log "BUS_WATCH_ONCE=1 bash $t/bus-watch.sh w1'")"
check "then Escape, then Enter" "1 1" "$(count tmux.log '^send-keys -t c:4.1 Escape$') $(count tmux.log '^send-keys -t c:4.1 Enter$')"
check "one summary to the coordinator" 1 "$(count bus.log '^send coord monitor-check NO BUS WATCH: w1 had no')"
check "a lane with a bus-watch.sh process is not poked" 0 "$(count tmux.log 'c:2.1')"
check "a lane with a claude-bus wait process is not poked" 0 "$(count tmux.log 'c:5.1')"
check "the coordinator is never checked" 0 "$(count tmux.log 'c:1.1')"
check "a commented-out lane is never checked" 0 "$(count tmux.log 'c:6.1')"
: > "$t/tmux.log"; : > "$t/bus.log"; run
check "still missing within 30 min: no second poke" 0 "$(count tmux.log .)"
check "still missing within 30 min: no second mail" 0 "$(count bus.log .)"
touch --date=@$(( $(date +%s) - 1900 )) "$t/state/.monitor-check-poked-w1"; run
check "still missing after 30 min: poked again" 1 "$(count tmux.log '^send-keys -t c:4.1 -l')"

fresh; watching "11 bash /x/bus-watch.sh helper" "12 claude-bus wait w10"; run
watching "11 bash /x/bus-watch.sh helper" "12 claude-bus wait w10" "13 bash /x/bus-watch.sh w1"; run
check "missed, then a watch is back: no poke" 0 "$(count tmux.log .)"
fresh; watching "12 claude-bus wait w10"; run; watching "12 claude-bus wait w10" "11 bash /x/bus-watch.sh helper"; run
watching "12 claude-bus wait w10"; run
check "two misses that are not in a row: helper not poked" 0 "$(count tmux.log 'c:2.1')"
fresh; watching "11 bash /x/bus-watch.sh helper" "12 bash /x/bus-watch.sh w10"; run; run
check "a watch for w10 does not count for w1 (name match is exact)" 1 "$(count tmux.log '^send-keys -t c:4.1 -l')"
fresh; watching "11 bash /x/bus-watch.sh helper" "12 bash /x/bus-watch.sh w1"; run; run
check "a watch for w1 does not count for w10" 1 "$(count tmux.log '^send-keys -t c:5.1 -l')"

fresh; watching "11 bash /x/bus-watch.sh helper" "12 claude-bus wait w10"; mkdir --parents "$t/state"; touch "$t/state/.parked-w1"; run; run
check "a parked lane is skipped" 0 "$(count tmux.log .)"
fresh; watching "11 bash /x/bus-watch.sh helper" "12 claude-bus wait w10"; mkdir --parents "$t/state/logged-out"; touch "$t/state/logged-out/w1"; run; run
check "a logged-out lane is skipped" 0 "$(count tmux.log .)"
fresh; watching "11 bash /x/my-watch.sh helper" "12 bash /x/my-watch.sh w1" "13 bash /x/my-watch.sh w10"
MONITOR_CHECK_WATCH_RE='my-watch\.sh' run; MONITOR_CHECK_WATCH_RE='my-watch\.sh' run
check "MONITOR_CHECK_WATCH_RE names another watch command" 0 "$(count tmux.log .)"

fresh; AGENT_CIRCLE_COORDINATOR='' bash "$script" --once > /dev/null 2> "$t/err"; rc=$?
check "no coordinator set: exit 2 and it says what to set" "2 1" "$rc $(grep --count AGENT_CIRCLE_COORDINATOR "$t/err")"
AGENT_CIRCLE_ROSTER=$t/none bash "$script" --once > /dev/null 2> "$t/err"; rc=$?
check "no roster: exit 2 and it says what to set" "2 1" "$rc $(grep --count AGENT_CIRCLE_ROSTER "$t/err")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
