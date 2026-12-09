#!/usr/bin/env bash
# promise-hook.test.sh: pins promise-hook.py, the Stop hook that files the lead lane's conditional promises on a board
# and points at the user's unrecorded decisions.
# Why: a lead agent said "I'll close the runners issue once the fix PR is up" and forgot until the user asked.
# Promises live on a board; the hook files them when the lead did not, and (second check) flags a user decision that
# nothing recorded.
# Each case feeds the hook the Stop JSON Claude Code sends, with a transcript fixture built here with jq.
# The board is a stub that records its argv. HOME, cwd, the board and the log are temp; no real board or gh is run.
# Run: bash tests/promise-hook.test.sh                  .claude/hooks/promise-hook.py (HOOKS_DIR overrides the dir)
#      bash tests/promise-hook.test.sh --script FILE    another copy (a no-op stand-in shows every case red)
#      bash tests/promise-hook.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^\s*check "\K[^"]+' "$0"; exit 0; }
script=${HOOKS_DIR:-$here/../.claude/hooks}/promise-hook.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
script=$(realpath "$script")

t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
pass=0 fail=0 got=""
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

# a version-manager shim can break under a temp HOME: put the real interpreter first on PATH
mkdir -p "$t/bin"; ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$t/bin/python3"; export PATH=$t/bin:$PATH
export DBOX_LANE=lead PROMISE_HOOK_LEAD=lead HOME=$t/fakehome
unset PROMISE_BOARD_NAME
mkdir -p "$t/fakehome" "$t/cwd" "$t/log"; cd "$t/cwd"
export PROMISE_HOOK_LOG=$t/log/promise-hook.log
export PROMISE_REPOS="acme/runners, acme/app acme/tools"
# the board: a stub that records its argv, writes the items file like a real board, and can fail or hang on demand
export PROMISE_ITEMS=$t/items.jsonl PROMISE_BOARD=$t/board PROMISE_BOARD_TIMEOUT=1
export PROMISE_SHOW=1   # the lines are only PRINTED with this; the tests below read the lines, the silence tests unset it
cat > "$t/board" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
[ -n "${STUB_FAIL:-}" ] && { echo "board: boom" >&2; exit 1; }
[ -n "${STUB_SLOW:-}" ] && sleep 10
if [ "$1" = new ]; then
  n=$(grep -c '^new ' "$STUB_CALLS"); id="A$((899 + n))"
  jq --compact-output --null-input --arg id "$id" --arg text "$2" --arg now "${STUB_NOW:-$(date --iso-8601=seconds)}" \
    '{id:$id,text:$text,state:"blocked",owner:"lead",created:$now,updated:$now}' >> "$PROMISE_ITEMS"
  echo "$id"
fi
STUB
chmod +x "$t/board"; export STUB_CALLS=$t/board.calls; : > "$STUB_CALLS"

# --- helpers ---
hook() {
  [ -n "${KEEP_BOARD:-}" ] || { : > "$STUB_CALLS"; rm -f "$PROMISE_ITEMS"; }
  out=$(printf '%s' "$1" | python3 -I "$script" 2>"$t/err"); rc=$?
  return 0
}
msg() { jq --raw-output '.systemMessage // empty' <<<"$out" 2>/dev/null; }
nl() { msg | grep -c .; }
has() { grep -c -F -- "$1" <<<"$(msg)"; }

# transcript entries, one JSON line each
u() { jq --compact-output --null-input --arg s "$1" '{type:"user",message:{content:$s}}'; }
utext() { jq --compact-output --null-input --arg s "$1" '{type:"user",message:{content:[{type:"text",text:$s}]}}'; }
ures() { jq --compact-output --null-input '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"t1",content:"ok"}]}}'; }
atext() { jq --compact-output --null-input --arg s "$1" '{type:"assistant",message:{content:[{type:"text",text:$s}]}}'; }
abash() { jq --compact-output --null-input --arg c "$1" '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{command:$c}}]}}'; }
afile() { jq --compact-output --null-input --arg n "$1" --arg p "$2" '{type:"assistant",message:{content:[{type:"tool_use",name:$n,input:{file_path:$p,content:"x"}}]}}'; }
fixture() { printf '%s\n' "$@" > "$t/tr.jsonl"; }
go() { hook "$(jq --null-input --arg m "$1" --arg p "$t/tr.jsonl" '{hook_event_name:"Stop",transcript_path:$p,last_assistant_message:$m}')"; }
# a quiet user turn, then the lead's reply
say() { fixture "$(u 'what is the status of the runners')" "$(atext "$1")"; go "$1"; }
# a turn where the user asks, the lead runs a command, then replies
after_cmd() { fixture "$(u 'what is the status of the runners')" "$(abash "$1")" "$(ures)" "$(atext "$2")"; go "$2"; }

