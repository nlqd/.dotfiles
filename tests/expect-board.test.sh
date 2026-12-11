#!/usr/bin/env bash
# expect-board.test.sh: every row expect.sh records also lands on the board, and closing the row closes the item.
# Why: tasks handed out over the bus lived only in the ledger and were lost when nobody listed it.
# Side effects are all faked before anything runs: a temp ledger, a stub bus and a stub board in a temp dir. The
# script refuses to start if a seam is outside the temp dir. Run: bash tests/expect-board.test.sh
# (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^ok "\K[^"]+' "$0"; exit 0; }
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
# A stub board CLI: logs each call's argv to calls.log beside it and keeps its items in items.jsonl beside it.
# `new` prints the next A<n>; `set` writes key=value (an empty value removes the key). BOARD_STUB_MODE=fail|hang|slow|
# refuse fakes a broken board. It carries the NEEDS_MAX_CHARS line expect.sh reads, as the real board does.
make_board() {
  mkdir --parents "$1"
  cat > "$1/board" <<'PY'
#!/usr/bin/env python3
import json, os, sys, time
NEEDS_MAX_CHARS = 100
here = os.path.dirname(os.path.realpath(__file__))
with open(os.path.join(here, "calls.log"), "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
mode = os.environ.get("BOARD_STUB_MODE", "")
if mode == "fail":
    sys.exit("board: boom")
if mode == "hang":
    time.sleep(30)
if mode == "slow":
    time.sleep(0.5)
if mode == "refuse":
    sys.exit("board: refused, the line is too long")
path = os.path.join(here, "items.jsonl")
items = [json.loads(line) for line in open(path)] if os.path.exists(path) else []
cmd, args = sys.argv[1], sys.argv[2:]
if cmd == "new":
    item = {"id": f"A{len(items) + 1}"}
    while args:
        a = args.pop(0)
        if a.startswith("--"):
            item[a[2:]] = args.pop(0)
        else:
            item["text"] = a
    items.append(item)
    print(item["id"])
elif cmd == "set":
    item = next(i for i in items if i["id"] == args[0])
    for pair in args[1:]:
        key, _, value = pair.partition("=")
        if value:
            item[key] = value
        else:
            item.pop(key, None)
with open(path, "w") as f:
    f.writelines(json.dumps(i) + "\n" for i in items)
PY
  chmod +x "$1/board"
}
make_board "$t/b"
printf '#!/usr/bin/env bash\necho "$*" >> %s/sent\n' "$t" > "$t/bus" && chmod +x "$t/bus"
unset EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY BOARD_STUB_MODE
mkdir "$t/circle" "$t/log"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_BUS=$t/bus EXPECT_LOG=$t/log EXPECT_BOARD_TIMEOUT=2
# a default that is never a real board: if the default-ledger guard breaks, this stub is what gets called
export EXPECT_BOARD_DEFAULT=$t/default-stub
printf '#!/usr/bin/env bash\necho "$*" >> %s/default.log\necho A900\n' "$t" > "$t/default-stub" && chmod +x "$t/default-stub"
for v in EXPECT_BUS EXPECT_LOG EXPECT_BOARD_DEFAULT AGENT_CIRCLE_DIR; do
  case "${!v}" in "$t"/*) ;; *) echo "refusing: $v is not under the temp dir" >&2; exit 2 ;; esac
done
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
items() { cat "$t/b/items.jsonl" 2>/dev/null; }
field() { items | jq --raw-output --slurp --arg id "$1" --arg k "$2" 'map(select(.id == $id)) | if length == 0 then "<no item>" else (.[0][$k] // "") end'; }
calls() { cat "$t/b/calls.log" 2>/dev/null; }
col7() { awk -F'\t' -v id="$1" '$1==id{print $7}' "$EXPECT_FILE"; }
workday() { local d=$1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done; date --date="+$d day" +%m-%d; }
nwd=$(workday 1)
D="$nwd 23:59"

# --- filed on the board ---
export EXPECT_FILE=$t/a.tsv EXPECT_BOARD=$t/b/board
out=$(bash "$script" add build "$D" "rerun the gates and report why they failed" 2>"$t/err")
ok "add still prints only the id (deadline-hook reads it)" '[ "$out" = E1 ]'
ok "add files one item on the board" '[ "$(items | wc --lines)" -eq 1 ]'
bid=$(col7 E1)
ok "the board id is kept in the ledger's 7th column" '[[ "$bid" =~ ^A[0-9]+$ ]]'
ok "the item text names the task, its E-id and its deadline" '[ "$(field "$bid" text)" = "rerun the gates and report why they failed (E1, due $D)" ]'
ok "state asked" '[ "$(field "$bid" state)" = asked ]'
ok "owner is the worker" '[ "$(field "$bid" owner)" = build ]'
ok "by is the coordinator" '[ "$(field "$bid" by)" = lead ]'
ok "grouped under the bus tasks heading" '[ "$(field "$bid" group)" = "Bus tasks (auto-filed from expect.sh)" ]'
mins=$(field "$bid" recheck_min)
want=$(( ( $(awk -F'\t' '$1=="E1"{print $3}' "$EXPECT_FILE") - $(date +%s) ) / 60 + 1 ))
ok "recheck window ends at the deadline (minutes from now to due, +-1)" '[ "$mins" -ge $((want - 1)) ] && [ "$mins" -le $((want + 1)) ]'
bash "$script" done E1 >/dev/null
ok "expect.sh done moves the item to done" '[ "$(field "$bid" state)" = done ]'
ok "and drops its deadline recheck window back to the default" '[ -z "$(field "$bid" recheck_min)" ]'
ok "with the close as evidence" '[ "$(field "$bid" evidence)" = "expect.sh done E1" ]'
far=$(workday 5)
EXPECT_FILE=$t/due.tsv bash "$script" add build "$far 10:00" "read the WIP metric" >/dev/null 2>"$t/err"
bid=$(awk -F'\t' '$1=="E1"{print $7}' "$t/due.tsv")
ok "a deadline over 48 h out gives the item that due" '[ "$(field "$bid" due | cut --characters=6-16)" = "${far}T10:00" ]'
# tomorrow, marked as worked: on a Friday the next working day is more than 48 h out
mkdir "$t/weekend"; touch "$t/weekend/weekend-ok-$(date --date="+1 day" +%F)"
EXPECT_WEEKEND_OK_DIR=$t/weekend EXPECT_FILE=$t/due2.tsv bash "$script" add build "$(date --date="+1 day" +%m-%d) 23:59" "a near task" >/dev/null 2>"$t/err"
bid2=$(awk -F'\t' '$1=="E1"{print $7}' "$t/due2.tsv")
ok "a deadline within 48 h passes no due (the board's default stands)" '[ -z "$(field "$bid2" due)" ]'
bash "$script" add build "$nwd 23:58" x >/dev/null 2>&1
ok "done still prints closed for the caller" '[ "$(bash "$script" done E2)" = "closed E2" ]'
long=$(printf 'word%.0s ' $(seq 1 60))
bash "$script" add w2 "$D" "$long" >/dev/null 2>&1
ok "a long ask is trimmed so the line stays within 160 chars" 'field "$(col7 E3)" text | grep --quiet "^word" && [ "$(field "$(col7 E3)" text | wc --chars)" -le 161 ]'
ok "and the trimmed line still ends with its E-id and deadline" 'field "$(col7 E3)" text | grep --quiet "(E3, due $D)$"'

# --- auto-close in check: a real message from the worker closes the item too ---
export EXPECT_FILE=$t/b.tsv
bash "$script" add w1 "$D" "two results" >/dev/null 2>&1
bash "$script" add w2 "$D" "acks only" >/dev/null 2>&1
mid=$(col7 E1) rid=$(col7 E2)
sleep 1
printf '{"kind": "msg", "body": "result"}\n' > "$t/log/1.from-w1.msg"
printf '{"kind": "ack", "body": ""}\n' > "$t/log/2.from-w2.msg"
awk -F'\t' -v OFS='\t' 'NR>1{$3=1} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
bash "$script" check
ok "auto-done in check moves its item to done" '[ "$(field "$mid" state)" = done ]'
ok "an overdue ask that was only mailed stays open on the board" '[ "$(field "$rid" state)" = asked ]'

# --- what is not filed ---
export EXPECT_FILE=$t/c.tsv
: > "$t/b/calls.log"
bash "$script" add board "$D" "board new item due 23:59" >/dev/null 2>&1
ok "a row on the board itself (worker board) files nothing" '[ ! -s "$t/b/calls.log" ]'
ok "and its 7th column says so" '[ "$(col7 E1)" = - ]'
export EXPECT_FILE=$t/c2.tsv
bash "$script" add human "$D" "v2.0.0 live, next check by 23:59" >/dev/null 2>&1
ok "a row on the user inbox (news, not a task they owe) files nothing" '[ ! -s "$t/b/calls.log" ] && [ "$(col7 E1)" = - ]'

# --- a script inbox (off-roster name) is no board owner, so the coordinator owns the item ---
printf 'w9\n' > "$t/off-roster"
export EXPECT_OFF_ROSTER=$t/off-roster EXPECT_FILE=$t/c4.tsv
bash "$script" add w9 "$D" "re-check the w9 claims" >/dev/null 2>&1
ok "an off-roster name files its item with the coordinator as owner" 'calls | grep --quiet -- "--owner lead "'
ok "and the item text still names who it is for" 'calls | grep --quiet "(E1, due $D, for w9)"'
export EXPECT_FILE=$t/c5.tsv
: > "$t/b/calls.log"
bash "$script" add build "$D" "a roster lane task" >/dev/null 2>&1
ok "a roster lane keeps its own name as owner" 'calls | grep --quiet -- "--owner build " && ! calls | grep --quiet "for build)"'
unset EXPECT_OFF_ROSTER

# --- the same ask registered twice (hook + manual add, same worker and deadline, seconds apart) is one row ---
export EXPECT_FILE=$t/c3.tsv
: > "$t/b/calls.log"
first=$(bash "$script" add build "$D" "printer settings: draft PRs" 2>/dev/null)
second=$(bash "$script" add build "$D" "NEW TASK: cut the print queue wait" 2>/dev/null); rc=$?
ok "a second add for the same worker and deadline within 2 min returns the first id" '[ "$rc" = 0 ] && [ "$second" = "$first" ]'
ok "and adds no row" '[ "$(tail --lines=+2 "$EXPECT_FILE" | wc --lines)" = 1 ]'
ok "and files no second board item" '[ "$(calls | grep --count "^new ")" = 1 ]'
other=$(bash "$script" add build "$nwd 22:59" "another ask, another deadline" 2>/dev/null)
ok "a different deadline is a new row" '[ "$other" != "$first" ]'
another=$(bash "$script" add w8 "$D" "same deadline, other worker" 2>/dev/null)
ok "a different worker is a new row" '[ "$another" != "$first" ] && [ "$another" != "$other" ]'
bash "$script" done "$first" >/dev/null
again=$(bash "$script" add build "$D" "asked again after it closed" 2>/dev/null)
ok "a closed row is not matched: asking again opens a new one" '[ "$again" != "$first" ]'
awk -F'\t' -v OFS='\t' -v id="$again" '$1==id{$6=$6-121} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
later=$(bash "$script" add build "$D" "same deadline, 2 min later" 2>/dev/null)
ok "an open row older than 2 min is not matched" '[ "$later" != "$again" ]'

# --- a task the board refuses still gets its id, and the writer learns why ---
export EXPECT_FILE=$t/r.tsv
out=$(BOARD_STUB_MODE=refuse bash "$script" add build "$D" "a task the board will not take" 2>"$t/err")
ok "a refused task still prints its id" '[ "$out" = E1 ] && [ "$(col7 E1)" = - ]'
ok "and stderr carries the board's reason" 'grep --quiet "board: refused" "$t/err"'

# --- the board never breaks expect.sh ---
export EXPECT_FILE=$t/d.tsv
out=$(BOARD_STUB_MODE=fail bash "$script" add build "$D" "board down" 2>/dev/null); rc=$?
ok "a failing board: add still exits 0 and prints the id" '[ "$rc" = 0 ] && [ "$out" = E1 ]'
ok "and records no board id" '[ "$(col7 E1)" = - ]'
: > "$t/b/calls.log"
bash "$script" done E1 >/dev/null
ok "done with no board id calls nothing" '[ ! -s "$t/b/calls.log" ]'
start=$(date +%s)
out=$(BOARD_STUB_MODE=hang bash "$script" add build "$nwd 23:58" "board hangs" 2>/dev/null)
ok "a hanging board is cut off by the timeout and add still prints the id" '[ $(( $(date +%s) - start )) -lt 15 ] && [ "$out" = E2 ]'
bash "$script" add build "$nwd 23:57" "board up" >/dev/null 2>&1
bid3=$(col7 E3)
: > "${EXPECT_FILE}.board-errors"
BOARD_STUB_MODE=fail bash "$script" done E3 >"$t/out" 2>/dev/null; rc=$?
ok "a failing board on done: the row still closes" '[ "$rc" = 0 ] && grep --quiet "closed E3" "$t/out" && ! bash "$script" list | grep --quiet "^E3 "'
ok "a board failure on done is logged, never silent" 'grep --quiet "board set $bid3 state=done" "${EXPECT_FILE}.board-errors"'

# --- concurrent adds (the hook and a manual add at once) get distinct ids and rows ---
export EXPECT_FILE=$t/g.tsv
( BOARD_STUB_MODE=slow bash "$script" add build "$D" "first at once" > "$t/id1" 2>/dev/null ) &
( BOARD_STUB_MODE=slow bash "$script" add w8 "$D" "second at once" > "$t/id2" 2>/dev/null ) &
wait
ok "two adds at once get two different ids" '[ -s "$t/id1" ] && [ -s "$t/id2" ] && [ "$(cat "$t/id1")" != "$(cat "$t/id2")" ]'
ok "and two different rows" '[ "$(tail --lines=+2 "$EXPECT_FILE" | cut --fields=1 | sort --unique | wc --lines)" -eq 2 ]'

# --- a row check already auto-closed: a late done must not reopen its (maybe cleaned) item ---
export EXPECT_FILE=$t/h.tsv
printf 'id\tworker\tdue_epoch\twhat\tstate\nE1\tbuild\t1\tlate\tauto-done\t%s\tA500\n' "$(date +%s)" > "$EXPECT_FILE"
: > "$t/b/calls.log"
bash "$script" done E1 >/dev/null 2>&1
ok "done on an auto-done row leaves the board alone" '[ ! -s "$t/b/calls.log" ]'

# --- guard: a non-default ledger with no EXPECT_BOARD never reaches the default board ---
unset EXPECT_BOARD
export EXPECT_FILE=$t/e.tsv
bash "$script" add build "$D" "test ledger" >/dev/null 2>&1
ok "a non-default ledger without EXPECT_BOARD files nothing on the default board" '[ ! -f "$t/default.log" ]'
printf 'build\tcircle:1.1\ttask\tclaude --model sonnet\t-\t-\n' > "$t/roster.tsv"
( unset EXPECT_FILE; AGENT_CIRCLE_ROSTER=$t/roster.tsv AGENT_CIRCLE_STATE=$t/state bash "$script" add build "$D" "default ledger" >/dev/null 2>&1 )
ok "the default ledger (in AGENT_CIRCLE_STATE) files on the default board" 'grep --quiet "^new " "$t/default.log" && [ -s "$t/state/expects.tsv" ]'

# --- old ledgers: 5- and 6-column rows still work ---
export EXPECT_FILE=$t/f.tsv EXPECT_BOARD=$t/b/board
printf 'id\tworker\tdue_epoch\twhat\tstate\nE1\tbuild\t1\told five\topen\nE2\tbuild\t1\told six\topen\t%s\n' "$(date +%s)" > "$EXPECT_FILE"
bash "$script" check
ok "check still mails for old 5- and 6-column rows" '[ "$(grep --count "OVERDUE E[12]: build" "$t/sent")" -eq 2 ]'
: > "$t/b/calls.log"
bash "$script" done E1 >/dev/null
ok "done on an old row works and calls no board" '! bash "$script" list | grep --quiet "^E1 " && [ ! -s "$t/b/calls.log" ]'

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
