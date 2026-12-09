#!/usr/bin/env bash
# guard-header-token.test.sh: pins guard-header-token.py, the PreToolUse hook that keeps tokens out of argv headers.
# Why: a CircleCI token went on curl's argv as -H "Circle-Token: $T", visible in ps to the whole sandbox.
# No side effects: the hook only reads its stdin and the temp scripts written here; every token is fake.
# Run: bash tests/guard-header-token.test.sh [--script FILE] | --list
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow) "\K[^"]+' "$0"; grep --count --extended-regexp '^(refuse|allow) "' "$0"; exit 0; }
script=$here/../.claude/hooks/guard-header-token.py
[ "${1:-}" = --script ] && script=$2
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$here/../.claude/hooks/guard-zsh.py}
export GUARD_HEADER_TOKEN_LOG=$(mktemp)
trap 'rm -f "$GUARD_HEADER_TOKEN_LOG"' EXIT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | DBOX_LANE=${LANE-ops} python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { feed "$2"; check "refuse: $1" 2 "$rc"; }
allow() { feed "$2"; check "allow: $1" 0 "$rc"; }

refuse "Circle-Token header from a variable (the 16:2x case)" 'curl --silent --header "Circle-Token: $T" https://circleci.com/api/v2/me'
refuse "Circle-Token with -H" 'curl -H "Circle-Token: abc123" https://circleci.com/api/v2/me'
refuse "--header= form" 'curl --header="Circle-Token: $T" https://x'
refuse "-H with the value attached" 'curl "-HCircle-Token: $T" https://x'
refuse "lower-case header name" 'curl -H "circle-token: $T" https://x'
refuse "Authorization Bearer from a variable" 'curl -H "Authorization: Bearer $TOKEN" https://api.example.com'
refuse "Authorization with a literal token" 'curl -H "Authorization: token ghp_abcdefghijklmnopqrstuvwxyz0123456789" https://api.github.com'
refuse "a PRIVATE-TOKEN header" 'curl -H "PRIVATE-TOKEN: $GL" https://gitlab.example.com/api/v4/user'
refuse "an X-Api-Key header" 'curl -H "X-Api-Key: $KEY" https://x'
refuse "a Cookie header" 'curl -H "Cookie: session=$S" https://x'
refuse "wget --header" 'wget --header "Circle-Token: $T" https://x'
refuse "wget to a bare host" 'wget --header "Circle-Token: $T" example.com/x'
refuse "gh api with an auth header" 'gh api -H "Authorization: token $T" /user'
refuse "inside a loop after cd" 'cd /tmp && for j in 1 2; do curl -H "Circle-Token: $T" "https://x/$j"; done'
refuse "inside bash -c after cd" "bash -c 'cd /tmp && curl -H \"Circle-Token: \$T\" https://x'"
refuse "a wrapped shell" "timeout 30 bash -c 'cd /tmp && curl -H \"Circle-Token: \$T\" https://x'"
refuse "inside bash -c" "bash -c 'curl -H \"Circle-Token: \$T\" https://x'"
refuse "a -sH cluster" 'curl -sH "Circle-Token: $T" https://x'
refuse "after env and timeout wrappers" 'env FOO=1 timeout 30 curl -H "Circle-Token: $T" https://x'
refuse "a plain header name with a token-prefixed value" 'curl -H "X-Upstream: ghp_abcdefghijklmnopqrstuvwxyz0123456789" https://x'
refuse "inside \$(...) within double quotes" 'out="$(curl -sH "Authorization: Bearer $T" https://x)"'
refuse "inside backticks" 'out=`curl -H "Circle-Token: $T" https://x`'
refuse "after sudo -E (takes no value)" 'sudo -E curl -H "Circle-Token: $T" https://x'
refuse "run by kubectl exec" 'kubectl exec deploy/web -- curl -H "Authorization: Bearer $T" http://localhost/x'
refuse "run by ssh as one quoted word" "ssh host 'curl -H \"Circle-Token: \$T\" https://x'"
refuse "under watch" 'watch -n 5 curl -H "Circle-Token: $T" https://x'
refuse "an HTTPie header item" 'xh https://api.github.com/user "Authorization:Bearer $T"'
refuse "curl --oauth2-bearer" 'curl --oauth2-bearer "$T" https://x'
refuse "curl -u with a password" 'curl -u "bot:$T" https://x'
refuse "wget --password" 'wget --user bot --password "$T" https://x'
refuse "the second of two headers" 'curl -H "Accept: application/json" -H "Circle-Token: $T" https://x'

