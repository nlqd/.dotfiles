#!/usr/bin/env bash
# guard-devnull.test.sh: pins guard-devnull.py, the PreToolUse hook that refuses throwing stderr away in the lanes
# named by GUARD_DEVNULL_LANES. No side effects: the hook only reads stdin.
# Run: bash tests/guard-devnull.test.sh                  .claude/hooks/guard-devnull.py
#      bash tests/guard-devnull.test.sh --script FILE    another copy (a mutant)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-devnull.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
export GUARD_DEVNULL_LANES=ops,build
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
# feed <tool_name> <tool_input json>
feed() { err=$(jq --null-input --arg t "$1" --argjson i "$2" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$i}' \
               | DBOX_LANE=${LANE-ops} python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
cmd() { jq --null-input --compact-output --arg c "$1" '{command:$c}'; }
refuse() { feed Bash "$(cmd "$2")"; check "refuse: $1" 2 "$rc"; }
allow() { feed Bash "$(cmd "$2")"; check "allow: $1" 0 "$rc"; }

# --- commands that hide stderr ---
refuse "2>/dev/null" "ls nope 2>/dev/null"
refuse "2>> /dev/null" "ls nope 2>> /dev/null"
refuse "quoted target" 'ls nope 2>"/dev/null"'
refuse "&>/dev/null" "make &>/dev/null"
refuse "&>>/dev/null" "make &>>/dev/null"
refuse ">&/dev/null" "make >&/dev/null"
refuse "closing stderr" "make 2>&-"
refuse ">/dev/null 2>&1" "make >/dev/null 2>&1"
refuse ">/dev/null <in 2>&1" "make >/dev/null <in 2>&1"
refuse "inside \$(...)" 'x=$(git rev-parse HEAD 2>/dev/null)'
refuse "inside bash -c '...'" "bash -c 'make 2>/dev/null'"
refuse "inside ssh '...'" "ssh host 'journalctl 2>/dev/null'"
refuse "a note that only mentions it" "echo 'never use 2>/dev/null'"
LANE=build refuse "the second listed lane" "ls 2>/dev/null"
feed Monitor "$(cmd "tail -f log 2>/dev/null")"; check "refuse: Monitor command" 2 "$rc"

# --- stderr stays visible ---
allow "stdout alone to /dev/null" "make >/dev/null"
allow "stderr to a file" "make 2>run.err"
allow "2>&1 into a log" "make >run.out 2>&1"
allow ">/dev/null then 2>&1 in the next command" "make >/dev/null; other 2>&1"
allow "plain command" "ls -la"

# --- lane scope ---
LANE=web allow "a lane not listed" "ls 2>/dev/null"
LANE= allow "no lane (host session)" "ls 2>/dev/null"
err=$(jq --null-input --argjson i "$(cmd 'ls 2>/dev/null')" '{tool_name:"Bash",tool_input:$i}' \
      | env --unset=GUARD_DEVNULL_LANES DBOX_LANE=ops python3 -I "$script" 2>&1 >/dev/null); check "allow: GUARD_DEVNULL_LANES unset" 0 "$?"
LANE=op allow "a lane name that is only a prefix of a listed one" "ls 2>/dev/null"

# --- lane scripts ---
write() { jq --null-input --compact-output --arg p "$1" --arg c "$2" '{file_path:$p,content:$c}'; }
feed Write "$(write /home/u/.cache/claude-bus/lanes/ops/run.sh 'make 2>/dev/null')"; check "refuse: Write of a lane .sh" 2 "$rc"
feed Write "$(write /home/u/.cache/claude-bus/lanes/ops/sub/run.bash 'make 2>/dev/null')"; check "refuse: Write of a nested lane .bash" 2 "$rc"
feed Edit '{"file_path":"/x/lanes/ops/run.sh","old_string":"a","new_string":"make 2>/dev/null"}'; check "refuse: Edit of a lane .sh" 2 "$rc"
feed MultiEdit '{"file_path":"/x/lanes/ops/run.sh","edits":[{"new_string":"ok"},{"new_string":"make &>/dev/null"}]}'; check "refuse: MultiEdit, second edit" 2 "$rc"
feed Write "$(write /x/lanes/web/run.sh 'make 2>/dev/null')"; check "allow: another lane's script" 0 "$rc"
feed Write "$(write /x/lanes/ops/notes.md 'make 2>/dev/null')"; check "allow: a lane file that is not a script" 0 "$rc"
feed Write "$(write /x/elsewhere/run.sh 'make 2>/dev/null')"; check "allow: a script outside the lane dir" 0 "$rc"
feed Write "$(write /x/lanes/ops/run.sh 'make >/dev/null')"; check "allow: a lane script hiding only stdout" 0 "$rc"

# --- the refusal ---
feed Bash "$(cmd 'ls 2>/dev/null')"
case "$err" in *"Refused by guard-devnull"*".err"*) check "refusal names the fix" yes yes ;; *) check "refusal names the fix" yes "$err" ;; esac

# --- robustness ---
err=$(printf 'not json' | DBOX_LANE=ops python3 -I "$script" 2>&1); check "allow: garbage stdin" "0/" "$?/$err"
feed Read '{"file_path":"/x/lanes/ops/run.sh"}'; check "allow: a tool out of scope" 0 "$rc"
feed Bash '{"command":null}'; check "allow: null command" 0 "$rc"

echo "SUMMARY pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
