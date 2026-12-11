#!/usr/bin/env bash
# expect-nextday.test.sh: expect.sh accepts a deadline on another day (MM-DD HH:MM) and `check` handles it.
# Temp ledger, stub bus. Run: bash tests/expect-nextday.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY
mkdir "$t/circle" "$t/log"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_LOG=$t/log
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
workday() { local d=$1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done; date --date="+$d day" +%m-%d; }
tomorrow=$(workday 1); in3=$(workday 3); yesterday=$(date --date=yesterday +%m-%d)

id=$(bash "$script" add build "$tomorrow 12:00" "next-day result" 2>/dev/null)
ok "a quoted 'MM-DD HH:MM' deadline is accepted and gets an id" '[ "$id" = E1 ]'
want=$(date --date="$(date +%Y)-$tomorrow 12:00" +%s)
[ "$want" -gt "$(date +%s)" ] || want=$(date --date="$(( $(date +%Y) + 1 ))-$tomorrow 12:00" +%s)
ok "its due epoch is that date at 12:00" '[ "$(awk -F"\t" "NR==2{print \$3}" "$EXPECT_FILE")" = "$want" ]'
ok "the ask text is kept without the date words" 'awk -F"\t" "NR==2{print \$4}" "$EXPECT_FILE" | grep --quiet -x "next-day result"'
id2=$(bash "$script" add w2 "$in3" 09:30 "two-word form" 2>/dev/null)
ok "MM-DD HH:MM as two words is accepted too" '[ "$id2" = E2 ]'
ok "and the ask text is only what follows" 'awk -F"\t" "NR==3{print \$4}" "$EXPECT_FILE" | grep --quiet -x "two-word form"'
ok "a dated deadline that is already past is refused" '! bash "$script" add build "$yesterday 08:00" x 2>/dev/null'
ok "an impossible date is refused" '! bash "$script" add build "13-45 10:00" x 2>/dev/null'
ok "a date with no time is refused" '! bash "$script" add build "$tomorrow" x 2>/dev/null'
lst=$(bash "$script" list)
ok "list shows the date for a deadline on another day" 'grep --quiet "^E1 build due $tomorrow 12:00" <<<"$lst"'
if [ "$(date +%u)" -le 5 ]; then
  bash "$script" add build 23:59 today-one >/dev/null 2>&1; lst=$(bash "$script" list)
  ok "list still shows a bare time for today" 'grep --quiet -E "^E3 build due 23:59 " <<<"$lst"'
fi
bash "$script" check
ok "check mails nothing for a deadline that is days away" '[ ! -f "$t/sent" ]'
awk -F'\t' -v OFS='\t' 'NR==2{$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "check mails once the dated deadline has passed (E1 made overdue)" 'grep --quiet "OVERDUE E1: build owed" "$t/sent"'
ok "and not for the other dated one (E2) that is still ahead" '! grep --quiet "OVERDUE E2" "$t/sent"'
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
