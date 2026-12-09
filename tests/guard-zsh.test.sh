#!/usr/bin/env bash
# guard-zsh.test.sh: pins guard-zsh.py, the PreToolUse hook that refuses five shell pitfalls in a Bash command.
# Why: (1) an unquoted word starting with = is expanded to a command path (`echo =====` -> "= not found"),
# (2) assigning to a zsh special variable (path, status, ...) breaks the shell, (3) an unbraced $name:X is a
# modifier that mangles the word, (4) `for x in $SCALAR` runs once, (5) an unquoted heredoc runs a backtick or $(
# in its body. Each case feeds the hook the JSON Claude Code sends.
# The optional ledger writer is a stub here, writing to a temp file, so nothing touches live state.
# Run: bash tests/guard-zsh.test.sh                  .claude/hooks/guard-zsh.py
#      bash tests/guard-zsh.test.sh --script FILE    another copy (a no-op stand-in shows the refusals red)
#      bash tests/guard-zsh.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow|check|raw) "\K[^"]+' "$0"; exit 0; }
script=$here/../.claude/hooks/guard-zsh.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
# A refusal by a bus lane writes a ledger row: point it at a temp ledger, and refuse to run on a script without the seam.
export GUARD_ZSH_ERRORS=$t/errors.tsv
# Belt: if a hook ever drops the LOG_ERROR_LEDGER override, the writer writes here instead.
export LOG_ERROR_LEDGER=$t/belt.tsv
cat > "$t/log-error.sh" <<'EOF'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
EOF
export GUARD_ZSH_LOG_ERROR=$t/log-error.sh
printf '#!/usr/bin/env bash\nsleep 10\n' > $t/hang-log-error.sh
whats() { tail --lines=+2 "$GUARD_ZSH_ERRORS" 2>/dev/null | cut --fields=4; }
export GUARD_ZSH_BUS_ROOT=$t/bus
mkdir --parents "$t/bus/meta" && printf '{"name":"tl-zsh"}\n' > "$t/bus/meta/tl-zsh.json"
grep --quiet GUARD_ZSH_ERRORS "$script" || { echo "REFUSING to run: $script has no GUARD_ZSH_ERRORS seam, a refusal would write the live errors.tsv"; exit 3; }
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }

