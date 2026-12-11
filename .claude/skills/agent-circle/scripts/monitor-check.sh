#!/usr/bin/env bash
# monitor-check.sh: every 10 min, poke a lane's pane and tell the coordinator when the lane has had no inbox watch
# (no bus-watch.sh or `claude-bus wait` process for its inbox) on two checks in a row. Runs on the host to see processes.
# Why: a lane's watch once lapsed twice and only the unread-mail symptom, much later, caught it; this catches the cause.
# Two checks in a row, because a watch is briefly absent while a session re-arms it after the 30-min Monitor expiry.
# Run: monitor-check.sh [--once]
# Env:
#   AGENT_CIRCLE_COORDINATOR    gets the summary and is never checked itself (required)
#   AGENT_CIRCLE_ROSTER         default $AGENT_CIRCLE_DIR/roster.tsv; every lane on it is checked
#   AGENT_CIRCLE_DIR            default: this script's dir
#   AGENT_CIRCLE_STATE          default $CLAUDE_BUS_ROOT/agent-circle
#   CLAUDE_BUS_ROOT             default ~/.cache/claude-bus
#   CLAUDE_BUS                  default ~/.claude/skills/claude-bus/claude-bus (MONITOR_CHECK_BUS overrides it here)
#   MONITOR_CHECK_STATE         lanes missing a watch at the last check (default $AGENT_CIRCLE_STATE/monitor-check.state)
#   MONITOR_CHECK_PARKED_DIR    a file .parked-<lane> here skips the lane: parked on purpose, no watch wanted
#                               (default $AGENT_CIRCLE_STATE)
#   MONITOR_CHECK_LOGGEDOUT_DIR a file <lane> here skips it: logged out, it cannot read a poke
#                               (default $AGENT_CIRCLE_STATE/logged-out)
#   MONITOR_CHECK_WATCH_RE      extended regex of a watch command; it must be followed by the inbox name
#                               (default 'bus-watch\.sh|claude-bus wait')
#   MONITOR_CHECK_PGREP, MONITOR_CHECK_TMUX   tests only: stand-ins for pgrep and tmux
#   MONITOR_CHECK_KEY_GAP_S     seconds between the poke's keys (default 1)
set -u
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}
roster=${AGENT_CIRCLE_ROSTER:-$dir/roster.tsv}
BUS=${MONITOR_CHECK_BUS:-${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}}
WATCH_SH=$(dirname "$BUS")/bus-watch.sh
STATE=${MONITOR_CHECK_STATE:-$state/monitor-check.state}
WATCH_RE=${MONITOR_CHECK_WATCH_RE:-'bus-watch\.sh|claude-bus wait'}
coord=${AGENT_CIRCLE_COORDINATOR:-}
[ -n "$coord" ] || { echo "monitor-check: set AGENT_CIRCLE_COORDINATOR to the lane that gets the summary" >&2; exit 2; }
[ -r "$roster" ] || { echo "monitor-check: no roster at $roster; set AGENT_CIRCLE_ROSTER (see roster.example.tsv)" >&2; exit 2; }
mkdir --parents "$state" "$(dirname "$STATE")"
touch "$STATE"
check_once() {
  local missing=""
  local procs
  procs=$(${MONITOR_CHECK_PGREP:-pgrep} --full --list-full "$WATCH_RE" 2>/dev/null)
  while IFS=$'\t' read -r lane _rest; do
    case "$lane" in ''|\#*|"$coord") continue ;; esac
    [ -e "${MONITOR_CHECK_PARKED_DIR:-$state}/.parked-$lane" ] && continue
    [ -e "${MONITOR_CHECK_LOGGEDOUT_DIR:-$state/logged-out}/$lane" ] && continue
    # The process list, not the pane footer: a footer line can scroll off screen, a process cannot hide.
    printf '%s\n' "$procs" | grep --quiet --extended-regexp "($WATCH_RE) $lane(\$|[ '])" && continue
    missing+="$lane "
  done < "$roster"
  local alert=""
  for w in $missing; do grep --quiet --line-regexp "$w" "$STATE" && alert+="$w "; done
  printf '%s\n' $missing > "$STATE"
  # Poke the pane itself, so the fix does not depend on the coordinator acting on a mail; then tell the coordinator.
  local poked=""
  for w in $alert; do
    # One poke per lane per 30 min: a lane blocked in a long foreground command queues every poke.
    last="$state/.monitor-check-poked-$w"
    if [ -e "$last" ] && [ $(( $(date +%s) - $(stat --format=%Y "$last") )) -lt 1800 ]; then continue; fi
    touch "$last"
    pane=$(awk -F'\t' -v w="$w" '$1==w {print $2}' "$roster")
    [ -n "$pane" ] || continue
    # Known issue: the Escape leaves a vim-mode input box in NORMAL mode, so the next raw send-keys into that pane can
    # lose its first keys.
    ${MONITOR_CHECK_TMUX:-tmux} send-keys -t "$pane" -l "monitor-check: you have no bus watch running, so you will miss mail. Drain $w, then arm the once-watch: the Bash tool with run_in_background: true on 'BUS_WATCH_ONCE=1 bash $WATCH_SH $w' (no expiry; it exits on the first real mail, which wakes you: drain, re-arm it at once, then act). Fallback if you cannot: the Monitor tool on 'bash $WATCH_SH $w' with timeout_ms 1800000."
    sleep "${MONITOR_CHECK_KEY_GAP_S:-1}"; ${MONITOR_CHECK_TMUX:-tmux} send-keys -t "$pane" Escape
    sleep "${MONITOR_CHECK_KEY_GAP_S:-1}"; ${MONITOR_CHECK_TMUX:-tmux} send-keys -t "$pane" Enter
    poked+="$w "
  done
  [ -n "$poked" ] && "$BUS" send "$coord" monitor-check "NO BUS WATCH: ${poked}had no bus-watch.sh or claude-bus wait process on two checks 10 min apart; poked their panes to re-arm. FYI only."
  return 0
}
if [ "${1:-}" = --once ]; then check_once; exit 0; fi
while true; do check_once; sleep 600; done
