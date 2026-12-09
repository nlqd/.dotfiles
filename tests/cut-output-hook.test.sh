#!/usr/bin/env bash
# cut-output-hook.test.sh: pins cut-output-hook.py, the Claude Code hook that warns when `grep|rg|find... | head -n N`
# returned exactly N lines (the output was probably CUT, and an absence claim built on it is unsafe).
# Why: "only X calls it" claims that rest on `git grep ... | head --lines=12` keep coming back.
# Each case feeds the hook the JSON Claude Code would send, with a faked stdout of seq 1..K lines.
# The hook has no state; TRACKER_DIR (its error log) is a temp dir. Nothing here touches live hook files.
# Run: bash tests/cut-output-hook.test.sh                  .claude/hooks/cut-output-hook.py
#      bash tests/cut-output-hook.test.sh --script FILE    another copy (a no-op stand-in shows the firing cases red)
#      bash tests/cut-output-hook.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^\s*check "\K[^"]+' "$0"; exit 0; }
script=$here/../.claude/hooks/cut-output-hook.py
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

export TRACKER_DIR=$t/state
hook() { out=$(printf '%s' "$1" | python3 "$script" 2>"$t/err"); rc=$?; }
ctx() { jq --raw-output '.hookSpecificOutput.additionalContext // empty' <<<"$out" 2>/dev/null; }
bash_ev() { jq --null-input --arg c "$1" --arg r "${2:-}" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$r,stderr:""}}'; }
# run <command> <number of stdout lines>: the hook's output goes to $out
run() { hook "$(bash_ev "$1" "$(seq 1 "$2")")"; }
warn() { printf "cut-output: %s piped to %s %s returned exactly %s lines, so more matches may exist; do not use this output for an absence claim ('only X', 'no other'): list all matches or count them first." "$1" "$2" "$3" "$3"; }
fires() { run "$2" "$3"; check "$1" "$4" "$(ctx)"; }   # fires <name> <command> <lines> <wanted warning>
silent() { run "$2" "$3"; check "$1" "|" "$out|$(ctx)"; }   # silent <name> <command> <lines>

# --- heredoc bodies are text, not shell (found by replaying real commands: a python heredoc with 'rg ... | head -8' inside fired) ---
printf -v hd1 '%s\n' "python3 - <<'EOF'" 'print("x")' 'rg foo | head -n 3' 'EOF'
silent "a probe | head inside a heredoc body is ignored" "$hd1" 3
printf -v hd2 '%s\n' "cat <<EOF >/dev/null" 'body line' 'EOF' 'rg foo | head -n 3'
fires "a real pipeline after a heredoc still counts" "$hd2" 3 "$(warn rg head 3)"
printf -v hd3 '%s\n' "cat <<-EOF" '	rg foo | head -n 3' '	EOF'
silent "a <<- heredoc with an indented terminator is skipped" "$hd3" 3
fires "a here-string (<<<) is not a heredoc" 'rg foo <<< "x" | head -n 2' 2 "$(warn rg head 2)"
printf -v hs '%s\n' 'cat <<< "x" >/dev/null' 'rg bar | head -n 2'
fires "a line after a here-string is still shell" "$hs" 2 "$(warn rg head 2)"
printf -v hd5 '%s\n' "cat <<-EOF >/dev/null" '	body' '	EOF' 'rg foo | head -n 3'
fires "a pipeline after a <<- heredoc counts (the tab-indented terminator ended it)" "$hd5" 3 "$(warn rg head 3)"
printf -v hd4 '%s\n' "cat <<'A'" 'rg x | head -n 3' 'A' "cat <<'B'" 'rg y | head -n 3' 'B'
silent "two heredocs in one command are both skipped" "$hd4" 3

# --- each head/tail form fires at exactly N lines ---
fires "head -n 12 fires at 12 lines" 'git grep -n foo | head -n 12' 12 "$(warn 'git grep' head 12)"
fires "head -n12 fires" 'git grep -n foo | head -n12' 12 "$(warn 'git grep' head 12)"
fires "head -12 fires" 'git grep -n foo | head -12' 12 "$(warn 'git grep' head 12)"
fires "head --lines=12 fires" 'git grep -n foo | head --lines=12' 12 "$(warn 'git grep' head 12)"
fires "head --lines 12 fires" 'git grep -n foo | head --lines 12' 12 "$(warn 'git grep' head 12)"
fires "tail -n 7 fires at 7 lines" 'rg foo | tail -n 7' 7 "$(warn rg tail 7)"
fires "tail -n7 fires" 'rg foo | tail -n7' 7 "$(warn rg tail 7)"
fires "tail -7 fires" 'rg foo | tail -7' 7 "$(warn rg tail 7)"
fires "tail --lines=7 fires" 'rg foo | tail --lines=7' 7 "$(warn rg tail 7)"
fires "tail --lines 7 fires" 'rg foo | tail --lines 7' 7 "$(warn rg tail 7)"
fires "no spaces around the pipe" 'rg foo|head -3' 3 "$(warn rg head 3)"
fires "N of 1 fires" 'rg foo | head -n 1' 1 "$(warn rg head 1)"
fires "quoted numeric limit fires" 'rg foo | head -n "4"' 4 "$(warn rg head 4)"
fires "head options after the limit still read" 'rg foo | head -n 4 -q' 4 "$(warn rg head 4)"
fires "a redirect of stderr before the pipe is fine" 'rg foo 2>/dev/null | head -n 4' 4 "$(warn rg head 4)"
fires "2>&1 after head is fine" 'rg foo | head -n 4 2>&1' 4 "$(warn rg head 4)"

