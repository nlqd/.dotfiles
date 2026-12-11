#!/usr/bin/env bash
# host-gate.sh: read-only gate, run on the HOST before arming the host watchdog (host-arm-monitor.sh).
# For every long-lived lane on the roster, does the host resolve the scope the lane registered with `claude-bus init`?
# All alive here: the watchdog is safe to arm. Any dead even on the host: the stored scopes are wrong, so do not arm
# (an armed watchdog would page "dead" for a live session on every tick).
# Run it on the host, not in a sandbox: a sandbox sees only its own processes and reads every scope as dead.
# Writes the report to $AGENT_CIRCLE_STATE/gate-probe.out too, for a sandboxed session to read. Exit 0 on PASS, 1 on
# FAIL, 2 on missing config.
# Env: AGENT_CIRCLE_ROSTER (default $AGENT_CIRCLE_DIR/roster.tsv), AGENT_CIRCLE_DIR (default: this script's dir),
#      AGENT_CIRCLE_STATE (default $CLAUDE_BUS_ROOT/agent-circle), CLAUDE_BUS_ROOT (default ~/.cache/claude-bus),
#      CLAUDE_BUS (default ~/.claude/skills/claude-bus/claude-bus).
set -u
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}
roster=${AGENT_CIRCLE_ROSTER:-$dir/roster.tsv}
CB=${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}
[ -r "$roster" ] || { echo "host-gate: no roster at $roster; set AGENT_CIRCLE_ROSTER (see roster.example.tsv)" >&2; exit 2; }
mapfile -t lanes < <(awk -F'\t' '!/^#/ && $3 == "long" {print $1}' "$roster")
[ "${#lanes[@]}" -gt 0 ] || { echo "host-gate: no lane of kind long in $roster" >&2; exit 2; }
mkdir --parents "$state"
out=$state/gate-probe.out
{
  echo "HOST GATE probe host=$(hostname) $(date -u +%FT%TZ)"
  ok=1
  for a in "${lanes[@]}"; do
    snap="$("$CB" probe-snapshot "$a" 2>/dev/null)"
    alive="$(jq -r '.alive' <<<"$snap" 2>/dev/null)"
    known="$(jq -r '.known' <<<"$snap" 2>/dev/null)"
    printf '  %-12s known=%s alive=%s\n' "$a" "$known" "$alive"
    [ "$alive" = 1 ] || ok=0
  done
  [ "$ok" = 1 ] && echo "GATE=PASS" || echo "GATE=FAIL"
} | tee "$out"
grep --quiet '^GATE=PASS' "$out"
