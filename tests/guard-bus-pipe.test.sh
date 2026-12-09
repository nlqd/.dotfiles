#!/usr/bin/env bash
# guard-bus-pipe.test.sh: pins guard-bus-pipe.py, the PreToolUse hook that refuses a claude-bus send piped into a
# command that hides its exit status.
# Why: a pipe's status is its last command's, so a refused send (exit 3) looked like a delivery and briefs were lost.
# The hook only reads stdin; its refusal log is a temp file.
# Run: bash tests/guard-bus-pipe.test.sh                  .claude/hooks/guard-bus-pipe.py
#      bash tests/guard-bus-pipe.test.sh --script FILE    another copy (a missing or no-op stand-in shows the cases red)
#      bash tests/guard-bus-pipe.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow|raw) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_BUS_PIPE_SCRIPT:-$here/../.claude/hooks/guard-bus-pipe.py}
[ "${1:-}" = --script ] && script=$2
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$here/../.claude/hooks/guard-zsh.py}
[ -f "$GUARD_ZSH_PATH" ] || { echo "no tokenizer at $GUARD_ZSH_PATH (set GUARD_ZSH_PATH)"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export GUARD_BUS_PIPE_LOG=$t/pipe.tsv
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(printf '%s' "$1" | DBOX_LANE=lane-a python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
bash_json() { jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
refuse() { feed "$(bash_json "$2")"; check "refuse: $1" 2 "$rc"; }
allow() { feed "$(bash_json "$2")"; check "allow: $1" 0 "$rc"; }
raw() { feed "$2"; check "allow: $1" 0 "$rc"; }

# --- a send piped into anything that keeps or drops its status blindly ---
refuse "send piped into tail" "claude-bus send peer me 'brief' | tail -1"
refuse "send piped into head" "claude-bus send peer me 'brief' 2>&1 | head -3"
refuse "send-path piped into tail" "claude-bus send-path peer me /tmp/brief.md 'read it' | tail -1"
refuse "dispatch piped into sed" "claude-bus dispatch peer me 'task' | sed 's/x/y/'"
refuse "reply piped into cut" "claude-bus reply peer me 1-2 done 'ok' | cut -d' ' -f2"
refuse "the bash <path>/claude-bus form" "bash ~/.claude/skills/claude-bus/claude-bus send peer me 'x' | tail -1"
refuse "|& is a pipe too" "claude-bus send peer me 'x' |& tail -1"
refuse "an inverted grep drops the failure" "claude-bus send peer me 'x' 2>&1 | rg --invert-match '^next:'"
refuse "-v in a flag cluster is inverted" "claude-bus send peer me 'x' | grep -iv next"
refuse "a grep that does not match the sent line" "claude-bus send peer me 'x' | grep delivered"
refuse "a grep, then tail" "claude-bus send peer me 'x' | grep sent | tail -1"
refuse "after an assignment" "X=1 claude-bus send peer me 'x' | tail -1"
refuse "the second command of a chain" "date && claude-bus send peer me 'x' | tail -1"
refuse "inside a for loop body" "for p in a b; do claude-bus send \$p me 'x' | tail -1; done"
refuse "pipefail set after the send does not count" "claude-bus send peer me 'x' | tail -1; set -o pipefail"
feed "$(bash_json "claude-bus send peer me 'x' | tail -1")"
check "the reason names the command" 1 "$(grep --count 'piped into tail' <<<"$err")"
check "the reason gives the fixes" 1 "$(grep --count 'set -o pipefail' <<<"$err")"
check "a refusal is logged with lane and command" "lane-a tail" "$(tail --lines=1 "$GUARD_BUS_PIPE_LOG" | cut --fields=2,3 --output-delimiter=" ")"

# --- what keeps the status ---
allow "a send with no pipe" "claude-bus send peer me 'x'"
allow "a send to /dev/null then echo" "claude-bus send peer me 'x' >/dev/null && echo sent"
allow "grep for the sent line" "claude-bus send peer me 'x' | grep '^sent'"
allow "rg for the sent line" "claude-bus send peer me 'x' 2>&1 | rg 'sent [0-9-]+ ->'"
allow "grep -e for the sent line" "claude-bus send peer me 'x' | grep -e sent"
allow "grep --regexp= for the sent line" "claude-bus send peer me 'x' | grep --regexp=sent"
allow "set -o pipefail first" "set -o pipefail; claude-bus send peer me 'x' | tail -1"
allow "setopt pipefail first (zsh)" "setopt pipe_fail; claude-bus send peer me 'x' | tail -1"
allow "a drain piped is not a send" "claude-bus drain me | tail -5"
allow "a pipe into the send is fine" "echo x | claude-bus send peer me 'x'"
allow "2>&1 alone is a redirect, not a pipe" "claude-bus send peer me 'x' 2>&1"
allow "a send in quotes" "echo \"claude-bus send peer me 'x' | tail -1\""
allow "a send in a heredoc body" $'cat > notes.md <<\'EOF\'\nclaude-bus send peer me x | tail -1\nEOF'
allow "a command with no claude-bus" "ls | tail -1"

# --- robustness ---
raw "garbage stdin" 'not json'
raw "a non-Bash tool" "$(jq --null-input '{tool_name:"Read",tool_input:{file_path:"x"}}')"
raw "command is not a string" '{"tool_name":"Bash","tool_input":{"command":5}}'
GUARD_ZSH_PATH=/nonexistent feed "$(bash_json "claude-bus send peer me 'x' | tail -1")"
check "a missing tokenizer allows (a broken guard never blocks)" 0 "$rc"
GUARD_BUS_PIPE_LOG=/nonexistent/dir/x.tsv feed "$(bash_json "claude-bus send peer me 'x' | tail -1")"
check "an unwritable log still refuses" 2 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