allow "a header file via --config (the fix)" 'curl --config "$cfg" https://circleci.com/api/v2/me'
allow "writing the 0600 config with printf (a builtin, no argv)" 'umask 077; printf '"'"'header = "Circle-Token: %s"\n'"'"' "$T" > "$cfg"'
allow "a Content-Type header" 'curl -H "Content-Type: application/json" -d @body.json https://x'
allow "an Accept header" 'curl --header "Accept: application/vnd.github+json" https://api.github.com/repos/o/r'
allow "gh api with an Accept header" 'gh api -H "Accept: application/vnd.github.raw" /repos/o/r/contents/x'
allow "the word in a commit message" 'git commit --message "fix: never pass -H Circle-Token: on argv"'
allow "the word in a grep pattern" 'grep --recursive "Circle-Token:" scripts/'
allow "a heredoc body" $'cat <<\'EOF\'\ncurl -H "Circle-Token: $T" https://x\nEOF'
allow "a comment" '# curl -H "Circle-Token: $T"'
allow "grep -H with a header-shaped pattern (not an HTTP client)" 'grep --recursive -rH "Circle-Token: " scripts/'
allow "-H @file (headers from a file)" 'curl -H @auth-token-headers.txt https://x'
allow "gh pr create -H is the head branch" 'gh pr create -H fix/auth-session-token --fill'
allow "gh pr list -H" 'gh pr list -H chore/api-key-rotation'
allow "an Idempotency-Key header" 'curl -H "Idempotency-Key: $(uuidgen)" https://x'
allow "a locale that starts with sk-" 'curl -H "Accept-Language: sk-SK" https://x'
allow "curl -u with a user only" 'curl -u bot https://x'
allow "an HTTPie JSON field is not a header" 'xh POST https://x session:=true'
allow "an HTTPie URL is not a header" 'xh https://example.com/a q==1'
allow "no header at all" 'curl --silent https://example.com'
refuse "a substitution in double quotes after an apostrophe" "echo \"it's \$(curl -H 'Circle-Token: x' https://x)\""
allow "an escaped \$( is text" "echo \"\\\$(curl -H 'Circle-Token: x' https://x)\""
allow "gh pr create -H owner:branch (cross-repo head)" 'gh pr create -H auth-team:fix-login --title t'
allow "-H @file whose path has a colon" 'curl -H @/tmp/auth:headers https://x'

# Script files: a script that puts a bearer on curl argv is caught when it is run, not only when typed.
sd=$(mktemp --directory)
trap 'rm -f "$GUARD_HEADER_TOKEN_LOG"; rm -rf "$sd"' EXIT
cat > "$sd/burst.sh" <<'FIXTURE'
# fixture: counts log lines from a local Loki; the token is fake
LOKI_BEARER_TOKEN=fake-not-a-real-token-0000
LB=http://127.0.0.1:3100; AUTH="Authorization: Bearer ${LOKI_BEARER_TOKEN}"
q(){ curl -sS -m 30 -G "$LB/loki/api/v1/query" -H "$AUTH" --data-urlencode "query=$1"; }
q 'sum(count_over_time({app="web"} [5m]))' | jq -r '.data.result[0].value[1]'
echo DONE
FIXTURE
printf '#!/usr/bin/env bash\ncurl --silent https://example.com\n' > "$sd/clean.sh"
printf '#!/bin/sh\ncurl -H "Circle-Token: $T" https://x\n' > "$sd/noext"
printf 'bash %s/burst.sh\n' "$sd" > "$sd/outer.sh"
head --bytes=300000 /dev/zero | tr '\0' '#' > "$sd/huge.sh"; printf '\ncurl -H "Circle-Token: $T" https://x\n' >> "$sd/huge.sh"
feedcwd() { err=$(jq --null-input --arg c "$1" --arg d "$sd" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
                  | DBOX_LANE=ops GUARD_HEADER_TOKEN_SCRIPTS=${SCRIPTS-refuse} python3 -I "$script" 2>&1 >"$sd/stdout"); rc=$?; }
