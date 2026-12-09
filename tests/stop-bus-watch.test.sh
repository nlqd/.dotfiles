#!/usr/bin/env bash
# stop-bus-watch.test.sh: pins stop-bus-watch.py, the Stop hook that keeps a bus lane from ending a turn deaf.
# Why: a lane whose bus watch had died stayed deaf until someone typed a drain nudge into its pane.
# A fake /proc (PROC_ROOT) and a temp bus root; nothing reads the real process table or the live bus.
# Run: bash tests/stop-bus-watch.test.sh                  .claude/hooks/stop-bus-watch.py
#      bash tests/stop-bus-watch.test.sh --script FILE    another copy
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${STOP_BUS_WATCH_SCRIPT:-$here/../.claude/hooks/stop-bus-watch.py}
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export PROC_ROOT=$t/proc CLAUDE_BUS_ROOT=$t/bus
unset PARK_DIR SBW_ONCE_WATCH
# A refusal writes a ledger row through a stub writer into a temp ledger.
export SBW_ERRORS=$t/errors.tsv
# Belt: if a hook ever drops the LOG_ERROR_LEDGER override, the writer writes here instead.
export LOG_ERROR_LEDGER=$t/belt.tsv
cat > "$t/log-error.sh" <<'EOF'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
EOF
export SBW_LOG_ERROR=$t/log-error.sh
printf '#!/usr/bin/env bash\nsleep 10\n' > $t/hang-log-error.sh
whats() { tail --lines=+2 "$SBW_ERRORS" 2>/dev/null | cut --fields=4; }
mkdir --parents "$PROC_ROOT" "$CLAUDE_BUS_ROOT/inbox/tl-ci"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
add_proc() { local pid=$1; shift; mkdir --parents "$PROC_ROOT/$pid"; printf '%s\0' "$@" > "$PROC_ROOT/$pid/cmdline"; }
clear_procs() { rm --recursive --force "$PROC_ROOT"; mkdir --parents "$PROC_ROOT"; }
stop() { err=$(jq --null-input --argjson a "${active:-false}" '{hook_event_name:"Stop",stop_hook_active:$a}' \
             | DBOX_LANE=${LANE-tl-ci} python3 -I "$script" 2>&1 >/dev/null); rc=$?; }

clear_procs; add_proc 100 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci
stop; check "a bus-watch Monitor for the lane: the turn ends" 0 "$rc"
clear_procs; add_proc 101 bash /opt/x/.claude/skills/claude-bus/claude-bus wait tl-ci
stop; check "a background claude-bus wait for the lane: the turn ends" 0 "$rc"
clear_procs; add_proc 102 /opt/x/.claude/skills/claude-bus/claude-bus wait tl-ci
stop; check "claude-bus wait run directly" 0 "$rc"

clear_procs; add_proc 110 /usr/bin/bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci
stop; check "an absolute path to bash" 0 "$rc"
clear_procs; add_proc 111 sh -e /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci
stop; check "sh with a flag" 0 "$rc"
clear_procs; add_proc 112 bash -x -- /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci
stop; check "bash -x --" 0 "$rc"
clear_procs; add_proc 113 bash /opt/x/.local/bin/claude-bus wait tl-ci
stop; check "the claude-bus shim in a bin dir" 0 "$rc"

clear_procs
stop; check "no watch at all: refused" 2 "$rc"
check "the refusal gives the Monitor command" 1 "$(grep --count --fixed-strings 'bus-watch.sh tl-ci' <<<"$err")"
check "the refusal says to drain first" 1 "$(grep --count --fixed-strings 'claude-bus drain tl-ci' <<<"$err")"
check "the refusal is logged" 1 "$(grep --count 'tl-ci' "$CLAUDE_BUS_ROOT/log/stop-bus-watch.tsv")"
add_proc 103 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-other
stop; check "another lane's watch does not count" 2 "$rc"
clear_procs; add_proc 104 zsh -c "eval 'bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci'"
stop; check "a shell whose script only mentions it does not count" 2 "$rc"
clear_procs; add_proc 105 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci-old
stop; check "a lane whose name starts the same does not count" 2 "$rc"
clear_procs; add_proc 107 bash /opt/x/.claude/skills/claude-bus/claude-bus wait tl-other
stop; check "a claude-bus wait for another lane does not count" 2 "$rc"
clear_procs; add_proc 108 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci tl-other
stop; check "a bus-watch with a second lane argument does not count" 2 "$rc"
clear_procs; add_proc 114 bash /opt/x/.claude/skills/claude-bus/my-bus-watch.sh tl-ci
stop; check "a script that only ends in bus-watch.sh does not count" 2 "$rc"
clear_procs; add_proc 115 bash /tmp/x/bus-watch.sh tl-ci
stop; check "a bus-watch.sh outside a claude-bus dir does not count" 2 "$rc"
clear_procs; add_proc 106 vim /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci
stop; check "an editor on the script does not count" 2 "$rc"

