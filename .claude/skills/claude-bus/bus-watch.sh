#!/usr/bin/env bash
# A claude-bus inbox watch for the Claude Code Monitor tool: Monitor on 'bash bus-watch.sh <me>'.
# Emits one line when a NON-ack message has sat undrained for GRACE seconds, then repeats it every REMIND
# seconds until that backlog is drained. Acks never wake the agent (they are drained with the next real message), same rule as
# the old one-shot wait. The grace keeps it silent during a live turn, when the agent drains within seconds.
# Senders listed one per line in $BUS/quiet-senders/<me> do not wake the agent either (cost: each wake
# re-reads the whole context); their mail is drained with the next real message or the 30-min re-arm.
ME="${1:?usage: bus-watch.sh <me>}"
BUS="${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}"
INBOX="$BUS/inbox/$ME"
QUIET="$BUS/quiet-senders/$ME"
GRACE=${BUS_WATCH_GRACE:-60}
# Repeat the line while the same backlog stays undrained (agents missed a single line).
REMIND=${BUS_WATCH_REMIND:-180}
[[ "$REMIND" =~ ^[0-9]+$ ]] && [ "$REMIND" -ge 3 ] || REMIND=180
shopt -s nullglob

is_quiet() {
  [ -f "$QUIET" ] || return 1
  local sender="${1##*.from-}"
  grep --quiet --line-regexp --fixed-strings "${sender%.msg}" "$QUIET"
}

real_msgs() {
  local f
  for f in "$INBOX"/*.msg; do
    # fyi: news the sender marked as needing no action now (claude-bus send --fyi); drained with the next real message.
    grep --quiet --extended-regexp '"kind": *"(ack|fyi)"' "$f" && continue
    is_quiet "$f" && continue
    printf '%s\n' "$f"
  done
}

summary() {
  local senders
  senders=$(printf '%s\n' "$1" | sed -E 's/.*\.from-([^.]+)\.msg/\1/' | sort | uniq --count | tr -s ' \n' ' ')
  echo "$(printf '%s\n' "$1" | wc --lines) real msg (from:${senders})"
}

# One line per wake, so wakes can be counted (rg --count first <log>); a failed write is ignored.
WAKES="$BUS/wake-log/$ME.tsv"
log_wake() {
  mkdir --parents "$BUS/wake-log" 2>/dev/null
  printf '%s\t%s\t%s\n' "$(date +%FT%T%z)" "$1" "$2" >> "$WAKES" 2>/dev/null
  return 0
}

any_left() {
  local f
  while read -r f; do [ -e "$f" ] && return 0; done <<<"$1"
  return 1
}

while true; do
  if [ -n "$(real_msgs)" ]; then
    sleep "$GRACE"
    pending="$(real_msgs)"
    if [ -n "$pending" ]; then
      echo "bus: $(summary "$pending") waiting - drain $ME"
      log_wake first "$(summary "$pending")"
      # BUS_WATCH_ONCE=1: exit on the first line, for a background Bash run. A background command wakes the agent only
      # when it exits, and it has no 30-min expiry, so an idle or parked lane takes no re-arm turns.
      [ "${BUS_WATCH_ONCE:-}" = 1 ] && exit 0
      # Wait for THESE messages to go, not for an empty inbox: mail that lands while the agent drains must wake it
      # again (a message seconds after a drain once kept the inbox non-empty through every poll, and the watch stayed silent).
      waited=0
      while any_left "$pending"; do
        if [ "$waited" -ge "$REMIND" ]; then
          # Count the inbox as it is now: part of the batch may be gone and new mail may have joined it.
          echo "bus: still undrained: $(summary "$(real_msgs)") - drain $ME"
          log_wake remind "$(summary "$(real_msgs)")"
          waited=0
        fi
        sleep 3; waited=$((waited + 3))
      done
    fi
  fi
  sleep 2
done
