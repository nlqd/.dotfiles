#!/usr/bin/env bash
# expect-closed.test.sh: expect.sh writes the close epoch in column 8 on done and on auto-done, so open-to-close
# minutes can be measured from the ledger alone. Temp ledger, stub bus, never a board.
# Run: bash tests/expect-closed.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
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
col() { awk -F'\t' -v id="$1" -v n="$2" '$1==id{print $n}' "$EXPECT_FILE"; }
d=1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done
due="$(date --date="+$d day" +%m-%d) 10:00"

before=$(date +%s)
id=$(bash "$script" add build "$due" "a result" 2>/dev/null)
ok "an open row has no close epoch" '[ -z "$(col "$id" 8)" ]'
bash "$script" done "$id" > /dev/null
after=$(date +%s)
closed=$(col "$id" 8)
ok "done writes a close epoch" '[ -n "$closed" ] && [ "$closed" -ge "$before" ] && [ "$closed" -le "$after" ]'
ok "a closed row has exactly 8 columns" '[ "$(awk -F"\t" -v id="$id" "\$1==id{print NF}" "$EXPECT_FILE")" = 8 ]'

id2=$(bash "$script" add w2 "$due" "a fix" 2>/dev/null)
created=$(col "$id2" 6)
awk -F'\t' -v OFS='\t' -v a="$id2" '$1==a {$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
printf '{"kind": "msg", "body": "done"}\n' > "$t/log/$(( created + 5 ))000000000-1.from-w2.msg"
touch --date="@$(( created + 5 ))" "$t/log/$(( created + 5 ))000000000-1.from-w2.msg"
bash "$script" check > /dev/null 2>&1
ok "check auto-closes on the worker's message" '[ "$(col "$id2" 5)" = auto-done ]'
ok "auto-done writes a close epoch" '[ -n "$(col "$id2" 8)" ] && [ "$(col "$id2" 8)" -ge "$created" ]'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
