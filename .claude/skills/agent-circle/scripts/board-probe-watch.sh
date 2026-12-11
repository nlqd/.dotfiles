#!/usr/bin/env bash
# board-probe-watch.sh: every 5 min, run the board's probes (PR state plus finished checks) and mail the coordinator at
# once when one changes, so a merged PR or a finished CI run nudges on the event, not at the next 30-min sweep.
# A probe is only {"type": "gh_pr", "repo": "owner/name", "number": N}; `board probe` checks that shape again before it
# runs gh (argv, no shell) and logs any other probe as skipped. Errors go to probe-watch.err in BOARD_DIR.
# Run: board-probe-watch.sh          loop
#      board-probe-watch.sh --once   one round
# Config (env): AGENT_CIRCLE_COORDINATOR (unset: exit 2), AGENT_CIRCLE_DIR, BOARD_DIR, CLAUDE_BUS, CLAUDE_BUS_ROOT,
# AGENT_CIRCLE_STATE (default $CLAUDE_BUS_ROOT/agent-circle), PROBE_OUTBOX (default $AGENT_CIRCLE_STATE/board-outbox),
# PROBE_INTERVAL_S (300). Seams for tests: PROBE_BUS, PROBE_BOARD.
COORD="${AGENT_CIRCLE_COORDINATOR:-}"
[ -n "$COORD" ] || { echo "board-probe-watch.sh: set AGENT_CIRCLE_COORDINATOR to the coordinator's bus name" >&2; exit 2; }
CIRCLE_DIR="${AGENT_CIRCLE_DIR:-$(dirname "$(realpath "$0")")}"
BOARD_DIR="${BOARD_DIR:-$HOME/.local/share/agent-circle/board}"
BUS="${PROBE_BUS:-${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}}"
BOARD="${PROBE_BOARD:-$CIRCLE_DIR/board}"
OUTBOX="${PROBE_OUTBOX:-${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}/board-outbox}"
FROM=board-probe
mkdir --parents "$OUTBOX" "$BOARD_DIR"
cd "$BOARD_DIR" || exit 1
# Mutual watch: each loop writes its heartbeat and checks the sweep's.
stale_after() { local f=$1 max_s=$2; [ ! -f "$f" ] || [ $(( $(date +%s) - $(stat --format=%Y "$f") )) -gt "$max_s" ]; }
probe_once() {
  date +%s >.probe.heartbeat
  if stale_after .sweep.heartbeat 4200 && [ ! -f .sweep.stale-told ]; then
    "$BUS" send "$COORD" "$FROM" "NUDGER DOWN: the 30-min board sweep has not run for 70+ min. Restart board-sweep.sh." >>probe-watch.err 2>&1 && touch .sweep.stale-told
  elif ! stale_after .sweep.heartbeat 4200; then rm -f .sweep.stale-told; fi
  local changes f
  changes="$("$BOARD" probe 2>>probe-watch.err)"
  if [ -n "$changes" ]; then
    f="$OUTBOX/probe-$(date +%Y%m%d-%H%M).txt"
    printf 'board probe %s: these items changed on GitHub; look and act (merge, rerun, or stamp):\n%s\n' "$(date '+%F %H:%M')" "$changes" >"$f"
    "$BUS" send-path "$COORD" "$FROM" "$f" "probe: $(printf '%s\n' "$changes" | cut --fields=1 | tr '\n' ' ')changed" >>probe-watch.err 2>&1 \
      || echo "$(date +%FT%T) send failed for $f" >>probe-watch.err
  fi
}
if [ "${1:-}" = --once ]; then
  probe_once
  exit 0
fi
while true; do
  probe_once
  sleep "${PROBE_INTERVAL_S:-300}"
done