# --- each producer ---
for p in grep egrep fgrep rg find fd ag ack; do
  fires "producer $p fires" "$p foo . | head -n 5" 5 "$(warn "$p" head 5)"
done
fires "producer with a path prefix fires" '/usr/bin/grep -rn foo . | head -n 5' 5 "$(warn grep head 5)"
fires "env prefix before the producer" 'env LC_ALL=C grep -rn foo . | head -n 5' 5 "$(warn grep head 5)"
fires "sudo prefix before the producer" 'sudo rg foo / | head -n 5' 5 "$(warn rg head 5)"
fires "VAR=1 prefix before the producer" 'LC_ALL=C grep -rn foo . | head -n 5' 5 "$(warn grep head 5)"
fires "git -C dir grep is git grep" 'git -C /x grep foo | head -n 5' 5 "$(warn 'git grep' head 5)"
fires "a quoted pipe argument then a real pipe fires" "grep -rn '|' . | head -n 5" 5 "$(warn grep head 5)"

# --- the line count decides ---
silent "N-1 lines is silent" 'git grep -n foo | head -n 12' 11
silent "more than N lines is silent" 'git grep -n foo | head -n 12' 13
silent "no output is silent" 'git grep -n foo | head -n 12' 0
run 'git grep foo | head -n 3' 3; w=$(ctx)
hook "$(bash_ev 'git grep foo | head -n 3' "$(printf '1\n\n2\n\n3\n\n')")"
check "blank lines are not counted" "$w" "$(ctx)"
hook "$(bash_ev 'git grep foo | head -n 3' "$(printf '1\n\n2\n\n')")"
check "N-1 real lines plus blank lines is silent" "" "$(ctx)"
hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 3"},tool_response:{stdout:"1\n2\n",stderr:"warn a\n"}}')"
check "stderr lines do not count toward N" "" "$(ctx)"
silent "head -n 0 on empty output is silent" 'rg foo | head -n 0' 0

# --- other producers are normal ---
silent "git log | head is silent" 'git log --oneline | head -n 5' 5
silent "git log --grep is not git grep" 'git log --grep=foo | head -n 5' 5
silent "git status | head is silent" 'git status | head -n 5' 5
silent "ls | head is silent" 'ls | head -n 5' 5
silent "cat | head is silent" 'cat file | head -n 5' 5
silent "a grep word that is only an argument is silent" 'echo grep | head -n 5' 5
silent "a producer path named like a probe, not the command, is silent" 'cat grep.txt | head -n 5' 5

# --- needs a real pipe to head/tail with a numeric limit ---
silent "no pipe is silent" 'git grep -n foo' 5
silent "head without a pipe is silent" 'head -n 5 file' 5
silent "a redirect is not a pipe" 'rg foo > head' 5
silent "head with no limit is silent" 'rg foo | head' 10
silent "tail -n +5 (from line 5) is not a limit" 'rg foo | tail -n +5' 5
silent "head -n -5 (all but the last 5) is not a limit" 'rg foo | head -n -5' 5
silent "a stage that is not head/tail is not a limiter" 'rg foo | uniq -5' 5
silent "a non-numeric limit is silent" 'rg foo | head -n x' 5
silent "head after another stage is silent" 'rg foo | sort | head -n 5' 5
silent "head that is not last (piped on) is silent" 'rg foo | head -n 5 | sort' 5
silent "head then tail is silent" 'rg foo | head -n 5 | tail -n 5' 5
silent "head redirected to a file prints nothing: silent" 'rg foo | head -n 5 > out.txt' 0
silent "wc after the probe is silent" 'rg foo | wc -l' 5

