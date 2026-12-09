#!/usr/bin/env bash
# guard-jenkins-echo.test.sh: pins guard-jenkins-echo.py, the PreToolUse hook that keeps Jenkins credentials out of
# curl's printed URLs and headers.
# Why (it happened twice): an authenticated curl printed %{redirect_url}; Jenkins put the admin user:password into the
# Location URL, so the password landed in the transcript.
# No side effects: the hook only reads its stdin; its refusal log is a temp file. Hosts are example.test names.
# Run: bash tests/guard-jenkins-echo.test.sh                  .claude/hooks/guard-jenkins-echo.py
#      bash tests/guard-jenkins-echo.test.sh --script FILE    another copy (GUARD_JENKINS_ECHO_HOOK=FILE works too)
#      bash tests/guard-jenkins-echo.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_JENKINS_ECHO_HOOK:-$here/../.claude/hooks/guard-jenkins-echo.py}
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$(dirname "$script")/guard-zsh.py}
export GUARD_HEADER_TOKEN_PATH=${GUARD_HEADER_TOKEN_PATH:-$(dirname "$script")/guard-header-token.py}
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export GUARD_JENKINS_ECHO_LOG=$t/guard-jenkins-echo.log
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | DBOX_LANE=${LANE-ops} python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { feed "$2"; check "refuse: $1" 2 "$rc"; }
allow() { feed "$2"; check "allow: $1" 0 "$rc"; }

