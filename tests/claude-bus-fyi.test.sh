#!/usr/bin/env bash
# claude-bus --fyi and bus-watch.sh: news that needs no action must not wake the receiver, and must still be read.
# Why: every wake re-reads the receiver's whole context, and most of a coordinator's mail was "noted".
# Everything runs in a temp bus root. Run: bash tests/claude-bus-fyi.test.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
bus_cmd=${BUS_SCRIPT:-$here/../.claude/skills/claude-bus/claude-bus}
watch=${WATCH_SCRIPT:-$here/../.claude/skills/claude-bus/bus-watch.sh}
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export CLAUDE_BUS_ROOT=$t/bus CLAUDE_BUS_TRUST_CONF=$t/trust.conf
unset DBOX_LANE CLAUDE_BUS_LANE_DIRS
printf 'feed low\nlead high\nbuild high\n' > "$t/trust.conf"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
bus() { bash "$bus_cmd" "$@" 2>/dev/null; }
inbox=$CLAUDE_BUS_ROOT/inbox/lead
kinds() { cat "$inbox"/*.msg 2>/dev/null | jq --raw-output '.kind' | sort | tr '\n' ' '; }
body() { jq --raw-output '.body' "$inbox"/*.msg 2>/dev/null; }
clear_inbox() { rm --force "$inbox"/*.msg; }
run_watch() { BUS_WATCH_GRACE=1 timeout "${1:-5}" bash "$watch" lead 2>/dev/null; }
bus init lead >/dev/null; bus init build >/dev/null

bus send --fyi lead build "sweep clean" >/dev/null
check "send --fyi publishes kind fyi" "fyi " "$(kinds)"
check "the flag is not part of the body" "sweep clean" "$(body)"
clear_inbox; bus send lead build --fyi "noted" >/dev/null
check "--fyi right after the names works too" "fyi noted" "$(kinds)$(body)"
clear_inbox; bus send lead build "noted --fyi" >/dev/null
check "--fyi inside the body is plain text" "msg " "$(kinds)"
clear_inbox; echo note > "$t/digest.txt"; bus send-path --fyi lead build "$t/digest.txt" "digest" >/dev/null
check "send-path --fyi publishes kind fyi with the path" "fyi [path] $t/digest.txt" "$(kinds)$(body | head --lines=1)"
clear_inbox; bus send lead --fyi build "x" >/dev/null
check "--fyi where a name goes is refused" "7" "$?"
check "and nothing is published" "" "$(kinds)"
bus dispatch --fyi lead build "x" >/dev/null
check "dispatch has no --fyi and refuses it" "7" "$?"

bus send --fyi lead build "noted" >/dev/null
check "the watch stays silent on fyi mail" "" "$(run_watch)"
check "the stale check skips an unread fyi" "" "$(bash -c 'source "$1"; oldest_msg lead skip' _ "$bus_cmd")"
check "drain still prints it" "1" "$(bus drain lead | grep --count '\[fyi\]')"
check "a drained fyi is not acked" "0" "$(find "$CLAUDE_BUS_ROOT/inbox/build" -name '*.msg' | wc --lines)"
bus send lead build "real ask" >/dev/null
check "the watch wakes on a real message" "bus: 1 real msg (from: 1 build ) waiting - drain lead" "$(run_watch)"
check "each wake is logged once" "1" "$(grep --count $'\tfirst\t' "$CLAUDE_BUS_ROOT/wake-log/lead.tsv" 2>/dev/null)"
check "BUS_WATCH_ONCE exits after the first line" "0" "$(BUS_WATCH_ONCE=1 run_watch 8 >/dev/null; echo $?)"
mkdir "$CLAUDE_BUS_ROOT/quiet-senders"; echo build > "$CLAUDE_BUS_ROOT/quiet-senders/lead"
check "a quiet sender does not wake the agent" "" "$(run_watch)"

for k in path fyi; do
  jq --null-input --arg k "$k" '{from:"feed", to:"lead", lane:"feed", trust:"low", kind:$k, id:"1", ts:"1", ref:"",
    body:"[path] /etc/hostname\nnote: x"}' > "$t/$k.json"
  check "a low-trust $k message pointing outside its lane dir is a violation" "true" \
    "$(bus verify-file lead "$t/$k.json" | jq --raw-output '.path_violation')"
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