# --- quotes: a pipe inside a quoted argument is not an operator ---
silent "single-quoted | head is silent" "grep -rn 'a | head -n 5' ." 5
silent "double-quoted | head is silent" 'grep -rn "a | head -n 5" .' 5
silent "an echo of the whole thing is silent" 'echo "grep x | head -n 5"' 5
silent "a quoted pipe then no head is silent" "grep -rn 'x|y' ." 5
silent "unbalanced quote is silent, no crash" "grep -rn 'x | head -n 5" 5
check "unbalanced quote exits 0" 0 "$rc"

# --- several pipelines in one command: the one with the probe is judged ---
fires "cd && probe | head" 'cd /x && git grep foo | head -n 5' 5 "$(warn 'git grep' head 5)"
fires "cd ; probe | head" 'cd /x; git grep foo | head -n 5' 5 "$(warn 'git grep' head 5)"
fires "probe | head || true" 'git grep foo | head -n 5 || true' 5 "$(warn 'git grep' head 5)"
fires "probe | head after a newline" 'cd /x
git grep foo | head -n 5' 5 "$(warn 'git grep' head 5)"
silent "a head pipeline of a non-probe, then a probe with no head" 'git log | head -n 5 && grep foo f' 5
silent "probe | wc then ls | head is silent" 'grep foo f | wc -l; ls | head -n 5' 5
fires "second pipeline is the probe" 'ls | wc -l && rg foo | tail -n 5' 5 "$(warn rg tail 5)"
silent "extra output after the probe pipeline makes the count differ: silent" 'git grep foo | head -n 5; echo done' 6

# --- the line is exactly one line, JSON shaped like the other hooks ---
run 'git grep foo | head -n 5' 5
check "output is hookSpecificOutput with the event name" "PostToolUse" "$(jq --raw-output '.hookSpecificOutput.hookEventName' <<<"$out")"
check "the warning is one line" 1 "$(ctx | wc -l)"
check "exit 0" 0 "$rc"
check "stdout is a single JSON document" 1 "$(jq --slurp 'length' <<<"$out")"

# --- tool_response shapes ---
hook "$(jq --null-input --arg r "$(seq 1 5)" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"},tool_response:$r}')"
check "tool_response as a plain string works" "$(warn rg head 5)" "$(ctx)"
hook "$(jq --null-input --arg r "$(seq 1 4)" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"},tool_response:$r}')"
check "tool_response as a plain string, N-1 lines, is silent" "" "$(ctx)"
hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"},tool_response:{}}')"
check "tool_response with no stdout is silent" "" "$out"
hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"}}')"
check "no tool_response at all is silent, exit 0" "0 " "$rc $out"
hook "$(jq --null-input --arg r "$(seq 1 5)" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"},tool_response:{output:$r}}')"
check "tool_response with output instead of stdout works" "$(warn rg head 5)" "$(ctx)"

# --- other tools and events ---
hook "$(jq --null-input --arg r "$(seq 1 5)" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{command:"rg foo | head -n 5"},tool_response:$r}')"
check "a non-Bash tool is silent" "" "$out"
hook "$(jq --null-input --arg r "$(seq 1 5)" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"rg foo | head -n 5"},tool_response:$r}')"
check "a non-PostToolUse event is silent" "" "$out"
hook "$(jq --null-input '{hook_event_name:"Stop",last_assistant_message:"rg foo | head -n 5"}')"
check "Stop is silent" "" "$out"
hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{},tool_response:{stdout:"1"}}')"
check "no command is silent, exit 0" "0 " "$rc $out"
hook "$(jq --null-input '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:null},tool_response:{stdout:"1"}}')"
check "a null command is silent, exit 0" "0 " "$rc $out"
DBOX_LANE=worker run 'rg foo | head -n 5' 5
check "no lane gate: a worker lane fires too" "$(warn rg head 5)" "$(ctx)"
( unset DBOX_LANE; run 'rg foo | head -n 5' 5; echo "$(ctx)" > "$t/r" )
check "no lane at all fires too" "$(warn rg head 5)" "$(cat "$t/r")"

# --- robustness ---
rm --recursive --force "$t/state"; hook "not json at all"
check "bad stdin: exit 0, no output" "0 " "$rc $out"
check "bad stdin: the error is logged to TRACKER_DIR/errors" 1 "$([ -s "$t/state/errors" ] && echo 1 || echo 0)"
hook ""
check "empty stdin: exit 0" 0 "$rc"
hook '[1,2,3]'
check "stdin that is JSON but not an object: exit 0, no output" "0 " "$rc $out"
hook '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":"rg foo | head -n 5","tool_response":{"stdout":"1\n2\n3\n4\n5"}}'
check "tool_input that is not an object: exit 0, no output" "0 " "$rc $out"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
