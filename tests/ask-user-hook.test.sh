#!/usr/bin/env bash
# ask-user-hook.test.sh: pins ask-user-hook.py, the UserPromptSubmit hook that turns each user prompt in the
# coordinating lane into a tracker row due in 2 h.
# Why: a user's question was answered in chat only, never reached the board, and nothing could see it was dropped.
# The tracker and the redactor are stubs in a temp dir; the state file is a temp file.
# Run: bash tests/ask-user-hook.test.sh                  .claude/hooks/ask-user-hook.py
#      bash tests/ask-user-hook.test.sh --script FILE    another copy
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${ASK_USER_HOOK_SCRIPT:-$here/../.claude/hooks/ask-user-hook.py}
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory) || exit 1; trap 'rm --recursive --force "$t"' EXIT
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\n' "$t" > "$t/tracker"; chmod +x "$t/tracker"
printf '#!/usr/bin/env bash\nsed --regexp-extended "s/hunter2|xoxb-[A-Za-z0-9-]+/[REDACTED]/g"\n' > "$t/redact.py"; chmod +x "$t/redact.py"
export ASK_USER_LANE=lead ASK_USER_TRACKER="$t/tracker add --owner lead" ASK_USER_STATE=$t/last ASK_USER_NOW="2026-11-02 11:50"
cat > "$t/log-error.sh" <<'EOF'
#!/usr/bin/env bash
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
EOF
chmod +x "$t/log-error.sh"
export LOG_ERROR_LEDGER=$t/errors.tsv
unset ASK_USER_REDACT ASK_USER_LOG_ERROR ASK_USER_SURFACE
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() {  # feed <prompt>: runs the hook in the lead lane; sets rc, out, rows
  : > "$t/calls"; rm --force "$t/last"
  out=$(jq --null-input --arg p "$1" '{hook_event_name:"UserPromptSubmit",prompt:$p}' | DBOX_LANE=${LANE-lead} python3 -I "$script" 2>/dev/null); rc=$?
  rows=$(wc --lines < "$t/calls")
}
row() { feed "$2"; check "row: $1" "0 1" "$rc $rows"; }
none() { feed "$2"; check "no row: $1" "0 0" "$rc $rows"; }

row "an ask with no question mark" "btw i asked about the backup thing last week... still dont see it..."
row "an ask with a spaced question mark" "weekly summary where ? its not on the board"
row "an instruction" "fix the build so we can ship"
row "a nudge with a why" "go on, why stop there"
row "done? is a question" "done?"
none "ok" "ok"
none "a short ack with punctuation" "Yes, thanks!"
none "thank you" "thank you"
none "lgtm" "lgtm"
none "done for X is a report" "done for the release PR"
none "a slash command" "/compact"
none "a task notification" $'<task-notification>\n<task-id>b1</task-id>\n</task-notification>'
none "a system notification" "[SYSTEM NOTIFICATION - NOT USER INPUT] This is an automated background-task event"
none "a bracket-tagged typer" "[self-poke] lead: drain your inbox"
none "the bus wake nudge" "bus wake: undrained mail, run: claude-bus drain lead"
none "monitor-check" "monitor-check: you have no bus watch running, so you will miss mail."
none "the undrained-mail nudge" "lead: you have 4 bus messages undrained since 16:47 and your bus watch did not wake you."
none "a resume nudge" "Resumed after a host restart: run claude-bus init lead"
none "the restart nudge" "You were just restarted. Run claude-bus init lead"
none "the unpark nudge" "Unparked, good morning. Start the Monitor tool"
none "a harness command tag" "<command-name>/compact</command-name>"
none "a local command output tag" "<local-command-stdout>Compacted</local-command-stdout>"
none "the compact continuation" "This session is being continued from a previous conversation that ran out of context."
none "an interrupt marker" "[Request interrupted by user for tool use]"
LANE=worker none "another lane" "fix the build so we can ship"
LANE= none "a host session" "fix the build so we can ship"
ASK_USER_LANE= none "ASK_USER_LANE unset: nothing is tracked" "fix the build so we can ship"
ASK_USER_TRACKER= none "ASK_USER_TRACKER unset: nothing is tracked" "fix the build so we can ship"
check "and it prints nothing" "" "$out"

feed "fix the build so we can ship"
check "prints nothing (stdout reaches the lane)" "" "$out"
check "due 2 h out, the tracker's own arguments first" "add --owner lead 13:50 User asked 11:50: fix the build so we can ship" "$(cat "$t/calls")"
feed $'fix\t it\nnow'
check "tabs, newlines and runs of spaces become one space" "add --owner lead 13:50 User asked 11:50: fix it now" "$(cat "$t/calls")"
feed "the password is hunter2, rotate it"
check "the text goes through the redactor" "add --owner lead 13:50 User asked 11:50: the password is [REDACTED], rotate it" "$(cat "$t/calls")"
feed "$(printf 'x%.0s' {1..80}) token xox""b-1234-$(printf 'A%.0s' {1..20})LEAK1"
check "a token near the 100-char cut is redacted whole, not cut in half" "0" "$(grep --count --extended-regexp 'xoxb|LEAK1' "$t/calls")"
feed "$(printf 'y%.0s' {1..150})"
check "the ask text is cut to 100 chars" "100" "$(sed 's/.*User asked 11:50: //' "$t/calls" | tr --delete '\n' | wc --chars)"
ASK_USER_NOW="2026-11-02 23:10" feed "check tmr"
check "after 22:00 the due is tomorrow's date" "add --owner lead 11-03 01:10 User asked 23:10: check tmr" "$(cat "$t/calls")"
ASK_USER_NOW="2026-11-06 22:30" feed "fix it before monday"
check "a due on the weekend moves to Monday 09:00" "add --owner lead 11-09 09:00 User asked 22:30: fix it before monday" "$(cat "$t/calls")"