feed() { out=$(printf '%s' "$1" | python3 "$script" 2>"$t/err"); rc=$?; }
bash_json() { jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
# refuse "name" 'command' [text the reason must contain]
refuse() { feed "$(bash_json "$2")"; check "refuse: $1" 2 "$rc"
           [ -n "${3:-}" ] && check "refuse: $1 (reason names the fix)" yes "$(grep --quiet --fixed-strings -- "$3" "$t/err" && echo yes || echo no)"; }
raw() { feed "$2"; check "allow: $1" 0 "$rc"; }
allow() { feed "$(bash_json "$2")"; check "allow: $1" 0 "$rc"; }

# --- pitfall 1: an unquoted word starting with = ---
refuse "echo =====" 'echo =====' "printf '%s\n'"
refuse "echo ====X====" 'echo ====X====' "quote the word"
refuse "echo ===== x" 'echo ===== x'
refuse "echo =x" 'echo =x'
refuse "echo -n ====" 'echo -n ===='
refuse "echo == (two signs)" 'echo =='
refuse "print =====" 'print ====='
refuse "printf '%s\n' ====" "printf '%s\n' ===="
refuse "any command's argument" 'ls =foo'
refuse "after &&" 'cd /tmp && echo ====='
refuse "after a semicolon" 'true; echo ====='
refuse "after a pipe" 'cat f | grep ===='
refuse "after a newline" $'true\necho ====='
refuse "inside a group" '( echo ===== )'
refuse "after an assignment prefix" 'X=1 echo ====='
refuse "sudo echo" 'sudo echo ====='
refuse "unquoted word next to a quoted one" 'echo ==== "x"'
refuse "inside an if body" 'if true; then echo =====; fi'
refuse "after a redirect" 'echo hi > f; echo ===='
allow "double-quoted equals" 'echo "====="'
allow "single-quoted equals" "echo '====='"
allow "quoted equals with text" 'echo "====X===="'
allow "printf with quoted equals" "printf '%s\n' '===='"
allow "backslash-escaped equals" 'echo \=====x'
allow "word that merely contains =" 'echo a=b'
allow "echo a==b" 'echo a==b'
allow "quoted a=b" 'echo "a=b"'
allow "flag with =" 'git log --format=oneline'
allow "single = alone" 'echo ='
allow "=(cmd) process substitution" 'diff =(echo a) =(echo b)'
allow "=ls as the command word" '=ls /tmp'
allow "[ a == b ]" '[ a == b ]'
allow "[ a = b ]" '[ a = b ]'
allow "[[ \$a == b ]]" '[[ $a == b ]]'
allow "[[ \$a =~ re ]]" '[[ $a =~ ^x ]]'
allow "[[ with a group" '[[ ( $a == b ) ]]'
allow "[[ with two groups" '[[ ( $a == b ) && ( $c == d ) ]]'
allow "test a == b" 'test a == b'
allow "[[ then echo with quoted equals" '[[ $x == y ]] && echo "===="'
allow "equals inside a heredoc body" $'cat <<EOF\necho ====\nEOF'
allow "equals inside a quoted heredoc body" $'cat <<\'EOF\'\n===== x\nEOF'
allow "equals inside a <<- heredoc body" $'cat <<-EOF\n\techo ====\n\tEOF'
allow "comment with equals" '# echo ===='
allow "trailing comment with equals" 'ls # echo ===='
allow "# inside a word is not a comment start for the next lines" $'echo a#b\nls'
refuse "command after a heredoc is still checked" $'cat <<EOF\nbody\nEOF\necho ===='
refuse "command after a here-string is still checked (11-02: <<< was read as a heredoc)" $'read -r U <<< "$x"\necho ===='
refuse "command after an unquoted here-string is still checked" $'cat <<<word\necho ===='
allow "a heredoc after a here-string still opens (its body is skipped)" $'cat <<< x; cat <<EOF\necho ====\nEOF\necho ok'
refuse "command after a here-string glued to its command" $'cat<<<x\necho ===='
refuse "command after a <<- heredoc is still checked" $'cat <<-EOF\n\techo ====\n\tEOF\necho ===='
refuse "# inside a word is not a comment" 'echo a#b ===='
refuse "command after a comment line is still checked" $'# note\necho ===='

# --- pitfall 2: assigning to a zsh special variable ---
refuse "path=/x" 'path=/x' "different variable name"
refuse "path=(a b)" 'path=(a b)'
refuse "path+=x" 'path+=x'
refuse "status=0" 'status=0' "target"
refuse "pipestatus=1" 'pipestatus=1'
refuse "argv=1" 'argv=1'
refuse "cdpath=/x" 'cdpath=/x'
refuse "fpath=/x" 'fpath=/x'
refuse "manpath=/x" 'manpath=/x'
refuse "mailpath=/x" 'mailpath=/x'
refuse "module_path=/x" 'module_path=/x'
refuse "watch=me" 'watch=me'
refuse "export path=x" 'export path=x'
refuse "export -x path=x" 'export -x path=x'
refuse "local status=1" 'local status=1'
refuse "typeset path=x" 'typeset path=x'
refuse "declare watch=x" 'declare watch=x'
refuse "readonly fpath=x" 'readonly fpath=x'
refuse "a=1; path=2" 'a=1; path=2'
refuse "after &&" 'true && path=/x'
refuse "after ||" 'false || status=1'
refuse "after a pipe" 'echo x | path=/x'
refuse "after a newline" $'true\npath=/x'
refuse "after (" '(path=/x)'
refuse "after {" '{ path=/x; }'
refuse "after a command with another assignment first" 'a=1 path=/x'
refuse "path with a quoted value" 'path="/x y"'
refuse "inside an if body" 'if true; then status=1; fi'
refuse "export a=1 path=2" 'export a=1 path=2'
allow "PATH=/x" 'PATH=/x'
allow "export PATH=/x" 'export PATH=/x'
allow "FPATH=x" 'FPATH=x'
allow "Path=x" 'Path=x'
allow "VAR=x cmd" 'VAR=x cmd'
allow "PATH=/x cmd" 'PATH=/x cmd'
allow "p=/x" 'p=/x'
allow "target=1" 'target=1'
allow "my_path=1" 'my_path=1'
allow "path_x=1" 'path_x=1'
allow "x.path=1" 'x.path=1'
allow "--path=foo" 'ls --path=foo'
allow "cd path" 'cd path'
allow "git config path.x" 'git config path.x'
allow "echo path=x" 'echo path=x'
allow "quoted echo 'path=x'" "echo 'path=x'"
allow "argument path=x of a command" 'make path=x'
allow "env path=x cmd" 'env path=x cmd'
allow "path in a double-quoted string" 'echo "a; path=x"'
allow "path in a heredoc body" $'cat <<EOF\npath=/x\nEOF'
allow "path in a comment" '# path=/x'
allow "quoted name" '"path"=x'
allow "local path without assignment" 'local path'
allow "for loop (known gap)" 'for path in a b; do echo $path; done'

# --- robustness ---
raw "garbage stdin" 'not json at all'
raw "empty stdin" ''
raw "json null" 'null'
raw "json list" '[1,2]'
raw "no tool_input" '{"tool_name":"Bash"}'
raw "tool_input null" '{"tool_name":"Bash","tool_input":null}'
raw "command is not a string" '{"tool_name":"Bash","tool_input":{"command":5}}'
raw "non-Bash tool is allowed" "$(jq --null-input '{tool_name:"Write",tool_input:{command:"echo ====="}}')"
raw "empty command" "$(bash_json '')"
allow "whitespace command" '   '
allow "unterminated quote is allowed" "echo ===== 'unterminated"
allow "unterminated double quote is allowed" 'path="x'
allow "unterminated heredoc is allowed" $'cat <<EOF\nbody'
allow "plain command" 'ls -la /tmp'

# --- pitfall 3: an unbraced $name:X is a zsh modifier, also inside double quotes ---
refuse "\$r:src in a path" 'ls $r:src/main.rs' '${r}:'
refuse "\$f:t after an apostrophe inside double quotes" "echo \"it's \$f:t\""
allow "braced \${r}:src" 'ls ${r}:src/main.rs'
allow "braced modifier \${f:t}" 'echo ${f:t}'
allow "single-quoted \$r:src" "echo '\$r:src'"
allow "\$host:443 (a digit is no modifier)" 'curl $host:443'
allow "\$r:src in a quoted heredoc body" $'cat <<\'EOF\'\nls $r:src\nEOF'
refuse "\$H:frontend (:f takes a second letter)" 'git show $H:frontend/app.ts'
refuse "\$H:web (:w takes a second letter)" 'git show $H:web/index.ts'
refuse "\$H:Pipfile (:P)" 'git show $H:Pipfile'
refuse "\$x:gs/a/b/ (:g then s)" 'echo $x:gs/a/b/'
allow "\$H:foo (no modifier starts fo)" 'git show $H:foo'
allow "quote ends the name before ':'" 'echo "$f":t'
allow "escaped \$r:t" 'echo \$r:t'
allow "escaped \$r:t inside double quotes" 'echo "\$r:t"'
refuse "an apostrophe in a comment leaves pitfall 2 on" $'# don\'t\npath=/x'
refuse "an apostrophe in a comment leaves pitfall 1 on" $'# it\'s a sep\necho ====='
refuse "an apostrophe in an unquoted heredoc leaves pitfall 2 on" $'cat <<EOF\nit\'s\nEOF\npath=/x'

# --- pitfall 4: for x in $SCALAR is one item in zsh ---
refuse "for over a scalar set on the line" 'NEED="a b c"; for c in $NEED; do echo $c; done' '${=NEED}'
refuse "for over a braced scalar" 'export NEED="a b"; for c in ${NEED}; do echo $c; done'
refuse "for over a scalar from \$(...)" 'files=$(ls); for f in $files; do echo $f; done'
allow "for over an array" 'NEED=(a b c); for c in $NEED; do echo $c; done'
allow "for over \${=NEED}" 'NEED="a b c"; for c in ${=NEED}; do echo $c; done'
allow "for over a quoted \"\$NEED\" (one item on purpose)" 'NEED="a b"; for c in "$NEED"; do echo $c; done'
allow "for over a name not set on the line" 'for c in $files; do echo $c; done'

# --- pitfall 5: substitution in an unquoted heredoc body ---
refuse "unquoted heredoc, backtick in body" $'cat > v.md <<EOF\nrun `rm notes.txt`\nEOF' "<<'EOF'"
refuse "unquoted heredoc, \$(curl) in body" $'cat > n.md <<EOF\nsee $(curl -s https://x.invalid)\nEOF' "Write tool"
refuse "<<-EOF with a tab-indented body and end" $'cat <<-EOF\n\tx `id`\n\tEOF'
refuse "second heredoc unquoted, first quoted" $'cat <<\'A\' > a\n`ok here`\nA\ncat <<B > b\n`not here`\nB'
refuse "\$(date) followed by a command is not plain date" $'cat <<EOF\n$(date; id)\nEOF'
refuse "a plain date then a backtick" $'cat <<EOF\nat $(date +%H:%M) ran `id`\nEOF'
refuse "\$( inside double quotes in the body still runs" $'cat <<EOF\n"$(id)"\nEOF'
allow "<<'EOF' keeps backticks literal" $'cat > v.md <<\'EOF\'\nrun `rm notes.txt`\nEOF'
allow "<<\"EOF\" keeps \$( literal" $'cat <<"EOF"\nsee $(curl x)\nEOF'
allow "<<\\EOF keeps both literal" $'cat <<\\EOF\n`a` $(b)\nEOF'
allow "escaped backtick and \$( in an unquoted body" $'cat <<EOF\n\\`a\\` and \\$(b)\nEOF'
allow "a plain \$(date +%H:%M) in an unquoted body" $'cat <<EOF\nwritten $(date +%H:%M) +07\nEOF'
allow "a bare \$(date)" $'cat <<EOF\n$(date)\nEOF'
allow "arithmetic \$(( )) in an unquoted body" $'cat <<EOF\nsum $((1 + 2))\nEOF'
allow "plain variables in an unquoted body" $'cat <<EOF\nhello $USER ${HOME}\nEOF'
allow "a backtick on the command line after the body is not this rule" $'cat <<EOF\nplain\nEOF\necho `id`'
allow "a here-string is not a heredoc" 'cat <<< "plain text"'

# --- the optional ledger: one row per refusal by a claude-bus lane ---
rows() { awk -F'\t' -v who="$1" 'NR > 1 && $2 == who' "$GUARD_ZSH_ERRORS" 2>/dev/null | wc --lines; }
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-zsh refuse "a refusal for the ledger case" 'echo ====='
check "a refusal writes one errors.tsv row for the lane" 1 "$(rows tl-zsh)"
check "the row is a fixed label, not the command" "guard-zsh refused: equals-word" "$(whats)"
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-zsh refuse "a secret-shaped equals word" 'curl --token =ghpSYNTHFAKEtoken123'
check "the command text never reaches the row" 0 "$(cat "$GUARD_ZSH_ERRORS" 2>/dev/null | grep --count SYNTHFAKE)"
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-zsh refuse "a heredoc refusal for the ledger case" $'cat <<EOF\n`id`\nEOF'
check "the heredoc row has its fixed label" "guard-zsh refused: heredoc-substitution" "$(whats)"
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-unregistered refuse "a refusal in a lane not on the bus" 'echo ====='
check "a lane not on the bus writes no row" 0 "$(cat "$GUARD_ZSH_ERRORS" 2>/dev/null | wc --lines)"
rm --force "$GUARD_ZSH_ERRORS"
(unset DBOX_LANE; refuse "a refusal with no lane" 'echo =====') > /dev/null
check "a refusal with no lane writes no row" 0 "$(cat "$GUARD_ZSH_ERRORS" 2>/dev/null | wc --lines)"
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-zsh feed "$(bash_json 'echo hello')"
check "an allowed call writes no row" 0 "$(rows tl-zsh)"
rm --force "$GUARD_ZSH_ERRORS"
DBOX_LANE=tl-zsh GUARD_ZSH_LOG_ERROR= refuse "a refusal with no ledger writer set" 'echo ====='
check "no GUARD_ZSH_LOG_ERROR writes no row" 0 "$(cat "$GUARD_ZSH_ERRORS" 2>/dev/null | wc --lines)"
DBOX_LANE=tl-zsh GUARD_ZSH_LOG_ERROR=$t/missing-log-error.sh refuse "a broken ledger writer still refuses" 'echo ====='
check "a broken writer is noted in hook-ledger-row.log" 1 "$(grep --count 'guard-zsh' "$t/hook-ledger-row.log" 2>/dev/null)"
s0=$(date +%s); DBOX_LANE=tl-zsh GUARD_ZSH_LOG_ERROR=$t/hang-log-error.sh refuse "a hanging ledger writer still refuses" 'echo ====='; s1=$(date +%s)
check "a hanging ledger writer costs under 4 s" yes "$([ $((s1 - s0)) -lt 4 ] && echo yes || echo no)"
check "the belt ledger stays empty (every row went to the seam)" 0 "$(cat "$LOG_ERROR_LEDGER" 2>/dev/null | wc --lines)"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