line() { printf 'promise-board: filed %s for "%s" (auto, group auto-filed). Claim it: board set %s owner=<who> waiting_on=<who>' "${2:-A900}" "$1" "${2:-A900}"; }
probe_calls() { grep -c -F -- "set A900 group=auto-filed probe={\"type\":\"gh_pr\",\"repo\":\"$1\",\"number\":$2}" "$STUB_CALLS"; }
new_calls() { grep -c '^new ' "$STUB_CALLS"; }
dline() { printf 'decision-board: the user decided: "%s". Record it so it survives (board new '"'"'<text>'"'"' --state info --owner lead, or a memory file).' "$1"; }

# --- the promise-board line ---
real="I'll close runners#12 once w1's PR is up."
say "$real"
check "the real sentence prints the promise-board line" "$(line "$real")" "$(msg)"
check "the real sentence prints one line only" 1 "$(nl)"
check "the real sentence has no probe (the condition names no PR)" 0 "$(grep -c 'probe=' "$STUB_CALLS")"
check "the hook exits 0" 0 "$rc"
say "I'll merge it after #1234 is green."
check "a bare #N with no repo named: the line, and the repo is never guessed" "$(line "I'll merge it after #1234 is green.")" "$(msg)"
say "I'll cut the tag after acme/app#40 merges."
check "owner/repo#N in the condition probes that repo" "$(line "I'll cut the tag after acme/app#40 merges.")" "$(msg)"
say "I'll cut the tag after tools#40 merges."
check "a bare repo name listed in PROMISE_REPOS gets its owner" 1 "$(probe_calls acme/tools 40)"
say "I'll close runners#12 once #34 lands."
check "a bare #N borrows the repo named earlier in the sentence" "$(line "I'll close runners#12 once #34 lands.")" "$(msg)"
say "I'll cut the tag once nosuchrepo#34 lands."
check "an unknown bare repo name gives the line without a probe" "$(line "I'll cut the tag once nosuchrepo#34 lands.")" "$(msg)"
say "I'll merge app#40 once the fix finishes."
check "a PR named only in the action clause gives no probe" "$(line "I'll merge app#40 once the fix finishes.")" "$(msg)"
say "Once the fix PR lands, I'll close runners#12."
check "condition-first form fires" 1 "$(has 'promise-board: filed A900 for "Once the fix PR lands')"
say "Once acme/runners#9 lands, I'll close app#12."
check "condition-first form probes the condition's PR, not the action's" 1 "$(probe_calls acme/runners 9)"
say "I will close the old issue as soon as w1 ships."
check "'I will ... as soon as' fires" 1 "$(nl)"
say "I'm going to close the old issue when the fix ships."
check "'I'm going to ... when' fires" 1 "$(nl)"
say "We will cut the tag the moment the fix ships."
check "'we will ... the moment' fires" 1 "$(nl)"
say "I’ll close the old issue after the fix ships."
check "a curly apostrophe still fires" 1 "$(nl)"
say "Done with the sweep. I'll close runners#12 once w1's PR is up. Next topic is disk."
check "one promise inside a longer reply gives one line" 1 "$(nl)"
long="I'll close the old issue and archive every related ticket and mail the whole team a long summary once w1 ships the final fix for it."
say "$long"
quoted=$(msg | sed --regexp-extended 's/^promise-board: filed A900 for "(.*)" \(auto, group auto-filed\).*/\1/')
check "a long sentence is clipped to 100 chars" 100 "${#quoted}"
check "a clipped sentence ends with three dots" "..." "${quoted: -3}"

