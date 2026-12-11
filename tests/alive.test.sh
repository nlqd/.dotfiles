#!/usr/bin/env bash
# alive.test.sh: pins alive.sh, the process count that does not count its caller.
# Why: a caller whose argv holds the pattern (a shell running `alive.sh X`, or the '[p]attern' trick) was counted as a
# match, so a dead poller read as alive. Callers must not count; real targets must.
# alive.sh exits 3 for a 0 seen inside a sandbox (alive-sandbox.test.sh pins that); these checks pin host behaviour.
# Targets are python sleeps this test starts with a unique marker and kills on exit.
# Run: bash tests/alive.test.sh                  .claude/skills/agent-circle/scripts/alive.sh
#      bash tests/alive.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/alive.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/alive.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
host_comm=$(mktemp)
errlog=$(mktemp)
printf 'systemd\n' > "$host_comm"
export ALIVE_INIT_COMM_FILE=$host_comm
marker="alive-test-target-$$-$RANDOM"
pass=0 fail=0
check() { local got; got=$(printf '%s' "$3" | tr '\n' ' '); if [ "$2" = "$got" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$got')"; fi; }
targets=()
start_target() { python3 -I -c 'import time; time.sleep(60)' "$marker" & targets+=($!); sleep 0.3; }
stop_targets() { kill "${targets[@]}" 2>/dev/null; wait "${targets[@]}" 2>/dev/null; targets=(); }
trap 'stop_targets; rm --force -- "$host_comm" "$errlog"' EXIT

check "down, called directly: 0" "0 rc=1" "$(bash "$script" "$marker" 2>>"$errlog"; echo "rc=$?")"
check "down, caller shell argv holds the pattern: 0" "0 rc=1" \
  "$(bash -c 'bash "$1" "$2"; echo "rc=$?" # $2' _ "$script" "$marker" 2>>"$errlog")"
check "down, pattern two shells up: 0" "0 rc=1" \
  "$(bash -c 'bash -c "bash \"\$1\" \"\$2\"; echo rc=\$?" _ "$1" "$2" # $2' _ "$script" "$marker" 2>>"$errlog")"
check "down, bracket form in caller argv: 0" "0 rc=1" \
  "$(bash -c 'bash "$1" "[${2:0:1}]${2:1}"; echo "rc=$?" # $2' _ "$script" "$marker" 2>>"$errlog")"
start_target
check "one target up: 1" "1 rc=0" "$(bash "$script" "$marker" 2>>"$errlog"; echo "rc=$?")"
check "one up, caller argv holds the pattern: still 1" "1 rc=0" \
  "$(bash -c 'bash "$1" "$2"; echo "rc=$?" # $2' _ "$script" "$marker" 2>>"$errlog")"
start_target
check "two targets up: 2" "2 rc=0" "$(bash "$script" "$marker" 2>>"$errlog"; echo "rc=$?")"
stop_targets
check "after stop: 0" "0 rc=1" "$(bash "$script" "$marker" 2>>"$errlog"; echo "rc=$?")"
check "no pattern: rc 2" "rc=2" "$(bash "$script" 2>/dev/null; echo "rc=$?")"
check "empty pattern: rc 2" "rc=2" "$(bash "$script" '' 2>/dev/null; echo "rc=$?")"

check "stderr: match lines for the targets that were up" 4 "$(grep --count '^pid=' "$errlog")"
check "stderr: host mode prints no sandbox line" 0 "$(grep --count --fixed-strings 'sandbox:' "$errlog")"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
