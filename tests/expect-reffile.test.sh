#!/usr/bin/env bash
# expect-reffile.test.sh: `expect.sh done` refuses a --claims or --ref file that does not exist, or that was last
# changed before the row was opened, unless the file's name holds the row's E-id; a --ref file must also name its row.
# Why: rows were closed on the wrong file several times, each a file left over from earlier work, and once on a fresh
# file written for other work. Temp ledger, stub bus, a stub board. Run: bash tests/expect-reffile.test.sh
# (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'chmod --recursive u+rw "$t"; rm --recursive --force "$t"' EXIT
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
row() { bash "$script" add build "$tm 23:5$1" "a result for the lead $1" 2>/dev/null; }
table() { printf '| claim | source | result |\n|---|---|---|\n| it works | run | ok MEASURED |\n' > "$1"; }
old() { table "$1"; touch --date='-2 hours' "$1"; }
PR=https://github.com/example/repo/pull/1

old "$t/left-over.md"
a=$(row 0)
ex done "$a" --claims "$t/left-over.md"; rc=$?
ok "a --claims file last changed before the row opened is refused, exit 3" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ok "the refusal names the file and says it predates the row" 'grep --quiet "left-over.md" "$t/err" && grep --quiet "before $a" "$t/err"'
ex done "$a" --claims "$t/missing.md"; rc=$?
ok "a --claims file that does not exist is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ok "the refusal says it does not exist" 'grep --quiet "does not exist" "$t/err"'
ex done "$a" --ref "$t/left-over.md"; rc=$?
ok "a --ref file last changed before the row opened is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --ref "$t/missing.md"; rc=$?
ok "a --ref file that does not exist is refused" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --claims "$t/left-over.md" --ref "$PR"; rc=$?
ok "a PR URL in --ref does not excuse an old --claims file" '[ "$rc" = 3 ] && [ "$(state "$a")" = open ]'
ex done "$a" --ref "$PR"; rc=$?
ok "a PR URL in --ref is not a file and closes the row" '[ "$rc" = 0 ] && [ "$(state "$a")" = done ]'

b=$(row 1)
old "$t/notes-$b.md"
ex done "$b" --claims "$t/notes-$b.md"; rc=$?
ok "an old file named for this row closes it" '[ "$rc" = 0 ] && [ "$(state "$b")" = done ]'

c=$(row 2)
table "$t/fresh.md"; echo "for $c" >> "$t/fresh.md"
ex done "$c" --claims "$t/fresh.md" --ref "$t/fresh.md"; rc=$?
ok "a file written after the row opened closes it" '[ "$rc" = 0 ] && [ "$(state "$c")" = done ]'

e=$(row 3)
old "$t/older.md"
ex done "$e" --ref "$t/older.md"; rc=$?
ok "an old --ref is refused even with no --claims" '[ "$rc" = 3 ] && [ "$(state "$e")" = open ]'
ex done "$e"; rc=$?
ok "a plain row with neither flag still closes" '[ "$rc" = 0 ] && [ "$(state "$e")" = done ]'

f=$(bash "$script" add --user w7 "$tm 23:59" "the api check the user asked for" 2>/dev/null)
old "$t/good-table.md"
ex done "$f" --claims "$t/good-table.md"; rc=$?
ok "a user item with a full but old claim table is refused" '[ "$rc" = 3 ] && [ "$(state "$f")" = open ]'
table "$t/good-table.md"
ex done "$f" --claims "$t/good-table.md"; rc=$?
ok "the same table rewritten after the row opened closes it" '[ "$rc" = 0 ] && [ "$(state "$f")" = done ]'

# An old 5-column row has no creation time: the age check has nothing to compare, so only existence holds.
n=$(( $(wc --lines < "$EXPECT_FILE") ))
printf 'E%s\tbuild\t%s\tan old row\topen\n' "$n" "$(date --date="$(date +%Y)-$tm 23:59" +%s)" >> "$EXPECT_FILE"
ex done "E$n" --claims "$t/left-over.md"; rc=$?
ok "a row with no creation time takes an old file" '[ "$rc" = 0 ] && [ "$(state "E$n")" = done ]'

g=$(row 4)
mkdir "$t/dir-$g"
ex done "$g" --claims "$t/dir-$g"; rc=$?
ok "a directory is not a file, even named for the row" '[ "$rc" = 3 ] && [ "$(state "$g")" = open ]'