J=https://jenkins.example.test
refuse "redirect_url after a Replay POST with a config (the first case)" "curl --silent --config \"\$cfg\" -X POST -o /dev/null -w '%{http_code} %{redirect_url}' $J/job/x/1/replay/run"
refuse "redirect_url after a doDelete with -u (the second case)" "curl -s -u \"admin:\$P\" -X POST -w '%{redirect_url}\\n' $J/job/x/doDelete"
refuse "url_effective with -L" "curl -sL -K \"\$cfg\" --write-out '%{url_effective}' $J/job/x/"
refuse "--write-out= form" "curl -K \"\$cfg\" --write-out='%{redirect_url}' $J/x"
refuse "-w with the value attached" "curl -K \"\$cfg\" '-w%{redirect_url}' $J/x"
refuse "a -sw cluster" "curl -K \"\$cfg\" -sw '%{redirect_url}' $J/x"
refuse "the json write-out (it carries every URL)" "curl -K \"\$cfg\" -w '%{json}' $J/x"
refuse "the input url write-out" "curl -K \"\$cfg\" -w '%{url}' $J/x"
refuse "the Location header write-out" "curl -K \"\$cfg\" -w '%header{location}' $J/x"
refuse "the header_json write-out" "curl -K \"\$cfg\" -w '%{header_json}' $J/x"
refuse "a write-out file (cannot be read here)" "curl -K \"\$cfg\" -w @fmt.txt $J/x"
refuse "-i prints the Location header" "curl -i -K \"\$cfg\" -X POST $J/job/x/doDelete"
refuse "--include" "curl --include --config \"\$cfg\" $J/x"
refuse "--show-headers (curl 8.10 name of -i)" "curl --show-headers --config \"\$cfg\" $J/x"
refuse "an -si cluster" "curl -si --config \"\$cfg\" $J/x"
refuse "an -sSiL cluster" "curl -sSiL --config \"\$cfg\" $J/x"
refuse "-D - dumps headers to stdout" "curl -D - -K \"\$cfg\" $J/x"
refuse "--dump-header to a file" "curl --dump-header h.txt -K \"\$cfg\" $J/x"
refuse "-Dfile attached" "curl -Dh.txt -K \"\$cfg\" $J/x"
refuse "-v prints the Authorization and Location headers" "curl -v -u \"admin:\$P\" $J/x"
refuse "--verbose" "curl --verbose --config \"\$cfg\" $J/x"
refuse "an -sv cluster" "curl -sv --config \"\$cfg\" $J/x"
refuse "--trace-ascii" "curl --trace-ascii - --config \"\$cfg\" $J/x"
refuse "--trace" "curl --trace t.log --config \"\$cfg\" $J/x"
refuse "userinfo in the URL" "curl -s -w '%{redirect_url}' https://admin:\$P@jenkins.example.test/x"
refuse "--netrc" "curl --netrc -i $J/x"
refuse "--netrc-file" "curl --netrc-file n.rc -i $J/x"
refuse "-n in a cluster" "curl -sni $J/x"
refuse "an Authorization header" "curl -H \"Authorization: Basic \$B\" -i $J/x"
refuse "--user= form" "curl --user=\"admin:\$P\" -i $J/x"
refuse "-u with a variable only" "curl -u \"\$JU\" -i $J/x"
refuse "the host held in a variable set on the same line" "J=$J; curl -K \"\$cfg\" -w '%{redirect_url}' \"\$J/x\""
refuse "a JENKINS_URL variable" "curl -K \"\$cfg\" -i \"\$JENKINS_URL/job/x/\""
refuse "upper-case host" "curl -K \"\$cfg\" -i https://JENKINS.example.test/x"
refuse "inside bash -c" "bash -c 'curl -K \"\$cfg\" -i $J/x'"
refuse "inside \$(...)" "loc=\$(curl -s -K \"\$cfg\" -o /dev/null -w '%{redirect_url}' $J/x)"
refuse "inside \$(...) within double quotes" "loc=\"\$(curl -s -K \"\$cfg\" -o /dev/null -w '%{redirect_url}' $J/x)\""
refuse "inside backticks" "loc=\`curl -s -K \"\$cfg\" -w '%{redirect_url}' $J/x\`"
refuse "\$(curl) in an unquoted heredoc body (bash runs it)" $'cat <<EOF\nloc=$(curl -s -K "$cfg" -w \'%{redirect_url}\' https://jenkins.example.test/x)\nEOF'
refuse "-I prints the Location header" "curl -sI -K \"\$cfg\" $J/job/x/"
refuse "--head" "curl --head --config \"\$cfg\" $J/job/x/"
refuse "ssh string starting with cd" "ssh buildhost 'cd /tmp && curl -u \"admin:\$P\" -i http://jenkins:8080/x'"
refuse "kubectl exec sh -c" "kubectl --context ci exec deploy/jenkins -- sh -c 'set -e; curl -u \"admin:\$P\" -i http://jenkins:8080/x'"
refuse "-H @file is credentials" "curl -H @auth.hdr -i $J/x"
refuse "-H from a variable is credentials" "curl -H \"\$H\" -i $J/x"
refuse "--libcurl prints the config's user:password" "curl --libcurl - -K \"\$cfg\" $J/x"
refuse "url.password write-out" "curl -K \"\$cfg\" -w '%{url.password}' $J/x"
refuse "urle write-out" "curl -K \"\$cfg\" -w '%{urle.user}' $J/x"
refuse "a line the tokenizer cannot read" "curl -K \"\$cfg\" -i $J/x; echo \$'don\\'t'"
refuse "a substitution the tokenizer cannot read, then a leak" "n=\$(printf \"%s\" \")\"); curl -K \"\$cfg\" -i $J/x"
refuse "\$(curl) in double quotes after an apostrophe" "echo \"it's here: \$(curl -s -K \\\"\$cfg\\\" -i $J/x)\""
refuse "the first case's shape with an unreadable tail" "curl --silent --config \"\$cfg\" -X POST -o /dev/null -w '%{http_code} %{redirect_url}' $J/job/x/1/replay/run; echo \$'don\\'t'"
refuse "after cd and timeout" "cd /tmp && timeout 30 curl -K \"\$cfg\" -i $J/x"
refuse "run by kubectl exec" "kubectl --context ci exec deploy/jenkins -- curl -u \"admin:\$P\" -i http://jenkins:8080/x"
refuse "run by ssh as one quoted word" "ssh buildhost 'curl -u \"admin:\$P\" -i http://jenkins.local/x'"
refuse "the second curl of two" "curl -s $J/api/json; curl -K \"\$cfg\" -i $J/x"

