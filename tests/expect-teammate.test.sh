#!/usr/bin/env bash
# expect-teammate.test.sh: a "teammate ask" row (filed by a relay script) closes only with --ref <PR URL | file>, and a
# message from the coordinator does not auto-close it.
# Why: a teammate's relayed ask once waited hours; the close must show the action taken, or the user's "no", or a ref
# file giving the cheapest reversible action and why it was not taken. Temp ledger, stub bus, never a board.
# Run: bash tests/expect-teammate.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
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
d=1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done
tm=$(date --date="+$d day" +%m-%d)
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
ex() { bash "$script" "$@" >"$t/out" 2>"$t/err"; }
state() { awk -F'\t' -v id="$1" '$1==id{print $5}' "$EXPECT_FILE"; }
ask() { bash "$script" add lead "$tm 23:5$1" "teammate ask sam 13:42 in the team chat: act or answer" 2>/dev/null; }

a=$(ask 0)
ex done "$a"; rc=$?
ok "a teammate ask without --ref is refused, exit 3" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --ref "$t/none.md"; rc=$?
ok "a --ref file that does not exist is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
: > "$t/$a-empty.md"
ex done "$a" --ref "$t/$a-empty.md"; rc=$?
ok "an empty --ref file is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --ref "see thread"; rc=$?
ok "a --ref that is neither a URL nor a file is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
printf 'cheapest reversible action: raise the cache cap; not taken because the user said no at 14:00\n' > "$t/why.md"
ex done "$a" --ref "$t/why.md"; rc=$?
ok "a --ref file not named for the row is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --ref "http://example.com/x"; rc=$?
ok "a URL that is not a GitHub PR is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
cp "$t/why.md" "$t/$a-why.md"
ex done "$a" --ref "$t/$a-why.md"; ok "a non-empty --ref file named for the row closes it" '[ $? = 0 ] && [ "$(state "$a")" = done ]'

h=$(ask 3)
cp "$t/why.md" "$t/$h-why.md"
HOME=$t ex done "$h" --ref "$t/$h-why.md"
ok "a --ref file under HOME closes it (HOME is written as ~ for the board line)" '[ $? = 0 ] && [ "$(state "$h")" = done ]'

b=$(ask 1)
ex done "$b" --ref "https://github.com/example/repo/pull/247"
ok "a PR URL closes it" '[ $? = 0 ] && [ "$(state "$b")" = done ]'

c=$(ask 2)
echo '{"kind": "msg", "body": "x"}' > "$EXPECT_LOG/1-1.from-lead.msg"
touch --date='+1 min' "$EXPECT_LOG/1-1.from-lead.msg"
awk -F'\t' -v OFS='\t' -v id="$c" '$1==id{$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
ex check
ok "a message from the coordinator does not auto-close a teammate ask" '[ "$(state "$c")" = mailed ]'
ok "the overdue mail says to close it with --ref" 'grep --quiet -- "--ref" "$t/sent"'

m=$(bash "$script" add lead "$tm 23:57" "chase the paper order" 2>/dev/null)
q=$(bash "$script" add lead "$tm 23:57" "teammate ask kim 09:39 in the team chat: act or answer" 2>/dev/null)
ok "a teammate ask is not merged into another row with the same due" '[ -n "$q" ] && [ "$q" != "$m" ]'
r=$(bash "$script" add lead "$tm 23:57" "teammate ask sam 09:39 in the team chat: act or answer" 2>/dev/null)
ok "two teammate asks with the same due get two rows" '[ -n "$r" ] && [ "$r" != "$q" ]'
u=$(bash "$script" add lead "$tm 23:56" "teammate ask lee 19:00 in the repo chat: act or answer" 2>/dev/null)
o=$(bash "$script" add lead "$tm 23:56" "reply to kim about the plants" 2>/dev/null)
ok "a later row with the same due is not merged into a teammate ask" '[ -n "$o" ] && [ "$o" != "$u" ]'

p=$(bash "$script" add build "$tm 23:58" "a result for the lead" 2>/dev/null)
ex done "$p"; ok "a plain item still closes without --ref" '[ $? = 0 ] && [ "$(state "$p")" = done ]'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