: > "$t/calls"; rm --force "$t/last"
for p in "first ask" "second ask" "third ask"; do jq --null-input --arg p "$p" '{prompt:$p}' | DBOX_LANE=lead python3 -I "$script"; done
check "asks in one minute get their own due minutes (a tracker may merge a shared one)" "13:50 13:51 13:52" "$(awk '{print $4}' "$t/calls" | paste --serial --delimiters=' ')"

ASK_USER_REDACT=$t/missing-redact feed "fix it now"
check "a missing redactor files no row" "0 0" "$rc $rows"
check "and tells the lane, as hook JSON on one line" "no row" "$(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --only-matching 'no row')"
printf '#!/usr/bin/env bash\necho "tracker: ledger is locked" >&2; exit 2\n' > "$t/tracker"
feed "fix it now"
check "a tracker failure still lets the prompt through" "0" "$rc"
check "and tells the lane, as hook JSON on one line" "no row" "$(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --only-matching 'no row')"
check "and the message carries the tracker's reason" "1" "$(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --count 'ledger is locked')"

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\n' "$t" > "$t/tracker"

# A tracker that files the row but says something on stderr: ASK_USER_SURFACE picks what reaches the lane.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\necho "item 7: is not on the board: needs a sign-off" >&2\n' "$t" > "$t/tracker"
ASK_USER_SURFACE='is not on the board' feed "install the sensor tools on the build host?"
check "a surfaced tracker line reaches the lane" "1 1" "$rows $(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --count 'is not on the board')"
feed "install the sensor tools on the build host?"
check "with ASK_USER_SURFACE unset, nothing is passed on" "1 " "$rows $out"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\n' "$t" > "$t/tracker"

# A prompt that reads as a correction also files one ledger row, fix PENDING, so a later review sees it.
export ASK_USER_LOG_ERROR=$t/log-error.sh
corr() {  # corr <prompt>: rows in the temp ledger after one prompt (header excluded)
  rm --force "$t/errors.tsv"; feed "$1"
  ledger=$( [ -f "$t/errors.tsv" ] && tail --lines=+2 "$t/errors.tsv" | wc --lines || echo 0)
}
correction() { corr "$2"; check "correction row: $1" "0 1 1" "$rc $rows $ledger"; }
plain() { corr "$2"; check "no correction row: $1" "0 0" "$rc $ledger"; }
correction "i thought" "but i thought we shiped the retry-on-timeout thing"
correction "really?" "really? i thought 2.1 is on all hosts"
correction "check old notes" "check old notes. we solved it in the other repo before"
correction "why still open" "hmm... for the stale branches, why are they still open?"
correction "no no no" "2. no no no that is not the plan"
correction "remind u, past 100 chars" "lets first pin the version per what we agreed, then rerun the benchmark on the same machines and the same inputs. remind u the limit = 2 on box"
correction "why X has to" "deploy step: why bob has to run the script? cant we run?"
correction "i told u" "i told u not to retry it blindly"
correction "upper case" "I THOUGHT we did that"
plain "a plain question" "where is the dashboard login?"
plain "a why question" "why do we need a second cache?"
plain "a go-ahead" "1234 go ahead"
plain "a phrase inside a word (also slow)" "the build is also slow on arm, add a note"
correction "really? alone" "really? that took all day"
LANE=worker corr "i thought we did that"; check "no correction row: another lane" "0 0" "$rc $ledger"
ASK_USER_LOG_ERROR= corr "i thought we did that"; check "no correction row: ASK_USER_LOG_ERROR unset" "0 1 0" "$rc $rows $ledger"
corr "really? i thought 2.1 is on host-b"
check "the row: who the lane, comms, quote, fix PENDING" "lead comms yes PENDING" "$(tail --lines=1 "$t/errors.tsv" | awk --field-separator='\t' '{print $2, $3, ($4 ~ /^User correction 11:50: really\? i thought 2\.1 is on host-b/ ? "yes" : "no"), substr($5, 1, 7)}')"
check "the lane hears the row and what to log" "yes" "$(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --quiet 'correction.*log-error.sh lead' && echo yes || echo no)"
corr "i thought we did that, the password is hunter2"
check "the quote is redacted" "no" "$(grep --quiet 'hunter2' "$t/errors.tsv" && echo yes || echo no)"
ASK_USER_LOG_ERROR=/bin/false corr "i thought we did that"
check "the ledger writer fails: the tracker row is still filed, the lane is told" "0 1 yes" "$rc $rows $(jq --raw-output '.systemMessage' <<<"$out" 2>/dev/null | grep --quiet 'no ledger row' && echo yes || echo no)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
