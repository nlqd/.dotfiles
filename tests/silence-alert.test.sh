#!/usr/bin/env bash
# silence-alert.test.sh: pins silence-alert.sh, the tmux alert-silence hook target: one bus alert for a silent window
# in the circle's session, nothing for any other session, and no output at all (tmux run-shell would echo it into the
# user's pane). The window name is looked up by the script, so a name with shell characters is safe.
# Stand-ins on PATH: tmux answers from files; the bus appends to a file. The real tmux is never called.
# Run: bash tests/silence-alert.test.sh                  .claude/skills/agent-circle/scripts/silence-alert.sh
#      bash tests/silence-alert.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/silence-alert.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/silence-alert.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force -- "$t"' EXIT
mkdir "$t/bin" "$t/windows"
cat > "$t/bin/tmux" <<'EOF'
#!/usr/bin/env bash
w=$(dirname "$0")/../windows
case "$1" in
  list-panes) [ -e "$w/$3" ] || exit 1 ;;
  display-message) cat "$w/$4" ;;
esac
EOF
printf '#!/bin/sh\nprintf "%%s|" "$@" >> %s/bus.log; echo >> %s/bus.log; echo "sent to $2"; echo noise >&2\n' "$t" "$t" > "$t/claude-bus"
chmod +x "$t/bin/tmux" "$t/claude-bus"
printf 'ci-run |||||\n' > "$t/windows/circle:4"
export PATH="$t/bin:$PATH" CLAUDE_BUS=$t/claude-bus AGENT_CIRCLE_SESSION=circle AGENT_CIRCLE_COORDINATOR=coord
unset AGENT_CIRCLE_SECRETARY SILENCE_ALERT_TO
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
sent() { cat "$t/bus.log" 2>/dev/null | grep --count -- "$1"; }
run() { rm --force -- "$t/bus.log"; out=$(bash "$script" "$@" 2>&1); rc=$?; }

run circle 4
check "the circle's session: exit 0" 0 "$rc"
check "the circle's session: no output at all" "" "$out"
check "one alert to the coordinator" 1 "$(sent '^send|coord|tmuxsilence|SILENCE: circle:4 (ci-run |||||) went silent')"
AGENT_CIRCLE_SECRETARY=desk run circle 4
check "a secretary set: the alert goes there" 1 "$(sent '^send|desk|tmuxsilence|')"
SILENCE_ALERT_TO=watcher AGENT_CIRCLE_SECRETARY=desk run circle 4
check "SILENCE_ALERT_TO wins" 1 "$(sent '^send|watcher|tmuxsilence|')"
run other 4
check "another session: nothing sent, no output" "0 " "$(sent .) $out"
AGENT_CIRCLE_SESSION='' run circle 4
check "no session configured: nothing sent" 0 "$(sent .)"
AGENT_CIRCLE_COORDINATOR='' run circle 4
check "no recipient configured: nothing sent, exit 0" "0 0" "$(sent .) $rc"
run circle 9
check "a window that is gone: the alert still goes, with an empty name" 1 "$(sent 'SILENCE: circle:9 () went silent')"
CLAUDE_BUS=$t/no-such-bus run circle 4
check "the bus failing: exit 0, no output" "0 " "$rc $out"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
