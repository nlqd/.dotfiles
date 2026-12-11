#!/usr/bin/env bash
# expect-ack.test.sh: a row owed to the user that came from the user's own message ("User asked HH:MM: ...", filed by
# the ask hook) closes only with --answer (the line goes on the board, already done, owned by the user) or --no-reply.
# Why: answers printed in the coordinator's chat scrolled away unseen; an ack item on the user's list was one more
# thing to clear, so the answer is filed done. Temp ledger, a stub board in a temp dir, stub bus.
# Run: bash tests/expect-ack.test.sh   (EXPECT_SCRIPT=<path> tests another copy)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${EXPECT_SCRIPT:-$here/../.claude/skills/agent-circle/scripts/expect.sh}
[ -f "$script" ] || { echo "no such script: $script (set EXPECT_SCRIPT)"; exit 1; }
script=$(realpath "$script")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
cd "$t" || exit 1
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
unset EXPECT_BOARD_DEFAULT EXPECT_ROSTER EXPECT_PARK_DIR EXPECT_OFF_ROSTER AGENT_CIRCLE_ROSTER AGENT_CIRCLE_SECRETARY BOARD_STUB_MODE
mkdir "$t/circle" "$t/log"
export AGENT_CIRCLE_DIR=$t/circle CLAUDE_BUS_ROOT=$t/busroot CLAUDE_BUS=$t/bus AGENT_CIRCLE_COORDINATOR=lead AGENT_CIRCLE_USER_INBOX=human
export EXPECT_FILE=$t/expects.tsv EXPECT_BUS=$t/bus EXPECT_LOG=$t/log EXPECT_BOARD=$t/b/board
: > "$t/sent"
d=1; until [ "$(date --date="+$d day" +%u)" -le 5 ]; do d=$((d + 1)); done
tm=$(date --date="+$d day" +%m-%d)
pass=0 fail=0 n=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
ex() { bash "$script" "$@" >"$t/out" 2>"$t/err" </dev/null; }
state() { awk -F'\t' -v id="$1" '$1==id{print $5}' "$EXPECT_FILE"; }
items() { cat "$t/b/items.jsonl" 2>/dev/null; }
acks() { items | jq --raw-output --slurp 'map(select(.state == "needs_ack") | .owner + ":" + .text) | join("|")'; }
# The newest answer filed for the user, as state:owner:text, and how many items the user owns.
answer() { items | jq --raw-output --slurp 'map(select(.owner == "human")) | last | if . == null then "" else .state + ":" + .owner + ":" + .text end'; }
user_items() { items | jq --slurp 'map(select(.owner == "human")) | length'; }
# done refuses a --claims/--ref file older than its row, so each row gets fresh fixture files.
mkdir "$t/notes" "$t/hm"
# One case runs with HOME=$t/hm; a version-manager shim for python3 may need the real HOME, so use the interpreter.
PATH="$(dirname "$(python3 -I -c 'import sys; print(sys.executable)')"):$PATH"
refs=("$t/notes/r.md" "$t/hm/r.md" "$t/"$'r.md\n## Done')
fresh() { touch "$t/good.md" "${refs[@]}"; }
# A --ref file names its row, so each fixture ref holds the new id.
row() { n=$((n + 1)); local i f; i=$(bash "$script" add --user lead-owes-human "$tm 23:$((10 + n))" "${1:-User asked 21:30: what is X}" 2>/dev/null); fresh; for f in "${refs[@]}"; do echo "$i" > "$f"; done; echo "$i"; }
printf '| claim | source | result |\n|---|---|---|\n| X is Y | probe 21:31 | Y MEASURED |\n' > "$t/good.md"

id=$(row); ex done "$id"; rc=$?
check "a bare done on a message from the user is refused" "3:open" "$rc:$(state "$id")"
check "the refusal names both ways out" yes "$(grep --quiet -- '--answer' "$t/err" && grep --quiet -- '--no-reply' "$t/err" && echo yes || echo no)"
ex done "$id" --claims "$t/good.md"; rc=$?
check "a claim table alone is not an answer" "3:open" "$rc:$(state "$id")"
ex done "$id" --no-reply; rc=$?
check "--no-reply closes it" "0:done" "$rc:$(state "$id")"
check "and puts nothing on the board for the user" 0 "$(user_items)"

