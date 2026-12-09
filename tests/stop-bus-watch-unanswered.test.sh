#!/usr/bin/env bash
# stop-bus-watch-unanswered.test.sh: stop-bus-watch refuses a Stop once per drained ask that is 10 to 60 min old and
# got no reply from the lane. Why: a lane once drained a review ask and read it 40 min later.
# Fake /proc, a temp bus root and a stub ledger writer.
# Run: bash tests/stop-bus-watch-unanswered.test.sh [--script FILE]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${STOP_BUS_WATCH_SCRIPT:-$here/../.claude/hooks/stop-bus-watch.py}
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export PROC_ROOT=$t/proc CLAUDE_BUS_ROOT=$t/bus SBW_ERRORS=$t/errors.tsv LOG_ERROR_LEDGER=$t/belt.tsv
cat > "$t/log-error.sh" <<'EOF'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
EOF
export SBW_LOG_ERROR=$t/log-error.sh
unset PARK_DIR SBW_ONCE_WATCH
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
watch_on() { rm --recursive --force "$PROC_ROOT"; mkdir --parents "$PROC_ROOT/100"
  printf '%s\0' bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-a > "$PROC_ROOT/100/cmdline"; }
reset() { rm --recursive --force "$CLAUDE_BUS_ROOT" "$SBW_ERRORS"; mkdir --parents "$CLAUDE_BUS_ROOT"/inbox/{tl-a,tl-b,tl-lead} "$CLAUDE_BUS_ROOT"/log/{tl-a,tl-b,tl-lead}; watch_on; }
id_at() { printf '%d000000000-%d' "$(( $(date +%s) - $1 * 60 ))" "$RANDOM"; }
# put <box> <to> <from> <min ago> <kind> <body> [extra jq fields]: one envelope as claude-bus writes it
put() { local id; id=$(id_at "$4")
  jq --null-input --arg f "$3" --arg to "$2" --arg k "$5" --arg b "$6" --arg id "$id" \
     "{from:\$f,to:\$to,id:\$id,kind:\$k,body:\$b,ref:\"\",session:\"s-\(\$f)\"} ${7:-}" \
     > "$CLAUDE_BUS_ROOT/$1/$2/$id.from-$3.msg"; }
stop() { err=$(jq --null-input '{hook_event_name:"Stop",stop_hook_active:false}' | DBOX_LANE=tl-a python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
ASK="[path] /x/appbox-seq.md
note: review ask"

reset; put log tl-a tl-b 15 path "$ASK"; stop
check "a drained review ask 15 min old with no reply: refused" 2 "$rc"
check "the refusal names the sender and the age" 1 "$(grep --count 'tl-b (15 min' <<<"$err")"
check "the refusal says to send only the reply" 1 "$(grep --count 'Send only that' <<<"$err")"
# An fyi wakes no one, so the text keeps fyi for a bare "noted" and sends news the normal way.
check "the refusal gives the fyi command with this lane" 1 "$(grep --count --fixed-strings 'claude-bus send <peer> tl-a --fyi "noted"' <<<"$err")"
check "the refusal says news goes in a normal send" 1 "$(grep --count 'news or a question goes in a normal send' <<<"$err")"
check "the refusal is logged as unanswered" "stop-bus-watch refused: unanswered" "$(tail --lines=1 "$SBW_ERRORS" | cut --fields=4)"
stop; check "the same message refuses only once" 0 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put inbox tl-b tl-a 5 msg "appbox-seq OK"; stop
check "a reply still in the peer's inbox clears it" 0 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put log tl-b tl-a 5 msg "appbox-seq OK"; stop
check "a reply the peer drained clears it" 0 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put inbox tl-b tl-a 5 fyi "noted"; stop
check "an fyi \"noted\" reply clears it" 0 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put log tl-b tl-a 14 ack ""; stop
check "the automatic ack is not a reply" 2 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put log tl-b tl-a 20 msg "older note"; stop
check "a send from before the ask is not a reply" 2 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; put log tl-lead tl-a 5 msg "about appbox"; stop
check "a send to someone else is not a reply" 2 "$rc"
reset; put log tl-a tl-b 5 path "$ASK"; stop
check "an ask under 10 min old: the turn ends" 0 "$rc"
reset; put log tl-a tl-b 70 path "$ASK"; stop
check "an ask over 60 min old is out of the window" 0 "$rc"
reset; put log tl-a tl-lead 15 msg "can you check the seq?"; stop
check "a question refuses" 2 "$rc"
reset; put log tl-a tl-lead 15 msg "build it, due 11:00"; stop
check "a due time refuses" 2 "$rc"
reset; put log tl-a tl-lead 15 msg "09:39 (1) done: watcher line now reads X"; stop
check "a report with no ask: the turn ends" 0 "$rc"
reset; put log tl-a tl-lead 15 msg "FYI, live now: use alive.sh. Questions?"; stop
check "an FYI: the turn ends" 0 "$rc"
reset; put log tl-a tl-lead 15 msg "can you check?" '| del(.session)'; stop
check "a host script (no session) needs no reply" 0 "$rc"
reset; put log tl-a tl-lead 15 msg "answer: yes?" '| .ref = "1-2"'; stop
check "an answer to the lane's own ask (ref) needs no reply" 0 "$rc"
reset; mkdir --parents "$CLAUDE_BUS_ROOT/quiet-senders"; echo tl-lead > "$CLAUDE_BUS_ROOT/quiet-senders/tl-a"
put log tl-a tl-lead 15 msg "can you check?"; stop
check "a quiet sender needs no reply" 0 "$rc"
reset; mkdir --parents "$CLAUDE_BUS_ROOT/log/tl-gone"; put log tl-a tl-gone 15 msg "can you check?"; stop
check "a sender with no inbox cannot be answered" 0 "$rc"
reset; put log tl-a tl-lead 15 fyi "can you check?"; stop
check "an --fyi message needs no reply" 0 "$rc"
reset; put log tl-a tl-b 15 path "$ASK"; rm --recursive --force "$PROC_ROOT"; mkdir --parents "$PROC_ROOT"; stop
check "with no watch either, the refusal also gives the Monitor command" 1 "$(grep --count 'bus-watch.sh tl-a' <<<"$err")"
reset; put log tl-a tl-b 15 path "$ASK"
err=$(jq --null-input '{hook_event_name:"Stop",stop_hook_active:true}' | DBOX_LANE=tl-a python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "a Stop right after a refusal is let through" 0 "$rc"

echo "SUMMARY pass=$pass fail=$((fail)) total=$((pass + fail))"
[ "$fail" -eq 0 ]
