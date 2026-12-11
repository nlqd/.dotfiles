#!/usr/bin/env bash
# resume-rearm-hook.test.sh: pins resume-rearm-hook.sh, the SessionStart:resume hook that tells a resumed bus session
# to re-arm its inbox watch (the watch died with the old process, and a hook cannot arm it itself).
# The hook only prints JSON; nothing is armed or sent.
# Run: bash tests/resume-rearm-hook.test.sh                  .claude/skills/agent-circle/scripts/resume-rearm-hook.sh
#      bash tests/resume-rearm-hook.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/resume-rearm-hook.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/resume-rearm-hook.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
has() { grep --quiet --fixed-strings -- "$1" <<<"$ctx" && echo yes || echo no; }

out=$(CLAUDE_BUS=/opt/bus/claude-bus CLAUDE_BUS_ROOT=/var/bus bash "$script" </dev/null); rc=$?
ctx=$(jq --raw-output '.hookSpecificOutput.additionalContext' <<<"$out" 2>/dev/null)
check "exit 0" 0 "$rc"
check "the output is SessionStart hook JSON" SessionStart "$(jq --raw-output '.hookSpecificOutput.hookEventName' <<<"$out" 2>/dev/null)"
check "it names the inbox under CLAUDE_BUS_ROOT" yes "$(has '/var/bus/inbox/<you>')"
check "it says to run init with CLAUDE_BUS" yes "$(has '/opt/bus/claude-bus init <you>')"
check "it arms the once-watch in the background" yes "$(has 'run_in_background: true on `BUS_WATCH_ONCE=1 bash /opt/bus/bus-watch.sh <you>`')"
check "it gives the Monitor fallback with its timeout" yes "$(has 'timeout_ms 1800000')"
check "it says to drain the gap" yes "$(has 'drain any mail queued during the gap')"
check "a session not on the bus is told to ignore it" yes "$(has 'If you are not on claude-bus, ignore this entirely.')"

ctx=$(env --unset=CLAUDE_BUS --unset=CLAUDE_BUS_ROOT HOME=/nonexistent/u bash "$script" </dev/null | jq --raw-output '.hookSpecificOutput.additionalContext')
check "unset: the default bus root" yes "$(has '/nonexistent/u/.cache/claude-bus/inbox/<you>')"
check "unset: the default bus CLI" yes "$(has '/nonexistent/u/.claude/skills/claude-bus/claude-bus init')"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
