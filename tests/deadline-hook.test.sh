#!/usr/bin/env bash
# deadline-hook.test.sh: pins deadline-hook.py, the Claude Code hook that turns deadlines in the lead lane's messages
# into tracker lines (expect.sh add).
# Why: deadlines written into bus messages are forgotten; few of them ever reach the tracker by hand. Each case feeds
# the hook the JSON Claude Code would send.
# expect.sh is a STUB on EXPECT_SH (logs its arguments, '|'-separated). Nothing here touches a live bus, tracker or
# hook state: CLAUDE_BUS_ROOT, TRACKER_DIR and TRACKER_HOME are temp. The lead lane is "lead", the human "human",
# the sequence reviewer "reviewer".
# Run: bash tests/deadline-hook.test.sh                  .claude/hooks/deadline-hook.py (HOOKS_DIR overrides the dir)
#      bash tests/deadline-hook.test.sh --script FILE    another copy (a no-op stand-in shows every case red)
#      bash tests/deadline-hook.test.sh --list           the case names
#      REAL_EXPECT_SH=/path/to/expect.sh bash tests/deadline-hook.test.sh   also runs a real tracker on a temp file
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^\s*check "\K[^"]+' "$0"; exit 0; }
script=${HOOKS_DIR:-$here/../.claude/hooks}/deadline-hook.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

cat > "$t/expect.sh" <<'STUB'
#!/usr/bin/env bash
# stub: add prints the next E-id (E101...); done prints "closed <id>"; a deadline of 10-01 08:00 is "already past"
[ "$1" = list ] && { cat "$FIX/list" 2>/dev/null; exit 0; }
printf '%s|' "$@" >> "$FIX/calls"; echo >> "$FIX/calls"
case "$1" in
add) [ "$3" = "10-01 08:00" ] && { echo "expect: deadline 10-01 08:00 is already past" >&2; exit 2; }
     echo "E$(( $(grep -c '^add|' "$FIX/calls") + 100 ))" ;;
done) [ -f "$FIX/human" ] && { echo "expect: $2 is owed to the human and stays open: no --claims file." >&2; exit 3; }
      echo "closed $2" ;;
esac
STUB
export TRACKER_NOW=$(date --date="today 08:00" +%s) CLAUDE_BUS_ROOT=$t/bus DBOX_LANE=lead FIX=$t EXPECT_SH=$t/expect.sh \
  TRACKER_DIR=$t/state TRACKER_HOME=$t/fakehome DEADLINE_HOOK_LEAD=lead DEADLINE_HOOK_HUMAN=human DEADLINE_HOOK_REVIEWER=reviewer
unset TRACKER_SENDER
mkdir -p "$t/fakehome"

reset() { : > "$t/calls"; rm --recursive --force "$t/state"; }
hook() { out=$(printf '%s' "$1" | python3 -I "$script" 2>"$t/err"); rc=$?; }
ctx() { jq --raw-output '.hookSpecificOutput.additionalContext // .systemMessage // empty' <<<"$out" 2>/dev/null; }
calls() { cat "$t/calls"; }
nadd() { grep -c '^add|' "$t/calls"; }
bash_ev() { jq --null-input --arg c "$1" --arg r "${2:-}" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$r}}'; }
send_ev() {  # send_ev <text> [peer] [from]
  bash_ev "bash ~/.claude/skills/claude-bus/claude-bus send ${2:-worker} ${3:-lead} \"$1\"" "sent 1792590072-111 -> ${2:-worker}"; }
drain_ev() {  # drain_ev <kind> <ref> <from> <body>
  bash_ev "bash ~/.claude/skills/claude-bus/claude-bus drain lead" "$(printf '===== 1792590999-222 [%s] ref:%s from %s =====\n%s\n===== end =====\n' "$1" "$2" "$3" "$4")"; }
register_one() { reset; hook "$(send_ev "build the thing, due 17:00" worker)"; }   # leaves E101 open, keyed to message 1792590072-111

