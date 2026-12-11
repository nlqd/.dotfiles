#!/usr/bin/env bash
# heartbeat-watch.test.sh: pins heartbeat-watch.py: one mail per change of state, latched across runs.
# Why: a watcher once crashed for about a day while touching a heartbeat nobody read.
# A fake bus records sends; the table, the latches and the own heartbeat are in a temp dir.
# Run: bash tests/heartbeat-watch.test.sh                  .claude/skills/agent-circle/scripts/heartbeat-watch.py
#      bash tests/heartbeat-watch.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/heartbeat-watch.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/heartbeat-watch.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force -- "$t"' EXIT
cat > "$t/bus" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/sent"
EOF
chmod +x "$t/bus"
export HB_TABLE=$t/table.tsv HB_STATE_DIR=$t/state HB_BUS=$t/bus HB_OWN_HEARTBEAT=$t/own.heartbeat
export AGENT_CIRCLE_COORDINATOR=coord AGENT_CIRCLE_STATE=$t/circle-state
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
run() { : > "$t/sent"; python3 -I "$script" --once > /dev/null 2>&1; }
sent() { grep --count "$1" "$t/sent"; }
age() { touch --date="@$(( $(date +%s) - $2 ))" "$1"; }

printf '# comment\nlc\t%s\t600\tsecretary\n' "$t/lc.heartbeat" > "$t/table.tsv"
date +%s > "$t/lc.heartbeat"
run
check "a fresh heartbeat sends nothing" 0 "$(wc --lines < "$t/sent")"
check "it writes its own heartbeat" yes "$([ -s "$t/own.heartbeat" ] && echo yes)"

age "$t/lc.heartbeat" 700
run
check "a stale heartbeat mails once" 1 "$(sent 'HEARTBEAT STALE: lc')"
check "the mail goes to the coordinator" 1 "$(grep --count '^send coord heartbeat-watch ' "$t/sent")"
check "the mail names the owner" 1 "$(sent 'Owner secretary')"
run
check "still stale: no second mail" 0 "$(wc --lines < "$t/sent")"

age "$t/lc.heartbeat" 599
run
check "fresh again: one CLEARED mail" 1 "$(sent 'HEARTBEAT CLEARED: lc')"
run
check "still fresh: no mail" 0 "$(wc --lines < "$t/sent")"

rm -- "$t/lc.heartbeat"
run
check "a missing heartbeat mails" 1 "$(sent 'HEARTBEAT MISSING: lc')"
date +%s > "$t/lc.heartbeat"
run
check "back from missing: CLEARED" 1 "$(sent 'HEARTBEAT CLEARED: lc')"

age "$t/lc.heartbeat" 700
run
rm --recursive --force -- "$t/state"
age "$t/lc.heartbeat" 700
: > "$t/sent"; python3 -I "$script" --once --no-mail > /dev/null 2>&1
check "--no-mail sends nothing" 0 "$(wc --lines < "$t/sent")"

printf 'lc\t%s\tsoon\tsecretary\n' "$t/lc.heartbeat" > "$t/table.tsv"
run
check "a malformed row mails TABLE BAD" 1 "$(sent 'HEARTBEAT TABLE BAD')"
rm -- "$t/table.tsv"
rm --recursive --force -- "$t/state"
run
check "no table mails TABLE BAD" 1 "$(sent 'HEARTBEAT TABLE BAD')"

: > "$t/sent"; AGENT_CIRCLE_COORDINATOR='' python3 -I "$script" --once > /dev/null 2> "$t/err"; rc=$?
check "no coordinator set: exit 2" 2 "$rc"
check "no coordinator set: it says what to set" 1 "$(grep --count AGENT_CIRCLE_COORDINATOR "$t/err")"
check "no coordinator set: nothing sent" 0 "$(wc --lines < "$t/sent")"
env --unset=HB_TABLE --unset=HB_STATE_DIR --unset=HB_OWN_HEARTBEAT AGENT_CIRCLE_DIR=$t/conf \
  python3 -I "$script" --once --no-mail > /dev/null 2>&1
check "defaults: latches and own heartbeat go under AGENT_CIRCLE_STATE" yes \
  "$([ -s "$t/circle-state/heartbeat-watch.heartbeat" ] && [ -f "$t/circle-state/heartbeat-watch.state/_table" ] && echo yes)"
check "defaults: the table is read from AGENT_CIRCLE_DIR" BAD "$(cat "$t/circle-state/heartbeat-watch.state/_table" 2>/dev/null)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