# Two-digit ids from here, so a shorter id (E2 for E21) exists to be confused with. Own minutes: add merges one
# worker's rows due the same minute.
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do bash "$script" add build "$tm 23:$((20 + i))" "filler $i" >/dev/null 2>&1; done
x=$(row 5)
[ "${#x}" -ge 3 ] || { echo "FAIL setup: $x is not a two-digit id"; fail=$((fail+1)); }
table "$t/notes-${x}0.md"
ex done "$x" --ref "$t/notes-${x}0.md"; rc=$?
ok "a new --ref named for another row (${x}0, not $x) is refused" '[ "$rc" = 3 ] && [ "$(state "$x")" = open ] && grep --quiet "named for ${x}0" "$t/err"'
old "$t/notes-${x:1:-1}.md"
ex done "$x" --claims "$t/notes-${x:1:-1}.md" --ref "$PR"; rc=$?
ok "an old file named for a shorter id (E${x:1:-1}) is not named for $x" '[ "$rc" = 3 ] && [ "$(state "$x")" = open ]'
old "$t/target.md"; ln --symbolic "$t/target.md" "$t/link.md"
ex done "$x" --claims "$t/link.md"; rc=$?
ok "a new symlink to an old file is judged by the file" '[ "$rc" = 3 ] && [ "$(state "$x")" = open ]'
( cd "$t" && bash "$script" done "$x" --claims nowhere.md >/dev/null 2>"$t/err" ); rc=$?
ok "a relative path that is not found names the directory it was looked up in" '[ "$rc" = 3 ] && grep --quiet --fixed-strings "relative to $t" "$t/err"'

# A refused close must not file the answer on the board first (a late check would post, then refuse).
printf '#!/usr/bin/env bash\necho "$*" >> %s/board-calls\necho A1\n' "$t" > "$t/board" && chmod +x "$t/board"
q=$(EXPECT_BOARD=$t/board bash "$script" add --user lead-owes-human "$tm 23:59" "User asked 21:30: what is X" 2>/dev/null)
EXPECT_BOARD=$t/board ex done "$q" --answer "it is Y" --claims "$t/left-over.md"; rc=$?
ok "an answer with an old claim table is refused and nothing goes on the board for the user" '[ "$rc" = 3 ] && [ "$(state "$q")" = open ] && ! grep --quiet -- "--owner human" "$t/board-calls"'
table "$t/answer.md"
EXPECT_BOARD=$t/board ex done "$q" --answer "it is Y" --claims "$t/answer.md"; rc=$?
ok "the same answer with a fresh table closes it and files it once" '[ "$rc" = 0 ] && [ "$(grep --count -- "--owner human" "$t/board-calls")" = 1 ]'

r=$(row 6)
table "$t/install.md"
ex done "$r" --ref "$t/install.md"; rc=$?
ok "a fresh --ref that does not mention the row is refused, exit 3" '[ "$rc" = 3 ] && [ "$(state "$r")" = open ]'
ok "the refusal names the row and says how to fix it" 'grep --quiet "does not mention $r" "$t/err" && grep --quiet "name $r in the file" "$t/err"'
ok "the refusal gives one fix, not a second 'write another file' task" '! grep --quiet "Write the file for this row" "$t/err"'
echo "evidence for ${r}0 and E${r:1}9" >> "$t/install.md"
ex done "$r" --ref "$t/install.md"; rc=$?
ok "a longer id that starts with the row id does not count as a mention" '[ "$rc" = 3 ] && [ "$(state "$r")" = open ]'
echo "closes $r: the evidence" >> "$t/install.md"
ex done "$r" --ref "$t/install.md"; rc=$?
ok "the same file once its text names the row closes it" '[ "$rc" = 0 ] && [ "$(state "$r")" = done ]'
s2=$(row 7)
table "$t/report-$s2.md"
ex done "$s2" --ref "$t/report-$s2.md"; rc=$?
ok "a --ref named for the row needs no mention in the text" '[ "$rc" = 0 ] && [ "$(state "$s2")" = done ]'
u=$(row 8)
table "$t/plain.md"
ex done "$u" --claims "$t/plain.md"; rc=$?
ok "a --claims file need not mention the row (only --ref is checked)" '[ "$rc" = 0 ] && [ "$(state "$u")" = done ]'
v=$(row 9)
table "$t/locked.md"; echo "for $v" >> "$t/locked.md"; chmod 000 "$t/locked.md"
ex done "$v" --ref "$t/locked.md"; rc=$?
if [ -r "$t/locked.md" ]; then echo "skip an unreadable --ref (running as root: chmod 000 still reads)"
else ok "an unreadable --ref is refused as unreadable, not as missing the id" '[ "$rc" = 3 ] && grep --quiet "cannot be read" "$t/err" && ! grep --quiet "does not mention" "$t/err"'; fi

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