# --- every deadline form registers, with the deadline expect.sh takes ---
for pair in "do the thing, due 17:00|17:00" "do the thing by 17:00|17:00" "Due 10-22 12:00 please|10-22 12:00" \
            "ship it by 10-22 12:00|10-22 12:00" "report by 17:00|17:00" "deadline 17:00|17:00" "fix it BY 9:30|09:30" \
            "keep watching until 18:00|18:00" "mail me before 16:00|16:00" "UNTIL 10-23 09:00|10-23 09:00"; do
  msg=${pair%|*}; want=${pair##*|}
  reset; hook "$(send_ev "$msg")"
  check "form '$msg' registers $want" "add|worker|$want|" "$(calls | head -1 | cut -d'|' -f1-3)|"
done
reset; hook "$(send_ev "build the thing, due 17:00")"
check "registered line names the E-id, peer and deadline" "E101 registered: worker due 17:00" "$(ctx)"
check "what is the first 60 chars of the ask" "build the thing, due 17:00" "$(calls | head -1 | cut -d'|' -f4)"
reset; hook "$(send_ev "$(printf 'x%.0s' {1..100}) due 17:00")"
check "a long ask is cut to 60 chars" 60 "$(calls | head -1 | cut -d'|' -f4 | tr -d '\n' | wc -c)"
reset; hook "$(send_ev "context sent 10-21 16:25, work from 09:00, ship it by 17:00")"
check "several times: the one after a by/due word wins" "17:00" "$(calls | head -1 | cut -d'|' -f3)"
reset; hook "$(send_ev "header 10-21 16:25. Due 10-22 12:00")"
check "a header date+time without a due word is ignored" "10-22 12:00" "$(calls | head -1 | cut -d'|' -f3)"
reset; hook "$(send_ev "the build is done by now, see 16:25")"
check "a time with no due/by word right before it registers nothing" 0 "$(nadd)"

# --- who sends ---
reset; hook "$(send_ev "build it by 17:00" worker w2)"
check "a send from someone other than the lead is not tracked" 0 "$(nadd)"
reset; hook "$(send_ev "v1.2.3 is live; next check by 17:00" human)"
check "a send to the human is news, not a task the human owes: not tracked" 0 "$(nadd)"
reset; hook "$(send_ev "build it by 17:00" humanx)"
check "a peer whose name only starts with the human's is still tracked" 1 "$(nadd)"
reset; DEADLINE_HOOK_HUMAN= hook "$(send_ev "build it by 17:00" human)"
check "DEADLINE_HOOK_HUMAN unset: no peer is exempt" 1 "$(nadd)"
reset; hook "$(bash_ev "claude-bus dispatch worker lead \"fix it by 17:00\"" "1792590072-333")"
check "dispatch from the lead registers" "add|worker|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
reset; hook "$(bash_ev "claude-bus send worker lead 'build it' && echo 'by 03:00'" "sent 1-2 -> worker")"
check "text after && is not part of the message" 0 "$(nadd)"
reset; hook "$(bash_ev "claude-bus send worker lead \"line one
please measure it, line two. due 18:00\"" "sent 1-2 -> worker")"
check "a quoted multi-line message is read whole" "add|worker|18:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"

# --- same message twice, a past deadline ---
reset; hook "$(send_ev "build it by 17:00")"; hook "$(send_ev "build it by 17:00")"
check "the same ask sent twice registers once" 1 "$(nadd)"
reset; hook "$(send_ev "build it by 10-01 08:00")"
check "a deadline expect.sh refuses is reported, not swallowed" "not registered: worker due 10-01 08:00: expect: deadline 10-01 08:00 is already past" "$(ctx)"

# --- nudge ---
reset; hook "$(send_ev "please measure the cold-cache time")"
check "an ask with no deadline gets the nudge" "no deadline found: add one? (expect.sh add worker HH:MM ...)" "$(ctx)"
for quiet in "ack" "FYI the build is done" "ok thanks" "lunch is at noon" "done, merged"; do
  reset; hook "$(send_ev "$quiet")"
  check "no nudge for '$quiet'" "" "$(ctx)"
done
reset; hook "$(bash_ev "claude-bus reply worker lead 1792-5 done \"please check the report\"" "replied 1792-5 -> worker")"
check "a reply is never nudged" "" "$(ctx)"
reset; hook "$(send_ev "please measure the cold-cache time")"; hook "$(send_ev "please measure the cold-cache time")"
check "the nudge for one text speaks once" "" "$(ctx)"
reset; hook "$(send_ev "build it by 17:00")"
check "a registered ask is not also nudged" "E101 registered: worker due 17:00" "$(ctx)"

# --- send-path reads the file ---
reset; printf 'the task\nPlease diagnose it. Due 10-22 12:00\n' > "$t/fakehome/brief.md"
hook "$(bash_ev "claude-bus send-path worker lead ~/brief.md 'brief for you'" "sent 1792-9 -> worker")"
check "send-path reads the file for the deadline" "add|worker|10-22 12:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
reset; hook "$(bash_ev "claude-bus send-path worker lead ~/missing.md 'by 17:00 please'" "sent 1792-9 -> worker")"
check "send-path with a missing file still reads the note" "add|worker|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"

# --- other channels ---
reset; hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Agent",tool_input:{description:"probe cache",prompt:"Measure the miss rate. Report by 17:00."},tool_response:{}}')"
check "an Agent prompt registers under its description" "add|probe cache|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
reset; hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Agent",tool_input:{description:"probe cache",prompt:"Measure the miss rate."},tool_response:{}}')"
check "an Agent prompt with an ask and no deadline is nudged" "no deadline found: add one? (expect.sh add probe cache HH:MM ...)" "$(ctx)"
reset; hook "$(bash_ev "tmux send-keys -t claude:w3 'fix the lint, due 15:30' Enter")"
check "tmux send-keys into a worker pane registers under the pane" "add|claude:w3|15:30|" "$(calls | head -1 | cut -d'|' -f1-3)|"
# A row owned by a tool rather than a lane has no reader to answer it, so it only goes overdue.
reset; hook "$(bash_ev "tracker stories update 123 --note 'due 10-23 10:00'")"
check "another CLI's command with a deadline registers nothing" "" "$(calls)"
reset; hook "$(send_ev "the board gate refuses state=executing on a seq item now, report by 17:20" w2)"
check "a send that names a tool registers its peer only" "add|w2|17:20 " "$(calls | cut -d'|' -f1-3 | tr '\n' ' ')"