# --- several promises, cap ---
say "Two things. I'll close runners#12 once w1's PR is up. I'll mail the user after the nightly finishes."
check "two promises give two lines" 2 "$(nl)"
check "two promises give no '+N more'" 0 "$(has 'more')"
body=""; for i in 1 2 3 4 5; do body="$body I'll ship batch $i once review $i lands."; done; say "$body"
check "the cap prints 3 promise lines plus one overflow line" 4 "$(nl)"
check "the cap says how many more" 1 "$(has '+2 more')"
check "the cap keeps the first promises" "1|0" "$(has 'batch 1 once')|$(has 'batch 4 once')"
body=""; for i in 1 2 3; do body="$body I'll ship batch $i once review $i lands."; done; say "$body"
check "exactly 3 promises give 3 lines and no overflow" "3|0" "$(nl)|$(has 'more')"

# --- the board command in this turn silences it ---
b1="board new 'close runners#12' --state blocked --owner w1"
after_cmd "$b1" "$real"
check "a board new in the turn: silent" "" "$(msg)"
after_cmd "board set A9 waiting_on=w1" "$real"
check "a board set in the turn: silent" "" "$(msg)"
after_cmd "python3 /opt/board/board new 'x' --state blocked --owner w1" "$real"
check "a path-prefixed board new: silent" "" "$(msg)"
after_cmd "cd /opt/board && ./board set A9 waiting_on=w1" "$real"
check "board set after cd and &&: silent" "" "$(msg)"
after_cmd 'echo "now run board new foo"' "$real"
check "a quoted board new in an echo still fires" 1 "$(nl)"
after_cmd "echo 'then board set A9'" "$real"
check "a single-quoted board set still fires" 1 "$(nl)"
after_cmd "ls # board new later" "$real"
check "a commented board new still fires" 1 "$(nl)"
after_cmd "board list" "$real"
check "board list is not a board write: still fires" 1 "$(nl)"
after_cmd "board" "$real"
check "bare board is not a board write: still fires" 1 "$(nl)"
after_cmd "ls /opt/my-board new" "$real"
check "a directory named like the board is not the command: still fires" 1 "$(nl)"
PROMISE_BOARD_NAME=tasks after_cmd "tasks new 'x'" "$real"
check "PROMISE_BOARD_NAME sets the command word that counts" "" "$(msg)"
PROMISE_BOARD_NAME=tasks after_cmd "board new 'x'" "$real"
check "with PROMISE_BOARD_NAME set, the stub's own name no longer counts" 1 "$(nl)"
fixture "$(u 'what is the status of the runners')" "$(abash "$b1")" "$(ures)" "$(abash ls)" "$(ures)" "$(atext "$real")"; go "$real"
check "a tool_result-only user entry mid-turn does not reset the turn" "" "$(msg)"
fixture "$(u 'what is the status of the runners')" "$(abash "$b1")" "$(ures)" "$(atext done)" "$(u 'and the next thing please')" "$(atext "$real")"; go "$real"
check "a new string user message resets the turn: an earlier board call no longer counts" 1 "$(nl)"
fixture "$(u 'what is the status of the runners')" "$(abash "$b1")" "$(ures)" "$(atext done)" "$(utext 'and the next thing please')" "$(atext "$real")"; go "$real"
check "a user text block also resets the turn" 1 "$(nl)"
fixture "$(u 'what is the status of the runners')" "$(atext "$real")"; go "$real"
check "no board command anywhere: fires" 1 "$(nl)"

# --- not promises ---
say "w1 will open it once CI is green."
check "someone else's promise is silent" "" "$(msg)"
say "If the nightly passes, I'll close runners#12 once w1's PR is up."
check "if-hypothetical (condition first) is silent" "" "$(msg)"
say "I'll close runners#12 once w1's PR is up, if CI allows."
check "if-hypothetical (if trailing) is silent" "" "$(msg)"
say "Do you want me to say I'll close runners#12 once w1's PR is up?"
check "a question is silent" "" "$(msg)"
say 'He wrote "I will close it once w1 ships the fix" in the thread yesterday.'
check "quoted text is silent" "" "$(msg)"
say "I'll mail the report once CI is green, due 17:00."
check "a 'due HH:MM' deadline sentence is left to deadline-hook" "" "$(msg)"
say "I'll mail the report once CI is green by 17:00."
check "a 'by HH:MM' deadline sentence is left to deadline-hook" "" "$(msg)"
say "I'll go once done."
check "a sentence under 5 words is silent" "" "$(msg)"
say "$(printf 'Here is the plan:\n```\nI will close the old issue once w1 ships it\n```\nThat is all.')"
check "a code block is silent" "" "$(msg)"
say "I'll close the old issue right away."
check "an unconditional promise (done this turn, no deferral) is silent" "" "$(msg)"
say "Nothing owed here, just a status note."
check "no promise: silent" "" "$(msg)"

