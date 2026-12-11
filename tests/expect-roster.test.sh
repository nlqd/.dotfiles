#!/usr/bin/env bash
# expect-roster.test.sh: expect.sh add refuses a worker whose roster row is commented out or missing, takes the due
# from --due, and refuses text that holds an unexpanded $(date ...).
# Why: rows were booked on a lane whose roster row had been commented out as dead, so nobody read them; and many
# rows stored a literal $(date +%H:%M) from a single-quoted send. Temp ledger, temp roster, stub bus, never a board.
# Run: bash tests/expect-roster.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY
mkdir "$t/circle"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
printf '%s\n' '# lane	pane	kind	launcher	session	cwd' \
  '# a note line' \
  'lead	circle:1.1	long	claude --model opus	-	-' \
  'build	circle:5.1	task	claude --model sonnet	-	~/src/app-build' \
  '#w10 (off since the last restart)	circle:8.1	task	claude	-	-' \
  '#w12	circle:4.1	task	claude	-	-' > "$t/roster.tsv"
printf '%s\n' '# script inboxes with no roster row' 'notify' 'script-x  # a trailing note' 'lead-relay' \
  'notify-daily' '' 'w12' > "$t/off.txt"
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_LOG=$t/log EXPECT_ROSTER=$t/roster.tsv EXPECT_OFF_ROSTER=$t/off.txt
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
add() { out=$(bash "$script" add "$@" 2>"$t/err"); rc=$?; err=$(cat "$t/err"); }
rows() { tail --lines=+2 "$EXPECT_FILE" 2>/dev/null | wc --lines; }
due_of() { awk -F'\t' -v id="$1" '$1==id{print $3}' "$EXPECT_FILE"; }
what_of() { awk -F'\t' -v id="$1" '$1==id{print $4}' "$EXPECT_FILE"; }
for i in 1 2 3 4; do [ "$(date --date="+$i day" +%u)" -le 5 ] && { day=$(date --date="+$i day" +%m-%d); break; }; done
year=$(date +%Y); [ "$(date --date="$year-$day 10:00" +%s)" -gt "$(date +%s)" ] || year=$((year + 1))

# --- (1) the roster ---
add w10 --due "$day 10:00" "an answer"
check "a commented-out roster row is refused" 2 "$rc"
check "the refusal says the row is commented out" 1 "$(grep --count 'commented out' <<<"$err")"
check "a refused add writes no row" 0 "$(rows)"
add w12 --due "$day 10:00" "x"
check "a commented row with no note after the name is refused" 1 "$(grep --count 'commented out' <<<"$err")"
add w11 --due "$day 10:00" "x"
check "a name with no row is refused" 2 "$rc"
check "the refusal says it has no row" 1 "$(grep --count 'has no row' <<<"$err")"
add lane --due "$day 10:00" "x"
check "the '# lane' header is no commented lane" 1 "$(grep --count 'has no row' <<<"$err")"
add build --due "$day 10:00" "a result"
check "a live roster row is booked" "0 E1" "$rc $out"
for owner in lead-owes-human human board; do
  add "$owner" --due "$day 10:00" "x for $owner"
  check "$owner needs no roster row" 0 "$rc"
done
for owner in notify script-x lead-relay notify-daily; do
  add "$owner" --due "$day 10:00" "x for $owner"
  check "$owner on the off-roster list is booked" 0 "$rc"
done
add w12 --due "$day 10:00" "x"
check "a commented roster row stays refused even when listed" 1 "$(grep --count 'commented out' <<<"$err")"
EXPECT_OFF_ROSTER=$t/nonexistent add notify --due "$day 10:00" "x"
check "no readable list: a listed name is refused" 2 "$rc"
check "and the refusal names the list file" 1 "$(grep --count "$t/nonexistent" <<<"$err")"
EXPECT_OFF_ROSTER=$t/nonexistent add lead-owes-human --due "$day 10:00" "x"
check "no readable list: the owed row still books" 0 "$rc"
AGENT_CIRCLE_USER_INBOX= add lead-owes-user --due "$day 10:00" "x"
check "no user inbox set: <coordinator>-owes-user books" 0 "$rc"

