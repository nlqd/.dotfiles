#!/usr/bin/env bash
# expect-claims.test.sh: a row the user asked for closes only with a claim table that has no row left unknown; an
# install-smoke row closes only on the verdict script's line for its own version.
# Why: a user-asked item was once closed on "verified" and the user had to re-ask what was checked; "smokes green"
# once reached the user from a job status instead of the report. Temp ledger, stub bus, temp bus log, never a board.
# Run: bash tests/expect-claims.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_BOARD EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY EXPECT_VERDICT_CMD
mkdir "$t/circle" "$t/log"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_LOG=$t/log
pass=0 fail=0 n=0 m=0 k=0
d=1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done
tm=$(date --date="+$d day" +%m-%d)   # the next working day: every deadline is ahead at any hour, and never on a weekend
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
ex() { bash "$script" "$@" >"$t/out" 2>"$t/err"; }
add() { bash "$script" add "$@" 2>/dev/null; }
claims() { local f=$t/$1; shift; printf '| claim | source | result |\n|-------|--------|--------|\n' > "$f"; printf '%s\n' "$@" >> "$f"; }
state() { awk -F'\t' -v id="$1" '$1==id{print $5}' "$EXPECT_FILE"; }

owes=$(add lead-owes-human "$tm 23:59" "I'll send the user the api check by 21:00")
usre=$(add build "$tm 23:59" "User 15:45 on the printer settings: report")
asked=$(add w7 "$tm 23:59" "User asked: is the demo page up")
flag=$(add --user w2 "$tm 23:59" "archive smoke on v2.0.1")
plain=$(add build "$tm 23:58" "a result for the lead")
tbl=$(add --user w7 "$tm 23:59" "the api check the user asked for")

ex done "$plain"; ok "a plain item closes without claims" '[ $? = 0 ] && [ "$(state "$plain")" = done ]'
ex done "$owes"; rc=$?
ok "a row owed to the user without --claims is refused, exit 3" '[ "$rc" = 3 ] && [ "$(state "$owes")" = open ]'
ok "the refusal says how to close it" 'grep --quiet -- "--claims" "$t/err"'
ex done "$usre"; ok "a 'User HH:MM' item is a user item" '[ $? = 3 ] && [ "$(state "$usre")" = open ]'
ex done "$asked"; ok "a 'User asked' item is a user item" '[ $? = 3 ] && [ "$(state "$asked")" = open ]'
ex done "$flag"; ok "an item added with --user is a user item" '[ $? = 3 ] && [ "$(state "$flag")" = open ]'
ok "--user is not part of the worker" '[ "$(awk -F"\t" -v id="$flag" "\$1==id{print \$2}" "$EXPECT_FILE")" = w2 ]'

claims unk.md '| api answers 200 | curl from the lead | 200 MEASURED |' '| the fix is deployed | deploy tool | unknown |'
ex done "$tbl" --claims "$t/unk.md"; rc=$?
ok "a row left unknown is refused" '[ "$rc" = 3 ] && [ "$(state "$tbl")" = open ]'
ok "the refusal names the open row" 'grep --quiet --fixed-strings "row 2 \"the fix is deployed\"" "$t/err"'
claims empty.md '| api answers 200 | curl from the lead | |'
ex done "$tbl" --claims "$t/empty.md"; ok "an empty result is refused" '[ $? = 3 ] && grep --quiet "api answers 200" "$t/err"'
claims nosrc.md '| api answers 200 |  | 200 |'
ex done "$tbl" --claims "$t/nosrc.md"; ok "an empty source is refused" '[ $? = 3 ]'
claims norows.md
ex done "$tbl" --claims "$t/norows.md"; ok "a table with no rows is refused" '[ $? = 3 ]'
printf 'all verified\n' > "$t/prose.md"
ex done "$tbl" --claims "$t/prose.md"; ok "prose without the table is refused" '[ $? = 3 ] && grep --quiet --fixed-strings "no \"| claim | source | result |\" table" "$t/err"'
ex done "$tbl" --claims "$t/missing.md"; ok "a missing claims file is refused" '[ $? = 3 ] && grep --quiet "not readable" "$t/err"'
claims caps.md '| api answers 200 | curl | UNKNOWN |'
ex done "$tbl" --claims "$t/caps.md"; ok "UNKNOWN in capitals is unknown too" '[ $? = 3 ]'