srefuse() { feedcwd "$2"; check "refuse: $1" 2 "$rc"; }
sallow() { feedcwd "$2"; check "allow: $1" 0 "$rc"; }
srefuse "bash on a script with a bearer header" 'bash burst.sh'
srefuse "the script by absolute path under bash" "bash $sd/burst.sh"
srefuse "sh with options before the file" 'sh -eu burst.sh'
srefuse "zsh on the script" 'zsh burst.sh'
srefuse "source" 'source burst.sh'
srefuse "dot" '. ./burst.sh'
srefuse "run directly as ./x.sh" './burst.sh'
srefuse "a script with no .sh but a shebang, by path" './noext'
srefuse "wrapped: timeout and a pipe" 'timeout 120 bash burst.sh 2>&1 | tail -n 5'
srefuse "after cd into the script dir" "cd $sd && bash burst.sh"
srefuse "one level of nesting" 'bash outer.sh'
sed 's/AUTH/HDR/g' "$sd/burst.sh" > "$sd/renamed.sh"
printf '#!/bin/bash\nH=Authorization\nV="Bearer $T"\ncurl -H "$H: $V" https://x\n' > "$sd/split.sh"
mkdir --parents "$sd/sub"; cp "$sd/burst.sh" "$sd/sub/g.sh"
printf '#!/bin/bash\nACCEPT="Accept: application/json"\ncurl -H "$ACCEPT" https://x\n' > "$sd/accept.sh"
srefuse "a header variable with a plain name (HDR)" 'bash renamed.sh'
srefuse "a header split across two variables" 'bash split.sh'
srefuse "combined options ending in o (set -euo habit)" 'bash -euo pipefail burst.sh'
srefuse "pushd before the script" 'pushd sub && bash g.sh'
srefuse "the script on stdin" 'bash < burst.sh'
sallow "a plain header variable stays allowed" 'bash accept.sh'
printf 'bash %s/outer.sh\n' "$sd" > "$sd/lvl0.sh"
sallow "a third script level is not read (cost bound, documented)" 'bash lvl0.sh'
sallow "a clean script" 'bash clean.sh'
sallow "a missing script" 'bash nope.sh'
sallow "a script over the size cap is not read" 'bash huge.sh'
sallow "bash with no file" 'bash'
sallow "the script named as an argument, not run" 'cat burst.sh'
feedcwd 'bash burst.sh'
check "the reason names the script file" 1 "$(grep --count --fixed-strings 'burst.sh' <<<"$err")"
check "the reason never prints the token" 0 "$(grep --count --fixed-strings 'fake-not-a-real-token' <<<"$err")"
check "the reason names the line" 1 "$(grep --count --extended-regexp 'burst.sh:[1-9]' <<<"$err")"

# False refusals: text about curl is not a curl run.
cat > "$sd/suite.sh" <<'EOF'
refuse "bearer" 'curl -H "Authorization: Bearer x" https://x'
echo "curl -H 'Authorization: <token>' https://x"
echo 'tip: `curl -H "Authorization: Bearer x" u`'
# Do not run `curl -H "Authorization: Bearer x" u` here
cat <<'USAGE'
  $(curl -H "Authorization: Bearer x" u)