# --- Stop: the lead's own promises ---
stop_ev() { jq --null-input --arg m "$1" '{hook_event_name:"Stop",last_assistant_message:$m}'; }
reset; hook "$(stop_ev "Merged. I'll mail the report by 17:00.")"
check "a promise with a time is a commitment" "add|lead-owes-human|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
check "the Stop hook speaks through systemMessage" "E101 registered: lead-owes-human due 17:00" "$(jq --raw-output '.systemMessage // empty' <<<"$out")"
reset; DEADLINE_HOOK_HUMAN= hook "$(stop_ev "Merged. I'll mail the report by 17:00.")"
check "DEADLINE_HOOK_HUMAN unset: the promise is owed to 'user'" "add|lead-owes-user|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
reset; hook "$(stop_ev "The build is green. Reports are due by 17:00 for the whole team.")"
check "a sentence with a time but no promise is not a commitment" 0 "$(nadd)"
reset; hook "$(stop_ev "I'll do that after the release.")"
check "a promise with no time registers nothing" 0 "$(nadd)"
reset; transcript=$t/tr.jsonl
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"I will send the diff by 18:00."}]}}' > "$transcript"
hook "$(jq --null-input --arg p "$transcript" '{hook_event_name:"Stop",transcript_path:$p}')"
check "without last_assistant_message the transcript's last reply is read" "add|lead-owes-human|18:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"

# --- auto-close from the drain output ---
register_one; hook "$(drain_ev done 1792590072-111 worker "all finished")"
check "a done reply with the ref closes the E-id" "closed E101" "$(ctx)"
register_one; hook "$(drain_ev path 1792590072-111 worker "[path] /x/report.md")"
check "a path message with the ref closes it" "closed E101" "$(ctx)"
register_one; hook "$(drain_ev msg 1792590072-111 worker "the report is ready")"
check "a message saying ready closes it" "closed E101" "$(ctx)"
register_one; hook "$(drain_ev msg 1792590072-111 worker "PR merged")"
check "a message saying merged closes it" "closed E101" "$(ctx)"
register_one; hook "$(drain_ev ack 1792590072-111 worker "")"
check "a plain ack does NOT close it" "" "$(ctx)"
register_one; hook "$(drain_ev ack 1792590072-111 worker "done")"
check "an ack kind never closes, whatever the text" "" "$(ctx)"
register_one; hook "$(drain_ev msg 1792590072-111 worker "still working on it")"
check "a progress message does not close it" "" "$(ctx)"
register_one; hook "$(drain_ev done 1792590072-111 someone-else "done")"
check "a done from a different peer does not close it" "" "$(ctx)"
register_one; hook "$(drain_ev done 9999999999-999 worker "done")"
check "a done for an unknown ref closes nothing" "" "$(ctx)"
register_one; hook "$(bash_ev "bash ~/.claude/skills/claude-bus/claude-bus wait lead" "$(printf '===== 1-2 [done] ref:1792590072-111 from worker =====\ndone\n===== end =====\n')")"
check "only a drain command is read for closes" "" "$(ctx)"
register_one; hook "$(drain_ev done 1792590072-111 worker "done")"; hook "$(drain_ev done 1792590072-111 worker "done")"
check "closing the same E-id twice calls done twice at most once per drain (no crash)" 0 "$rc"
register_one; touch "$t/human"; hook "$(drain_ev done 1792590072-111 worker "all finished")"; rm -f "$t/human"
check "an item the tracker keeps open says why" "not closed E101: expect: E101 is owed to the human and stays open: no --claims file." "$(ctx)"

# --- PR merged or closed closes the item that names it ---
reset; hook "$(send_ev "get #4181 green, due 17:00")"
hook "$(bash_ev "gh pr merge 4181 --squash" "")"
check "gh pr merge closes the E-id whose ask names that PR" "closed E101" "$(ctx)"
reset; hook "$(send_ev "get #4181 green, due 17:00")"
hook "$(bash_ev "gh pr merge 99999 --squash" "")"
check "a merge of another PR closes nothing" "" "$(ctx)"

# --- only the lead's session (settings.json is shared by every session) ---
reset; DBOX_LANE=worker hook "$(send_ev "build it by 17:00")"
check "DBOX_LANE=worker: exits 0, no output, nothing registered" "0 |0" "$rc $out|$(nadd)"
reset; DBOX_LANE= hook "$(send_ev "build it by 17:00")"
check "DBOX_LANE empty: nothing registered" 0 "$(nadd)"
reset; ( unset DBOX_LANE; hook "$(send_ev "build it by 17:00")"; echo "$rc|$(nadd)" > "$t/r" )
check "DBOX_LANE unset: exits 0, nothing registered" "0|0" "$(cat "$t/r")"
reset; DBOX_LANE=worker hook "$(stop_ev "I will mail the report by 17:00.")"
check "DBOX_LANE=worker: a Stop promise is not tracked" 0 "$(nadd)"
reset; DBOX_LANE=worker hook "not json"
check "DBOX_LANE=worker: even bad stdin is ignored at once (no error log)" 0 "$([ -s "$t/state/errors" ] && echo 1 || echo 0)"
reset; ( unset DEADLINE_HOOK_LEAD; hook "$(send_ev "build it by 17:00")"; echo "$rc|$out|$(nadd)" > "$t/r" )
check "DEADLINE_HOOK_LEAD unset: exits 0, no output, nothing registered" "0||0" "$(cat "$t/r")"
reset; DEADLINE_HOOK_LEAD= DBOX_LANE= hook "$(send_ev "build it by 17:00")"
check "DEADLINE_HOOK_LEAD and DBOX_LANE both empty: nothing registered" 0 "$(nadd)"

