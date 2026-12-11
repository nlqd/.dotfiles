#!/usr/bin/env bash
# silence-alert.sh SESSION WINDOW_INDEX: called by a tmux alert-silence hook when a window with monitor-silence set
# has printed nothing for its threshold. It sends one bus alert: the agent in that window may be dead, or frozen while
# its process lives (a sandboxed worker that a cgroup probe cannot see).
#
# Wiring, scoped to the circle's session only (a global -g hook or option leaks into every session you have):
#   tmux set-option -t <session> silence-action any       # 'none' suppresses the alert, so the hook never fires
#   tmux set-option -t <session> visual-silence off
#   tmux set-option -t <session> visual-bell off
#   tmux set-option -t <session> monitor-bell off
#   tmux set-hook -t <session> alert-silence 'run-shell -b "bash <AGENT_CIRCLE_DIR>/silence-alert.sh #{session_name} #{window_index} >/dev/null 2>&1"'
#   tmux set-window-option -t <session>:<window> monitor-silence 60    # per worker window; 0 turns it off
# Pass session and index, never #{window_name}: a name can hold shell characters (a name with pipes once made the
# hook's shell fail, and tmux echoed the error into the user's pane). The name is looked up here instead.
# Silent: stdout and stderr go nowhere, else run-shell echoes them into the user's pane.
#
# Env:
#   AGENT_CIRCLE_SESSION      the circle's session; a call for any other session, or with this unset, does nothing
#   SILENCE_ALERT_TO          the lane that gets the alert (default $AGENT_CIRCLE_SECRETARY, then
#                             $AGENT_CIRCLE_COORDINATOR); none set: nothing is sent
#   CLAUDE_BUS                default ~/.claude/skills/claude-bus/claude-bus
#   CLAUDE_BUS_ROOT           default ~/.cache/claude-bus
exec >/dev/null 2>&1
session=${1:-}; idx=${2:-}
[ -n "${AGENT_CIRCLE_SESSION:-}" ] && [ "$session" = "$AGENT_CIRCLE_SESSION" ] || exit 0
to=${SILENCE_ALERT_TO:-${AGENT_CIRCLE_SECRETARY:-${AGENT_CIRCLE_COORDINATOR:-}}}
[ -n "$to" ] || exit 0
export CLAUDE_BUS_ROOT=${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}
CB=${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}
name="$(tmux list-panes -t "${session}:${idx}" >/dev/null 2>&1 && tmux display-message -p -t "${session}:${idx}" '#{window_name}' 2>/dev/null)"
"$CB" send "$to" tmuxsilence "SILENCE: ${session}:${idx} (${name}) went silent past its monitor-silence threshold -- possible DEAD/FROZEN agent; spot-check it and relaunch if dead" || true
exit 0