USAGE
curl -H "$AUTH_HEADER_FILE" https://x
curl -H "X-Request-Id: 1234" https://x
EOF
sallow "fixtures, echo text, comments and a quoted heredoc in a script" 'bash suite.sh'
printf 'cat <<USAGE\n$(curl -H "Circle-Token: $T" u)\nUSAGE\n' > "$sd/live-heredoc.sh"
srefuse "an unquoted heredoc runs its \$(...)" 'bash live-heredoc.sh'
printf 'resp=$(date +%%s)\nok=$(echo "$resp")\ncurl -H "Circle-Token: $T" https://x\n' > "$sd/subst-var.sh"
srefuse "a variable holding \$(...) does not hide a later leak" 'bash subst-var.sh'
printf 'H="Circle-Token: $(cat /dev/null)"\ncurl --silent --header "$H" https://x\n' > "$sd/hvar-subst.sh"
srefuse "a header variable whose value runs \$(...)" 'bash hvar-subst.sh'
printf 'S=a|b\ncurl $S -H "Circle-Token: $T" https://x\n' > "$sd/pipe-var.sh"
srefuse "a value with | is not substituted (it would split the curl)" 'bash pipe-var.sh'
printf 'ssh host '"'"'curl -H "Authorization: Bearer $T" u'"'"'\n' > "$sd/ssh.sh"
srefuse "ssh runs a quoted curl inside a script" 'bash ssh.sh'
sallow "bash -s reads stdin; the file is an argument" 'bash -s burst.sh'
srefuse "cd - returns to the script dir" 'cd /tmp && cd - && ./burst.sh'
printf 'bash ./g.sh\n' > "$sd/sub/caller.sh"
srefuse "a path inside a script also resolves next to that script" 'bash sub/caller.sh'
# Quoting cases whose text was once read as code
cat > "$sd/quotes.sh" <<'QUOTES'
refuse "\$(curl) in an unquoted heredoc body (bash runs it)" $'cat <<EOF\nloc=$(curl -s -K "$cfg" -w \'%{redirect_url}\' https://jenkins.example.com/x)\nEOF'
refuse "--libcurl prints the config's user:password" "curl --libcurl - -K \"\$cfg\" $J/x"
refuse "a line the tokenizer cannot read" "curl -K \"\$cfg\" -i $J/x; echo \$'don\\'t'"
refuse "\$(curl) in double quotes after an apostrophe" "echo \"it's here: \$(curl -s -K \\\"\$cfg\\\" -i $J/x)\""
refuse "a replay POST with an unreadable tail" "curl --silent --config \"\$cfg\" -X POST -o /dev/null -w '%{http_code} %{redirect_url}' $J/job/x/1/replay/run; echo \$'don\\'t'"
allow "the words in a commit message" "git commit --message 'never print curl -w %{redirect_url} -i from jenkins.example.com with -u'"
allow "a heredoc body" $'cat <<\'EOF\'\ncurl -i -u "admin:$P" https://jenkins.example.com/x\nEOF'
allow "a double-quoted apostrophe does not open a quote" "echo \"it's ok\"; curl -s -o /dev/null -w '%{http_code}' $J/login"
allow "a comment" "true # curl -i -u admin:$P https://jenkins.example.com/x"
QUOTES
sallow "apostrophes in double quotes, \$'...' and escaped \$( are text" 'bash quotes.sh'
feedcwd 'bash outer.sh'
check "a nested hit names the inner file" 1 "$(grep --count 'burst.sh:[1-9]' <<<"$err")"
printf '#!/bin/sh\ntrue\ncurl -u "admin:$P" https://x\n' > "$sd/basic.sh"
feedcwd 'bash basic.sh'
check "a -u hit names its line" 1 "$(grep --count 'basic.sh:3' <<<"$err")"
SCRIPTS=warn feedcwd 'bash burst.sh'
check "warn mode allows a script hit" 0 "$rc"
check "warn mode says so in a systemMessage" 1 "$(grep --count 'systemMessage.*burst.sh:[1-9]' "$sd/stdout")"
check "warn mode logs a warn line" 1 "$(tail --lines=1 "$GUARD_HEADER_TOKEN_LOG" | grep --count --perl-regexp '\twarn ')"
SCRIPTS=warn feedcwd 'curl -H "Circle-Token: $T" https://x'
check "warn mode still refuses a curl typed in the command" 2 "$rc"

DBOX_LANE=ops feed 'curl -H "Circle-Token: $T" https://x'
check "the reason says to use a 0600 curl config" 1 "$(grep --count '0600 curl config' <<<"$err")"
: > "$GUARD_HEADER_TOKEN_LOG"; DBOX_LANE=ops feed 'curl -H "Authorization: token ghp_abcdefghijklmnopqrstuvwxyz0123456789" https://x'
check "a refusal logs the header name, never the value" "ops Authorization" "$(tail --lines=1 "$GUARD_HEADER_TOKEN_LOG" | cut --fields=2,3 | tr '\t' ' ')"
check "the log never holds a value" 0 "$(grep --count --fixed-strings 'ghp_abcdef' "$GUARD_HEADER_TOKEN_LOG")"
LANE= feed 'curl -H "Circle-Token: $T" https://x'
check "refuse: a host session too (no lane)" 2 "$rc"
check "a host refusal logs the lane as host" host "$(tail --lines=1 "$GUARD_HEADER_TOKEN_LOG" | cut --fields=2)"
d=$(mktemp --directory); cp "$script" "$d/hook.py"; cp "$GUARD_ZSH_PATH" "$d/guard-zsh.py"
err=$(jq --null-input '{tool_name:"Bash",tool_input:{command:"curl -H \"Circle-Token: x\" u"}}' | env --unset=GUARD_ZSH_PATH python3 -I "$d/hook.py" 2>&1 >/dev/null); rc=$?
rm -rf "$d"
check "refuse: the tokenizer next to the hook is found by default" 2 "$rc"
err=$(jq --null-input '{tool_name:"Read",tool_input:{command:"curl -H \"Circle-Token: x\""}}' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: a tool other than Bash" 0 "$rc"
err=$(printf 'not json' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: bad stdin" 0 "$rc"
err=$(jq --null-input '{tool_name:"Bash",tool_input:{command:"curl -H \"Circle-Token: x\" u"}}' | GUARD_ZSH_PATH=/nonexistent python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: tokenizer missing" 0 "$rc"

echo "SUMMARY pass=$pass fail=$fail total=$((pass + fail))"
[ "$fail" -eq 0 ]
