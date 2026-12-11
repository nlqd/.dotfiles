#!/usr/bin/env bash
# board-watch.test.sh: board-watch.sh --once renders board.md and commits it with items.jsonl, naming the changed ids,
# so git is the board's undo tree; it refuses (exit 2) a board dir that is not a git repository.
# The real board CLI on a temp git repo; never the real board. The loop (entr) is not run here.
# Run: bash tests/board-watch.test.sh   (BOARD_WATCH_SCRIPT=<path>, AGENT_CIRCLE_DIR=<scripts dir> test other copies)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
WATCH=${BOARD_WATCH_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-watch.sh}
export AGENT_CIRCLE_DIR=${AGENT_CIRCLE_DIR:-$(dirname "$WATCH")}
for f in "$WATCH" "$AGENT_CIRCLE_DIR/board"; do [ -f "$f" ] || { echo "no such script: $f"; exit 1; }; done
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
export BOARD_DIR=$W/board AGENT_CIRCLE_ROSTER=/dev/null AGENT_CIRCLE_COORDINATOR=lead TZ=Etc/GMT-7
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
last_msg() { git -C "$BOARD_DIR" log -1 --format=%s; }

mkdir --parents "$BOARD_DIR"
bash "$WATCH" --once >/dev/null 2>"$W/err"; rc=$?
check "a board dir that is not a git repo: exit 2" test "$rc" = 2
check "it says how to fix it" grep --quiet "git init" "$W/err"

git init --quiet "$BOARD_DIR"
bash "$WATCH" --once >/dev/null 2>&1
check "an empty board renders" grep --quiet '^## Needs you' "$BOARD_DIR/board.md"
check "the first run commits both files" test "$(git -C "$BOARD_DIR" ls-files | tr '\n' ' ')" = "board.md items.jsonl "
"$AGENT_CIRCLE_DIR/board" new --owner user "water the plants" >/dev/null 2>&1
bash "$WATCH" --once >/dev/null 2>&1
check "a change is committed, naming the id" test "$(last_msg)" = "auto: A1"
check "the view shows the new item" grep --quiet 'A1. water the plants' "$BOARD_DIR/board.md"
before=$(git -C "$BOARD_DIR" rev-list --count HEAD)
bash "$WATCH" --once >/dev/null 2>&1
check "no change, no commit" test "$(git -C "$BOARD_DIR" rev-list --count HEAD)" = "$before"
check "board at renders a past state" bash -c "'$AGENT_CIRCLE_DIR/board' at HEAD~1 | grep --quiet '^## Done' && ! '$AGENT_CIRCLE_DIR/board' at HEAD~1 | grep --quiet 'water the plants'"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
