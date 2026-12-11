#!/usr/bin/env bash
# host-arm-monitor.sh: arm the host watchdog, `claude-bus monitor <coordinator>`, which pages the coordinator's inbox
# with `dead <lane>` or `stale <lane>`. Run it on the HOST, only after host-gate.sh says GATE=PASS; it re-checks the
# gate itself and never arms while a long-lived lane reads dead on the host.
# Then: a watch record from the coordinator on every other long-lived lane, and one detached monitor process. A
# monitor started from inside a sandbox dies with that sandbox, which is when it is needed; setsid on the host does not.
# Writes the report to $AGENT_CIRCLE_STATE/arm-monitor.out too. Exit 0 when armed or already running, 1 when the gate
# re-check fails or the monitor does not start, 2 on missing config.
# Env: AGENT_CIRCLE_COORDINATOR (required), AGENT_CIRCLE_ROSTER (default $AGENT_CIRCLE_DIR/roster.tsv),
#      AGENT_CIRCLE_DIR (default: this script's dir), AGENT_CIRCLE_STATE (default $CLAUDE_BUS_ROOT/agent-circle),
#      CLAUDE_BUS_ROOT (default ~/.cache/claude-bus), CLAUDE_BUS (default ~/.claude/skills/claude-bus/claude-bus),
#      ARM_MONITOR_WAIT_S (seconds to wait before checking the new monitor runs, default 2).
set -u
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
bus_root=${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}
state=${AGENT_CIRCLE_STATE:-$bus_root/agent-circle}
roster=${AGENT_CIRCLE_ROSTER:-$dir/roster.tsv}
CB=${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}
coord=${AGENT_CIRCLE_COORDINATOR:-}
[ -n "$coord" ] || { echo "host-arm-monitor: set AGENT_CIRCLE_COORDINATOR to the lane the watchdog pages" >&2; exit 2; }
[ -r "$roster" ] || { echo "host-arm-monitor: no roster at $roster; set AGENT_CIRCLE_ROSTER (see roster.example.tsv)" >&2; exit 2; }
mapfile -t lanes < <(awk -F'\t' '!/^#/ && $3 == "long" {print $1}' "$roster")
[ "${#lanes[@]}" -gt 0 ] || { echo "host-arm-monitor: no lane of kind long in $roster" >&2; exit 2; }
mkdir --parents "$state"
out=$state/arm-monitor.out
pattern="claude-bus monitor $coord\$"
{
  echo "HOST ARM host=$(hostname) $(date -u +%FT%TZ)"
  ok=1
  for a in "${lanes[@]}"; do
    alive="$("$CB" probe-snapshot "$a" 2>/dev/null | jq -r '.alive' 2>/dev/null)"
    [ "$alive" = 1 ] || { echo "REFUSE: $a reads dead on host (alive=$alive)"; ok=0; }
  done
  if [ "$ok" != 1 ]; then echo "ARM=ABORTED (gate re-check failed)"; exit 0; fi

  for a in "${lanes[@]}"; do
    [ "$a" = "$coord" ] || "$CB" watch "$coord" "$a"
  done
  echo "watch/$coord records:"; ls -1 "$bus_root/watch/$coord/"*.json 2>/dev/null

  if pgrep -af "$pattern" >/dev/null 2>&1; then
    echo "monitor $coord already running:"; pgrep -af "$pattern"
  else
    setsid "$CB" monitor "$coord" >"$state/monitor-$coord.log" 2>&1 </dev/null &
    sleep "${ARM_MONITOR_WAIT_S:-2}"
    echo "monitor $coord after arm:"; pgrep -af "$pattern" || echo "  NOT RUNNING (failed to start)"
  fi
  echo "ARM=DONE"
} | tee "$out"
grep --quiet '^ARM=DONE' "$out" && ! grep --quiet 'NOT RUNNING' "$out"
