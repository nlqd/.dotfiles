#!/usr/bin/env bash
# alive.sh PATTERN: print how many processes have PATTERN in their full command line, not counting this script, the
# shells that started it, or anything they started. Exit 0 when the count is over 0, 1 when it is 0, 2 on misuse or
# a pgrep error (a bad regex; no count is printed then),
# 3 when the count is 0 inside a pid-namespace sandbox (unknown, not dead).
# Why: `pgrep --full PATTERN` and the '[p]attern' bracket trick both counted the caller's own shell, whose argv held
# the pattern, so a dead poller read as alive.
# Why: a sandbox (bwrap --unshare-pid) sees only its own processes; a 0 there once closed windows that were alive on
# the host. So inside a sandbox a 0 is exit 3, and stderr says how to run it on the host.
# stdout is the count only (callers do n=$(alive.sh X)). stderr gets one line per match: pid, ppid, etime and comm.
# comm, never args: args can hold tokens.
# Env:
#   AGENT_CIRCLE_DIR      where this script is installed (default: its own dir); the host line runs it from there
#   AGENT_CIRCLE_STATE    where the host run writes alive.out (default: $CLAUDE_BUS_ROOT/agent-circle)
#   CLAUDE_BUS_ROOT       default ~/.cache/claude-bus
#   AGENT_CIRCLE_SESSION  tmux session for the host window; unset: the host line names no session (tmux uses the
#                         caller's own)
#   ALIVE_INIT_COMM_FILE  tests only: replaces /proc/1/comm, the sandbox check (on the host pid 1 is systemd or init;
#                         in a bwrap sandbox it is bwrap)
set -u
[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: alive.sh PATTERN" >&2; exit 2; }
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$0")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}

declare -A skip=()
pid=$$
while [ "${pid:-0}" -gt 1 ]; do
  skip[$pid]=1
  pid=$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null)
done

# Into a file, not a pipe: a pipe side that is a { } group or a loop is a forked copy of this shell, whose argv holds
# PATTERN too, and it is alive while pgrep reads /proc.
found=$(mktemp)
trap 'rm --force -- "$found"' EXIT
pgrep --full -- "$1" > "$found"
prc=$?
[ "$prc" -le 1 ] || { echo "alive.sh: pgrep failed (rc $prc), no count" >&2; exit 2; }
count=0
matches=()
while read -r p; do
  [ -n "${skip[$p]:-}" ] && continue
  count=$((count + 1))
  matches+=("$p")
done < "$found"
echo "$count"

for p in "${matches[@]}"; do
  if read -r mpid ppid etime comm < <(ps --no-headers -o pid=,ppid=,etime=,comm= -p "$p"); then
    printf 'pid=%s ppid=%s etime=%s comm=%s\n' "$mpid" "$ppid" "$etime" "${comm:0:60}" >&2
  else
    printf 'pid=%s gone\n' "$p" >&2
  fi
done

init_comm=$(cat -- "${ALIVE_INIT_COMM_FILE:-/proc/1/comm}" 2>/dev/null)
case "$init_comm" in
  systemd|init) sandboxed=0 ;;
  *) sandboxed=1 ;;
esac
if [ "$sandboxed" -eq 1 ]; then
  echo "sandbox: sees only this sandbox's processes; run on the host (tmux window) for host truth" >&2
  if [ "$count" -eq 0 ]; then
    out=$state/alive.out
    q="'\\''"
    inner="bash $dir/alive.sh '${1//\'/$q}' > $out 2>&1"
    # Double quotes read best, but the outer shell would expand $, ` and \ inside them; then quote it whole.
    case "$inner" in
      *[\"\$\`\\!]*) wrapped="'${inner//\'/$q}'" ;;
      *) wrapped="\"$inner\"" ;;
    esac
    target=${AGENT_CIRCLE_SESSION:+-t $AGENT_CIRCLE_SESSION }
    # rm first: if the window never runs, a missing file says so instead of an old result.
    echo "host: rm --force -- $out && tmux new-window ${target}-d -n alive $wrapped" >&2
    echo "then read $out (no file = the window did not run)" >&2
    exit 3
  fi
fi
[ "$count" -gt 0 ]
