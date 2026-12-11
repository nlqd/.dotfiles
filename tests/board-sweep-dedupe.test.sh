#!/usr/bin/env bash
# board-sweep-dedupe.test.sh: a review once saw 25 digests to the coordinator that alternated two unchanged due lists
# (the --demote rotation turns 5 slots into A, B, A, B). A digest whose key (the due ids as a set) was already sent in
# the last 24 h is not sent again; one-off news (auto-closed, info expired, metrics) always goes.
# Stubs only: a fake board CLI and a fake bus in a temp dir.
# Run: bash tests/board-sweep-dedupe.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
: > "$W/stale-binds-stub.py"
cat > "$W/board" <<'SH'
#!/usr/bin/env bash
case "$1" in
  due) for id in $STUB_DUE; do printf '%s\texecuting\tlead\tchecked never\titem %s\n' "$id" "$id"; done ;;
  lint) [ -n "$STUB_LINT" ] && printf '%s\n' "$STUB_LINT" ;;
  load) printf 'lead\t3\n' ;;
esac
SH
printf '#!/usr/bin/env bash\necho "bus $*" >> "$STUB_LOG"\n' > "$W/bus"
: > "$W/items.jsonl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/metrics.sh"
chmod +x "$W/board" "$W/bus" "$W/metrics.sh"
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_STALE_BINDS SWEEP_BOARD; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it"; exit 1; }
done
sends() {  # sends DUE [LINT]: run one sweep, print how many digests went to lead
  : > "$W/log"; touch "$W/.probe.heartbeat"
  ( STUB_DUE="$1" STUB_LINT="${2:-}" CLAUDE_BUS_ROOT="$W/busroot" SWEEP_ITEMS="$W/items.jsonl" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_BOARD="$W/board" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM=0900 SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>&1
  grep --count '^bus send-path lead board-sweep .*digest' "$W/log"
}
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1 (wanted '$2', got '$3')"; fail=$((fail + 1)); fi; }
check "a first digest is sent" 1 "$(sends 'A1 A2')"
check "the same list right after is not sent" 0 "$(sends 'A1 A2')"
check "the skip is logged for the daily review" 1 "$(grep --count 'skipped digest' "$W/sweep-skipped.log")"
check "a new list is sent" 1 "$(sends 'A3')"
check "the first list again (A, B, A) is not sent" 0 "$(sends 'A1 A2')"
check "the same ids in another order are the same list" 0 "$(sends 'A2 A1')"
check "a changed lint alone is not sent again (key = due ids only)" 0 "$(sends 'A1 A2' 'A9: needs a pick')"
sed --in-place 's/^[0-9]*/1000/' "$W/.sent-digest-keys"
check "a list last sent over 24 h ago is sent again" 1 "$(sends 'A1 A2')"
echo A5 > "$W/.info-expired-pending"
check "one-off news goes even with a list already sent" 1 "$(sends 'A1 A2')"

# An evening: the auto-filed rows end with their age in hours, so a key that held them would change every hour and
# 20:15, 20:45 and 21:15 would all go. An auto item created at T0; the sweep's clock is T0 + 25 h and on.
rm -f "$W/.sent-digest-keys"
t0=1796400000
printf '{"id":"A30","text":"auto: I will water the plants once both are back. [ph:11111111]","state":"blocked","owner":"lead","created":"%s","updated":"%s"}\n' \
  "$(date --utc --date="@$t0" +%FT%T+00:00)" "$(date --utc --date="@$t0" +%FT%T+00:00)" > "$W/items.jsonl"
at() { SWEEP_NOW_EPOCH=$((t0 + $1)) sends "$2"; }
check "evening 19:15: list A with the auto row (25 h) is sent" 1 "$(at 90000 'A1 A2')"
check "evening 19:45: list B is sent" 1 "$(at 91800 'A3 A4')"
check "evening 20:15: list A again, the auto row now 26 h, is not sent" 0 "$(at 93600 'A1 A2')"
check "evening 20:45: list B again is not sent" 0 "$(at 95400 'A3 A4')"
echo A31 > "$W/.autoclosed-pending"
check "evening 21:15: list A again with an auto-close (news) is sent" 1 "$(at 97200 'A1 A2')"
check "a new auto-filed item alone is not sent again (key = due ids only)" 0 "$(
  printf '{"id":"A32","text":"auto: I will order more paper. [ph:22222222]","state":"blocked","owner":"lead","created":"%s","updated":"%s"}\n' \
    "$(date --utc --date="@$t0" +%FT%T+00:00)" "$(date --utc --date="@$t0" +%FT%T+00:00)" >> "$W/items.jsonl"
  at 99000 'A1 A2')"
# A day: lists B and A alternate from 09:09, A33 and A34 auto-close at 14:39, and dropping their auto-filed rows
# from the key must not send B again at 15:09.
rm -f "$W/.sent-digest-keys" "$W/.autoclosed-pending"
B='A5 A6 A7 N8 A9' A='A10 A11 A12 A13 A14'
t0=1796500000
auto_item() { printf '{"id":"%s","text":"auto: %s [ph:%s]","state":"blocked","owner":"lead","created":"%s","updated":"%s"}\n' \
  "$1" "$2" "$3" "$(date --utc --date="@$t0" +%FT%T+00:00)" "$(date --utc --date="@$t0" +%FT%T+00:00)"; }
{ auto_item A33 "I'll add that to the plant care notes." 33333333; auto_item A34 "I'll ask Sam about the paper order." 44444444; } > "$W/items.jsonl"
check "day 2 09:09: list B is sent" 1 "$(at 237600 "$B")"
check "day 2 09:39: list A is sent" 1 "$(at 239400 "$A")"
check "day 2 10:09: list B again is not sent" 0 "$(at 241200 "$B")"
: > "$W/items.jsonl"; printf 'A33\nA34\n' > "$W/.autoclosed-pending"
check "day 2 14:39: list A with the auto-close news is sent" 1 "$(at 257400 "$A")"
check "day 2 15:09: list B, only the auto rows gone, is not sent" 0 "$(at 259200 "$B")"
check "day 2 15:39: list A again is not sent" 0 "$(at 261000 "$A")"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