# --- lane gate, config gate, garbage, missing transcript, other events ---
DBOX_LANE=w2 say "$real"
check "DBOX_LANE other than the lead: silent" "|0" "$out|$rc"
check "DBOX_LANE other than the lead: nothing filed" 0 "$(new_calls)"
fixture "$(u 'what is the status of the runners')" "$(atext "$real")"
payload=$(jq --null-input --arg m "$real" --arg p "$t/tr.jsonl" '{hook_event_name:"Stop",transcript_path:$p,last_assistant_message:$m}')
out=$(printf '%s' "$payload" | env -u DBOX_LANE python3 -I "$script" 2>/dev/null); rc=$?
check "DBOX_LANE unset: silent" "|0" "$out|$rc"
: > "$STUB_CALLS"; out=$(printf '%s' "$payload" | env -u PROMISE_HOOK_LEAD python3 -I "$script" 2>/dev/null); rc=$?
check "PROMISE_HOOK_LEAD unset: silent, nothing filed" "|0|0" "$out|$rc|$(new_calls)"
: > "$STUB_CALLS"; out=$(printf '%s' "$payload" | env -u PROMISE_BOARD python3 -I "$script" 2>/dev/null); rc=$?
check "PROMISE_BOARD unset: silent" "|0" "$out|$rc"
hook "this is not json {"
check "garbage stdin exits 0 and prints nothing" "0|" "$rc|$out"
hook ""
check "empty stdin exits 0 and prints nothing" "0|" "$rc|$out"
hook "$(jq --null-input --arg m "$real" '{hook_event_name:"Stop",transcript_path:"/nonexistent/none.jsonl",last_assistant_message:$m}')"
check "a missing transcript exits 0 and prints nothing" "0|" "$rc|$out"
hook "$(jq --null-input --arg m "$real" '{hook_event_name:"Stop",last_assistant_message:$m}')"
check "no transcript_path exits 0 and prints nothing" "0|" "$rc|$out"
fixture "$(u 'what is the status of the runners')" "$(atext 'Earlier chatter.')" "$(atext "$real")"
hook "$(jq --null-input --arg p "$t/tr.jsonl" '{hook_event_name:"Stop",transcript_path:$p}')"
check "the last assistant text is read from the transcript when the payload has no message" 1 "$(nl)"
fixture "$(u 'what is the status of the runners')" "$(atext "$real")"
hook "$(jq --null-input --arg m "$real" --arg p "$t/tr.jsonl" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"ls"},transcript_path:$p,last_assistant_message:$m}')"
check "a non-Stop event is ignored" "0|" "$rc|$out"
# a long session's transcript: only its tail is read, and the turn at its end still counts
python3 -I -c 'import json,sys
pad = json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":"x" * 1000}]}})
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type":"user","message":{"content":"an old turn"}}) + "\n")
    f.write((pad + "\n") * 9000)
    f.write(json.dumps({"type":"user","message":{"content":"what is the status"}}) + "\n")
    f.write(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"board new x"}}]}}) + "\n")
' "$t/tr.jsonl"
check "the long transcript fixture is over 8 MiB" yes "$([ "$(stat --format=%s "$t/tr.jsonl")" -gt 8388608 ] && echo yes || echo no)"
go "$real"
check "a transcript over 8 MiB: the board call in the turn at its tail still silences it" "0|" "$rc|$(msg)"

