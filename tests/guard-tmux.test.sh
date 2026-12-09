#!/usr/bin/env bash
# guard-tmux.test.sh: pins guard-tmux.py, the PreToolUse hook that refuses tmux send-keys / pipe-pane into a pane
# we are not meant to drive, and capture-pane of an editor or pager.
# Why: an agent once typed into the user's own vim pane and captured an editor pane that held a credentials note.
# Safety: the hook resolves the target through GUARD_TMUX; this suite points it at a FAKE script that answers from a
# table, and GUARD_ROSTER at a temp roster. It refuses to run otherwise. The real tmux is never called.
# Run: bash tests/guard-tmux.test.sh                  .claude/hooks/guard-tmux.py
#      bash tests/guard-tmux.test.sh --script FILE    another copy (a missing or no-op stand-in shows the cases red)
#      bash tests/guard-tmux.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow|silent|raw|check) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_TMUX_SCRIPT:-$here/../.claude/hooks/guard-tmux.py}
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT

# --- fake tmux: answers display-message from a table, logs every call ---
cat > "$t/table.tsv" <<'TABLE'
%shell	work:1.1	zsh
%bashp	work:1.2	bash
%vim	work:2.1	vim
%nvim	work:3.1	nvim
%less	work:4.1	less
%man	work:5.1	man
%nano	work:6.1	nano
%claudeR	agents:2.1	claude
agents:2	agents:2.1	claude
%vimR	agents:3.1	vim
%claudeX	other:1.1	claude
%winform	agents:5.2	claude
%winformvim	agents:5.3	vim
%blank	-	-
%ghost	ghost:9.9	claude
$P	work:2.1	vim
${P}	work:2.1	vim
$(cat /tmp/p)	work:2.1	vim
$	work:2.1	vim
`cat /tmp/p`	work:2.1	vim
`x`	work:2.1	vim
work:$W	work:2.1	vim
mywin	work:2.1	vim
%watch	agents:7.1	bash	a1-watch
%watchz	agents:7.2	bash	ci-watch
%probe	agents:8.1	bash	probe-host
%memain	main:1.1	claude
%meagents	agents:9.1	claude
%memainx	mainx:1.1	claude
%mainvim	main:1.2	vim
%node	agents:5.3	node
cw:draft-reply-due	cw:1.1	bash	stuck-job-watch
cw:draft-reply-due.1	cw:1.1	bash	stuck-job-watch
cw:stuck	cw:1.1	bash	stuck-job-watch
cw:stuck-job-watch	cw:1.1	bash	stuck-job-watch
cw:stuck-job-watch.1	cw:1.1	bash	stuck-job-watch
cw:1	cw:1.1	bash	stuck-job-watch
cw:1.1	cw:1.1	bash	stuck-job-watch
cw:!	cw:1.1	bash	stuck-job-watch
cw:@7	cw:1.1	bash	stuck-job-watch
cw:a.b	cw:3.1	bash	a.b
claude:1	claude-helpers:1.1	bash	stuck-job-watch
claude-helpers:1	claude-helpers:1.1	bash	stuck-job-watch
=cw:=stuck-job-watch	cw:1.1	bash	stuck-job-watch
=cw:=stuck	cw:1.1	bash	stuck-job-watch
claude	claude-helpers:0.1	bash	first
claude-helpers	claude-helpers:0.1	bash	first
stuck	cw:1.1	bash	stuck-job-watch
stuck-job-watch	cw:1.1	bash	stuck-job-watch
TABLE
cat > "$t/fake-tmux" <<'FAKE'
#!/usr/bin/env bash
# FAKE-TMUX-MARKER
echo "$*" >> "$FAKE_LOG"
fmt=${!#}
while [ "${1:-}" != display-message ] && [ $# -gt 0 ]; do shift; done
[ "${1:-}" = display-message ] || exit 1
tgt=""; while [ $# -gt 0 ]; do [ "$1" = -t ] && tgt=$2; shift; done
row=$(awk -F'\t' -v k="$tgt" '$1==k {print $2 "|" $3 "|" $4}' "$FAKE_TABLE")
[ -n "$row" ] || exit 1
[ "$row" = "-|-|" ] && exit 0
# the caller lookup asks for the session name only
[ "$fmt" = '#{session_name}' ] && { echo "${row%%:*}"; exit 0; }
echo "$row"
FAKE
chmod +x "$t/fake-tmux"
printf '# worker\tpane\n# comment line\nlead\tagents:2.1\tLead\nhelper\tagents:3.1\tHelper\nwin\tagents:5\tx\nbad\tnone\tx\nbad2\t-\tx\n# old\tghost:9.9\tx\n' > "$t/roster.tsv"
: > "$t/calls.log"
# the caller's own pane is set per case below; the host value must not leak in
unset TMUX_PANE GUARD_TMUX_OWNER_SESSION
export GUARD_TMUX=$t/fake-tmux GUARD_ROSTER=$t/roster.tsv FAKE_TABLE=$t/table.tsv FAKE_LOG=$t/calls.log
# refusals are counted in a log; test refusals must not reach the real one
export GUARD_TMUX_LOG=$t/refusals.log

# precheck: never run against the real tmux or the live roster
[ "$GUARD_TMUX" = "$t/fake-tmux" ] && grep --quiet FAKE-TMUX-MARKER "$GUARD_TMUX" || { echo "REFUSING TO RUN: GUARD_TMUX is not the fake"; exit 1; }
[ "$GUARD_ROSTER" = "$t/roster.tsv" ] && [ "${GUARD_ROSTER#/tmp/}" != "$GUARD_ROSTER" -o "${GUARD_ROSTER#"${TMPDIR:-/tmp}"/}" != "$GUARD_ROSTER" ] || { echo "REFUSING TO RUN: GUARD_ROSTER is not a temp roster"; exit 1; }
[ "${1:-}" = --script ] && [ ! -f "$script" ] && echo "(script missing: $script, every case runs red)"

pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

feed() { out=$(printf '%s' "$1" | python3 -I "$script" 2>"$t/err"); rc=$?; }
bash_json() { jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
has() { grep --quiet --fixed-strings -- "$1" "$t/err" && echo yes || echo no; }
# refuse "name" 'command' [text the reason must contain]
refuse() { feed "$(bash_json "$2")"; check "refuse: $1" 2 "$rc"
           [ -n "${3:-}" ] && check "refuse: $1 (reason has '$3')" yes "$(has "$3")"; }
allow() { feed "$(bash_json "$2")"; check "allow: $1" 0 "$rc"; }
silent() { feed "$(bash_json "$2")"; check "silent: $1" "0/" "$rc/$(cat "$t/err")"; }
raw() { feed "$2"; check "allow: $1" 0 "$rc"; }

# --- send-keys ---
allow "send-keys to a shell pane" "tmux send-keys -t %shell 'ls' Enter"
allow "send-keys to a bash pane" "tmux send-keys -t %bashp 'ls' Enter"
refuse "send-keys to a vim pane" "tmux send-keys -t %vim 'ihello' Enter"
refuse "send-keys to an nvim pane" "tmux send-keys -t %nvim x"
refuse "send-keys to a nano pane" "tmux send-keys -t %nano x"
allow "send-keys to a roster pane running claude" "tmux send-keys -t %claudeR 'hi' Enter"
allow "send-keys by the agents:2 window form" "tmux send-keys -t agents:2 'hi' Enter"
allow "send-keys to a window-form roster entry (any pane of the window)" "tmux send-keys -t %winform 'hi' Enter"
allow "send-keys to a roster pane running vim is still allowed (roster wins for send)" "tmux send-keys -t %vimR x"
refuse "send-keys to a non-roster pane running claude" "tmux send-keys -t %claudeX 'hi' Enter"
allow "send-keys to a vim pane of a window-form roster window (roster wins for send)" "tmux send-keys -t %winformvim x"
refuse "capture-pane of a vim pane of a window-form roster window" "tmux capture-pane -p -t %winformvim"
allow "send-keys to a nonexistent pane" "tmux send-keys -t %nope x"
allow "send-keys without -t" "tmux send-keys 'ls' Enter"
refuse "send-keys glued -t" "tmux send-keys -t%vim x"
allow "send-keys glued -t to a shell" "tmux send-keys -t%shell x"
refuse "send alias" "tmux send -t %vim x"
refuse "send-keys -l -t" "tmux send-keys -l -t %vim x"
refuse "send-keys -N 3 -t" "tmux send-keys -N 3 -t %vim x"
refuse "send-keys -Nt then -t (N takes a glued value)" "tmux send-keys -Nt -t %vim x"
refuse "capture-pane -bt then -t (b takes a glued value)" "tmux capture-pane -bt -t %vim"
refuse "capture-pane -St then -t (S takes a glued value)" "tmux capture-pane -St -t %vim"
refuse "capture-pane -Et then -t (E takes a glued value)" "tmux capture-pane -Et -t %vim"
refuse "commented-out roster line is not a roster pane" "tmux send-keys -t %ghost x"
refuse "send-keys cluster -lt" "tmux send-keys -lt %vim x"
refuse "send-keys with -L before the subcommand" "tmux -L other send-keys -t %vim x"
refuse "send-keys with -S before the subcommand" "tmux -S /tmp/sock send-keys -t %vim x"
refuse "send-keys with -f before the subcommand" "tmux -f /dev/null send-keys -t %vim x"
refuse "send-keys with glued -Lname" "tmux -Lother send-keys -t %vim x"
refuse "send-keys with several global flags" "tmux -2 -L a -S /s send-keys -t %vim x"
refuse "-t after the keys is still read as the target (conservative)" "tmux send-keys Enter -t %vim"
refuse "double-quoted target" 'tmux send-keys -t "%vim" x'
refuse "window name target resolved by tmux" "tmux send-keys -t mywin x"
refuse "reason names the target, the resolved pane, the command" "tmux send-keys -t %vim x" "send-keys to %vim (work:2.1) which runs 'vim': not a shell and not a roster pane. If this is the user's pane, do not type into it; ask."
refuse "reason starts with the guard name" "tmux send-keys -t %vim x" "Refused by guard-tmux: "

# --- an agent once sent C-c to a window name that did not exist. Measured on tmux: display-message (the guard's
# probe) answers a missing name with the ACTIVE window, send-keys fails on it, and a name PREFIX (window or session)
# makes send-keys hit the longer name. The fake answers like display-message.
refuse "send-keys to a window name that does not exist (tmux picks another window)" "tmux send-keys -t cw:draft-reply-due ls Enter" "not a window named 'draft-reply-due'"
refuse "send-keys C-c to a missing window name" "tmux send-keys -t cw:draft-reply-due C-c"
refuse "send-keys to a missing window name with a pane suffix" "tmux send-keys -t cw:draft-reply-due.1 ls Enter"
refuse "send-keys to a window name prefix (tmux matches the longer name)" "tmux send-keys -t cw:stuck ls Enter"
refuse "pipe-pane to a missing window name" "tmux pipe-pane -t cw:draft-reply-due 'cat >> /tmp/x'"
allow "send-keys to the exact window name" "tmux send-keys -t cw:stuck-job-watch ls Enter"
allow "send-keys to the exact window name with a pane suffix" "tmux send-keys -t cw:stuck-job-watch.1 ls Enter"
allow "send-keys by window index" "tmux send-keys -t cw:1 ls Enter"
allow "send-keys by window index and pane" "tmux send-keys -t cw:1.1 ls Enter"
allow "send-keys to a special window token" "tmux send-keys -t 'cw:!' ls Enter"
allow "send-keys to a window id" "tmux send-keys -t cw:@7 ls Enter"
allow "send-keys to an exact window name holding a dot" "tmux send-keys -t cw:a.b ls Enter"
refuse "send-keys to a session name prefix (tmux matches the longer session)" "tmux send-keys -t claude:1 ls Enter" "not a session named 'claude'"
allow "send-keys to the exact session name and index" "tmux send-keys -t claude-helpers:1 ls Enter"
allow "send-keys in the =exact form" "tmux send-keys -t =cw:=stuck-job-watch ls Enter"
refuse "send-keys in the =exact form to a prefix" "tmux send-keys -t =cw:=stuck ls Enter"
refuse "send-keys to a bare session prefix (claude would hit claude-helpers)" "tmux send-keys -t claude ls Enter" "neither the session nor the window is named 'claude'"
refuse "send-keys to a bare window prefix" "tmux send-keys -t stuck ls Enter"
allow "send-keys to a bare exact session name" "tmux send-keys -t claude-helpers ls Enter"
allow "send-keys to a bare exact window name" "tmux send-keys -t stuck-job-watch ls Enter"
allow "capture-pane of a missing window name is a read, not refused here" "tmux capture-pane -p -t cw:draft-reply-due"

# --- capture-pane ---
refuse "capture-pane of vim" "tmux capture-pane -p -t %vim"
refuse "capture-pane of nvim" "tmux capture-pane -p -t %nvim"
refuse "capture-pane of less" "tmux capture-pane -p -t %less"
refuse "capture-pane of man" "tmux capture-pane -p -t %man"
refuse "capture-pane of nano" "tmux capture-pane -p -t %nano"
allow "capture-pane of a shell" "tmux capture-pane -p -t %shell"
allow "capture-pane of a roster pane running claude" "tmux capture-pane -p -t %claudeR"
allow "capture-pane of a non-roster pane running claude" "tmux capture-pane -p -t %claudeX"
refuse "capture-pane of a roster pane running vim" "tmux capture-pane -p -t %vimR"
refuse "capturep alias" "tmux capturep -p -t %vim"
refuse "capture-pane cluster -pt" "tmux capture-pane -pt %vim"
refuse "capture-pane -S -30 -t" "tmux capture-pane -p -S -30 -t %vim"
refuse "capture-pane -b buf -t" "tmux capture-pane -b buf -t %vim"
refuse "capture-pane glued -t" "tmux capture-pane -p -t%vim"
refuse "capture-pane with -L" "tmux -L x capture-pane -p -t %vim"
allow "capture-pane of a nonexistent pane" "tmux capture-pane -p -t %nope"
allow "capture-pane without -t" "tmux capture-pane -p"
refuse "capture inside a command substitution" 'echo $(tmux capture-pane -p -t %vim)'
refuse "capture piped" "tmux capture-pane -p -t %vim | head"
refuse "capture reason names the target and command" "tmux capture-pane -p -t %less" "'less'"
refuse "capture reason names the target" "tmux capture-pane -p -t %less" "%less"

# --- pipe-pane ---
refuse "pipe-pane to a vim pane" "tmux pipe-pane -t %vim 'cat >> /tmp/f'"
refuse "pipe-pane -o to a vim pane" "tmux pipe-pane -o -t %vim 'cat >> /tmp/f'"
refuse "pipep alias" "tmux pipep -t %vim 'cat'"
allow "pipe-pane to a shell pane" "tmux pipe-pane -t %shell 'cat >> /tmp/f'"
allow "pipe-pane to a roster claude pane" "tmux pipe-pane -t %claudeR 'cat >> /tmp/f'"
refuse "pipe-pane to a non-roster claude pane" "tmux pipe-pane -t %claudeX 'cat'"
refuse "pipe-pane glued -t" "tmux pipe-pane -t%vim cat"
allow "pipe-pane to a nonexistent pane" "tmux pipe-pane -t %nope cat"
allow "pipe-pane without -t" "tmux pipe-pane cat"
refuse "pipe-pane reason names the subcommand" "tmux pipe-pane -t %vim cat" "pipe-pane to %vim"

# --- where the tmux call may sit ---
allow "send-keys inside double quotes" 'echo "tmux send-keys -t %vim x"'
allow "send-keys inside single quotes" "echo 'tmux send-keys -t %vim x'"
allow "quoted text with a semicolon before tmux" 'echo "a; tmux send-keys -t %vim x"'
allow "a backtick target cannot be judged (even when the table knows it as vim)" 'tmux send-keys -t `x` Enter'
allow "send-keys in a heredoc body" $'cat <<EOF\ntmux send-keys -t %vim x\nEOF'
allow "send-keys in a quoted heredoc body" $'cat <<\'EOF\'\ntmux send-keys -t %vim x\nEOF'
allow "tmux after a semicolon inside a comment" '# note; tmux send-keys -t %vim x'
allow "send-keys in a comment" '# tmux send-keys -t %vim x'
allow "send-keys in a trailing comment" 'ls # tmux send-keys -t %vim x'
refuse "command after a heredoc is still checked" $'cat <<EOF\nbody\nEOF\ntmux send-keys -t %vim x'
refuse "command after a comment line" $'# note\ntmux send-keys -t %vim x'
refuse "bad call second in an && chain" "tmux send-keys -t %shell a && tmux send-keys -t %vim b"
refuse "bad call after a semicolon" "echo hi; tmux send-keys -t %vim b"
refuse "bad call after ||" "false || tmux send-keys -t %vim b"
refuse "bad call after a pipe" "echo hi | tmux send-keys -t %vim b"
refuse "bad call in a group" "(tmux send-keys -t %vim b)"
refuse "bad call after a newline" $'echo hi\ntmux send-keys -t %vim b'
refuse "bad call in an if body" "if true; then tmux send-keys -t %vim b; fi"
refuse "after a variable assignment prefix" "X=1 tmux send-keys -t %vim b"
refuse "after env" "env X=1 tmux send-keys -t %vim b"
refuse "after env -i" "env -i tmux send-keys -t %vim b"
refuse "after sudo" "sudo tmux send-keys -t %vim b"
refuse "after sudo -u root" "sudo -u root tmux send-keys -t %vim b"
refuse "after command" "command tmux send-keys -t %vim b"
refuse "full path tmux" "/usr/bin/tmux send-keys -t %vim b"
refuse "inside bash -c" "bash -c 'tmux send-keys -t %vim b'"
refuse "inside sh -c with a double-quoted string" 'sh -c "tmux capture-pane -p -t %vim"'
allow "bash -c with a harmless command" "bash -c 'echo hi'"
refuse "a refusable call after an allowed one of another kind" "tmux display-message -p x; tmux send-keys -t %vim b"
allow "word tmux as an argument, not a command" "echo tmux send-keys -t %vim x"
allow "git commit message mentioning tmux" "git commit -m 'tmux send-keys -t %vim'"

# --- variable targets: cannot judge, allow, say nothing ---
silent "variable target, double-quoted" 'tmux send-keys -t "$P" x'
silent "variable target, bare" 'tmux send-keys -t $P x'
silent "variable target, braces" 'tmux send-keys -t ${P} x'
silent "command-substitution target" 'tmux send-keys -t "$(cat /tmp/p)" x'
silent "bare command-substitution target" 'tmux capture-pane -p -t $(cat /tmp/p)'
silent "backtick target" 'tmux send-keys -t `cat /tmp/p` x'
silent "variable inside a window name" 'tmux pipe-pane -t "work:$W" cat'
silent "variable target for capture" 'tmux capture-pane -p -t "$P"'

# --- out of scope: allowed, resolver not even asked ---
: > "$t/calls.log"
allow "list-panes" "tmux list-panes -a -t %vim"
allow "display-message" "tmux display-message -p -t %vim '#{pane_id}'"
allow "new-window" "tmux new-window -t %vim"
allow "respawn-pane" "tmux respawn-pane -k -t %vim"
allow "respawn-window" "tmux respawn-window -k -t %vim"
allow "paste-buffer" "tmux paste-buffer -t %vim"
allow "load-buffer" "tmux load-buffer /tmp/f"
allow "list-sessions" "tmux list-sessions"
check "out-of-scope subcommands never call the resolver" 0 "$(wc --lines < "$t/calls.log")"

# --- how the guard asks tmux ---
: > "$t/calls.log"
feed "$(bash_json 'tmux send-keys -t %vim x')"
check "one read-only resolve call per tmux call" 1 "$(wc --lines < "$t/calls.log")"
check "resolve call is display-message -p -t target with the format" "display-message -p -t %vim #{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{window_name}" "$(cat "$t/calls.log")"
: > "$t/calls.log"
feed "$(bash_json 'tmux -L other -S /s/sock send-keys -t %vim x')"
check "resolve call talks to the same server (-L and -S passed on)" "-L other -S /s/sock display-message -p -t %vim #{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{window_name}" "$(cat "$t/calls.log")"
: > "$t/calls.log"
feed "$(bash_json 'tmux send-keys -t %shell a && tmux send-keys -t %vim b && tmux send-keys -t %vim c')"
check "stops at the first refusable call" 2 "$(wc --lines < "$t/calls.log")"

# --- seams: failing resolver, missing roster ---
feed "$(bash_json 'tmux send-keys -t %vim x')"; check "no server (resolver missing) allows" 0 "$(printf '%s' "$(bash_json 'tmux send-keys -t %vim x')" | GUARD_TMUX=/nonexistent/tmux python3 -I "$script" 2>/dev/null; echo $?)"
check "blank resolver output allows" 0 "$(printf '%s' "$(bash_json 'tmux send-keys -t %blank x')" | python3 -I "$script" 2>/dev/null; echo $?)"
check "missing roster file means empty roster (claude pane refused)" 2 "$(printf '%s' "$(bash_json 'tmux send-keys -t %claudeR x')" | GUARD_ROSTER=$t/none.tsv python3 -I "$script" 2>/dev/null; echo $?)"
check "GUARD_ROSTER unset means empty roster (claude pane refused)" 2 "$(printf '%s' "$(bash_json 'tmux send-keys -t %claudeR x')" | env --unset=GUARD_ROSTER python3 -I "$script" 2>/dev/null; echo $?)"
check "GUARD_ROSTER unset does not block shells" 0 "$(printf '%s' "$(bash_json 'tmux send-keys -t %shell x')" | env --unset=GUARD_ROSTER python3 -I "$script" 2>/dev/null; echo $?)"
check "missing roster file does not block shells" 0 "$(printf '%s' "$(bash_json 'tmux send-keys -t %shell x')" | GUARD_ROSTER=$t/none.tsv python3 -I "$script" 2>/dev/null; echo $?)"
check "non-pane roster values are skipped (none, -)" 2 "$(printf '%s' "$(bash_json 'tmux send-keys -t %claudeX x')" | python3 -I "$script" 2>/dev/null; echo $?)"

# --- robustness ---
raw "garbage stdin" 'not json at all'
raw "empty stdin" ''
raw "json null" 'null'
raw "json list" '[1,2]'
raw "no tool_input" '{"tool_name":"Bash"}'
raw "tool_input null" '{"tool_name":"Bash","tool_input":null}'
raw "command is not a string" '{"tool_name":"Bash","tool_input":{"command":5}}'
raw "non-Bash tool is allowed" "$(jq --null-input '{tool_name:"Write",tool_input:{command:"tmux send-keys -t %vim x"}}')"
raw "empty command" "$(bash_json '')"
allow "whitespace command" '   '
allow "unterminated quote is allowed" "tmux send-keys -t %vim 'unterminated"
allow "unterminated heredoc is allowed" $'cat <<EOF\nbody'
allow "plain command" 'ls -la /tmp'
allow "bare tmux" 'tmux'
allow "tmux with only global flags" 'tmux -L x'
allow "send-keys -t with no value" 'tmux send-keys -t'

# --- Ctrl-C into a watch window kills the long watch running there ---
feed "$(bash_json 'tmux send-keys -t %watch C-c')"; check "C-c into a *-watch window is refused" 2 "$rc"
check "the reason names the watch window and where probes go" "1 1" "$(grep -c 'a1-watch' "$t/err") $(grep -c 'new-window' "$t/err")"
feed "$(bash_json 'tmux send-keys -t %watch C-c Enter')"; check "C-c then Enter into a watch window is refused" 2 "$rc"
feed "$(bash_json 'tmux send-keys -t %watchz ^C')"; check "^C into a watch window is refused" 2 "$rc"
feed "$(bash_json 'tmux send-keys -t %probe C-c')"; check "C-c into an ordinary shell window (a probe window) is allowed" 0 "$rc"
feed "$(bash_json 'tmux send-keys -t %watch ls Enter')"; check "other keys into a watch window are allowed" 0 "$rc"
feed "$(bash_json 'tmux send-keys -l -t %watch C-c')"; check "-l sends C-c as literal text: allowed" 0 "$rc"
feed "$(bash_json 'tmux capture-pane -p -t %watch')"; check "reading a watch window is allowed" 0 "$rc"

# --- a caller whose own pane is in the owner session (GUARD_TMUX_OWNER_SESSION, the user's) is never refused ---
as_pane() { out=$(printf '%s' "$(bash_json "$2")" | TMUX_PANE=$1 GUARD_TMUX_OWNER_SESSION=${OWNER-main} python3 -I "$script" 2>"$t/err"); rc=$?; }
as_pane %memain 'tmux send-keys -t %vim x'; check "caller in main: send-keys into a vim pane is allowed" 0 "$rc"
as_pane %memain 'tmux capture-pane -p -t %less'; check "caller in main: capture-pane of a pager is allowed" 0 "$rc"
as_pane %memain 'tmux send-keys -t %watch C-c'; check "caller in main: C-c into a watch window is allowed" 0 "$rc"
as_pane %meagents 'tmux send-keys -t %vim x'; check "caller in agents: send-keys into a vim pane is refused" 2 "$rc"
as_pane %meagents 'tmux send-keys -t %mainvim x'; check "caller in agents: send-keys into a pane in main is refused" 2 "$rc"
as_pane %memainx 'tmux send-keys -t %vim x'; check "caller in a session named mainx is not main: refused" 2 "$rc"
as_pane %nope 'tmux send-keys -t %vim x'; check "caller lookup fails (pane unknown to tmux): refused" 2 "$rc"
check "no TMUX_PANE: refused" 2 "$(printf '%s' "$(bash_json 'tmux send-keys -t %vim x')" | env --unset=TMUX_PANE GUARD_TMUX_OWNER_SESSION=main python3 -I "$script" 2>/dev/null; echo $?)"
OWNER= as_pane %memain 'tmux send-keys -t %vim x'; check "no owner session configured: a caller in main is refused too" 2 "$rc"
: > "$t/calls.log"
OWNER= as_pane %memain 'tmux send-keys -t %vim x'
check "no owner session configured: the caller is never looked up" 1 "$(wc --lines < "$t/calls.log")"
: > "$t/calls.log"
as_pane %memain 'tmux send-keys -t %vim x'
check "caller lookup is one display-message of the caller pane's session name" "display-message -p -t %memain #{session_name}" "$(sed --quiet 2p "$t/calls.log")"
: > "$t/calls.log"
as_pane %memain 'tmux send-keys -t %shell x'
check "an allowed call never looks up the caller" 1 "$(wc --lines < "$t/calls.log")"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