# --- what was SENT is read from the bus, quoted text is not a deadline ---
put_env() {  # put_env <box inbox|log> <peer> <id> <from> <body>
  mkdir -p "$t/bus/$1/$2"; jq --null-input --arg f "$4" --arg b "$5" --arg i "$3" '{from:$f,id:$i,kind:"msg",body:$b}' > "$t/bus/$1/$2/$3.from-$4.msg"; }
sent_resp() { for pair in "$@"; do printf 'sent %s -> %s\n' "${pair%%:*}" "${pair##*:}"; done; }
first3() { calls | head -1 | cut -d'|' -f1-3; }
reset; rm -rf "$t/bus"
M1='22:06 deadline hook miss, tomorrow (not urgent): my Bash call ran drain + send w1 lead "... mail green by 23:30." in ONE command. Fix, mail me. Due 10-22 12:00.'
hook "$(send_ev "$M1" w3)"
check "an ask that quotes an older 'by 23:30' and says Due 10-22 12:00 takes the Due" "add|w3|10-22 12:00" "$(first3)"
reset; hook "$(send_ev "second bug from that message: it registered E901 'due 23:30' from the quoted text. Fix it")"
check "a message whose only deadline is inside quotes registers nothing" 0 "$(nadd)"
check "and, being an ask, it gets the nudge instead" "no deadline found: add one? (expect.sh add worker HH:MM ...)" "$(ctx)"
reset; hook "$(send_ev "don't skip it, we can't wait. Fix it by 17:00")"
check "apostrophes inside words (don't, can't) do not open a quote" "add|worker|17:00" "$(first3)"
reset; hook "$(send_ev "the lead's note says finish by 09:00 per the devs' ask. Fix it by 17:00")"
check "an apostrophe after a letter never starts a quote (a real by 09:00 between two of them survives)" "add|worker|09:00" "$(first3)"
reset; hook "$(send_ev 'earlier I said "done by 09:00" but fix it, due 18:00')"
check "a double-quoted span is skipped" "add|worker|18:00" "$(first3)"
reset; hook "$(send_ev $'earlier “due 09:00”, now fix it by 19:00')"
check "curly-quoted text is skipped" "add|worker|19:00" "$(first3)"
reset; hook "$(send_ev "report by 17:00 please. Due 10-22 12:00.")"
check "a Due beats a bare by that comes first" "add|worker|10-22 12:00" "$(first3)"
reset; hook "$(send_ev "Due 10-22 12:00. Mail me by 17:00 if blocked")"
check "a Due beats a bare by that comes after" "add|worker|10-22 12:00" "$(first3)"
reset; hook "$(send_ev "watch until 18:00, due 10-22 12:00")"
check "a Due beats an until that comes first" "add|worker|10-22 12:00" "$(first3)"
reset; hook "$(send_ev "wait until the PR merges, nothing more")"
check "an until with no time registers nothing" "0" "$(nadd)"

# the command text cannot say what was sent when the message comes from a variable, a heredoc or $(...)
reset; rm -rf "$t/bus"; put_env inbox w1 1792-A lead "22:04 #4214 MERGED. Merge dev into #4174 and rerun; mail green by 23:30."
hook "$(bash_ev 'msg="x"; bash ~/.claude/skills/claude-bus/claude-bus send w1 lead "$msg"' "$(sent_resp 1792-A:w1)")"
check "a message built from a shell variable is read from its envelope" "add|w1|23:30" "$(first3)"
reset; hook "$(bash_ev 'claude-bus send w1 lead "$(cat <<HD
text
HD
)"' "$(sent_resp 1792-A:w1)")"
check "a heredoc message is read from its envelope" "add|w1|23:30" "$(first3)"
reset; rm -rf "$t/bus"; put_env inbox a 1792-B lead "do the first thing, due 17:00"; put_env inbox b 1792-C lead "do the second thing, due 18:00"
hook "$(bash_ev 'claude-bus send a lead "do the first thing, due 17:00"; claude-bus send b lead "do the second thing, due 18:00"' "$(sent_resp 1792-B:a 1792-C:b)")"
check "two sends in one command register both" "add|a|17:00;add|b|18:00;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
check "and the output names both E-ids" "E101 registered: a due 17:00
E102 registered: b due 18:00" "$(ctx)"
reset; rm -rf "$t/bus"; put_env inbox w1 1792-D lead "mail green by 23:30"
hook "$(bash_ev 'claude-bus drain lead; claude-bus send w1 lead "mail green by 23:30"; bash ~/bin/expect.sh done E902' "$(sent_resp 1792-D:w1)")"
check "drain + send + expect.sh done in one command registers the send" "add|w1|23:30" "$(first3)"
reset; rm -rf "$t/bus"; put_env log w1 1792-E lead "mail green by 23:30"
hook "$(bash_ev 'claude-bus send w1 lead "$m"' "$(sent_resp 1792-E:w1)")"
check "an envelope the peer already drained (in log/) is found" "add|w1|23:30" "$(first3)"
reset; rm -rf "$t/bus"; put_env inbox w1 1792-F w2 "mail green by 23:30"
hook "$(bash_ev 'claude-bus send w1 w2 "$m"' "$(sent_resp 1792-F:w1)")"
check "an envelope from someone other than the lead is not tracked" 0 "$(nadd)"
reset; rm -rf "$t/bus"; printf 'the task\nPlease diagnose it. Due 10-22 12:00\n' > "$t/fakehome/brief2.md"
put_env inbox worker 1792-G lead "[path] $t/fakehome/brief2.md
note: brief for you"
hook "$(bash_ev 'claude-bus send-path worker lead "$f" "brief for you"' "$(sent_resp 1792-G:worker)")"
check "a send-path envelope reads the file it points at" "add|worker|10-22 12:00" "$(first3)"
reset; rm -rf "$t/bus"
hook "$(bash_ev 'claude-bus send worker lead "build it by 17:00"' "$(sent_resp 1792-H:worker)")"
check "no envelope on disk: falls back to the command text" "add|worker|17:00" "$(first3)"
reset; rm -rf "$t/bus"; put_env inbox worker 1792-I lead "build it by 17:00"
hook "$(bash_ev 'claude-bus send worker lead "$m"' "$(sent_resp 1792-I:worker)")"
hook "$(drain_ev done 1792-I worker "done")"
check "the id read from the envelope is what a later done closes" "closed E101" "$(ctx)"