# --- second check: the user's decisions ---
dec="From now on we dont need the weekly sweep summary posted in the channel."
dturn() { fixture "$(u "$1")" "$(atext 'ok, noted')"; go 'ok, noted'; }
dturn "$dec"
check "a decision with no record prints the decision-board line" "$(dline "$dec")" "$(msg)"
check "the decision line is one line" 1 "$(nl)"
fixture "$(u "$dec")" "$(abash "board new 'drop the sweep summary' --state info --owner lead")" "$(ures)" "$(atext done)"; go done
check "a decision with a board new in the turn: silent" "" "$(msg)"
fixture "$(u "$dec")" "$(abash "board set A9 state=info")" "$(ures)" "$(atext done)"; go done
check "a decision with a board set in the turn: silent" "" "$(msg)"
fixture "$(u "$dec")" "$(afile Write /u/.claude/projects/p/memory/x.md)" "$(ures)" "$(atext done)"; go done
check "a decision with a Write to /memory/x.md: silent" "" "$(msg)"
fixture "$(u "$dec")" "$(afile Edit /u/.claude/projects/p/memory/MEMORY.md)" "$(ures)" "$(atext done)"; go done
check "a decision with an Edit of a /memory/ file: silent" "" "$(msg)"
fixture "$(u "$dec")" "$(afile Write /u/notes/x.md)" "$(ures)" "$(atext done)"; go done
check "a decision with a Write outside /memory/ still fires" 1 "$(nl)"
fixture "$(u "$dec")" "$(abash 'echo "board new x"')" "$(ures)" "$(atext done)"; go done
check "a decision with only a quoted board mention still fires" 1 "$(nl)"
fixture "$(u "$dec")" "$(abash ls)" "$(ures)" "$(abash ls)" "$(ures)" "$(atext done)"; go done
check "tool_result entries do not hide the user's message from the check" 1 "$(nl)"
dturn "yes go"
check "a short user message is silent" "" "$(msg)"
dturn "we dont need it"
check "a decision phrase in fewer than 8 words is silent" "" "$(msg)"
dturn "please look at the runners and tell me the status now"
check "8 words with no decision phrase is silent" "" "$(msg)"
dturn "FROM NOW ON the lead posts the digest only once a day please"
check "the decision phrase match is case-insensitive" 1 "$(nl)"
for phrase in "we dont need" "dont need" "do not need" "not needed" "from now on" "i decided" "decision" "instead of" "stop doing" "forget" "drop the" "only apply" "is the goal" "must always" "never again"; do
  dturn "so here is my word on the matter: $phrase the old way of working"
  got=$got$(nl)
done
check "every decision phrase fires" 111111111111111 "$got"
for pre in "<task-notification>" "<system-reminder>" "[SYSTEM NOTIFICATION]" "UserPromptSubmit hook" "<command-name>"; do
  dturn "$pre from now on we dont need the weekly sweep summary posted in the channel"
  check "an automated user message starting with '$pre' is never the user" "" "$(msg)"
done
fixture "$(utext "$dec")" "$(atext 'ok, noted')"; go 'ok, noted'
check "a user text-block message is not the user's string message: silent" "" "$(msg)"
fixture "$(u "$dec")" "$(atext 'ok, noted')" "$(u 'yes go')" "$(atext 'on it')"; go 'on it'
check "only the last real user message counts: an earlier decision is silent" "" "$(msg)"
fixture "$(u "$dec")" "$(atext 'ok, noted')" "$(u '<task-notification>done</task-notification>')" "$(atext 'on it')"; go 'on it'
check "an automated notice after the decision hides it (it is the last real message)" "" "$(msg)"
longdec="From now on we dont need the weekly sweep summary posted in the channel nor the monthly digest nor the quarterly recap of anything at all."
dturn "$longdec"
dq=$(msg | sed --regexp-extended 's/^decision-board: the user decided: "(.*)"\. Record it.*/\1/')
check "a long decision is clipped to 100 chars" 100 "${#dq}"
fixture "$(u "$dec")" "$(atext "$real")"; go "$real"
check "a decision and a promise with no record give two lines" 2 "$(nl)"
check "the promise line comes first, the decision line last" "promise-board|decision-board" "$(msg | head --lines=1 | cut --characters=1-13)|$(msg | tail --lines=1 | cut --characters=1-14)"
fixture "$(u "$dec")" "$(abash "board new 'x' --state blocked --owner w1")" "$(ures)" "$(atext "$real")"; go "$real"
check "one board new silences both checks" "" "$(msg)"
DBOX_LANE=w2 dturn "$dec"
check "the decision check is also lead-only" "" "$out"

# --- containment ---
check "nothing was written to HOME or cwd (the log went to its seam)" 0 "$(find "$t/fakehome" "$t/cwd" -mindepth 1 | wc -l)"

# --- promise-hook.log: a fire line per check that fires; a follow-up line at the next Stop says if that turn ran board new/set ---
LOG=$t/log/promise-hook.log
lg() { cat "$LOG" 2>/dev/null; }
ts_re='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}	'
quiet_text="all quiet, nothing to promise here today"
P1="I'll merge it after #1234 is green."
P2="I'll close app#12 once w1 finishes."
decide() { fixture "$(u "$1")" "$(atext "$2")"; go "$2"; }
DECISION="we dont need the shard step anymore, drop it from the plan please"