EXPECT_ROSTER=$t/nonexistent add build --due "$day 10:00" "x"
check "an unreadable roster refuses (fail fast)" 2 "$rc"
EXPECT_ROSTER='' add someone --due "$day 10:00" "a temp ledger with no roster seam checks nothing"
check "no roster seam on a non-default ledger: no check" 0 "$rc"
mkdir "$t/inst"; cp "$t/roster.tsv" "$t/inst/roster.tsv"
( unset EXPECT_FILE; EXPECT_ROSTER='' AGENT_CIRCLE_DIR=$t/inst AGENT_CIRCLE_STATE=$t/state EXPECT_BOARD_DEFAULT=/bin/false \
    bash "$script" add w11 --due "$day 10:00" "x" 2>"$t/err" )
check "the default ledger reads the roster in AGENT_CIRCLE_DIR" 1 "$(grep --count 'has no row' "$t/err")"
( unset EXPECT_FILE; EXPECT_ROSTER='' AGENT_CIRCLE_DIR=$t/inst AGENT_CIRCLE_STATE=$t/state EXPECT_BOARD_DEFAULT=/bin/false \
    bash "$script" add build --due "$day 10:00" "x" >/dev/null 2>&1 )
check "the default ledger lives in AGENT_CIRCLE_STATE" 1 "$(grep --count '	build	' "$t/state/expects.tsv")"
check "nothing is written to AGENT_CIRCLE_DIR" "roster.tsv" "$(ls --almost-all "$t/inst" | tr '\n' ' ' | sed 's/ $//')"

# --- (2) the due comes from --due ---
n=$(rows)
add build --due "$day 11:00" "one word"
check "--due \"MM-DD HH:MM\" sets the due" "$(date --date="$year-$day 11:00" +%s)" "$(due_of "$out")"
add build --due "$day" 11:30 "two words"
check "--due MM-DD HH:MM as two words sets the due" "$(date --date="$year-$day 11:30" +%s)" "$(due_of "$out")"
check "--due is not stored in the text" "two words" "$(what_of "$out")"
add --user build --due "$day 12:00" "a user ask"
check "--user then --due" "User asked: a user ask" "$(what_of "$out")"
add build "$day 12:30" "the bare form"
check "the bare form still books (older callers)" 0 "$rc"
check "4 rows booked in this block" $((n + 4)) "$(rows)"
add build --due "a thing" "$day 13:00"
check "--due with no time after it is refused" 2 "$rc"

# --- (3) no literal $(date ...) is stored ---
n=$(rows)
# shellcheck disable=SC2016  # the literal is the point
add build --due "$day 13:00" '$(date +%H:%M) #12 went RED'
check "a literal \$(date ...) in the text is refused" 2 "$rc"
check "the refusal says how to fix it" 1 "$(grep --count "write 'date' without" <<<"$err")"
check "and nothing was written" "$n" "$(rows)"
# shellcheck disable=SC2016
add build --due "$day 13:00" 'resumed at $(date +%H:%M) after'
check "a literal \$(date ...) mid-text is refused" 2 "$rc"
add build --due "$day 13:00" "$(date +%H:%M) #12 went RED"
check "the expanded text is booked" "$(date +%H:%M) #12 went RED" "$(what_of "$out")"
# shellcheck disable=SC2016
add --user lead-owes-human --due "$day 13:00" 'User asked 09:00: why does $(date +%s) print UTC'
check "the user's own words may quote shell text" 0 "$rc"
add build --due "$day 13:00" 'fix the literal $(date +%H:%M) bug in the guard'
check "even honest text naming \$(date is refused" 2 "$rc"
add build --due "$day 13:00" 'fix the $(nproc) count in the build guard'
check "other \$( text is booked" 0 "$rc"
check "the price sign alone is plain text" 0 "$(add build --due "$day 13:00" 'costs $5 a month'; echo "$rc")"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