# a variable that names claude-bus (B=.../claude-bus; $B send w1 lead "...")
VB='B=~/.claude/skills/claude-bus/claude-bus'
reset; rm -rf "$t/bus"
hook "$(bash_ev "$VB; \$B drain lead; \$B send w1 lead \"22:04 #4214 MERGED. Merge dev and rerun; mail green by 23:30.\"" "sent 1792-V1 -> w1")"
check "\$B send, B set to the claude-bus path in the same command, no envelope: registers" "add|w1|23:30" "$(first3)"
reset; hook "$(bash_ev "$VB; \${B} send w1 lead \"mail green by 23:31\"" "sent 1792-V1 -> w1")"
check "\${B} send works too" "add|w1|23:31" "$(first3)"
reset; hook "$(bash_ev "B=~/.claude/skills/claude-bus/claude-bus.sh; \$B dispatch w1 lead \"fix it by 23:32\"" "1792-V2")"
check "a variable set to claude-bus.sh and a dispatch" "add|w1|23:32" "$(first3)"
reset; hook "$(bash_ev "X=/bin/echo; \$X send w1 lead \"mail green by 23:33\"" "")"
check "a variable set to something else is not claude-bus" 0 "$(nadd)"
reset; hook "$(bash_ev "\$B send w1 lead \"mail green by 23:34\"" "")"
check "a \$B nobody set in the command is not guessed at" 0 "$(nadd)"
reset; rm -rf "$t/bus"; put_env inbox w1 1792-V3 lead "mail green by 23:35"
hook "$(bash_ev "$VB; \$B send w1 lead \"\$m\"" "$(sent_resp 1792-V3:w1)")"
check "\$B with the text in a variable too: read from the envelope" "add|w1|23:35" "$(first3)"
reset; rm -rf "$t/bus"; put_env inbox w1 1792-V4 lead "build it by 17:00"
hook "$(bash_ev "$VB; \$B send w1 lead \"build it by 17:00\"" "$(sent_resp 1792-V4:w1)")"
hook "$(bash_ev "$VB; \$B drain lead" "$(printf '===== 9-9 [done] ref:1792-V4 from w1 =====\ndone\n===== end =====\n')")"
check "a drain called as \$B closes the item" "closed E101" "$(ctx)"

# a for-loop over peers (for p in w1 w2; do $B send $p lead "... due 23:30 ..."; done once registered peer '$p')
LP='B=~/.claude/skills/claude-bus/claude-bus; for p in w1 w2; do $B send $p lead "mail green, due 23:30"; done'
reset; rm -rf "$t/bus"
hook "$(bash_ev "$LP" "")"
check "a for-loop over peers, no envelope: one E per peer, none named \$p" "add|w1|23:30;add|w2|23:30;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
reset; rm -rf "$t/bus"; put_env inbox w1 1792-L1 lead "mail green, due 23:30"; put_env inbox w2 1792-L2 lead "mail green, due 23:30"
hook "$(bash_ev "$LP" "$(sent_resp 1792-L1:w1 1792-L2:w2)")"
check "the same loop with envelopes: one E per peer" "add|w1|23:30;add|w2|23:30;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
reset; rm -rf "$t/bus"
hook "$(bash_ev 'B=~/.claude/skills/claude-bus/claude-bus; for p in $(cat peers.txt); do $B send $p lead "mail green, due 23:30"; done' "")"
check "a loop list built by command substitution registers nothing" 0 "$(nadd)"
check "and says so, naming the variable" "not tracked: peer \$p is a variable I cannot resolve (expect.sh add <peer> HH:MM ...)" "$(ctx)"
reset; hook "$(bash_ev 'B=~/.claude/skills/claude-bus/claude-bus; $B send $who lead "mail green, due 23:30"' "")"
check "a peer variable set nowhere in a for-list registers nothing" 0 "$(nadd)"
reset; hook "$(bash_ev 'B=~/.claude/skills/claude-bus/claude-bus; $B send $who lead "FYI nothing to do"' "")"
check "an unresolvable peer with a message that is neither task nor deadline stays silent" "" "$(ctx)"
reset; hook "$(bash_ev 'B=~/.claude/skills/claude-bus/claude-bus; for p in w1; do $B send ${p} lead "mail green, due 23:30"; done' "")"
check "\${p} works like \$p" "add|w1|23:30" "$(first3)"