allow "http_code only (the fix)" "curl --silent --config \"\$cfg\" -X POST -o /dev/null -w '%{http_code}\\n' $J/job/x/1/replay/run"
allow "http_code and time_total" "curl -s -K \"\$cfg\" -o /dev/null -w '%{http_code} %{time_total}' $J/x"
allow "a JSON read with a config" "curl -s -K \"\$cfg\" $J/job/x/api/json | jq .result"
allow "anonymous -i (no credentials)" "curl -sI $J/login"
allow "anonymous -v (no credentials)" "curl -v $J/login"
allow "anonymous redirect_url (no credentials)" "curl -s -o /dev/null -w '%{redirect_url}' $J/"
allow "-i with credentials to another host" "curl -i -K \"\$cfg\" https://ci.example.test/api/v2/me"
allow "redirect_url with credentials to another host" "curl -K \"\$cfg\" -w '%{redirect_url}' https://api.github.com/x"
allow "-o file and -w http_code (o takes a value)" "curl -K \"\$cfg\" -o out.json -w '%{http_code}' $J/x"
allow "an -so cluster with a value" "curl -K \"\$cfg\" -so out.json $J/x"
allow "-X with a value next to it" "curl -K \"\$cfg\" -X POST -o /dev/null -w '%{http_code}' $J/x"
allow "an Accept header" "curl -H 'Accept: application/json' -K \"\$cfg\" -o /dev/null -w '%{http_code}' $J/x"
allow "the words in a commit message" "git commit --message 'never print curl -w %{redirect_url} -i from jenkins.example.test with -u'"
allow "the words in a grep" "grep --recursive 'redirect_url' scripts/jenkins/"
allow "a heredoc body" $'cat <<\'EOF\'\ncurl -i -u "admin:$P" https://jenkins.example.test/x\nEOF'
allow "a \$(curl) example in a quoted heredoc body (a replayed false refusal)" $'python3 -I - <<\'EOF\'\nnew = "loc=\\"$(curl -s -K \\"$cfg\\" -w \'%{redirect_url}\' https://jenkins.example.test/x)\\""\nEOF\ntimeout 120 bash t.sh'
allow "a double-quoted apostrophe does not open a quote" "echo \"it's ok\"; curl -s -o /dev/null -w '%{http_code}' $J/login"
allow "curl as a grep argument" "grep curl -inr ops/jenkins/"
allow "anonymous -i with an ssh git@ URL in the data" "curl -si -d 'repo=ssh://git@github.com/o/jenkins-lib.git' https://example.com/hook"
allow "-D /dev/null" "curl -D /dev/null -K \"\$cfg\" -o /dev/null -w '%{http_code}' $J/x"
allow "a comment" "true # curl -i -u admin:x https://jenkins.example.test/x"
allow "a script file that mentions jenkins" "bash jenkins-post.sh job/x/doDelete"

