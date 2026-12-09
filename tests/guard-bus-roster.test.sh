#!/usr/bin/env bash
# guard-bus-roster.test.sh: pins guard-bus.py rule 15, a send to a name whose roster row is commented out (refused) or
# missing (logged; refused with GUARD_BUS_ROSTER_MISSING_REFUSE=1).
# Why: a coordinator booked asks on a lane whose roster row said it was dead.
# Temp bus root, temp config and roster, temp ledger; the hook only reads stdin.
# Run: bash tests/guard-bus-roster.test.sh [--script FILE]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${GUARD_BUS_SCRIPT:-$here/../.claude/hooks/guard-bus.py}
[ "${1:-}" = --script ] && script=$2
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$here/../.claude/hooks/guard-zsh.py}
broot=$(mktemp --directory); trap 'rm --recursive --force "$broot"' EXIT
mkdir --parents "$broot/meta" "$broot/log/lead"
printf '{"name":"lead"}\n' > "$broot/meta/lead.json"
printf '%s\n' '# worker	pane	session	inbox' \
  '# a note line' \
  'lead	agents:2.1	x	lead' \
  'ci	agents:5.1	x	ci' \
  '#old-model (dead since last week, bare zsh pane)	agents:8.1	x	old-model' \
  '#iso	core:4.1	iso	iso' > "$broot/workers.tsv"
sed 's/^#old-model ([^\t]*/old-model/' "$broot/workers.tsv" > "$broot/restored.tsv"
cat > "$broot/guard-bus.json" <<JSON
{"user_inbox": "boss", "roster_file": "$broot/workers.tsv", "off_roster_file": "$broot/off-roster-names.txt",
 "off_roster_names": ["boss", "sweep-timer", "tracker", "all"]}
JSON
echo "a report" > "$broot/report.md"
: > "$broot/log/lead/1795661518000000000-1.from-ci.msg"
export GUARD_BUS_ROOT=$broot GUARD_BUS_ERRORS=$broot/errors.tsv LOG_ERROR_LEDGER=$broot/belt.tsv
export GUARD_BUS_ROSTER_LOG=$broot/roster.log
unset GUARD_BUS_CONFIG GUARD_BUS_WORKERS GUARD_BUS_OFF_ROSTER GUARD_BUS_ROSTER_MISSING_REFUSE GUARD_BUS_ROSTER_REFUSE
cat > "$broot/log-error.sh" <<'SH'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
SH
export GUARD_BUS_LOG_ERROR=$broot/log-error.sh
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | DBOX_LANE=lead python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { feed "$2"; check "refuse: $1" 2 "$rc"; }
allow() { feed "$2"; check "allow: $1" 0 "$rc"; }
lastlog() { tail --lines=1 "$GUARD_BUS_ROSTER_LOG" 2>/dev/null | cut --fields=3-; }

# --- a commented-out row: refused by default ---
refuse "send to a commented row" "claude-bus send old-model lead 'answer on 1367790, due 10:00'"
check "the reason names the roster file" 1 "$(grep --count --fixed-strings "$broot/workers.tsv" <<<"$err")"
check "the reason says to restore the row" 1 "$(grep --count 'restore its row' <<<"$err")"
check "the hit is logged as commented" "refused	to=old-model,commented" "$(lastlog)"
check "the ledger row carries its own label" "guard-bus refused: off-roster-target" "$(tail --lines=1 "$GUARD_BUS_ERRORS" | cut --fields=4)"
refuse "bash <path>/claude-bus form" "bash ~/.claude/skills/claude-bus/claude-bus send old-model lead 'x'"
refuse "send --ref before the peer" "claude-bus send --ref 1795661518000000000-1 old-model lead 'x'"
refuse "dispatch" "claude-bus dispatch old-model lead 'build it'"
refuse "send-path" "claude-bus send-path old-model lead $broot/report.md 'read this'"
refuse "forward (target is the 4th word)" "claude-bus forward lead 1795661518000000000-1 old-model 'fyi'"
refuse "a commented row with no note after the name" "claude-bus send iso lead 'x'"
refuse "the second command of a chain" "date && claude-bus send old-model lead 'x'"
GUARD_BUS_ROSTER_REFUSE=0 allow "GUARD_BUS_ROSTER_REFUSE=0 logs only" "claude-bus send old-model lead 'x'"
check "and the log says logged" "logged	to=old-model,commented" "$(lastlog)"

