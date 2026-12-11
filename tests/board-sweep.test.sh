#!/usr/bin/env bash
# board-sweep.test.sh: auto-filed items (promise hook) nobody claimed are LISTED in the digest after 24 h and CLOSED
# after 72 h, and the once-a-day promise-board metrics line rides in the first digest after 08:00 local time.
# Stubs only: a fake board CLI, a fake bus and a fake metrics script in a temp dir, a temp board file.
# Run: bash tests/board-sweep.test.sh   (SWEEP_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SWEEP=${SWEEP_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/board-sweep.sh}
[ -f "$SWEEP" ] || { echo "no such script: $SWEEP (set SWEEP_SCRIPT)"; exit 1; }
W=$(mktemp --directory); trap 'rm --recursive --force "$W"' EXIT
# The board dir, bus root and every seam point into $W; the live bus, board and coordinator are never named.
export BOARD_DIR=$W AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=user CLAUDE_BUS_ROOT=$W/busroot TZ=Etc/GMT-7
unset SWEEP_DEJAVU SWEEP_STALE_BINDS SWEEP_PROMISE_METRICS SWEEP_INBOX_ROOT BOARD_NOW
: > "$W/stale-binds-stub.py"
cat > "$W/board-stub" <<'SH'
#!/usr/bin/env bash
{ printf 'board'; printf ' [%s]' "$@"; echo; } >> "$STUB_LOG"
case "$1" in
  due) [ -z "${STUB_DUE:-}" ] || printf 'A1\texecuting\tlead\tchecked never\tan item\n' ;;
  set) [ -z "${STUB_FAIL_SET:-}" ] || { echo "stub: set refused" >&2; exit 1; } ;;
  load) printf 'lead\t3\n' ;;
esac
SH
cat > "$W/bus" <<'SH'
#!/usr/bin/env bash
echo "bus $*" >> "$STUB_LOG"
SH
cat > "$W/metrics.sh" <<'SH'
#!/usr/bin/env bash
echo "metrics called" >> "$STUB_LOG"
[ -z "${STUB_METRICS_FAIL:-}" ] || exit 1
echo "promise-board 2026-10-14: STUBLINE"
SH
chmod +x "$W/board-stub" "$W/bus" "$W/metrics.sh"

# Safety first: without every seam the sweep would use the REAL bus or board. Refuse to run it at all.
missing=0
for seam in SWEEP_BUS SWEEP_OUTBOX SWEEP_NOW_HHMM SWEEP_ITEMS SWEEP_BOARD SWEEP_NOW_EPOCH SWEEP_PROMISE_METRICS SWEEP_STALE_BINDS; do
  grep --quiet "$seam" "$SWEEP" || { echo "FAIL board-sweep.sh has no $seam seam: not running it (it would use a live path)"; missing=1; }
done
if [ "$missing" = 1 ]; then echo "SUMMARY pass=0 fail=1 total=1"; exit 1; fi