rm -f "$LOG"; say "$P1"
check "a promise-board fire appends one fire line" "1|fire|promise-board" "$(lg | wc -l)|$(lg | cut -f2)|$(lg | cut -f3)"
check "the log line starts with a timestamp" 1 "$(lg | grep -cE "$ts_re")"
rm -f "$LOG"; say "$quiet_text"
check "no fire, no log line" 0 "$(lg | wc -l)"
rm -f "$LOG"; decide "$DECISION" "ok"
check "a decision-board fire is logged with its own check name" "1|fire|decision-board" "$(lg | wc -l)|$(lg | cut -f2)|$(lg | cut -f3)"
rm -f "$LOG"; say "$P1"; after_cmd "board new 'merge 1234' --state blocked --owner lead" "recorded."
check "next turn WITH board new: a follow-up line says yes" "fire,followup,|promise-board|next_board=yes" "$(lg | cut -f2 | tr '\n' ,)|$(lg | tail -1 | cut -f3)|$(lg | tail -1 | cut -f4)"
rm -f "$LOG"; say "$P1"; after_cmd "board set A9 state=done" "recorded."
check "next turn WITH board set: yes" "next_board=yes" "$(lg | tail -1 | cut -f4)"
rm -f "$LOG"; say "$P1"; after_cmd "ls" "done."
check "next turn WITHOUT the board: a follow-up line says no" "next_board=no" "$(lg | tail -1 | cut -f4)"
check "the follow-up line starts with a timestamp" 2 "$(lg | grep -cE "$ts_re")"
say "$quiet_text"
check "a follow-up is written once, a third Stop adds nothing" 2 "$(lg | wc -l)"
rm -f "$LOG"; fixture "$(u "$DECISION")" "$(atext "$P1")"; go "$P1"
check "two checks at one Stop: two fire lines" "fire,fire,|decision-board,promise-board" "$(lg | cut -f2 | tr '\n' ,)|$(lg | cut -f3 | sort | tr '\n' ,| sed 's/,$//')"
after_cmd "ls" "done."
check "the next Stop answers both: two follow-ups, both no" "followup,followup,|2" "$(lg | tail -2 | cut -f2 | tr '\n' ,)|$(lg | tail -2 | grep -c 'next_board=no')"
rm -f "$LOG"; say "$P1 $P2"
check "two promise sentences in one reply: one fire line per filed sentence" "2|promise-board" "$(lg | wc -l)|$(lg | cut -f3 | sort -u)"
rm -f "$LOG"; say "$P1"; say "$P2"
check "an earlier fire is answered before the new fire is logged" "fire,followup,fire," "$(lg | cut -f2 | tr '\n' ,)"
rm -f "$LOG"; PROMISE_HOOK_LOG="$t/no-such-dir/x.log" say "$P1"
check "an unwritable log never fails the session: exit 0 and the line still prints" "0|1" "$rc|$(nl)"
rm -f "$LOG"; DBOX_LANE=w2 say "$P1"
check "a lane other than the lead writes no log" 0 "$(lg | wc -l)"
rm -f "$LOG"