clear_procs; active=true stop; check "a second Stop in a row is let through (no loop)" 0 "$rc"
clear_procs; LANE= stop; check "a host session (no lane) is not judged" 0 "$rc"
clear_procs; LANE=tl-nobus stop; check "a lane with no inbox is not judged" 0 "$rc"
clear_procs; : > "$CLAUDE_BUS_ROOT/.parked-tl-ci"
stop; check "a parked lane (mark in the bus root by default) is not judged" 0 "$rc"
rm -f "$CLAUDE_BUS_ROOT/.parked-tl-ci"
mkdir --parents "$t/park"; : > "$t/park/.parked-tl-ci"
PARK_DIR=$t/park stop; check "PARK_DIR moves the mark" 0 "$rc"
: > "$t/park/.parked-tl-other"
rm -f "$t/park/.parked-tl-ci"; PARK_DIR=$t/park stop; check "another lane's mark does not count" 2 "$rc"

clear_procs; err=$(printf 'not json' | DBOX_LANE=tl-ci python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "bad stdin: the turn ends" 0 "$rc"
err=$(jq --null-input '{hook_event_name:"Stop"}' | DBOX_LANE=tl-ci PROC_ROOT=/nonexistent python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "an unreadable process table: the turn ends" 0 "$rc"

# Undrained mail: a live watch is not enough. A watch emits once per backlog, and a lane that misses that line goes
# deaf with the watch alive. Real mail older than 30 s at the end of a turn refuses it.
box=$CLAUDE_BUS_ROOT/inbox/tl-ci
mail() { printf '{"kind": "%s", "body": "x"}\n' "$3" > "$box/$1"; touch --date="$2" "$box/$1"; }
empty_box() { rm --recursive --force "$box"; mkdir --parents "$box"; }
watching() { clear_procs; add_proc 120 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh tl-ci; }
rm -f "$CLAUDE_BUS_ROOT/log/stop-bus-watch.tsv"

watching; empty_box; mail 1.from-ci.msg '60 seconds ago' msg
stop; check "a live watch with real mail 60 s old: refused" 2 "$rc"
check "the mail refusal says to drain" 1 "$(grep --count --fixed-strings 'claude-bus drain tl-ci' <<<"$err")"
check "the mail refusal names the sender" 1 "$(grep --count --fixed-strings 'from ci' <<<"$err")"
check "the mail refusal is logged with its reason" 1 "$(grep --count --perl-regexp '\ttl-ci\tmail' "$CLAUDE_BUS_ROOT/log/stop-bus-watch.tsv")"
watching; empty_box; mail 1.from-ci.msg '5 seconds ago' msg
stop; check "real mail 5 s old: the turn ends (the watch has not had its grace yet)" 0 "$rc"
watching; empty_box; mail 1.from-ci.msg '60 seconds ago' ack
stop; check "an old ack: the turn ends" 0 "$rc"
watching; empty_box; mail 1.from-ci.msg '60 seconds ago' fyi
stop; check "an old fyi (claude-bus send --fyi): the turn ends" 0 "$rc"
watching; empty_box; mkdir --parents "$CLAUDE_BUS_ROOT/quiet-senders"; printf 'stuck-pr-watch\n' > "$CLAUDE_BUS_ROOT/quiet-senders/tl-ci"
mail 1.from-stuck-pr-watch.msg '60 seconds ago' msg
stop; check "old mail from a quiet sender: the turn ends" 0 "$rc"
mail 2.from-stuck-pr.msg '60 seconds ago' msg
stop; check "a sender that only starts like a quiet one still refuses" 2 "$rc"
rm -f "$CLAUDE_BUS_ROOT/quiet-senders/tl-ci"
watching; empty_box; printf 'x' > "$box/1.from-ci.msg.tmp"; touch --date='60 seconds ago' "$box/1.from-ci.msg.tmp"
stop; check "a non-.msg file in the inbox: the turn ends" 0 "$rc"
watching; empty_box; mail 1.from-ci.msg '60 seconds ago' msg
active=true stop; check "old mail on a second Stop in a row: let through (no loop)" 0 "$rc"
: > "$CLAUDE_BUS_ROOT/.parked-tl-ci"
stop; check "old mail in a parked lane: the turn ends" 0 "$rc"
rm -f "$CLAUDE_BUS_ROOT/.parked-tl-ci"
clear_procs; empty_box; mail 1.from-ci.msg '60 seconds ago' msg
stop; check "old mail and no watch: refused" 2 "$rc"
check "with both, the drain comes first in the text" 1 "$(head -c 200 <<<"$err" | grep --count --fixed-strings 'claude-bus drain tl-ci')"
check "with both, the mail refusal also says to arm the Monitor (the next Stop is let through)" 1 "$(grep --count --fixed-strings 'bus-watch.sh tl-ci' <<<"$err")"
watching; empty_box; mail 1.from-ci.msg '60 seconds ago' msg
stop; check "with a live watch, the mail refusal does not ask to arm one" 0 "$(grep --count --fixed-strings 'arm the ' <<<"$err")"
clear_procs
empty_box

# The optional ledger: each refusal writes one row through SBW_LOG_ERROR.
has() { cat "$SBW_ERRORS" 2>/dev/null | grep --count --fixed-strings "$1"; }
rows() { awk -F'\t' -v who="$1" 'NR > 1 && $2 == who' "$SBW_ERRORS" 2>/dev/null | wc --lines; }
rm --force "$SBW_ERRORS"; clear_procs; empty_box
stop; check "a no-watch refusal writes one errors.tsv row for the lane" 1 "$(rows tl-ci)"
check "the row says which hook and which rule" "stop-bus-watch refused: no-watch" "$(whats)"
rm --force "$SBW_ERRORS"; mail 1.from-ci.msg '60 seconds ago' msg
stop; check "a mail refusal writes its own label" "stop-bus-watch refused: mail" "$(whats)"
rm --force "$SBW_ERRORS"; watching; empty_box
stop; check "a turn that ends writes no row" 0 "$(rows tl-ci)"
rm --force "$SBW_ERRORS"; clear_procs; empty_box
SBW_LOG_ERROR=$t/missing-log-error.sh stop
check "a broken ledger writer still refuses" 2 "$rc"
check "a broken writer is noted in hook-ledger-row.log" 1 "$(grep --count 'stop-bus-watch' "$t/hook-ledger-row.log" 2>/dev/null)"
s0=$(date +%s); SBW_LOG_ERROR=$t/hang-log-error.sh stop; s1=$(date +%s)
check "a hanging ledger writer still refuses" 2 "$rc"
check "a hanging ledger writer costs under 4 s" yes "$([ $((s1 - s0)) -lt 4 ] && echo yes || echo no)"
check "the belt ledger stays empty (every row went to the seam)" 0 "$(cat "$LOG_ERROR_LEDGER" 2>/dev/null | wc --lines)"
clear_procs; empty_box

# A 30-min Monitor costs an expiry wake every 30 min, so a lane arms a background once-watch. SBW_ONCE_WATCH names a
# lane's own wrapper when it has one.
once='BUS_WATCH_ONCE=1 bash /opt/x/lead-bus-monitor.sh'
printf '# lane\tcommand\nlead\t%s\n' "$once" > "$t/once.tsv"
export SBW_ONCE_WATCH=$t/once.tsv
mkdir --parents "$CLAUDE_BUS_ROOT/inbox/lead"
clear_procs; LANE=lead stop
check "lead with no watch: refused" 2 "$rc"
check "lead's no-watch refusal names its once-watch command" 1 "$(grep --count --fixed-strings "$once" <<<"$err")"
check "lead's no-watch refusal says run_in_background" 1 "$(grep --count --fixed-strings 'run_in_background: true' <<<"$err")"
check "lead's no-watch refusal keeps the Monitor as the fallback" 1 "$(grep --count --fixed-strings 'fallback: the Monitor' <<<"$err")"
printf '{"kind": "msg", "body": "x"}\n' > "$CLAUDE_BUS_ROOT/inbox/lead/1.from-ci.msg"
touch --date='60 seconds ago' "$CLAUDE_BUS_ROOT/inbox/lead/1.from-ci.msg"
LANE=lead stop
check "lead with old mail and no watch: the mail refusal names the once-watch" 1 "$(grep --count --fixed-strings "$once" <<<"$err")"
rm --force "$CLAUDE_BUS_ROOT/inbox/lead/1.from-ci.msg"
add_proc 130 bash /opt/x/.claude/skills/claude-bus/bus-watch.sh lead
LANE=lead stop; check "the once-watch, once its wrapper execs bus-watch.sh lead, counts as alive" 0 "$rc"
clear_procs; stop
check "another lane still gets the Monitor command" 1 "$(grep --count --fixed-strings 'timeout_ms: 1800000' <<<"$err")"
check "another lane gets the stock once-watch" 1 "$(grep --count --fixed-strings 'BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh tl-ci' <<<"$err")"
SBW_ONCE_WATCH=$t/none.tsv LANE=lead stop
check "an unreadable SBW_ONCE_WATCH: the stock once-watch" 1 "$(grep --count --fixed-strings 'BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh lead' <<<"$err")"
rm --force "$SBW_ERRORS"; clear_procs; empty_box
SBW_LOG_ERROR= stop
check "no SBW_LOG_ERROR: still refuses" 2 "$rc"
check "no SBW_LOG_ERROR: no ledger row" 0 "$(rows tl-ci)"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
