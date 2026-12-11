#!/usr/bin/env bash
# healthcheck.sh: is the circle ACTUALLY supervised right now, or does it only look alive?
#
# Run it on the HOST: a session in a bwrap sandbox with --unshare-pid sees only its own processes, so from inside one
# every host process (the watchdog, the peers' receive loops) reads as not running. A sandboxed session runs it in a
# throwaway host window and reads the report file:
#   tmux new-window -t <session> -d -n healthcheck "bash <AGENT_CIRCLE_DIR>/healthcheck.sh"
#   then read <AGENT_CIRCLE_STATE>/healthcheck.out
# Ends with VERDICT=OK or VERDICT=DEGRADED; exit 0 on OK, 1 on DEGRADED, 2 on missing config.
#
# Env:
#   AGENT_CIRCLE_COORDINATOR   the lane the host watchdog pages (required)
#   AGENT_CIRCLE_ROSTER        default $AGENT_CIRCLE_DIR/roster.tsv; the long-lived lanes (kind long) are checked
#   AGENT_CIRCLE_DIR           default: this script's dir
#   AGENT_CIRCLE_STATE         default $CLAUDE_BUS_ROOT/agent-circle
#   CLAUDE_BUS_ROOT            default ~/.cache/claude-bus
#   CLAUDE_BUS                 default ~/.claude/skills/claude-bus/claude-bus
#   HEALTHCHECK_OUT            the report file (default $AGENT_CIRCLE_STATE/healthcheck.out)
#   HEALTHCHECK_PANE_COMMANDS  pane commands that count as a running session (default "claude bwrap")
#   HEALTHCHECK_STALE_S        an inbox undrained longer than this is STUCK (default 120)
#   HEALTHCHECK_HEARTBEAT      heartbeat of the one heartbeat reader (default
#                              $AGENT_CIRCLE_STATE/heartbeat-watch.heartbeat), fresh within 120 s
#   AGENT_CIRCLE_SUPERVISOR_UNIT  the systemd --user unit that runs supervisor-loop.sh
#                              (default agent-circle-supervisor.service)
#   HEALTHCHECK_CHECKS         space-separated executables, each run in turn; its output is shown and a non-zero
#                              exit makes the verdict DEGRADED (wrap an informational one in `|| true`)
set -u
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
bus_root=${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}
state=${AGENT_CIRCLE_STATE:-$bus_root/agent-circle}
roster=${AGENT_CIRCLE_ROSTER:-$dir/roster.tsv}
CB=${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}
OUT=${HEALTHCHECK_OUT:-$state/healthcheck.out}
STALE=${HEALTHCHECK_STALE_S:-120}
PANE_COMMANDS=" ${HEALTHCHECK_PANE_COMMANDS:-claude bwrap} "
UNIT=${AGENT_CIRCLE_SUPERVISOR_UNIT:-agent-circle-supervisor.service}
coord=${AGENT_CIRCLE_COORDINATOR:-}
[ -n "$coord" ] || { echo "healthcheck: set AGENT_CIRCLE_COORDINATOR to the lane the host watchdog pages" >&2; exit 2; }
[ -r "$roster" ] || { echo "healthcheck: no roster at $roster; set AGENT_CIRCLE_ROSTER (see roster.example.tsv)" >&2; exit 2; }
mkdir --parents "$(dirname "$OUT")"
mapfile -t rows < <(awk -F'\t' '!/^#/ && $3 == "long" {print $1 "\t" $2}' "$roster")
loop_re=$(printf '%s' "$dir/supervisor-loop.sh" | sed 's/[][\.*^$+?(){}|]/\\&/g')

