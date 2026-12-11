#!/usr/bin/env bash
# expect.test.sh: expect.sh add/list/done/check against a temp ledger and a stub bus; never sends a real bus message.
# Also pins the auto-close: a real message from the worker after the row opened closes it. `find | grep -q` under
# pipefail once exited 141 on a busy log, so it never fired; here the log holds hundreds of messages.
# Run: bash tests/expect.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY EXPECT_LOG
mkdir "$t/circle"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }

AGENT_CIRCLE_COORDINATOR= bash "$script" add build 23:59 x >/dev/null 2>"$t/err"; rc=$?
ok "no coordinator set: add exits 2 and says what to set" '[ "$rc" = 2 ] && grep --quiet AGENT_CIRCLE_COORDINATOR "$t/err"'
ok "no coordinator set: list still works" 'AGENT_CIRCLE_COORDINATOR= bash "$script" list >/dev/null'
id=$(bash "$script" add build 23:59 "a result")
ok "add prints an id" '[ "$id" = E1 ]'
ok "past deadline refused" '! bash "$script" add build 00:00 x 2>/dev/null'
ok "bad time refused" '! bash "$script" add build 7pm x 2>/dev/null'
bash "$script" check
ok "not yet due: no mail" '[ ! -f "$t/sent" ]'
awk -F'\t' -v OFS='\t' 'NR==2{$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "overdue: one mail to the coordinator naming worker and id" 'grep --quiet "^send lead expect OVERDUE E1: build owed" "$t/sent"'
bash "$script" check
ok "overdue mails only once" '[ "$(wc --lines < "$t/sent")" -eq 1 ]'
ok "mailed still listed" 'bash "$script" list | grep --quiet "^E1 build due .* (mailed) a result$"'
bash "$script" done E1 >/dev/null
ok "done removes it from list" '! bash "$script" list | grep --quiet E1'
ok "done twice refused" '! bash "$script" done E1 2>/dev/null'
mkdir --parents "$t/busroot/log/lead"
id2=$(bash "$script" add w1 23:59 "two results")
id3=$(bash "$script" add w2 23:59 "acks only")
sleep 1
printf '{"kind": "msg", "body": "first"}\n' > "$t/busroot/log/lead/1.from-w1.msg"
printf '{"kind": "msg", "body": "second"}\n' > "$t/busroot/log/lead/2.from-w1.msg"
for i in $(seq 10 400); do printf '{"kind": "msg", "body": "x"}\n' > "$t/busroot/log/lead/$i.from-w1.msg"; done
printf '{"kind": "ack", "body": ""}\n' > "$t/busroot/log/lead/3.from-w2.msg"
awk -F'\t' -v OFS='\t' -v a="$id2" -v b="$id3" '$1==a || $1==b {$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "real messages after add (read from the coordinator's bus log) auto-close the row" '! bash "$script" list | grep --quiet "^$id2 "'
ok "acks alone do not close it (mailed instead)" 'grep --quiet "OVERDUE $id3: w2" "$t/sent"'
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
