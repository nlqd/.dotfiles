#!/usr/bin/env bash
# launch-monitors.sh: start the circle's host-side monitors, each one only if it is not running already.
#
# Why host-side: a coordinator in a bwrap sandbox loses every process it spawned, setsid or not, when the sandbox
# tears down, and it tears down on every restart, which is exactly when the watchdog is needed. Monitors started from
# inside a sandbox died silently on each restart and left the top of the circle unsupervised. Start them from a host
# shell instead (supervisor-loop.sh under systemd, or by hand):
#   tmux new-window -t <session> -d -n monitors "bash <AGENT_CIRCLE_DIR>/launch-monitors.sh"
#
# Idempotent, so it is safe to re-run after a resume. A pause file <AGENT_CIRCLE_STATE>/<script>.pause keeps that
# monitor down (and stops it) even though supervisor-loop.sh keeps re-running this: for a monitor that is noisy for a
# known reason. Remove the file and it comes back on the next run.
# The report goes to <AGENT_CIRCLE_STATE>/launch-monitors.out.
# Env:
#   AGENT_CIRCLE_DIR    where the monitors are installed (default: this script's dir)
#   AGENT_CIRCLE_STATE  default $CLAUDE_BUS_ROOT/agent-circle
#   CLAUDE_BUS_ROOT     default ~/.cache/claude-bus
#   LAUNCH_MONITORS     space-separated monitor scripts in AGENT_CIRCLE_DIR; .py runs under python3 -I, anything else
#                       under bash (default "heartbeat-watch.py monitor-check.sh worker-death-watch.sh")
#   Each monitor reads its own env (AGENT_CIRCLE_COORDINATOR and so on): export it where this runs, e.g. in the unit.
set -u
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}
monitors=${LAUNCH_MONITORS:-heartbeat-watch.py monitor-check.sh worker-death-watch.sh}
mkdir --parents "$state"
OUT=$state/launch-monitors.out

pattern() { printf '%s' "$dir/$1" | sed 's/[][\.*^$+?(){}|]/\\&/g'; }

start() {
  local script=$1 re
  re=$(pattern "$script")
  if [ -f "$state/${script}.pause" ]; then
    echo "paused (sentinel): $script"
    pkill -f "$re" 2>/dev/null
    return
  fi
  if pgrep -f "$re" >/dev/null 2>&1; then
    echo "already running: $script"
    return
  fi
  [ -f "$dir/$script" ] || { echo "missing: $dir/$script"; return; }
  case "$script" in
    *.py) setsid python3 -I "$dir/$script" >/dev/null 2>&1 </dev/null & ;;
    *) setsid bash "$dir/$script" >/dev/null 2>&1 </dev/null & ;;
  esac
  echo "started: $script"
}

{
  echo "=== launch-monitors $(date -u +%FT%TZ) ==="
  for m in $monitors; do start "$m"; done
  sleep 1
  echo "--- now running ---"
  for m in $monitors; do pgrep -af "$(pattern "$m")"; done
  echo "=== DONE ==="
} > "$OUT" 2>&1