# --- autofile: the hook files the item itself ---
S1="I'll close runners#12 once w1's PR is up."
hash_of() { python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("h",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.sentence_hash(sys.argv[2]))' "$script" "$1"; }
rm -f "$LOG"; say "$S1"
check "autofile: exactly one board new" 1 "$(new_calls)"
check "autofile: the text is 'auto: <sentence> [ph:hash]'" 1 "$(grep -c -F -- "new auto: $S1 [ph:" "$STUB_CALLS")"
check "autofile: state blocked, owner the lead, created by promise-hook" 1 "$(grep -c -F -- '--state blocked --owner lead --by promise-hook' "$STUB_CALLS")"
check "autofile: the group auto-filed is set on the new id" 1 "$(grep -c -F -- 'set A900 group=auto-filed' "$STUB_CALLS")"
check "autofile: the item is not internal (an internal item stays invisible after it is claimed)" 0 "$(grep -c -F -- '--internal' "$STUB_CALLS")"
check "autofile: the printed line names the item id and how to claim it" "$(line "$S1" A900)" "$(msg)"
check "autofile: the fire line carries id and sentence" "fire	promise-board	A900	$S1" "$(lg | head -1 | cut -f2-5)"
rm -f "$LOG"; say "$S1"; KEEP_BOARD=1 say "$S1"
check "idempotent: the same sentence again files nothing and prints nothing" "1|" "$(new_calls)|$(msg)"
check "idempotent: the second sighting is logged as exists with the id" "exists	promise-board	A900" "$(lg | grep -v followup | tail -1 | cut -f2-4)"
check "the hash itself ignores case and spacing" "$(hash_of "i'll close x once y")" "$(hash_of "I'LL  Close   X once  Y")"
say "$S1"; KEEP_BOARD=1 say "I'LL close   runners#12 once w1's PR is up."
check "idempotent: case and spacing do not make a new item" 1 "$(new_calls)"
say "$S1"; KEEP_BOARD=1 say "I'll close runners#13 once w1's PR is up."
check "a different sentence is a different item with its own hash" "2|2" "$(new_calls)|$(grep -o 'ph:[0-9a-f]*' "$STUB_CALLS" | sort -u | wc -l)"
h=$(hash_of "$S1"); : > "$STUB_CALLS"
jq --compact-output --null-input --arg t "auto: x [ph:$h]" '{id:"A5",text:$t,state:"done",created:"2020-01-01T10:00:00+00:00"}' > "$PROMISE_ITEMS"
KEEP_BOARD=1 say "$S1"
check "idempotent only for 24 h: an old item with the same hash does not block a new one" 1 "$(new_calls)"
: > "$STUB_CALLS"; jq --compact-output --null-input --arg t "auto: x [ph:$h]" --arg now "$(date --iso-8601=seconds)" '{id:"A5",text:$t,state:"done",created:$now}' > "$PROMISE_ITEMS"
KEEP_BOARD=1 say "$S1"
check "idempotent: a recent item with the same hash blocks it even when it is already done" 0 "$(new_calls)"
rm -f "$LOG"; STUB_FAIL=1 say "$S1"
check "the board failing: exit 0, nothing printed, an error line with the sentence" "0||1" "$rc|$(msg)|$(lg | grep -c "	error	promise-board	-	.* | $S1")"
rm -f "$LOG"; STUB_SLOW=1 say "$S1"
check "the board hanging: the hook gives up at the timeout, exit 0, an error line" "0||1" "$rc|$(msg)|$(lg | grep -c '	error	')"
rm -f "$LOG"; PROMISE_BOARD=/nonexistent/board say "$S1"
check "the board missing: exit 0, nothing printed, an error line" "0||1" "$rc|$(msg)|$(lg | grep -c '	error	')"
PROMISE_ITEMS="$t/no/such/items.jsonl" say "$S1"
check "an unreadable items file still files (the duplicate check is skipped, not the filing)" 1 "$(new_calls)"
say "I'll run \$(touch $t/pwned) \"quoted\" once the build finishes."
check "the sentence reaches the board as one literal argument, no shell" "1|no" "$(grep -c -F -- 'new auto: I'"'"'ll run $(touch' "$STUB_CALLS")|$([ -e "$t/pwned" ] && echo yes || echo no)"
long="I'll close the long running tracking story once the very long named dependency, which keeps going on and on without any end, finally lands."
say "$long"
len=$(grep '^new ' "$STUB_CALLS" | sed 's/^new auto: //; s/ \[ph:.*//' | awk '{print length($0)}')
check "the sentence in the item is clipped to about 100 characters" yes "$([ "$len" -le 103 ] && echo yes || echo "no:$len")"
say "I'll cut the tag after acme/app#40 merges."
check "a PR in the condition: the probe is set on the new item" 1 "$(probe_calls acme/app 40)"
say "I'll merge it after #1234 is green."
check "a bare #N: no probe (the repo is never guessed)" 0 "$(grep -c 'probe=' "$STUB_CALLS")"
say "I'll cut the tag once nosuchrepo#34 lands."
check "an unknown bare repo name: no probe" 0 "$(grep -c 'probe=' "$STUB_CALLS")"
PROMISE_REPOS= say "I'll cut the tag after tools#40 merges."
check "PROMISE_REPOS unset: a bare repo name gets no probe" 0 "$(grep -c 'probe=' "$STUB_CALLS")"
say "I'll close runners#12 once #34 lands."
check "a bare #N borrows the repo named earlier: the probe is set" 1 "$(probe_calls acme/runners 34)"
five="I'll close app#12 once w1 finishes. Also I'll cut the tag after #40 merges. And I'll ping the reviewer once it lands. Then I'll rerun the suite later. Finally I'll mail the user tomorrow."
fixture "$(u 'what is the status')" "$(atext "$five")"; go "$five"
check "the cap: three items are filed, the rest is counted in one '+N more' line" "3|3|1" "$(new_calls)|$(grep -c 'filed A90' <<<"$(msg)")|$(grep -c -F '+2 more' <<<"$(msg)")"
# the whole Stop is bounded: three hanging board calls must not hold the session for 3 x the timeout
three="I'll fix a once CI finishes today. I'll fix b once CI finishes today. I'll fix c once CI finishes today."
fixture "$(u 'what is the status')" "$(atext "$three")"
SECONDS=0; STUB_SLOW=1 PROMISE_BOARD_TIMEOUT=2 PROMISE_TIME_BUDGET=2 go "$three"
check "a hanging board holds the Stop for at most the time budget (not 3 timeouts)" "0|yes" "$rc|$([ "$SECONDS" -le 4 ] && echo yes || echo "no:${SECONDS}s")"
# precision: a state verb after I'll is not a promise; a deferral word is one
say "When it's done I'll know whether it clears most of them."
check "'I'll know' is not a promise" 0 "$(new_calls)"
say "I'll see the results once CI finishes today."
check "'I'll see' is not a promise" 0 "$(new_calls)"
say "I'll fix the flaky gate once CI finishes today."
check "'I'll fix' is a promise" 1 "$(new_calls)"
say "I'll rerun the whole suite tomorrow."
check "a bare deferral (tomorrow) is a promise" 1 "$(new_calls)"
say "I'll rerun the whole suite later."
check "a bare deferral (later) is a promise" 1 "$(new_calls)"
say "I'll rerun the whole suite now."
check "'now' is not a deferral" 0 "$(new_calls)"
say "I'll rerun the whole suite in the morning."
check "a bare deferral (in the morning) is a promise" 1 "$(new_calls)"
# the model files it itself: nothing is filed, the log says so
rm -f "$LOG"; after_cmd "board new 'merge 1234' --state blocked --owner lead" "$S1"
check "the lead filed it this turn: the hook files nothing" 0 "$(new_calls)"
check "the lead filed it this turn: the log says ok with the sentence" "ok	promise-board	-	$S1" "$(lg | head -1 | cut -f2-5)"
rm -f "$LOG"; DBOX_LANE=w2 say "$S1"
check "a lane other than the lead never calls the board" 0 "$(new_calls)"
rm -f "$LOG"

# --- silent by default (a Stop hook's message is drawn in the user's transcript): the work and the log stay ---
rm -f "$LOG"; PROMISE_SHOW= say "$S1"
check "silent by default: nothing printed" "0|" "$rc|$(msg)"
check "silent by default: the item is still filed" 1 "$(new_calls)"
check "silent by default: the fire row is still logged" "fire	promise-board	A900" "$(lg | head -1 | cut -f2-4)"
fixture "$(u "$DECISION")" "$(atext "ok")"; PROMISE_SHOW= go "ok"
check "silent by default: the decision check prints nothing either" "" "$(msg)"
check "silent by default: the decision check is still logged" "fire	decision-board" "$(lg | tail -1 | cut -f2,3)"
rm -f "$LOG"; PROMISE_SHOW=0 say "$S1"
check "PROMISE_SHOW=0 is silent too (only 1 prints)" "" "$(msg)"
rm -f "$LOG"; PROMISE_SHOW=1 say "$S1"
check "PROMISE_SHOW=1 prints the line (debugging)" "$(line "$S1" A900)" "$(msg)"
rm -f "$LOG"

# --- the default log path lives under HOME (temp here), never anywhere else ---
mkdir --parents "$t/fakehome/.cache/claude-bus"; PROMISE_HOOK_LOG= say "$P1"
check "PROMISE_HOOK_LOG unset: the log goes to ~/.cache/claude-bus/promise-hook.log" 1 "$(grep -c 'fire	promise-board' "$t/fakehome/.cache/claude-bus/promise-hook.log" 2>/dev/null)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