for bad in '| a | curl | `unknown` |' '| a | curl | **unknown** |' "| a | grep 'x\\|y' | unknown |" '| - | nothing | unknown |' '| a | curl | unknown (not checked) |'; do
  claims w.md "$bad"; ex done "$tbl" --claims "$t/w.md"
  ok "refused: $bad" '[ $? = 3 ] && [ "$(state "$tbl")" = open ]'
done
claims tail.md '| a | curl | 200 |' 'b | | unknown'
ex done "$tbl" --claims "$t/tail.md"; ok "refused: a bad row without a leading pipe" '[ $? = 3 ]'
claims hdr.md '| claim | source | result |'
ex done "$tbl" --claims "$t/hdr.md"; ok "refused: the header repeated is not a row" '[ $? = 3 ]'
for good in $'claim | source | result\n---|---|---\napi 200 | curl | 200' $'| claim | result | source |\n|---|---|---|\n| api 200 | 200 | curl |' \
            $'| # | claim | source | result |\n|---|---|---|---|\n| 1 | api 200 | curl | 200 |' $'| **claim** | **source** | **result** |\n|---|---|---|\n| api 200 | curl | 200 |' \
            $'| claim | source | result\r\n|---|---|---\r\n| api 200 | curl | 200\r' $'| claim | source | result |\n|---|---|---|\n| delta | metrics | -1 |'; do
  n=$((n + 1)); id=$(add --user w7 "$tm 23:4$n" "variant $n"); printf '%s\n' "$good" > "$t/v.md"
  ex done "$id" --claims "$t/v.md"; ok "closes: variant $n of a valid table" '[ $? = 0 ] && [ "$(state "$id")" = done ]'
done
for txt in "purge the user 10:00 cache entries" "a user wants a new cert" "SuperUser asked for the dump"; do
  m=$((m + 1)); id=$(add build "$tm 22:0$m" "$txt"); ex done "$id"
  ok "not a user item: $txt" '[ $? = 0 ]'
done
for txt in "User 9:30 asked for the dump" "User's ask: the dump" "for User: the dump"; do
  k=$((k + 1)); id=$(add build "$tm 21:0$k" "$txt"); ex done "$id"
  ok "a user item: $txt" '[ $? = 3 ]'
done
id=$(add LEAD-OWES-HUMAN "$tm 21:30" "upper-case worker"); ex done "$id"; ok "the owed row matches in any case" '[ $? = 3 ]'
hook=$(add w2 "$tm 20:00" "archive smoke")
again=$(add --user w2 "$tm 20:00" "the archive smoke the user wants")
ok "add --user on the hook's row returns that row" '[ "$again" = "$hook" ]'
ex done "$hook"; ok "and marks it a user item" '[ $? = 3 ]'
ex add w2 20:30 --user "x"; ok "a misplaced --user is refused" '[ $? = 2 ] && grep --quiet "right after add" "$t/err"'

claims good.md '| api answers 200 | curl from the lead 20:58 | 200 MEASURED |' '| the fix is deployed | deploy tool status | synced, sha abc123 |'
ex done "$asked" --claims "$t/good.md"; rc=$?
ok "a full claim table closes it" '[ "$rc" = 0 ] && [ "$(state "$asked")" = done ]'
ex done "$plain" --claims "$t/good.md"; ok "--claims on a closed item is still refused as not open" '[ $? = 2 ]'

auto_user=$(add --user w1 "$tm 23:57" "the user wants the w1 smoke")
auto_plain=$(add w1 "$tm 23:56" "a w1 result")
sleep 1
printf '{"kind": "msg", "body": "done"}\n' > "$EXPECT_LOG/1.from-w1.msg"
awk -F'\t' -v OFS='\t' -v a="$auto_user" -v b="$auto_plain" '$1==a || $1==b {$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "check auto-closes a plain item" '[ "$(state "$auto_plain")" = auto-done ]'
ok "check never auto-closes a user item" '[ "$(state "$auto_user")" = mailed ]'
ok "its overdue mail says to close it with --claims" 'grep "OVERDUE $auto_user" "$t/sent" | grep --quiet -- "--claims"'

