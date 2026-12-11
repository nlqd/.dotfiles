#!/usr/bin/env bash
# supervisor-loop.sh: every SUPERVISOR_LOOP_INTERVAL seconds (default 60), run launch-monitors.sh, which starts only
# the monitors not already running, so a monitor that dies is back within one interval.
# Anchor it with the systemd --user unit agent-circle-supervisor.service (Restart=always) so the loop itself survives
# death, and `loginctl enable-linger` so the unit starts at boot: process death and reboot are both covered.
# healthcheck.sh checks that exactly one loop runs, inside that unit.
# Env: AGENT_CIRCLE_DIR (default: this script's dir), AGENT_CIRCLE_STATE (default $CLAUDE_BUS_ROOT/agent-circle; the log
#      is supervisor-loop.log there), CLAUDE_BUS_ROOT (default ~/.cache/claude-bus), SUPERVISOR_LOOP_INTERVAL.
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}
INTERVAL=${SUPERVISOR_LOOP_INTERVAL:-60}
mkdir --parents "$state"
LOG=$state/supervisor-loop.log
echo "$(date -u +%FT%TZ) supervisor-loop START (interval ${INTERVAL}s)" >> "$LOG"
while true; do
  bash "$dir/launch-monitors.sh" >/dev/null 2>&1
  sleep "$INTERVAL"
done
