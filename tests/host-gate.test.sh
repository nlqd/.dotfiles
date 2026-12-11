#!/usr/bin/env bash
# host-gate.test.sh: pins host-gate.sh and host-arm-monitor.sh, the read-only gate and the arm of the host watchdog.
# Why: an armed watchdog whose stored scopes the host cannot resolve pages "dead" for live sessions on every tick, so
# it is armed only after every long-lived lane reads alive on the host, and the arm re-checks that itself.
# A fake claude-bus answers probe-snapshot from files, records watch calls, and runs `monitor` as a sleep this test
# kills. The roster, the bus root and the reports are in a temp dir.
# Run: bash tests/host-gate.test.sh                  .claude/skills/agent-circle/scripts/host-gate.sh (+ host-arm-monitor.sh)
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/host-gate.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
scripts=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}
gate=$scripts/host-gate.sh
arm=$scripts/host-arm-monitor.sh
[ -f "$gate" ] && [ -f "$arm" ] || { echo "no such scripts in $scripts"; exit 1; }
t=$(mktemp --directory)
coord=gate-test-coord-$$
trap 'pkill --full "$t/claude-bus monitor" 2>/dev/null; rm --recursive --force -- "$t"' EXIT
cat > "$t/claude-bus" <<'EOF'
#!/usr/bin/env bash
t=$(dirname "$0")
case "$1" in
  probe-snapshot) if [ -e "$t/alive/$2" ]; then echo '{"alive":1,"known":true}'; else echo '{"alive":0,"known":true}'; fi ;;
  watch) mkdir --parents "$CLAUDE_BUS_ROOT/watch/$2"; echo '{}' > "$CLAUDE_BUS_ROOT/watch/$2/$3.json"; echo "watch $2 $3" >> "$t/calls" ;;
  monitor) echo "monitor $2" >> "$t/calls"; sleep 30 ;;
esac
EOF
chmod +x "$t/claude-bus"
printf '# lane\tpane\tkind\tlauncher\tsession\tcwd\n%s\tc:1.1\tlong\tclaude\t-\t-\nhelper\tc:2.1\tlong\tclaude\t-\t-\n#gone\tc:3.1\tlong\tclaude\t-\t-\nw1\tc:4.1\ttask\tclaude\t-\t-\n' "$coord" > "$t/roster.tsv"
export CLAUDE_BUS=$t/claude-bus CLAUDE_BUS_ROOT=$t/bus AGENT_CIRCLE_STATE=$t/state AGENT_CIRCLE_ROSTER=$t/roster.tsv
export AGENT_CIRCLE_COORDINATOR=$coord ARM_MONITOR_WAIT_S=0.5
mkdir --parents "$t/alive"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
calls() { cat "$t/calls" 2>/dev/null | grep --count -- "$1"; }

touch "$t/alive/$coord"
bash "$gate" > "$t/out" 2>&1; rc=$?
check "gate: one long lane dead: exit 1" 1 "$rc"
check "gate: one long lane dead: GATE=FAIL" 1 "$(grep --count '^GATE=FAIL' "$t/state/gate-probe.out")"
check "gate: it names the dead lane" 1 "$(grep --count --extended-regexp '^  helper +known=true alive=0' "$t/out")"
check "gate: a commented-out lane is not probed" 0 "$(grep --count gone "$t/out")"
check "gate: a task lane is not probed" 0 "$(grep --count w1 "$t/out")"
touch "$t/alive/helper"
bash "$gate" > "$t/out" 2>&1; rc=$?
check "gate: every long lane alive: exit 0, GATE=PASS" "0 1" "$rc $(grep --count '^GATE=PASS' "$t/state/gate-probe.out")"
AGENT_CIRCLE_ROSTER=$t/none bash "$gate" > /dev/null 2> "$t/err"; rc=$?
check "gate: no roster: exit 2 and it says what to set" "2 1" "$rc $(grep --count AGENT_CIRCLE_ROSTER "$t/err")"

rm -- "$t/alive/helper"
bash "$arm" > "$t/out" 2>&1; rc=$?
check "arm: a long lane dead on the host: exit 1" 1 "$rc"
check "arm: ARM=ABORTED" 1 "$(grep --count '^ARM=ABORTED' "$t/state/arm-monitor.out")"
check "arm: aborted: no watch, no monitor" 0 "$(calls .)"
touch "$t/alive/helper"
bash "$arm" > "$t/out" 2>&1; rc=$?
check "arm: gate passes: exit 0" 0 "$rc"
check "arm: the coordinator watches the other long lane" 1 "$(calls "watch $coord helper")"
check "arm: the coordinator does not watch itself" 0 "$(calls "watch $coord $coord")"
check "arm: task lanes are not watched" 0 "$(calls 'watch .* w1')"
check "arm: one monitor started" 1 "$(calls "monitor $coord")"
check "arm: it reports the monitor running" 1 "$(grep --count "monitor $coord after arm:" "$t/out")"
bash "$arm" > "$t/out" 2>&1; rc=$?
check "arm again: exit 0" 0 "$rc"
check "arm again: no second monitor" 1 "$(calls "monitor $coord")"
check "arm again: it says already running" 1 "$(grep --count "monitor $coord already running" "$t/out")"
AGENT_CIRCLE_COORDINATOR='' bash "$arm" > /dev/null 2> "$t/err"; rc=$?
check "arm: no coordinator set: exit 2 and it says what to set" "2 1" "$rc $(grep --count AGENT_CIRCLE_COORDINATOR "$t/err")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