smoke=$(add w2 "$tm 19:00" "v2.0.3 install smoke per lane result")
ex done "$smoke"; rc=$?
ok "an install-smoke item without --claims is refused, exit 3" '[ "$rc" = 3 ] && [ "$(state "$smoke")" = open ]'
ok "the refusal names the verdict script" 'grep --quiet "smoke-verdict.sh 2.0.3" "$t/err"'
EXPECT_VERDICT_CMD=my-verdict ex done "$smoke"
ok "the verdict script name is config" 'grep --quiet "my-verdict 2.0.3" "$t/err"'
printf 'all lanes green\n' > "$t/sv-prose.md"
ex done "$smoke" --claims "$t/sv-prose.md"; ok "prose without the verdict line is refused" '[ $? = 3 ]'
printf 'Install smoke v2.0.2: 9/9 passed\n' > "$t/sv-old.md"
ex done "$smoke" --claims "$t/sv-old.md"; ok "another version's verdict is refused" '[ $? = 3 ]'
printf 'Install smoke v2.0.30: 9/9 passed\n' > "$t/sv-long.md"
ex done "$smoke" --claims "$t/sv-long.md"; ok "a longer version is not this version" '[ $? = 3 ]'
printf 'Install smoke v2x0x3: 9/9 passed\n' > "$t/sv-dots.md"
ex done "$smoke" --claims "$t/sv-dots.md"; ok "the dots in the version are literal" '[ $? = 3 ]'
ex done "$smoke" --claims "$t/sv-none.md"; ok "a missing verdict file is refused" '[ $? = 3 ] && grep --quiet "not readable" "$t/err"'
printf 'Install smoke v2.0.3: 7/9 passed\n- linux: FAIL\n' > "$t/sv-red.md"
ex done "$smoke" --claims "$t/sv-red.md"; ok "a red verdict still closes: the result arrived" '[ $? = 0 ] && [ "$(state "$smoke")" = done ]'
upper=$(add w2 "$tm 19:01" "INSTALL SMOKE V2.0.3 rerun")
ex done "$upper"; ok "an upper-case V is still a version" '[ $? = 3 ] && grep --quiet "smoke-verdict.sh 2.0.3" "$t/err"'
for txt in "release 12 reds: cause" "v2.0.3 build + upload" "install-smoke runner back"; do
  id=$(add w2 "$tm 18:00" "$txt"); ex done "$id"
  ok "no verdict needed: $txt" '[ $? = 0 ]'
done
usersmoke=$(add --user w2 "$tm 17:00" "v2.0.3 Install-Smoke green")
claims sv-table.md '| smoke green | verdict script | 9/9 MEASURED |'
ex done "$usersmoke" --claims "$t/sv-table.md"; ok "a user smoke item needs the verdict line besides the table" '[ $? = 3 ]'
cp "$t/sv-table.md" "$t/sv-both.md"; printf 'Install smoke v2.0.3: 9/9 passed\n' >> "$t/sv-both.md"
ex done "$usersmoke" --claims "$t/sv-both.md"; ok "a user smoke item closes with both" '[ $? = 0 ]'

auto_smoke=$(add w1 "$tm 23:55" "v2.0.3 install-smoke-linux rerun result")
sleep 1
printf '{"kind": "msg", "body": "green"}\n' > "$EXPECT_LOG/2.from-w1.msg"
awk -F'\t' -v OFS='\t' -v a="$auto_smoke" '$1==a {$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "check never auto-closes an install-smoke item" '[ "$(state "$auto_smoke")" = mailed ]'
ok "its overdue mail names the verdict script" 'grep "OVERDUE $auto_smoke" "$t/sent" | grep --quiet "smoke-verdict.sh 2.0.3"'

