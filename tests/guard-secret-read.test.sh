#!/usr/bin/env bash
# guard-secret-read.test.sh: pins guard-secret-read.py, the PreToolUse hook that refuses printing a secrets file to the
# session. Why: a masking sed on a hosts password file assumed ":" or "=" separators; the file used spaces, so 15 host
# passwords reached the transcript.
# No side effects: fixtures live in a temp dir; the hook's log goes there too.
# Run: bash tests/guard-secret-read.test.sh [--script FILE]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-secret-read.py
[ "${1:-}" = --script ] && script=$(realpath "$2")
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export GUARD_SECRET_READ_LOG=$t/log GUARD_SECRET_READ_LIST=$t/list GUARD_ZSH_PATH=$here/../.claude/hooks/guard-zsh.py \
       GUARD_HEADER_TOKEN_PATH=$here/../.claude/hooks/guard-header-token.py
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
run() { err=$(jq --null-input --arg c "$1" --arg cwd "$t/work" '{tool_name:"Bash",tool_input:{command:$c},cwd:$cwd}' \
              | python3 -I "$script" 2>&1 >/dev/null </dev/stdin); rc=$?; }
refused() { run "$2"; check "refused: $1" 2 "$rc"; }
allowed() { run "$2"; check "allowed: $1" 0 "$rc"; }

mkdir --parents "$t/work/sub" "$t/vault"
printf 'director-01  developer  SECRETVALUE1\n' > "$t/vault/hosts-passwords.txt"
printf '%s\n' "$t/vault/hosts-passwords.txt" > "$t/list"
printf 'GH_TOKEN=SECRETVALUE2\n' > "$t/work/run.env"
printf 'GH_TOKEN=SECRETVALUE3\n' > "$t/work/.env.local"
printf 'API_KEY=your-key\n' > "$t/work/.env.example"
printf 'header = "Authorization: Bearer SECRETVALUE4"\n' > "$t/work/sub/hub.curlrc"
printf 'a plain note\n' > "$t/work/notes.md"
printf '.env\n' > "$t/work/.gitignore"
printf 'K=SECRETVALUE5\n' > "$t/work/.env"
redact='python3 -I ~/bin/redact.py'
pw=$t/vault/hosts-passwords.txt

refused "the 15:47 shape: a masking sed on the hosts password file" "sed --regexp-extended 's/([:=]).*/\\1***/' $pw"
allowed "the same sed piped through redact.py" "sed --regexp-extended 's/([:=]).*/\\1***/' $pw | $redact"
refused "cat of a .env" "cat run.env"
refused "head of .env.local" "head --lines=3 .env.local"
refused "a bare listed name after a cd on the same line" "cd $t/vault && cat hosts-passwords.txt"
refused "rg in a curlrc" "rg Bearer sub/hub.curlrc"
refused "awk on the list file inside bash -c" "bash -c 'awk \"{print \\\$3}\" $pw'"
refused "a reader piped into another printer" "cat run.env | grep TOKEN"
refused "tail with input redirection" "tail <$pw"
refused "cut of a .env" "cut --delimiter== --fields=2 run.env"
refused "a quoted > in a grep pattern is not a redirect" "grep '>' run.env"
refused "a \$HOME path" "cat \$HOME/../..$pw"
refused "sed --expression= holds the script, so the first word is the file" "sed --expression='s/x/y/' run.env"
allowed "an .env.example" "cat .env.example"
allowed "a plain note" "cat notes.md"
refused "a .env written and printed in one call" "printf 'K=v' > new.env; cat new.env"
refused "an rg whose glob reaches .env files" "rg TOKEN -g '*.env'"
refused "a redirect in a later pipeline does not cover the read" "cat run.env; echo done > $t/x"
allowed "a pattern that only names curlrc" "rg curlrc notes.md"
allowed "a grep for .env in .gitignore, with a .env in cwd" "grep --line-number .env .gitignore"
allowed "a dot-star pattern" "grep '.*' notes.md"
allowed "rg with option values before a process.env pattern" "rg -n -A 3 -t ts -g '*.ts' process.env sub"
allowed "grep -m 1 then an import.meta.env pattern" "grep -m 1 import.meta.env notes.md"
allowed "grep --max-count 1 then an import.meta.env pattern" "grep --max-count 1 import.meta.env notes.md"
allowed "grep -e patterns" "grep -v -e .env -e node_modules notes.md"
allowed "an rg glob that excludes env files" "rg foo -g '!*.env' sub"
allowed "rg -d and --max-depth values before process.env" "rg -d 2 --max-depth 2 --color never process.env sub"
refused "diff --context of a .env (its value is optional)" "diff --context run.env notes.md"
refused "an rg glob .env* reaches env files" "rg TOKEN -g '.env*'"
refused "an upper-case --iglob" "rg TOKEN --iglob '*.ENV'"
refused "head -n 5 of a .env (an option value, then the file)" "head -n 5 run.env"
allowed "redact.py after python3 options" "cat run.env | python3 -I -u ~/bin/redact.py"
allowed "a count only" "grep --count TOKEN run.env"
allowed "a quiet grep" "grep -qE 'TOKEN=.' run.env && echo set"
allowed "line count through wc" "cat run.env | wc --lines"
allowed "awk to a file" "awk '{print \$3}' $pw > $t/out"
allowed "an in-place sed" "sed --in-place 's/old/new/' run.env"
allowed "a value read into a variable" "TOKEN=\$(sed --quiet 's/^GH_TOKEN=//p' run.env)"
# A shape read once printed 8 chars of a PEM private key. Key files are found by content.
printf -- '-----BEGIN PRIVATE KEY-----\nSECRETVALUE7\n-----END PRIVATE KEY-----\n' > "$t/work/AuthKey_X.txt"
printf -- '-----BEGIN CERTIFICATE-----\nPUBLICCERT\n-----END CERTIFICATE-----\n' > "$t/work/ca.crt"
refused "tail of a file that holds a PEM private key, any name" "tail --lines=1 AuthKey_X.txt"
refused "awk shape read of a PEM private key" "awk -F: '{print \$1}' AuthKey_X.txt"
refused "a .p8 written and printed in one call" "printf 'k' > AuthKey_Y.p8; cat AuthKey_Y.p8"
allowed "a public certificate" "cat ca.crt"
allowed "a PEM private key counted with wc" "cat AuthKey_X.txt | wc --lines"
mkfifo "$t/work/pipe"
run "cat pipe"; check "allowed: a named pipe is not opened (it would block the hook)" 0 "$rc"
{ for i in $(seq 1 120); do printf -- '-----BEGIN CERTIFICATE-----\nMIIBcert%s\n-----END CERTIFICATE-----\n' "$i"; done
  printf -- '-----BEGIN RSA PRIVATE KEY-----\nSECRETVALUE8\n-----END RSA PRIVATE KEY-----\n'; } > "$t/work/bundle.txt"