NOW=1792000000
ITEMS_FILE="$W/board/items.jsonl"
mkdir "$W/board"
# Every seam below must point inside the temp dir; refuse otherwise.
for p in "$W/bus" "$W/out" "$ITEMS_FILE" "$W/board-stub" "$W/metrics.sh"; do
  case "$p" in "$W"/*) ;; *) echo "FAIL seam $p is outside the temp dir"; echo "SUMMARY pass=0 fail=1 total=1"; exit 1 ;; esac
done

pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
iso() { date --date="@$1" --iso-8601=seconds; }

# add ID AGE_MIN TEXT [state=..] [owner=..] [waiting=..] [touched=1]
add() {
  local id=$1 age_min=$2 text=$3; shift 3
  local state=blocked owner=lead waiting="" touched=0 kv
  for kv in "$@"; do
    case "$kv" in state=*) state=${kv#state=} ;; owner=*) owner=${kv#owner=} ;; waiting=*) waiting=${kv#waiting=} ;; touched=*) touched=${kv#touched=} ;; esac
  done
  local created updated
  created=$(iso $((NOW - age_min * 60)))
  updated=$created
  [ "$touched" = 1 ] && updated=$(iso $((NOW - age_min * 60 + 600)))   # edited 10 minutes after filing: someone claimed it
  [ "$touched" = fresh ] && updated=$(iso $((NOW - age_min * 60 + 3))) # the hook's own group=auto-filed call, seconds after filing: still unclaimed
  printf '{"id": "%s", "text": "%s", "state": "%s", "owner": "%s", %s"created": "%s", "updated": "%s"}\n' \
    "$id" "$text" "$state" "$owner" "${waiting:+\"waiting_on\": \"$waiting\", }" "$created" "$updated" >> "$ITEMS_FILE"
}
auto() { echo "auto: promised thing $1 [ph:abcd1234]"; }

run() {  # run HHMM [keep] [epoch_offset_s] -> one sweep; $W/log, $W/stderr, $W/digest are left behind
  : > "$W/log"; touch "$W/.probe.heartbeat"; rm -f "$W/.last-digest-ids" "$W/.probe.stale-told" "$W/stderr" "$W/digest"
  rm -rf "$W/out"
  if [ "${2:-}" != keep ]; then rm -f "$W/.autoclosed-pending" "$W/.promise-metrics-day"; fi
  ( CLAUDE_BUS_ROOT="$W/busroot" STUB_LOG="$W/log" SWEEP_BUS="$W/bus" SWEEP_OUTBOX="$W/out" SWEEP_NOW_HHMM="$1" SWEEP_NOW_EPOCH=$((NOW + ${3:-0})) \
      SWEEP_ITEMS="$ITEMS_FILE" SWEEP_BOARD="$W/board-stub" SWEEP_PROMISE_METRICS="$W/metrics.sh" SWEEP_STALE_BINDS="$W/stale-binds-stub.py" bash "$SWEEP" --once ) >/dev/null 2>"$W/stderr"
  cat "$W"/out/digest-*.txt > "$W/digest" 2>/dev/null || : > "$W/digest"
}
fresh() { : > "$ITEMS_FILE"; }
sent() { grep --quiet '^bus send-path lead board-sweep' "$W/log"; }
set_calls() { grep --count '^board \[set\]' "$W/log"; }
digest_has() { grep --quiet --fixed-strings -- "$1" "$W/digest"; }
no_set() { ! grep --quiet '^board \[set\]' "$W/log"; }

# Canary: proves the temp board, outbox, bus and board stubs are the ones in use (the live ones are never named).
fresh; add CANARY 1500 "$(auto canary)"; run 1000
check "canary: temp board is read, digest lands in temp outbox, bus stub is called" bash -c "grep --quiet '^CANARY ' '$W/digest' && grep --quiet '^bus send-path' '$W/log'"
check "canary: the digest lists only the temp board's item" bash -c "[ \"\$(grep --count --extended-regexp '^[A-Z0-9]+ auto: ' '$W/digest')\" = 1 ]"

# Listing threshold: 24 h
fresh; add M1439 1439 "$(auto a)"; add M1440 1440 "$(auto b)"; add M1500 1500 "$(auto c)"; run 1000
check "23 h 59 min is not listed" bash -c "! grep --quiet '^M1439 ' '$W/digest'"
check "exactly 24 h is listed" grep --quiet '^M1440 ' "$W/digest"
check "25 h is listed with its age" grep --quiet --fixed-strings "M1500 $(auto c) (25 h)" "$W/digest"
check "the block is titled with a count" digest_has "AUTO-FILED, nobody claimed these (2):"
check "nothing is closed below 72 h" no_set
fresh; add H23 1380 "$(auto 23h)"; add H22 1320 "$(auto 22h)"; run 1000
check "22 h is not listed" bash -c "! grep --quiet '^H22 ' '$W/digest'"
check "a 22 h item alone sends no digest block" bash -c "! grep --quiet 'H22' '$W/digest'"

# The text is cut at 100 chars
long="auto: $(printf 'x%.0s' $(seq 1 140)) [ph:abcd1234]"
fresh; add LONG 1500 "$long"; run 1000
check "listed text is cut at 100 chars" grep --quiet --fixed-strings "LONG ${long:0:100} (25 h)" "$W/digest"
check "listed text is not longer than 100 chars" bash -c "! grep --quiet --fixed-strings '${long:0:101}' '$W/digest'"

# Closing threshold: 72 h
fresh; add C71 4319 "$(auto 71h)"; run 1000
check "71 h 59 min is not closed" no_set
check "71 h 59 min is listed instead (71 h)" digest_has "C71 $(auto 71h) (71 h)"
fresh; add C72 4320 "$(auto 72h)"; run 1000
check "exactly 72 h is closed" bash -c "[ \"\$(grep --count '^board \[set\]' '$W/log')\" = 1 ]"
fresh; add C73 4380 "$(auto 73h)"; cp "$ITEMS_FILE" "$W/board-before"; run 1000
check "73 h is closed with the exact board set call" grep --quiet --fixed-strings "board [set] [C73] [state=dropped] [text=$(auto 73h) (auto-closed after 72 h, never claimed)] [evidence=board-sweep.sh: auto-filed, unclaimed for 73 h (close after 72 h)]" "$W/log"
check "the digest says what was auto-closed" digest_has "AUTO-CLOSED (1): C73"
check "a closed item is not also listed as unclaimed" bash -c "! grep --quiet '^C73 ' '$W/digest'"
check "the board file is not edited by board-sweep.sh itself" cmp --silent "$W/board-before" "$ITEMS_FILE"
check "the digest names no AUTO-FILED block when only a close happened" bash -c "! grep --quiet 'AUTO-FILED' '$W/digest'"
fresh; run 1000 keep   # the real board has moved the item off the board by now
check "an auto-closed id is reported once, not in the next digest" bash -c "! grep --quiet 'AUTO-CLOSED' '$W/digest'"

# Claimed items are never listed or closed
fresh; add K1 4380 "$(auto k1)" owner=user; add K1L 1500 "$(auto k1l)" owner=user; run 1000
check "owner changed: not closed" no_set
check "owner changed: not listed" bash -c "! grep --quiet 'K1' '$W/digest'"
fresh; add K2 4380 "$(auto k2)" state=executing; add K2L 1500 "$(auto k2l)" state=executing; run 1000
check "state changed: not closed" no_set
check "state changed: not listed" bash -c "! grep --quiet 'K2' '$W/digest'"
fresh; add K3 4380 "$(auto k3)" waiting=Sam; add K3L 1500 "$(auto k3l)" waiting=Sam; run 1000
check "waiting_on set: not closed" no_set
check "waiting_on set: not listed" bash -c "! grep --quiet 'K3' '$W/digest'"
fresh; add K4 4380 "$(auto k4)" touched=1; add K4L 1500 "$(auto k4l)" touched=1; run 1000
check "updated != created: not closed" no_set
check "updated != created: not listed" bash -c "! grep --quiet 'K4' '$W/digest'"
fresh; add F1 1500 "$(auto f1)" touched=fresh; add F2 4380 "$(auto f2)" touched=fresh; run 1000
check "filed 3 s ago by the hook itself (group set): still listed at 25 h" bash -c "grep --quiet 'F1' '$W/digest'"
check "filed 3 s ago by the hook itself (group set): still closed at 73 h" bash -c "grep --quiet '\[set\] \[F2\]' '$W/log'"
fresh; add K5 4380 "$(auto k5)" state=done; add K5L 1500 "$(auto k5l)" state=dropped; run 1000
# The 72 h done cleaner (board 5S) may move K5 to cleaned; auto-close must not touch either.
check "finished states: not closed or listed" bash -c "! grep --quiet 'K5' '$W/digest' && ! grep '^board \[set\]' '$W/log' | grep --quiet --invert-match 'state=cleaned'"

# Non-auto items with the same age are untouched
fresh; add N1 4380 "just a blocked item"; add N2 1500 "just another"; add N3 4380 "auto: no hash here"; add N4 4380 "promised [ph:abcd1234] not prefixed"
add N5 1500 "auto: no hash either"; add N6 1500 "promised [ph:abcd1234] again"; run 1000
check "non-auto items are never closed" no_set
check "non-auto items are never listed" bash -c "! grep --quiet --extended-regexp '^N[0-9] ' '$W/digest'"
check "no digest at all when only non-auto items are old" bash -c "! grep --quiet '^bus send-path' '$W/log'"

# Two sections at once
fresh; add S1 1500 "$(auto s1)"; add S2 4380 "$(auto s2)"; add S3 1600 "$(auto s3)"; run 1000
check "list and close sections both appear" bash -c "grep --quiet 'AUTO-FILED, nobody claimed these (2):' '$W/digest' && grep --quiet 'AUTO-CLOSED (1): S2' '$W/digest'"
check "both listed ids appear" bash -c "grep --quiet '^S1 ' '$W/digest' && grep --quiet '^S3 ' '$W/digest'"
fresh; add T1 4380 "$(auto t1)"; add T2 4400 "$(auto t2)"; run 1000
check "two closes are counted and named" digest_has "AUTO-CLOSED (2): T1 T2"

# Nothing to say, nothing sent
fresh; run 1000
check "an empty board sends no digest" bash -c "! grep --quiet '^bus send-path' '$W/log'"
rm -f "$ITEMS_FILE"; run 1000
check "a missing board file sends no digest and does not crash" bash -c "! grep --quiet '^bus send-path' '$W/log' && [ ! -s '$W/stderr' ]"
fresh; add Y1 600 "$(auto young)"; run 1000
check "a young auto item sends no digest" bash -c "! grep --quiet '^bus send-path' '$W/log'"
fresh; echo "this is not json" > "$ITEMS_FILE"; add G1 1500 "$(auto after-garbage)"; run 1000
check "a garbage line on the board does not hide later items" grep --quiet '^G1 ' "$W/digest"

# Quiet hours: no digest, but the 72 h close still happens
fresh; add Q1 4380 "$(auto q1)"; add Q2 1500 "$(auto q2)"; run 0200
check "02:00: no digest" bash -c "! grep --quiet '^bus send-path' '$W/log'"
check "02:00: the 72 h close still happens" grep --quiet --fixed-strings "board [set] [Q1] [state=dropped]" "$W/log"
check "02:00: the 25 h item is not closed" bash -c "[ \"\$(grep --count '^board \[set\]' '$W/log')\" = 1 ]"
fresh; add Q2 1500 "$(auto q2)"; run 0900 keep
check "the close made in quiet hours is told in the next digest" digest_has "AUTO-CLOSED (1): Q1"
fresh; add Q3 4380 "$(auto q3)"; run 2300
check "23:00: no digest, close still happens" bash -c "! grep --quiet '^bus send-path' '$W/log' && grep --quiet '^board \[set\] \[Q3\]' '$W/log'"
fresh; add Q4 4380 "$(auto q4)"; run 0729
check "07:29: no digest, close still happens" bash -c "! grep --quiet '^bus send-path' '$W/log' && grep --quiet '^board \[set\] \[Q4\]' '$W/log'"
fresh; add Q5 1500 "$(auto q5)"; run 2359
check "23:59: the listing waits for the morning" bash -c "! grep --quiet '^bus send-path' '$W/log'"

# board failing
fresh; add F1 4380 "$(auto f1)"; add F2 1500 "$(auto f2)"
( STUB_FAIL_SET=1; export STUB_FAIL_SET; run 1000 )
check "a failing board set: the digest is still sent" sent
check "a failing board set: the failure is on stderr" grep --quiet 'F1' "$W/stderr"
check "a failing board set: the unclosed item stays on the list" bash -c "grep --quiet '^F1 ' '$W/digest' && grep --quiet '^F2 ' '$W/digest'"
check "a failing board set: nothing is reported as closed" bash -c "! grep --quiet 'AUTO-CLOSED' '$W/digest'"
( STUB_FAIL_SET=1; export STUB_FAIL_SET; run 0200 )
check "a failing close at night still reports on stderr" grep --quiet 'F1' "$W/stderr"
run 1000
check "when board works again the item is closed" grep --quiet '^board \[set\] \[F1\]' "$W/log"

# Other digest content is unaffected
fresh; ( STUB_DUE=1; export STUB_DUE; run 1000 )
check "a due item alone still sends a digest" sent
check "no auto section when nothing is unclaimed" bash -c "! grep --quiet 'AUTO-' '$W/digest'"
fresh; add D1 1500 "$(auto d1)"; ( STUB_DUE=1; export STUB_DUE; run 1000 )
check "due rows and the auto block share one digest" bash -c "grep --quiet '^A1' '$W/digest' && grep --quiet '^D1 ' '$W/digest'"

# Promise metrics line: once a day, first digest after 08:00
fresh; add P1 1500 "$(auto p1)"; run 0900
check "metrics: line is in the first digest after 08:00" digest_has "promise-board 2026-10-14: STUBLINE"
run 0930 keep
check "metrics: not repeated in the second digest of the day" bash -c "! grep --quiet 'STUBLINE' '$W/digest'"
check "metrics: the script is not even called again" bash -c "! grep --quiet 'metrics called' '$W/log'"
run 0930 keep 86400
check "metrics: back the next day" digest_has "STUBLINE"
run 0759
check "metrics: not before 08:00" bash -c "! grep --quiet 'STUBLINE' '$W/digest'"
run 0800
check "metrics: at 08:00 sharp" digest_has "STUBLINE"
run 0759; run 0900 keep
check "metrics: a digest before 08:00 does not use up the day" digest_has "STUBLINE"
fresh; run 0900
check "metrics: alone it does not trigger a digest" bash -c "! grep --quiet '^bus send-path' '$W/log'"
fresh; add P2 4380 "$(auto p2)"; run 0200; run 0900 keep
check "metrics: a quiet-hours run does not use up the day" digest_has "STUBLINE"
# A fresh digest (no sent key yet): the same empty due list sent just above would be skipped as a repeat.
fresh; rm -f "$W/.sent-digest-keys"; add P3 1500 "$(auto p3)"; ( STUB_METRICS_FAIL=1; export STUB_METRICS_FAIL; run 0900 )
check "metrics: a failing script does not break the digest" bash -c "grep --quiet '^P3 ' '$W/digest' && ! grep --quiet 'promise-board' '$W/digest'"
run 0930 keep
check "metrics: a failed run is retried in the next digest" digest_has "STUBLINE"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
