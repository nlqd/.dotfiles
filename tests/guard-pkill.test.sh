#!/usr/bin/env bash
# guard-pkill.test.sh: pins guard-pkill.py, the PreToolUse hook that previews a kill-by-pattern and asks for the count.
# Each case feeds the hook the JSON Claude Code sends. pgrep is a stub that prints fixed rows, and GUARD_ANCESTORS
# fakes the caller's process chain, so no real process is looked up and nothing is ever killed.
# Run: bash tests/guard-pkill.test.sh                  .claude/hooks/guard-pkill.py
#      bash tests/guard-pkill.test.sh --script FILE    another copy
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-pkill.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT

cat > "$t/pgrep" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
[ -n "${STUB_RC:-}" ] && exit "$STUB_RC"
[ -s "$STUB_ROWS" ] || exit 1
cat "$STUB_ROWS"
EOF
chmod +x "$t/pgrep"
export GUARD_PGREP=$t/pgrep STUB_CALLS=$t/calls STUB_ROWS=$t/rows GUARD_ANCESTORS=1,2
unset GUARD_PKILL_HINT STUB_RC
two_rows() { printf '4242 python3 -m jupyter lab\n4243 python3 -m jupyter notebook\n' > "$STUB_ROWS"; }
no_rows() { : > "$STUB_ROWS"; }

pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { : > "$STUB_CALLS"; out=$(printf '%s' "$1" | python3 -I "$script" 2>"$t/err"); rc=$?; }
bash_json() { jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
has() { grep --quiet --fixed-strings -- "$1" "$t/err" && echo yes || echo no; }
# refuse "name" 'command' [text the reason must contain]
refuse() { feed "$(bash_json "$2")"; check "refuse: $1" 2 "$rc"
           [ -n "${3:-}" ] && check "refuse: $1 (reason has '$3')" yes "$(has "$3")"; }
allow() { feed "$(bash_json "$2")"; check "allow: $1" "0/" "$rc/$(cat "$t/err")"; }

# --- never confirmable ---
two_rows
refuse "pkill -f with an empty pattern" "pkill -f ''" "empty or missing pattern"
refuse "pkill with no pattern" "pkill" "empty or missing pattern"
refuse "sudo pkill -f with an empty pattern" "sudo pkill -f ''" "empty or missing pattern"
refuse "a pattern that matches this command line" "pkill -f jupyter" "[j]upyter"
GUARD_ANCESTORS=1,4242 refuse "a match on the caller's own chain" "pkill -f '[j]upyter'" "would kill YOU"

# --- preview, then confirm with the count ---
refuse "pkill -f previews the matches" "pkill -f '[j]upyter'" "would terminate 2"
check "the preview lists each pid" yes "$(has '4243 python3 -m jupyter notebook')"
check "the preview names the confirm form" yes "$(has 'PKILL_CONFIRM=2')"
check "the preview ran pgrep with the pattern" "--list-full -f [j]upyter" "$(cat "$STUB_CALLS")"
allow "PKILL_CONFIRM with the right count" "PKILL_CONFIRM=2 pkill -f '[j]upyter'"
allow "trailing pkill-confirm comment with the right count" "pkill -f '[j]upyter' # pkill-confirm:2"
refuse "a stale count" "PKILL_CONFIRM=3 pkill -f '[j]upyter'" "you confirmed 3, but now it would terminate 2"
refuse "killall previews by exact name" "killall jupyter-lab" "would terminate 2"
check "killall previews with -x" "--list-full -x jupyter-lab" "$(cat "$STUB_CALLS")"
refuse "kill of a pgrep -f substitution" "kill \$(pgrep -f '[j]upyter')" "would terminate 2"
refuse "pgrep -f piped into kill" "pgrep -f '[j]upyter' | kill" "would terminate 2"
no_rows
refuse "nothing matches" "pkill -f '[j]upyter'" "nothing matches"
check "nothing to confirm when nothing matches" no "$(has 'PKILL_CONFIRM=')"
two_rows
STUB_RC=2 refuse "pgrep fails" "pkill -f '[j]upyter'" "could not run the read-only preview"

# --- the optional hint ---
refuse "no hint by default" "pkill -f ''"
check "no hint by default (no 'Or use')" no "$(has 'Or use:')"
GUARD_PKILL_HINT='safe-kill PATTERN' refuse "GUARD_PKILL_HINT is suggested" "pkill -f ''" "Or use: safe-kill PATTERN"

# --- not a kill-by-pattern ---
allow "pkill by exact name without -f" "pkill jupyter-lab"
check "pkill without -f runs no preview" "" "$(cat "$STUB_CALLS")"
allow "pgrep -f alone only lists" "pgrep -f '[j]upyter'"
allow "kill of a pid" "kill 4242"
allow "pkill inside quoted text" "echo 'pkill -f x'"
allow "plain command" "ls -la"

# --- robustness ---
feed 'not json at all'; check "allow: garbage stdin" 0 "$rc"
feed "$(jq --null-input '{tool_name:"Write",tool_input:{command:"pkill -f x"}}')"; check "allow: non-Bash tool" 0 "$rc"
allow "unterminated quote" "pkill -f 'oops"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