refused "a private key after a long cert chain (past 4 KiB)" "cat bundle.txt"
printf 'MARKER = "-----BEGIN PRIVATE KEY-----"\n' > "$t/work/code.py"
allowed "code that names the key marker mid-line" "cat code.py"
printf 'tls:\n  key: |\n    -----BEGIN PRIVATE KEY-----\n    SECRETVALUE9\n' > "$t/work/values.yaml"
refused "an indented key in YAML" "cat values.yaml"
printf '{"type": "service_account", "private_key": "-----BEGIN PRIVATE KEY-----\\nSECRETVALUE10\\n"}\n' > "$t/work/sa.json"
refused "a service-account JSON private_key" "cat sa.json"
printf -- '-----BEGIN PGP PRIVATE KEY BLOCK-----\nSECRETVALUE11\n' > "$t/work/pgp.asc"
refused "a PGP private key block" "cat pgp.asc"
refused "redact.py as an argument of the reader is not a redaction" "cat run.env redact.py"
refused "python3 running another script is not a redaction" "cat run.env | python3 -I /tmp/show.py"
# python3 and base64 read files too; "base64 of the PEM" was once the next step after a refused key read.
refused "base64 of a PEM private key" "base64 --wrap=0 AuthKey_X.txt"
refused "python3 -c opening a .env" "python3 -c 'print(open(\"run.env\").read())'"
refused "a python3 script given a .env" "python3 -I /tmp/show.py run.env"
refused "python3 with a .env on stdin" "python3 - < run.env"
allowed "python3 -c with no secrets path" "python3 -c 'print(1)'"
refused "python3 -Ic opening a .env" "python3 -Ic 'print(open(\"run.env\").read())'"
refused "python3.13 given a .env" "python3.13 -I /tmp/show.py run.env"
allowed "a glob in python3 -c code" "python3 -c 'import glob; print(len(glob.glob(\"*.env\")))'"
allowed "a python3 text argument that ends in .env" "python3 -I todo add 'rotate the key in the .env'"
allowed "redact.py as python3's script" "python3 -I ~/bin/redact.py run.env"
allowed "base64 of a plain note" "base64 notes.md"
allowed "base64 of a key into a file" "base64 AuthKey_X.txt > $t/out"
jq --null-input --arg c "cat $t/work/run.env" '{tool_name:"Monitor",tool_input:{command:$c}}' | python3 -I "$script" >/dev/null 2>&1
check "allowed: a non-Bash tool with the same command" 0 $?

run "cat run.env"
case "$err" in *redact.py*) check "the refusal names the redact.py fix" yes yes ;; *) check "the refusal names the redact.py fix" yes "$err" ;; esac
case "$err" in *SECRETVALUE*) check "the refusal prints no value" no yes ;; *) check "the refusal prints no value" no no ;; esac
check "the log has refusal lines and no values" "yes 0" "$([ -s "$t/log" ] && echo yes) $(grep --count SECRETVALUE "$t/log")"

run "cat $t/work/sub/hub.curlrc"
check "the log keeps the full path, so a refusal can be judged later" yes "$(grep --quiet "	$t/work/sub/hub.curlrc$" "$t/log" && echo yes)"
mkdir --parents "$t/work/a
b"; printf 'K=SECRETVALUE6\n' > "$t/work/a
b/x.env"
lines=$(wc --lines < "$t/log")
run "cat 'a
b/x.env'"
check "a newline in a path cannot forge a log line" "2 1" "$rc $(( $(wc --lines < "$t/log") - lines ))"

run "cat run.env"
check "the refusal names a redact.py filter by default" yes "$(grep --quiet 'through redact.py (a masking filter)' <<<"$err" && echo yes)"
GUARD_REDACT='mask-it --strict' run "cat run.env"
check "the refusal names GUARD_REDACT when set" yes "$(grep --quiet 'through mask-it --strict (a masking filter)' <<<"$err" && echo yes)"

echo "SUMMARY pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
