#!/usr/bin/env bash
# healthcheck.test.sh: pins healthcheck.sh, the host-side answer to "is the circle supervised, or does it only look
# alive". Each degraded part must flip the verdict, and a missing pane must read GONE, not "up".
# Why (GONE): tmux display-message -t <missing window> exits 0 and answers for the active pane, which can be another
# lane's sandbox, so a plain `|| echo GONE` never fired.
# Fakes on PATH: tmux (answers from files), pgrep (answers from files). A fake claude-bus answers probe-snapshot. The
# roster, the bus root and the report are in a temp dir; nothing live is read except this test's own cgroup line.
# Run: bash tests/healthcheck.test.sh                  .claude/skills/agent-circle/scripts/healthcheck.sh
#      bash tests/healthcheck.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/healthcheck.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/healthcheck.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
grep --quiet 'HEALTHCHECK_OUT:-' "$script" || { echo "REFUSING: no HEALTHCHECK_OUT seam, a run would write the live report"; exit 3; }
t=$(mktemp --directory); trap 'rm --recursive --force -- "$t"' EXIT
mkdir "$t/bin" "$t/alive" "$t/panes"
cat > "$t/bin/tmux" <<'EOF'
#!/usr/bin/env bash
panes=$(dirname "$0")/../panes
case "$1" in
  list-panes) [ -e "$panes/$3" ] || { echo "can't find window" >&2; exit 1; } ;;
  display-message) if [ -s "$panes/$4" ]; then cat "$panes/$4"; else echo bwrap; fi ;;
esac
exit 0
EOF
cat > "$t/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
t=$(dirname "$0")/..
case "$*" in
  *"claude-bus monitor"*) [ -e "$t/monitor-up" ] || exit 1; echo "4242 claude-bus monitor coord" ;;
  *supervisor-loop*) [ -s "$t/loops" ] || exit 1; cat "$t/loops" ;;
  *) exit 1 ;;
esac
EOF
cat > "$t/claude-bus" <<'EOF'
#!/usr/bin/env bash
[ "$1" = probe-snapshot ] || exit 0
if [ -e "$(dirname "$0")/alive/$2" ]; then echo '{"alive":1}'; else echo '{"alive":0}'; fi
EOF
chmod +x "$t/bin/tmux" "$t/bin/pgrep" "$t/claude-bus"
printf '# lane\tpane\tkind\tlauncher\tsession\tcwd\ncoord\tc:1.1\tlong\tclaude\t-\t-\nhelper\tc:2.1\tlong\tclaude\t-\t-\n#old\tc:3.1\tlong\tclaude\t-\t-\nw1\tc:4.1\ttask\tclaude\t-\t-\n' > "$t/roster.tsv"
export PATH="$t/bin:$PATH" CLAUDE_BUS=$t/claude-bus CLAUDE_BUS_ROOT=$t/bus AGENT_CIRCLE_STATE=$t/state
export AGENT_CIRCLE_ROSTER=$t/roster.tsv AGENT_CIRCLE_COORDINATOR=coord HEALTHCHECK_OUT=$t/out
# The singleton check reads /proc/<pid>/cgroup of the one supervisor-loop pid: this shell stands in for it, and the
# unit name is the last part of its own cgroup path.
export AGENT_CIRCLE_SUPERVISOR_UNIT=$(awk -F: '{print $3}' /proc/$$/cgroup | tail --lines=1 | awk -F/ '{print $NF}')
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
healthy() {
  rm --recursive --force -- "$t/bus" "$t/out" "$t/panes" "$t/alive"; mkdir --parents "$t/bus/watch/coord" "$t/bus/inbox/helper" "$t/panes" "$t/alive"
  touch "$t/panes/c:1.1" "$t/panes/c:2.1" "$t/alive/coord" "$t/alive/helper" "$t/monitor-up" "$t/bus/watch/coord/helper.json"
  echo $$ > "$t/loops"
  mkdir --parents "$t/state"; date +%s > "$t/state/heartbeat-watch.heartbeat"
}
run() { bash "$script" > /dev/null 2>&1; rc=$?; }
col() { awk -v l="$1" -v c="$2" '$1 == l {print $c; exit}' "$t/out"; }
verdict() { sed --quiet 's/^VERDICT=//p' "$t/out"; }