id=$(row); ex done "$id" --answer "it is Y" --claims "$t/good.md"; rc=$?
check "--answer with a claim table closes it" "0:done" "$rc:$(state "$id")"
check "the line is on the board, already done, owned by the user" "done:human:Re 21:30 'what is X': it is Y" "$(answer)"
check "nothing waits as an ack item" "" "$(acks)"
check "the closing note says no ack is needed" yes "$(grep --quiet 'no ack needed' "$t/out" && echo yes || echo no)"
check "fresh: no send to the user's inbox (the user is in the chat)" "" "$(cat "$t/sent")"

id=$(row "User asked 09:05: and the long tail of a question that goes on well past fifty characters")
ex done "$id" --answer "done" --ref notes/r.md --claims "$t/good.md"
check "the ask is cut to 20 chars and the ref is kept" "done:human:Re 09:05 'and the long tail of': done [notes/r.md]" "$(answer)"

id=$(row); HOME=$t/hm ex done "$id" --answer "see" --ref "$t/hm/r.md" --claims "$t/good.md"
check "a ref under HOME is written with ~ (it counts toward the line's limit)" "done:human:Re 21:30 'what is X': see [~/r.md]" "$(answer)"

id=$(row "the staging deploy started from that merge"); ex done "$id" --answer "ok" --claims "$t/good.md"
check "a row not written by the ask hook uses its own time and text" yes "$(answer | grep --quiet --extended-regexp "^done:human:Re [0-2][0-9]:[0-5][0-9] 'the staging deploy s': ok$" && echo yes || echo no)"

id=$(row); ex done "$id" --answer "y"; rc=$?
check "--answer still needs the claim table" "3:open" "$rc:$(state "$id")"
ex done "$id" --answer "y" --no-reply --claims "$t/good.md"; rc=$?
check "--answer and --no-reply together are refused" "3:open" "$rc:$(state "$id")"
before=$(user_items)
ex done "$id" --answer "$(printf 'y%.0s' $(seq 1 90))" --claims "$t/good.md"; rc=$?
check "a too-long answer keeps the row open and says why" "2:open:$before:yes" "$rc:$(state "$id"):$(user_items):$(grep --quiet 'Needs-you line is' "$t/err" && echo yes || echo no)"
EXPECT_BOARD=/bin/false ex done "$id" --answer "y" --claims "$t/good.md"; rc=$?
check "a board failure keeps the row open" "2:open" "$rc:$(state "$id")"
AGENT_CIRCLE_USER_INBOX= ex done "$id" --answer "y" --claims "$t/good.md"; rc=$?
check "no user inbox set: --answer exits 2 and says what to set" "2:open:yes" "$rc:$(state "$id"):$(grep --quiet AGENT_CIRCLE_USER_INBOX "$t/err" && echo yes || echo no)"

awk -F'\t' -v OFS='\t' -v id="$id" '$1==id{$6=$6-700} {print}' "$EXPECT_FILE" > "$t/x" && mv "$t/x" "$EXPECT_FILE"
ex done "$id" --answer "late" --claims "$t/good.md"
check "over 10 min after the ask the user's inbox gets it too, with the board id" yes "$(grep --quiet --extended-regexp "^send human lead A[0-9]+ Re 21:30 'what is X': late$" "$t/sent" && echo yes || echo no)"

id=$(row "the staging deploy started from that merge"); ex done "$id" --answer "$(printf 'z%.0s' $(seq 1 50))" --claims "$t/good.md"; rc=$?
check "a 50-char answer to a long ask fits on the board" "0:yes" "$rc:$(answer | grep --quiet 'zzzzzzzzzz' && echo yes || echo no)"
id=$(row); ex done "$id" --answer "   " --claims "$t/good.md"; rc=$?
check "a blank answer is refused" "2:open" "$rc:$(state "$id")"
ex done "$id" --answer "ok" --ref $'r.md\n## Done' --claims "$t/good.md"
check "a newline in --ref cannot start a new line on the board" "done:human:Re 21:30 'what is X': ok [r.md ## Done]" "$(answer)"

# The coordinator's own promise to the user (deadline-hook files it as an owed row too): the claim table still closes
# it, --no-reply never.
promise=$(row "I'll send the user the api check by 21:00"); before=$(user_items)
ex done "$promise" --no-reply; rc=$?
check "--no-reply cannot close the coordinator's own promise" "2:open" "$rc:$(state "$promise")"
ex done "$promise" --answer "y"; rc=$?
check "an answer to a promise still needs the claim table" "3:open" "$rc:$(state "$promise")"
ex done "$promise" --claims "$t/good.md"; rc=$?
check "the claim table alone closes a promise and files nothing for the user" "0:done:$before" "$rc:$(state "$promise"):$(user_items)"

