#!/usr/bin/env bash
# board-watch.sh: re-render the view (board.md) and commit both files on every change to items.jsonl, so
# `git log -p items.jsonl` is the board's undo tree and `board at "<when>"` can show any past state.
# Needs entr, and BOARD_DIR to be a git repository. entr exits when the watched file is replaced (the board CLI writes
# atomically), so the loop restarts it.
# Run: board-watch.sh          loop
#      board-watch.sh --once   render and commit once
# Config (env): BOARD_DIR (default ~/.local/share/agent-circle/board), AGENT_CIRCLE_DIR (the board CLI's dir; default
# this file's dir).
set -euo pipefail
export BOARD_DIR="${BOARD_DIR:-$HOME/.local/share/agent-circle/board}"
export BOARD="${AGENT_CIRCLE_DIR:-$(dirname "$(realpath "$0")")}/board"
cd "$BOARD_DIR" 2>/dev/null || { echo "board-watch.sh: no board dir $BOARD_DIR; create it with: git init $BOARD_DIR" >&2; exit 2; }
[ "$(git rev-parse --show-toplevel 2>/dev/null)" = "$(pwd -P)" ] \
  || { echo "board-watch.sh: $BOARD_DIR is not a git repository; run: git init $BOARD_DIR" >&2; exit 2; }
[ -e items.jsonl ] || : >items.jsonl

regen() {
  "$BOARD" render --out board.md
  local ids
  ids="$("$BOARD" changed)"
  git add items.jsonl board.md
  if ! git diff --cached --quiet; then
    git commit --quiet --message "auto: ${ids:-view only}"
  fi
}
export -f regen

regen
[ "${1:-}" = --once ] && exit 0
while true; do
  echo items.jsonl | entr -n -p bash -c regen || true
  sleep 0.2
done