healthy; run
check "all parts up: VERDICT=OK, exit 0" "OK 0" "$(verdict) $rc"
check "a present pane running bwrap reads up" up "$(col coord 2)"
check "a lane alive on the host reads alive" alive "$(col helper 3)"
check "an empty inbox reads drained" "drained(0)" "$(col helper 4)"
check "a commented-out lane is not checked" "" "$(col old 1)"
check "a task lane is not checked" "" "$(col w1 1)"
check "the coordinator's own watch record is not asked for" 0 "$(grep --count 'watch/coord:' "$t/out")"

healthy; rm -- "$t/panes/c:2.1"; run
check "a missing lane pane reads PANE=GONE" "PANE=GONE" "$(col helper 2)"
check "a missing lane pane: DEGRADED, exit 1" "DEGRADED 1" "$(verdict) $rc"
healthy; echo zsh > "$t/panes/c:2.1"; run
check "a pane fallen back to a shell reads PANE=zsh" "PANE=zsh" "$(col helper 2)"
healthy; echo node > "$t/panes/c:2.1"; HEALTHCHECK_PANE_COMMANDS="claude node" run
check "HEALTHCHECK_PANE_COMMANDS widens what counts as up" up "$(col helper 2)"
healthy; rm -- "$t/alive/helper"; run
check "a scope dead on the host reads DEAD" "DEAD(0)" "$(col helper 3)"
healthy; touch --date=@$(( $(date +%s) - 300 )) "$t/bus/inbox/helper/1.msg"; run
check "mail undrained past the stale age reads STUCK" "STUCK(1msg/300s)" "$(col helper 4)"
check "a stuck inbox: DEGRADED" DEGRADED "$(verdict)"
healthy; touch --date=@$(( $(date +%s) - 30 )) "$t/bus/inbox/helper/1.msg"; run
check "fresh mail reads pending and stays OK" "pending(1msg/30s) OK" "$(col helper 4) $(verdict)"
healthy; rm -- "$t/monitor-up"; run
check "watchdog not running: DOWN, DEGRADED" "1 DEGRADED" "$(grep --count 'monitor coord: DOWN' "$t/out") $(verdict)"
healthy; rm -- "$t/bus/watch/coord/helper.json"; run
check "a missing watch record: MISSING, DEGRADED" "1 DEGRADED" "$(grep --count 'watch/helper: MISSING' "$t/out") $(verdict)"
healthy; rm -- "$t/state/heartbeat-watch.heartbeat"; run
check "no heartbeat-watch heartbeat: MISSING, DEGRADED" "1 DEGRADED" "$(grep --count 'heartbeat: MISSING' "$t/out") $(verdict)"
healthy; touch --date=@$(( $(date +%s) - 600 )) "$t/state/heartbeat-watch.heartbeat"; run
check "an old heartbeat: STALE, DEGRADED" "1 DEGRADED" "$(grep --count 'heartbeat: STALE' "$t/out") $(verdict)"
healthy; printf '%s\n%s\n' $$ $$ > "$t/loops"; run
check "two supervisor loops: DEGRADED" "1 DEGRADED" "$(grep --count '2 instances' "$t/out") $(verdict)"
healthy; AGENT_CIRCLE_SUPERVISOR_UNIT=no-such-unit.service run
check "the loop outside its unit: DEGRADED" "1 DEGRADED" "$(grep --count 'NOT in no-such-unit.service' "$t/out") $(verdict)"
healthy; printf '#!/bin/sh\necho extra-ok\n' > "$t/c1"; printf '#!/bin/sh\necho extra-bad; exit 1\n' > "$t/c2"; chmod +x "$t/c1" "$t/c2"
HEALTHCHECK_CHECKS="$t/c1" run
check "an extra check that passes: shown, OK" "1 OK" "$(grep --count extra-ok "$t/out") $(verdict)"
healthy; HEALTHCHECK_CHECKS="$t/c1 $t/c2" run
check "an extra check that fails: DEGRADED" "1 DEGRADED" "$(grep --count extra-bad "$t/out") $(verdict)"
healthy; AGENT_CIRCLE_COORDINATOR='' bash "$script" > /dev/null 2> "$t/err"; rc=$?
check "no coordinator set: exit 2, says what to set, no report" "2 1 no" "$rc $(grep --count AGENT_CIRCLE_COORDINATOR "$t/err") $([ -e "$t/out" ] && echo yes || echo no)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