# Rows were closed on another row's claims file: a file whose name carries an E-id closes only the row with that id.
own=$(add --user w7 "$tm 16:00" "the claims-file id check")
other=E$(( ${own#E} + 1000 ))
claims "claims-${other,,}.md" '| api answers 200 | curl | 200 |'
ex done "$own" --claims "$t/claims-${other,,}.md"; rc=$?
ok "a claims file named for another E-id is refused" '[ "$rc" = 3 ] && [ "$(state "$own")" = open ]'
claims "claims-${own,,}0.md" '| api answers 200 | curl | 200 |'
ex done "$own" --claims "$t/claims-${own,,}0.md"; ok "a longer E-id that starts with this one is another id" '[ $? = 3 ]'
e2e=$(add --user w7 "$tm 16:01" "the e2e run")
claims smoke-e2e.md '| e2e green | ci run 12 | 9/9 |'
ex done "$e2e" --claims "$t/smoke-e2e.md"; ok "e2e in a file name is not an E-id" '[ $? = 0 ]'
claims "claims-${own,,}.md" '| api answers 200 | curl | 200 |'
ex done "$own" --claims "$t/claims-${own,,}.md"; ok "a claims file named for its own E-id closes it" '[ $? = 0 ] && [ "$(state "$own")" = done ]'

# A release dropped on purpose never gets an N/M line: --dropped "<reason>" closes it on the verdict script's
# "not yet published" line for its own version, and keeps the reason in the row.
drop=$(add w2 "$tm 19:02" "v2.0.5 installers not published (install-smoke 5)")
printf '> Install smoke v2.0.5: not tested, not yet published (12 h old)\n' > "$t/sv-unpub.md"
ex done "$drop" --claims "$t/sv-unpub.md"; ok "a not-published line alone does not close it" '[ $? = 3 ] && [ "$(state "$drop")" = open ]'
ex done "$drop" --dropped "" --claims "$t/sv-unpub.md"; ok "--dropped needs a reason" '[ $? = 2 ] && [ "$(state "$drop")" = open ]'
printf '> Install smoke v2.0.4: not tested, not yet published (2 h old)\n' > "$t/sv-unpub-old.md"
ex done "$drop" --dropped "skipped on purpose" --claims "$t/sv-unpub-old.md"; ok "another version's not-published line is refused" '[ $? = 3 ] && [ "$(state "$drop")" = open ]'
ex done "$drop" --dropped "skipped on purpose" --claims "$t/sv-prose.md"; ok "--dropped still needs the verdict line" '[ $? = 3 ] && [ "$(state "$drop")" = open ]'
plain=$(add w2 "$tm 18:01" "release 12 reds: cause")
ex done "$plain" --dropped "nope"; ok "--dropped is only for install-smoke items" '[ $? = 2 ] && [ "$(state "$plain")" = open ]'
cp "$t/sv-unpub.md" "$t/sv-unpub-then-red.md"; printf 'Install smoke v2.0.5: 5/8 passed\n' >> "$t/sv-unpub-then-red.md"
ex done "$drop" --dropped "skipped on purpose" --claims "$t/sv-unpub-then-red.md"; ok "a release with a real result is not dropped" '[ $? = 3 ] && [ "$(state "$drop")" = open ]'
esc=$(add w2 "$tm 19:03" "v2.0.5 install smoke rerun")
ex done "$esc" --dropped 'C:\new\tpath' --claims "$t/sv-unpub.md"
ok "a backslash in the reason is kept as typed" 'grep --quiet --fixed-strings "[dropped: C:\new\tpath]" "$EXPECT_FILE" && [ "$(awk -F"\t" "NF != 5 && NF != 7 && NF != 8" "$EXPECT_FILE" | wc --lines)" = 0 ]'
ex done "$drop" --dropped "skipped on purpose, v2.0.6 replaces it" --claims "$t/sv-unpub.md"
ok "--dropped with the not-published line closes it" '[ $? = 0 ] && [ "$(state "$drop")" = done ]'
ok "the reason stays in the row" 'grep --quiet --fixed-strings "[dropped: skipped on purpose, v2.0.6 replaces it]" "$EXPECT_FILE"'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