# --- 4 sends in one command (deadlines in the FILE and in the plain sends), and a past time means tomorrow ---
reset; rm -rf "$t/bus"
printf '## 1. w4: skip it. Due 10-22 15:00, plan first.\n## 3. w4: backstop. Due 10-22 18:00.\n' > "$t/fakehome/fixes.md"
put_env inbox w1 1792-M1 lead "[path] $t/fakehome/fixes.md
note: "
put_env inbox w4 1792-M2 lead "[path] $t/fakehome/fixes.md
note: "
put_env inbox w1 1792-M3 lead "23:11 read the file just sent: item 2 is yours, due 10-22 16:00."
put_env inbox w4 1792-M4 lead "23:11 read the file just sent: items 1 and 3 are yours. Plans first: item 1 due 10-22 15:00, item 3 due 10-22 18:00."
M4CMD='B=~/.claude/skills/claude-bus/claude-bus; F=$HOME/fixes.md
$B send-path w1 lead $F ""; $B send-path w4 lead $F ""
$B send w1 lead "23:11 read the file just sent: item 2 is yours, due 10-22 16:00."
$B send w4 lead "23:11 read the file just sent: items 1 and 3 are yours. Plans first: item 1 due 10-22 15:00, item 3 due 10-22 18:00."'
hook "$(bash_ev "$M4CMD" "$(sent_resp 1792-M1:w1 1792-M2:w4 1792-M3:w1 1792-M4:w4)")"
check "4 sends in one command (2 send-path with deadlines in the file, 2 plain): all four registered" "add|w1|10-22 15:00;add|w4|10-22 15:00;add|w1|10-22 16:00;add|w4|10-22 15:00;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
reset; hook "$(bash_ev "claude-bus send-path w1 lead $t/fakehome/fixes.md ''; claude-bus send-path w4 lead $t/fakehome/fixes.md ''; claude-bus send w1 lead \"item 2 is yours, due 10-22 16:00.\"; claude-bus send w4 lead \"item 1 due 10-22 17:00\"" "")"
check "the same 4 sends with no envelope to read: the command text still gives all four" "add|w1|10-22 15:00;add|w4|10-22 15:00;add|w1|10-22 16:00;add|w4|10-22 17:00;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
reset; hook "$(bash_ev 'claude-bus send a lead "do a"
claude-bus send b lead "do b, due 18:00"' "")"
check "newline-separated sends, no envelope: a deadline in the second is not credited to the first" "add|b|18:00;" "$(calls | cut -d'|' -f1-3 | tr '\n' ';')"
reset; rm -rf "$t/bus"; put_env inbox their-delegate 1792-M5 lead "mail green by 23:30"
hook "$(bash_ev 'claude-bus send peer lead "$m"' "$(sent_resp 1792-M5:peer)")"
check "an envelope delivered to a delegate's mailbox (not the peer's) is found by id" "add|peer|23:30" "$(first3)"
reset; rm -rf "$t/bus"; mkdir -p "$t/bus/inbox/worker"; jq --null-input '{from:"lead",id:"1792-M6",body:"mail green by 23:30"}' > "$t/bus/inbox/worker/1792-M6.msg"
hook "$(bash_ev 'claude-bus send worker lead "$m"' "$(sent_resp 1792-M6:worker)")"
check "a file not named <id>.from-<sender>.msg is not an envelope (the real bus never writes one)" 0 "$(nadd)"

# a bare HH:MM that already passed today means tomorrow
TM=$(date --date="tomorrow" +%m-%d)
reset; TRACKER_NOW=$(date --date="today 20:00" +%s) hook "$(send_ev "build it by 17:00")"
check "17:00 at 20:00 means tomorrow 17:00" "add|worker|$TM 17:00" "$(first3)"
check "and the registered line says tomorrow's date" "E101 registered: worker due $TM 17:00" "$(ctx)"
reset; TRACKER_NOW=$(date --date="today 20:00" +%s) hook "$(send_ev "build it by 21:00")"
check "21:00 at 20:00 stays today" "add|worker|21:00" "$(first3)"
reset; TRACKER_NOW=$(date --date="today 17:00" +%s) hook "$(send_ev "build it by 17:00")"
check "a time equal to now is past: tomorrow" "add|worker|$TM 17:00" "$(first3)"
reset; TRACKER_NOW=$(date --date="today 20:00" +%s) hook "$(send_ev "build it, Due 10-22 12:00")"
check "a dated deadline is left alone" "add|worker|10-22 12:00" "$(first3)"
reset; TRACKER_NOW=$(date --date="today 20:00" +%s) hook "$(jq --null-input '{hook_event_name:"Stop",last_assistant_message:"I will mail the report by 17:00."}')"
check "a Stop promise by a time already past is tomorrow's too" "add|lead-owes-human|$TM 17:00" "$(first3)"

# --- a past-tense due books nothing; a chase saying "was due 09:00" once booked a new due for the next day ---
chase() { reset; TRACKER_NOW=$(date --date="today 09:21" +%s) hook "$(bash_ev "claude-bus send w4 lead \"$1\"" "sent 1-2 -> w4")"; }
dues() { cut --delimiter='|' --fields=3 "$t/calls" | tr '\n' ' '; }
chase "chase: your answer on story 1367790 was due 09:00, where is it?"
check "a past-tense 'was due' books nothing" "" "$(dues)"
chase "the fixes were due by 08:30 and are late"
check "'were due by' books nothing" "" "$(dues)"
chase "it had been due 10-25 18:00; report it now"
check "'had been due MM-DD HH:MM' books nothing" "" "$(dues)"
chase "your answer was due 09:00; send it, due 09:45"
check "the new due in the same message still books" "09:45 " "$(dues)"
chase "report the counts, due 10:00"
check "a plain due still books" "10:00 " "$(dues)"
chase "the lane that was idle must report by 10:30"
check "a 'was' elsewhere in the sentence does not hide the due" "10:30 " "$(dues)"