plain=$(bash "$script" add build "$tm 22:00" "a result for the lead" 2>/dev/null)
ex done "$plain" --no-reply; rc=$?
check "--no-reply on a worker row is refused" "2:open" "$rc:$(state "$plain")"
ex done "$plain" --answer "y"; rc=$?
check "--answer on a worker row is refused" "2:open:$before" "$rc:$(state "$plain"):$(user_items)"
ex done "$plain"; check "a worker row still closes bare" 0 "$?"

# The length is checked before anything else and the refusal states the limit. A long ask leaves
# 100 - 14 ("- ack: A1000. ") - 33 ("Re 21:30 '<20 chars>': ") = 53 chars for the answer.
long="the staging deploy started from that merge"
errs() { wc --lines < "$EXPECT_FILE.board-errors" 2>/dev/null || echo 0; }
id=$(row "$long"); before=$(errs); ex done "$id" --answer "$(printf 'w%.0s' $(seq 1 54))" --claims "$t/good.md"; rc=$?
check "a 54-char answer to a long ask is refused and the row stays open" "2:open" "$rc:$(state "$id")"
check "the refusal states the answer length, the room and the board limit" yes "$(grep --quiet 'is 54 chars and this row allows 53' "$t/err" && grep --quiet 'at most 100' "$t/err" && echo yes || echo no)"
check "it is refused before the board is asked" "$before" "$(errs)"
ex done "$id" --answer "$(printf 'w%.0s' $(seq 1 54))"; rc=$?
check "it is refused before the claim table is checked" yes "$(grep --quiet 'allows 53' "$t/err" && echo yes || echo no)"
ex done "$id" --answer "$(printf 'w%.0s' $(seq 1 53))" --claims "$t/good.md"; rc=$?
check "a 53-char answer to the same ask closes it" "0:done" "$rc:$(state "$id")"
id=$(row "$long"); ex done "$id" --answer "$(printf '%.0s→' $(seq 1 53))" --claims "$t/good.md"; rc=$?
check "the length counts characters, not bytes" "0:done" "$rc:$(state "$id")"
id=$(row "$long"); ex done "$id" --answer "short" --ref "notes/$(printf 'r%.0s' $(seq 1 50)).md" --claims "$t/good.md"; rc=$?
check "a long --ref counts too, and the refusal names it" "2:open:yes" "$rc:$(state "$id"):$(grep --quiet -- '--ref path' "$t/err" && echo yes || echo no)"
# Variants of the stub beside it share its items file: one whose limit cannot be read, one with a lower limit.
sed 's/^NEEDS_MAX_CHARS = 100$/NEEDS_MAX_CHARS = int("100")/' "$t/b/board" > "$t/b/board-nolimit"; chmod +x "$t/b/board-nolimit"
EXPECT_BOARD=$t/b/board-nolimit ex done "$id" --answer "$(printf 'w%.0s' $(seq 1 60))" --claims "$t/good.md"; rc=$?
check "a board whose limit cannot be read files the answer, done, not as an ack item" "0:done::yes" "$rc:$(state "$id"):$(acks):$(answer | grep --quiet '^done:human:.*wwwwwwwwww' && echo yes || echo no)"
sed 's/^NEEDS_MAX_CHARS = 100$/NEEDS_MAX_CHARS = 80/' "$t/b/board" > "$t/b/board-80"; chmod +x "$t/b/board-80"
id=$(row "$long")
EXPECT_BOARD=$t/b/board-80 ex done "$id" --answer "$(printf 'w%.0s' $(seq 1 34))" --claims "$t/good.md"; rc=$?
check "the limit comes from the board: at most 80 leaves 33" "2:open:yes" "$rc:$(state "$id"):$(grep --quiet 'is 34 chars and this row allows 33 .*at most 80' "$t/err" && echo yes || echo no)"
mkdir --parents "$t/nopy"; printf '#!/usr/bin/env bash\nexit 1\n' > "$t/nopy/python3"; chmod +x "$t/nopy/python3"
PATH="$t/nopy:$PATH" ex done "$id" --answer "short" --claims "$t/good.md"; rc=$?
check "an answer that cannot be measured keeps the row open and says so" "2:open:yes" "$rc:$(state "$id"):$(grep --quiet 'could not measure' "$t/err" && echo yes || echo no)"
echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