now=$(date +%s)
verdict=OK
{
  echo "SUPERVISION HEALTHCHECK  host=$(hostname)  $(date -u +%FT%TZ)"
  echo

  echo "== watchdog =="
  if mon=$(pgrep -af "claude-bus monitor $coord\$"); then
    echo "  monitor $coord: ALIVE  [${mon%% *}]"
  else
    echo "  monitor $coord: DOWN   <-- circle is UNwatched; re-arm via host-gate.sh + host-arm-monitor.sh"
    verdict=DEGRADED
  fi
  for row in "${rows[@]}"; do
    w=${row%%$'\t'*}
    [ "$w" = "$coord" ] && continue
    [ -f "$bus_root/watch/$coord/$w.json" ] && echo "  watch/$w: present" || { echo "  watch/$w: MISSING"; verdict=DEGRADED; }
  done
  echo

  echo "== long-lived lanes =="
  printf '  %-12s %-10s %-9s %-s\n' NAME PANE SCOPE INBOX
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r lane pane <<<"$row"

    # list-panes first: display-message -t <missing window> exits 0 and answers for the active pane, so GONE never fired.
    cmd=$(tmux list-panes -t "$pane" >/dev/null 2>&1 && tmux display-message -p -t "$pane" '#{pane_current_command}' 2>/dev/null || echo GONE)
    case "$PANE_COMMANDS" in *" $cmd "*) paneok="up" ;; *) paneok="PANE=$cmd"; verdict=DEGRADED ;; esac

    alive=$("$CB" probe-snapshot "$lane" 2>/dev/null | jq -r '.alive // "?"' 2>/dev/null)
    [ "$alive" = 1 ] && cg="alive" || { cg="DEAD(${alive:-?})"; verdict=DEGRADED; }

    inbox=$bus_root/inbox/$lane
    oldest=$(find "$inbox" -maxdepth 1 -name '*.msg' -printf '%T@\n' 2>/dev/null | sort -n | head -1)
    n=$(find "$inbox" -maxdepth 1 -name '*.msg' 2>/dev/null | wc -l)
    if [ -z "$oldest" ]; then
      box="drained(0)"
    else
      age=$(( now - ${oldest%.*} ))
      if [ "$age" -gt "$STALE" ]; then box="STUCK(${n}msg/${age}s)"; verdict=DEGRADED
      else box="pending(${n}msg/${age}s)"; fi
    fi

    printf '  %-12s %-10s %-9s %-s\n' "$lane" "$paneok" "$cg" "$box"
  done
  echo

  # The heartbeat reader polls every 60 s; 120 s is two missed polls.
  echo "== heartbeat-watch =="
  hb_file=${HEALTHCHECK_HEARTBEAT:-$state/heartbeat-watch.heartbeat}
  if [ ! -e "$hb_file" ]; then
    echo "  heartbeat: MISSING"; verdict=DEGRADED
  else
    hb_age=$(( $(date +%s) - $(stat --format=%Y "$hb_file") ))
    if [ "$hb_age" -ge 0 ] && [ "$hb_age" -le 120 ]; then
      echo "  heartbeat: fresh(${hb_age}s)"
    else
      echo "  heartbeat: STALE(${hb_age}s)"; verdict=DEGRADED
    fi
  fi
  echo

  # A second supervisor-loop (an orphan reparented to pid 1, say) makes two launch-monitors race their own
  # already-running check and double-start monitors. That check cannot see a second launcher, so the invariant is
  # asserted here, one level up.
  echo "== supervisor singleton =="
  mapfile -t sup_pids < <(pgrep -f "$loop_re")
  if [ "${#sup_pids[@]}" -ne 1 ]; then
    echo "  supervisor-loop: ${#sup_pids[@]} instances (want exactly 1: ${sup_pids[*]:-none}) <-- DUPLICATE/absent; two launchers race + double-start monitors. Kill strays (keep the $UNIT one)."
    verdict=DEGRADED
  elif grep --quiet --fixed-strings "$UNIT" "/proc/${sup_pids[0]}/cgroup" 2>/dev/null; then
    echo "  supervisor-loop: 1 [${sup_pids[0]}] anchored to $UNIT  OK"
  else
    echo "  supervisor-loop: 1 [${sup_pids[0]}] but NOT in $UNIT cgroup <-- stray took over; restart the service"
    verdict=DEGRADED
  fi
  echo

  for c in ${HEALTHCHECK_CHECKS:-}; do
    echo "== $(basename "$c") =="
    "$c" || verdict=DEGRADED
    echo
  done

  echo "VERDICT=$verdict"
  [ "$verdict" = OK ] && echo "(all panes up, scopes alive, inboxes draining, watchdog running)" \
    || echo "(see the flagged rows above; re-arm the down component)"
} | tee "$OUT"

# The tee pipe masks the group's exit, so the verdict is read back from the report.
grep --quiet '^VERDICT=OK' "$OUT"