# --- what stays allowed ---
allow "a live roster row" "claude-bus send ci lead 'x'"
allow "the user's inbox (no roster row)" "claude-bus send boss lead 'x'"
allow "a script inbox on the list" "claude-bus send sweep-timer lead 'x'"
allow "a broadcast name on the list" "claude-bus send all lead 'x'"
allow "a commented name only in the text" "claude-bus send ci lead 'old-model is dead, take its ask'"
allow "a reply is not judged by the roster" "claude-bus reply old-model lead 1795661518000000000-1 'ok'"
allow "a peer in a variable is not judged" "claude-bus send \"\$p\" lead 'x'"
GUARD_BUS_WORKERS=$broot/restored.tsv allow "the row restored after a relaunch" "claude-bus send old-model lead 'x'"
GUARD_BUS_WORKERS=$broot/nonexistent allow "no readable roster: allowed" "claude-bus send old-model lead 'x'"
GUARD_BUS_CONFIG=$broot/none.json allow "no config and no GUARD_BUS_WORKERS: rule 15 is off" "claude-bus send old-model lead 'x'"

# --- a missing name: logged, refused only with the switch ---
allow "a name with no row is logged by default" "claude-bus send olm lead 'x'"
check "and the log says missing" "logged	to=olm,missing" "$(lastlog)"
allow "the '# worker' header is no commented row" "claude-bus send worker lead 'x'"
check "and it counts as missing, not commented" "logged	to=worker,missing" "$(lastlog)"
GUARD_BUS_ROSTER_MISSING_REFUSE=1 refuse "GUARD_BUS_ROSTER_MISSING_REFUSE=1 refuses a missing name" "claude-bus send olm lead 'x'"
check "the reason says it has no row" 1 "$(grep --count 'it has no row' <<<"$err")"
GUARD_BUS_ROSTER_MISSING_REFUSE=1 allow "the user's inbox stays allowed with the missing switch on" "claude-bus send boss lead 'x'"
GUARD_BUS_ROSTER_MISSING_REFUSE=1 allow "a listed script inbox stays allowed with the switch on" "claude-bus send tracker lead 'x'"

# --- the shared list file (off_roster_file or GUARD_BUS_OFF_ROSTER); none readable: off_roster_names ---
printf '%s\n' '# shared list' 'newwatch   # a note' 'boss' 'old-model' > "$broot/off.txt"
export GUARD_BUS_ROSTER_MISSING_REFUSE=1
GUARD_BUS_OFF_ROSTER=$broot/off.txt allow "a name in the shared file is allowed" "claude-bus send newwatch lead 'x'"
GUARD_BUS_OFF_ROSTER=$broot/off.txt refuse "the file, when readable, is the whole list" "claude-bus send sweep-timer lead 'x'"
GUARD_BUS_OFF_ROSTER=$broot/off.txt refuse "a commented roster row stays refused even when listed" "claude-bus send old-model lead 'x'"
check "and it is refused as commented" 1 "$(grep --count 'its row is commented out' <<<"$err")"
allow "no file at the configured path: off_roster_names" "claude-bus send sweep-timer lead 'x'"
cp "$broot/off.txt" "$broot/off-roster-names.txt"
allow "the configured off_roster_file is read" "claude-bus send newwatch lead 'x'"
rm "$broot/off-roster-names.txt"
printf '{"user_inbox": "boss", "roster_file": "%s"}\n' "$broot/workers.tsv" > "$broot/min.json"
GUARD_BUS_CONFIG=$broot/min.json allow "no list configured: the user's inbox is still allowed" "claude-bus send boss lead 'x'"
GUARD_BUS_CONFIG=$broot/min.json refuse "no list configured: any other missing name is refused with the switch" "claude-bus send sweep-timer lead 'x'"
unset GUARD_BUS_ROSTER_MISSING_REFUSE

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