# --- $(date ...) outside single quotes is what bash expands before the send: it must not reach expect.sh literally ---
# A send of "$(date +%H:%M) ..." read from the command line once looked unexpanded, was refused, and its deadline lost.
expand() { reset; TRACKER_NOW=$(date --date="today 09:21" +%s) hook "$(bash_ev "$1" "sent 1-2 -> w4")"; }
booked() { [ -s "$t/calls" ] && echo yes || echo no; }
literal() { grep --quiet --fixed-strings '$(date' "$t/calls" && echo yes || echo no; }
# shellcheck disable=SC2016  # the $(date ...) below is the literal command text under test
expand 'claude-bus send w4 lead "$(date +%H:%M) report the counts, due 10:00"'
check "double-quoted \$(date): the deadline books" yes "$(booked)"
check "double-quoted \$(date): expect.sh gets no literal \$(date" no "$(literal)"
# shellcheck disable=SC2016
expand 'claude-bus send w4 lead report "$(date +%H:%M)" counts, due 10:00'
check "a double-quoted \$(date) word among bare words: no literal \$(date" no "$(literal)"
# shellcheck disable=SC2016
expand "claude-bus send w4 lead '\$(date +%H:%M) report the counts, due 10:00'"
check "single-quoted \$(date): stays literal for expect.sh to refuse" yes "$(literal)"
# shellcheck disable=SC2016
expand 'claude-bus send w4 lead "fix the '"'"'$(date'"'"' stamp bug, due 10:00"'
check "single quotes inside double quotes do not protect it: no literal \$(date" no "$(literal)"
# shellcheck disable=SC2016
expand 'claude-bus send w4 lead don\'"'"'t wait "$(date +%H:%M)" due 10:00'
check "an escaped single quote opens no quote: no literal \$(date" no "$(literal)"

# --- a reversible-host sequence sent to the reviewer books a 10 min expect; the reviewer's next send naming it closes it ---
# A reviewer once read a sequence 40 min after it landed. These run in lanes other than the lead's.
printf '# host tool install\ntier: reversible-host\n1. `brew install colima`\nRollback: `brew uninstall colima`\n' > "$t/colima-seq.md"
printf '# cluster check\ntier: cluster\n1. `kubectl get pods`\n' > "$t/cluster-seq.md"
seq_reset() { : > "$t/calls"; rm --recursive --force "$t/state" "$t/bus"; }
lane() {  # lane <lane> <command> [stdout]
  out=$(jq --null-input --arg c "$2" --arg r "${3:-}" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$r}}' \
    | DBOX_LANE=$1 TRACKER_NOW=${SEQ_NOW:-$(date --date="today 13:23" +%s)} python3 -I "$script" 2>/dev/null); }
adds() { grep '^add|' "$t/calls" | cut --delimiter='|' --fields=2,3 | tr '\n' ' '; }
dones() { grep '^done|' "$t/calls" | cut --delimiter='|' --fields=2 | tr '\n' ' '; }
B="cd ~/.claude/skills/claude-bus && ./claude-bus"
due1333="$(date --date='today 13:33' +%m-%d) 13:33"

seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq for review\""
check "a lane's reversible-host seq to the reviewer books the reviewer 10 min out" "reviewer|$due1333 " "$(adds)"
check "the lane is told the E-id" "E101 booked: reviewer reviews colima-seq.md by $due1333" "$(ctx)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/cluster-seq.md \"seq\""
check "a cluster-tier seq books nothing" "" "$(adds)"
seq_reset; lane w1 "$B send-path lead w1 $t/colima-seq.md \"seq\""
check "a seq sent to the lead only books nothing" "" "$(adds)"
seq_reset; lane w1 "$B send reviewer w1 \"see $t/colima-seq.md\""
check "a plain send naming the seq books nothing" "" "$(adds)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq again\""
check "a resend books once" "reviewer|$due1333 " "$(adds)"
seq_reset; lane w1 "for p in lead reviewer; do $B send-path \$p w1 $t/colima-seq.md \"seq\"; done"
check "a for-loop send that includes the reviewer books the reviewer" "reviewer|$due1333 " "$(adds)"
seq_reset; mkdir --parents "$t/bus/inbox/reviewer"
jq --null-input --arg b "[path] $t/colima-seq.md
note: seq" '{from:"w1",body:$b}' > "$t/bus/inbox/reviewer/77-1.from-w1.msg"
lane w1 "$B send-path reviewer w1 \"\$f\" \"seq\"" "sent 77-1 -> reviewer"
check "a path in a variable is read from the envelope" "reviewer|$due1333 " "$(adds)"
seq_reset; DEADLINE_HOOK_REVIEWER= lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
check "DEADLINE_HOOK_REVIEWER unset: nothing is booked" "" "$(adds)"

seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
lane reviewer "$B send w1 reviewer \"colima-seq.md: OK after 1 fix\""
check "the reviewer's send naming the seq closes it" "E101 " "$(dones)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
printf 'seq-review of %s: OK\n' "$t/colima-seq.md" > "$t/review.md"
lane reviewer "$B send-path w1 reviewer $t/review.md \"review\""
check "the reviewer's send-path whose file names the seq closes it" "E101 " "$(dones)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
lane reviewer "$B send lead reviewer \"F1 installed\""
check "a reviewer send not naming the seq leaves it open" "" "$(dones)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
lane w2 "$B send reviewer w2 \"about colima-seq.md\""
check "another lane naming the seq does not close it" "" "$(dones)"
seq_reset; lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
lane reviewer "$B send w1 reviewer \"colima-seq.md OK\""; lane reviewer "$B send w1 reviewer \"colima-seq.md again\""
check "a closed review is not closed twice" "E101 " "$(dones)"
seq_reset; SEQ_NOW=$(date --date="today 23:55" +%s) lane w1 "$B send-path reviewer w1 $t/colima-seq.md \"seq\""
check "a review booked at 23:55 is due 00:05 the next day" "reviewer|$(date --date='tomorrow 00:05' +%m-%d) 00:05 " "$(adds)"
seq_reset; lane lead "$B send worker lead \"build the thing, due 17:00\""
check "the lead's own deadlines still book" "worker|17:00 " "$(adds)"
check "the lead is still told it registered" "E101 registered: worker due 17:00" "$(ctx)"

# --- robustness ---
reset; hook "not json at all"
check "bad stdin: exit 0, no output" "0 " "$rc $out"
check "bad stdin: the error is logged" 1 "$([ -s "$t/state/errors" ] && echo 1 || echo 0)"
reset; hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:"/x"},tool_response:"by 17:00"}')"
check "other tools are ignored" 0 "$(nadd)"
reset; hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"claude-bus send worker lead \"build it by 17:00\""},tool_response:"sent 5-6 -> worker"}')"
check "a plain-string tool_response works" "add|worker|17:00|" "$(calls | head -1 | cut -d'|' -f1-3)|"
reset; hook "$(send_ev "build it by 17:00")"
check "PostToolUse output is hookSpecificOutput with the event name" "PostToolUse" "$(jq --raw-output '.hookSpecificOutput.hookEventName' <<<"$out")"

# --- EXPECT_SH unset: the tracker next to the hook is used ---
mkdir --parents "$t/side"; cp "$script" "$t/side/deadline-hook.py"; cp "$t/expect.sh" "$t/side/expect.sh"
reset; out=$(send_ev "build it by 17:00" | env -u EXPECT_SH python3 -I "$t/side/deadline-hook.py" 2>/dev/null)
check "EXPECT_SH unset: expect.sh next to the hook registers" "E101 registered: worker due 17:00" "$(ctx)"
rm "$t/side/expect.sh"
reset; out=$(send_ev "build it by 17:00" | env -u EXPECT_SH python3 -I "$t/side/deadline-hook.py" 2>/dev/null)
check "no tracker next to the hook: the failure is reported, not swallowed" 1 "$(ctx | grep --count '^not registered: worker due 17:00: ')"

# --- load: a task sent to a busy worker shows its other open items; OVER CAP at 3 or more ---
reset; printf '%s\n' "E1 worker due 11:00 (open) a" "E2 worker due 12:00 (open) b" "E3 worker due 15:00 (open) c" "E4 other due 11:00 (open) d" "E5 worker due 09:00 (done) e" > "$t/list"
hook "$(send_ev "build the thing, due 17:00" worker)"
check "load: the registered line carries the receiver's other open count" 1 "$(ctx | grep -c '^E101 registered: worker due 17:00 (worker: 3 other open)$')"
check "load: 3 or more other open items add an OVER CAP line" 1 "$(ctx | grep -c '^OVER CAP worker: E1 11:00, E2 12:00, E3 15:00: move work')"
reset; printf '%s\n' "E1 worker due 11:00 (open) a" > "$t/list"
hook "$(send_ev "build the thing, due 17:00" worker)"
check "load: one other open item, no OVER CAP" "E101 registered: worker due 17:00 (worker: 1 other open)" "$(ctx)"
reset; printf '%s\n' "E1 worker due 11:00 (open) a" "E2 worker due 12:00 (open) b" "E3 worker due 15:00 (open) c" > "$t/list"
hook "$(send_ev "ok thanks" worker)"
check "load: an ack to a busy worker says nothing" "" "$(ctx)"
rm -f "$t/list"

# --- optional: a real tracker on a temp file ---
if [ -n "${REAL_EXPECT_SH:-}" ]; then
  export EXPECT_SH=$REAL_EXPECT_SH EXPECT_FILE=$t/real.tsv EXPECT_BUS=true; reset
  hook "$(bash_ev "claude-bus send worker lead 'build it, due 12-31 23:59'" "sent 1792590072-777 -> worker")"
  check "real expect.sh: registered with the next-day form" "E1 registered: worker due 12-31 23:59" "$(ctx | head -1)"
  check "real expect.sh: the line is open in the temp file" "open" "$(awk -F'\t' '$1=="E1"{print $5}' "$t/real.tsv")"
  hook "$(drain_ev done 1792590072-777 worker "done")"
  check "real expect.sh: the done reply closes it" "done" "$(awk -F'\t' '$1=="E1"{print $5}' "$t/real.tsv")"
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