LANE='' feed "curl -K \"\$cfg\" -i $J/x"
check "refuse: a host session too (no lane)" 2 "$rc"
check "the refusal names the option" yes "$(printf '%s' "$err" | grep --quiet -- "'-i'" && echo yes)"
check "the refusal never echoes the command's variables" 0 "$(printf '%s' "$err" | grep --count 'cfg')"
check "a refusal logs the lane as host" host "$(tail --lines=1 "$GUARD_JENKINS_ECHO_LOG" | cut --fields=2)"
check "a refusal logs the option" "-i" "$(tail --lines=1 "$GUARD_JENKINS_ECHO_LOG" | cut --fields=3)"
feed "curl -K \"\$cfg\" -w '%{redirect_url}' $J/x"
check "a write-out refusal logs only the option name" "-w" "$(tail --lines=1 "$GUARD_JENKINS_ECHO_LOG" | cut --fields=3)"
d=$t/copy; mkdir "$d"; cp "$script" "$d/hook.py"; cp "$GUARD_ZSH_PATH" "$d/guard-zsh.py"; cp "$GUARD_HEADER_TOKEN_PATH" "$d/guard-header-token.py"
err=$(jq --null-input --arg c "curl -K c -i $J/x" '{tool_name:"Bash",tool_input:{command:$c}}' | env --unset=GUARD_ZSH_PATH --unset=GUARD_HEADER_TOKEN_PATH python3 -I "$d/hook.py" 2>&1 >/dev/null); rc=$?
check "refuse: the helper modules next to the hook are found by default" 2 "$rc"
err=$(jq --null-input --arg c "curl -K c -i $J/x" '{tool_name:"Read",tool_input:{command:$c}}' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: a tool other than Bash" 0 "$rc"
err=$(printf 'not json' | python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: bad stdin" 0 "$rc"
err=$(jq --null-input --arg c "curl -K c -i $J/x" '{tool_name:"Bash",tool_input:{command:$c}}' | GUARD_ZSH_PATH=/nonexistent python3 -I "$script" 2>&1 >/dev/null); rc=$?
check "allow: tokenizer missing" 0 "$rc"

# A user value with no colon makes curl prompt for the password and echo the user part, which has been a bare token
# (a Jenkins -K file) and a whole basic-auth pair (a -u to a staging host). Any host.
d=$t/curlrc; mkdir "$d"
printf 'user = "SECRETVALUE9"\n' > "$d/token-only.curlrc"
printf 'user = "admin:SECRETVALUE9"\n' > "$d/pair.curlrc"
printf 'user: SECRETVALUE9\n' > "$d/colon-sep.curlrc"
printf 'header = "Authorization: Bearer SECRETVALUE9"\n' > "$d/header.curlrc"
refuse "a -K file whose user is the token alone (the bare-token case)" "curl --silent -K $d/token-only.curlrc -o /dev/null -w '%{http_code}' $J/api/json"
feed "curl -K $d/token-only.curlrc $J/api/json"
case "$err" in *SECRETVALUE9*) check "the refusal never prints the file" no yes ;; *) check "the refusal never prints the file" no no ;; esac
refuse "a --config= file with user: separator and no pair" "curl --config=$d/colon-sep.curlrc https://staging.example.test/"
refuse "-u with a literal user and no password (the basic-auth shape, any host)" "curl -s -u staginguser https://staging.example.test/"
allow "a -K file with user:secret" "curl -s -K $d/pair.curlrc -o /dev/null -w '%{http_code}' $J/api/json"
allow "a -K file with a header and no user" "curl -s -K $d/header.curlrc https://grafana.example.test/api/health"
allow "a -K file that does not exist yet" "curl -s -K $d/missing.curlrc https://staging.example.test/"
refuse "-u with no password before a quoted URL holding &" "curl -s -u tok 'https://x.test/api?a=1&b=2'"
refuse "-u with no password after a header holding ;" "curl -H 'Accept: application/json; charset=utf-8' -u tok https://x.test/"
refuse "-u with no password on a continuation line" $'curl -s \\\n  -u tok https://x.test/'
refuse "-u with no password inside bash -c" "bash -c \"curl -u tok https://x.test/\""
refuse "-u with no password run over ssh" "ssh h 'curl -u tok https://x.test/'"
refuse "-u with no password in kubectl exec sh -c" "kubectl exec p -- sh -c 'curl -sS -u tok http://svc/'"
allow "curl as an rg argument followed by -u" "rg curl -u src"
allow "curl as an echo argument followed by -u" "echo curl -u admin"
allow "a -u after a curl substitution belongs to the outer command" 'foo $(curl -s https://x.test/) -u y'
allow "a -K device is never read" "curl -K /dev/zero https://x.test/"
mkfifo "$d/pipe.curlrc"
allow "a -K fifo is never opened (it would block)" "curl -K $d/pipe.curlrc https://x.test/"
allow "-u with a variable (its value is not known here)" "curl -s -u \"\$CRED\" -o /dev/null https://staging.example.test/"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
