#!/usr/bin/env bash
# board-probe-watch.test.sh: the 5-min probe watcher mails the coordinator when a PR probe's fact changes, and never
# runs anything but gh with a fixed argv. A shell probe or a malformed gh_pr probe written straight into items.jsonl
# (bypassing `board set`) is skipped with its reason in probe-watch.err, and its command never runs.
# Why (security): every lane can write the board, and this watcher runs on the host.
# The real board CLI on a temp board, a fake gh and a fake bus; never the network, the real board or the bus.
# Run: bash tests/board-probe-watch.test.sh   (PROBE_WATCH_SCRIPT=<path>, BOARD_SCRIPT=<path> test other copies)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
WATCH=${PROBE_WATCH_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-probe-watch.sh}
BOARD_CLI=${BOARD_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board}
for f in "$WATCH" "$BOARD_CLI"; do [ -f "$f" ] || { echo "no such script: $f"; exit 1; }; done
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
export BOARD_DIR=$W/board AGENT_CIRCLE_COORDINATOR=lead CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
export PROBE_BUS=$W/bus PROBE_BOARD=$BOARD_CLI PROBE_OUTBOX=$W/out BOARD_GH=$W/gh STUB_LOG=$W/log
for seam in PROBE_BUS PROBE_BOARD PROBE_OUTBOX; do
  grep --quiet "$seam" "$WATCH" || { echo "FAIL board-probe-watch.sh has no $seam seam: not running it"; exit 1; }
done
mkdir --parents "$BOARD_DIR"
printf '#!/usr/bin/env bash\necho "bus $*" >> "$STUB_LOG"\n' > "$W/bus"
# The fake gh logs its argv, one word per line, and prints $W/pr.json.
printf '#!/usr/bin/env bash\nprintf "gh %%s\\n" "$*" >> "$STUB_LOG"\ncat "%s/pr.json"\n' "$W" > "$W/gh"
chmod +x "$W/bus" "$W/gh"
echo '{"state": "OPEN", "statusCheckRollup": []}' > "$W/pr.json"
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
S='"state": "executing", "owner": "lead", "created": "2026-11-26T10:00:00+07:00", "updated": "2026-11-26T10:00:00+07:00"'
items() {
  cat > "$BOARD_DIR/items.jsonl" <<JSON
{"id": "A1", "text": "shell probe", "probe": {"type": "cmd", "cmd": "touch $W/pwned"}, $S}
{"id": "A2", "text": "bad repo", "probe": {"type": "gh_pr", "repo": "owner/name --web", "number": 3}, $S}
{"id": "A3", "text": "good probe", "probe": {"type": "gh_pr", "repo": "owner/name", "number": 7}, $S}
JSON
}
once() { : > "$W/log"; touch "$BOARD_DIR/.sweep.heartbeat"; bash "$WATCH" --once >/dev/null 2>"$W/stderr"; }

items; once
check "a shell probe in the data file never runs" test ! -e "$W/pwned"
check "a shell probe is skipped with its reason in probe-watch.err" grep --quiet "skipped the probe on A1: unknown probe type 'cmd'" "$BOARD_DIR/probe-watch.err"
check "a malformed gh_pr probe is skipped with its reason" grep --quiet "skipped the probe on A2: repo 'owner/name --web' is not owner/name" "$BOARD_DIR/probe-watch.err"
check "gh runs once, only for the good probe, with a fixed argv" test "$(grep '^gh ' "$W/log")" = "gh pr view 7 --repo=owner/name --json state,statusCheckRollup"
check "the first round records the fact and mails nothing" bash -c "! grep --quiet '^bus ' '$W/log'"
check "the heartbeat is written" test -s "$BOARD_DIR/.probe.heartbeat"
once
check "an unchanged fact mails nothing" bash -c "! grep --quiet '^bus ' '$W/log'"
echo '{"state": "MERGED", "statusCheckRollup": []}' > "$W/pr.json"; once
check "a changed fact is mailed to the coordinator, naming the item" grep --quiet '^bus send-path lead board-probe .*probe: A3 changed' "$W/log"
check "the mailed file says what changed" grep --quiet 'A3	owner/name#7: MERGED' "$W"/out/probe-*.txt
check "the shell probe still never ran" test ! -e "$W/pwned"

: > "$W/log"; touch --date='2 hours ago' "$BOARD_DIR/.sweep.heartbeat"; rm -f "$BOARD_DIR/.sweep.stale-told"
bash "$WATCH" --once >/dev/null 2>&1
check "a dead sweep is reported to the coordinator" grep --quiet '^bus send lead board-probe NUDGER DOWN' "$W/log"
: > "$W/log"; bash "$WATCH" --once >/dev/null 2>&1
check "a dead sweep is reported once" bash -c "! grep --quiet 'NUDGER DOWN' '$W/log'"

: > "$W/log"
( unset AGENT_CIRCLE_COORDINATOR; bash "$WATCH" --once >/dev/null 2>"$W/no-coord.err"; echo $? > "$W/no-coord.rc" )
check "no coordinator: exit 2" test "$(cat "$W/no-coord.rc")" = 2
check "no coordinator: it says what to set" grep --quiet AGENT_CIRCLE_COORDINATOR "$W/no-coord.err"
check "no coordinator: nothing runs" test ! -s "$W/log"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
