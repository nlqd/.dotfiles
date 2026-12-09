#!/usr/bin/env bash
# guard-rg-noignore.test.sh: pins guard-rg-noignore.py, the PreToolUse hook that refuses an rg with ignore files turned
# off over a tree holding a secrets file. Each case runs the hook against a temp tree; nothing is searched or printed.
# Run: bash tests/guard-rg-noignore.test.sh                  .claude/hooks/guard-rg-noignore.py
#      bash tests/guard-rg-noignore.test.sh --script FILE    another copy (a mutant)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../.claude/hooks/guard-rg-noignore.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
unset GUARD_RG_NOIGNORE_NAMES

mkdir --parents "$t/app/src" "$t/app/deploy" "$t/clean/src" "$t/deep/a/b/c" "$t/placeholder" "$t/custom"
touch "$t/app/src/main.py" "$t/app/.env" "$t/app/deploy/prod.env" "$t/clean/src/main.py" "$t/deep/a/b/c/.env" \
      "$t/placeholder/.env.example" "$t/placeholder/.env.sample" "$t/custom/vault-secrets.md"

pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
# feed 'command' [cwd]
feed() { err=$(jq --null-input --arg c "$1" --arg d "${2:-$t/app}" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { feed "$2" "${3:-}"; check "refuse: $1" 2 "$rc"; }
allow() { feed "$2" "${3:-}"; check "allow: $1" 0 "$rc"; }

# --- ignore files off over a tree with a secrets file ---
refuse "--no-ignore from the cwd" "rg --no-ignore --line-number TOKEN"
refuse "--no-ignore with an explicit ." "rg --no-ignore TOKEN ."
refuse "--no-ignore-vcs" "rg --no-ignore-vcs TOKEN"
refuse "--no-ignore-parent" "rg --no-ignore-parent TOKEN"
refuse "-u" "rg -u TOKEN"
refuse "-uu" "rg -uu TOKEN"
refuse "-uuu clustered with -n" "rg -nuuu TOKEN"
refuse "a root given as a path" "rg --no-ignore TOKEN $t/app" "$t"
refuse "a relative root" "rg --no-ignore TOKEN app" "$t"
refuse "a root after cd" "cd $t/app && rg --no-ignore TOKEN" "$t/clean"
refuse "the secrets file itself as the root" "rg --no-ignore TOKEN .env"
refuse "behind timeout" "timeout 10 rg --no-ignore TOKEN"
refuse "behind VAR=value" "RIPGREP_CONFIG_PATH= rg --no-ignore TOKEN"
refuse "a pattern given with -e" "rg --no-ignore -e TOKEN"
refuse "an exclusion that misses one of two files" "rg --no-ignore -g '!.env' TOKEN"
refuse "within the depth limit" "rg --no-ignore TOKEN deep/a" "$t"
refuse "piped into something that is not a filter" "rg --no-ignore TOKEN | head"
feed "rg --no-ignore TOKEN"
case "$err" in *"Refused by guard-rg-noignore"*"--glob '!"*"--files-with-matches"*) check "refusal names the fixes" yes yes ;; *) check "refusal names the fixes" yes "$err" ;; esac
case "$err" in *"2 in all"*) check "refusal counts the secrets files" yes yes ;; *) check "refusal counts the secrets files" yes "$err" ;; esac

# --- allowed ---
allow "ignore files on" "rg --line-number TOKEN"
allow "no secrets file under the root" "rg --no-ignore TOKEN" "$t/clean"
allow "both secrets files globbed out" "rg --no-ignore -g '!.env' -g '!*.env' TOKEN"
allow "one wide exclusion" "rg --no-ignore --glob='!*env' TOKEN"
allow "an exclusion by path from the root" "rg --no-ignore --glob '!.env' --glob '!deploy/prod.env' TOKEN"
allow "--files-with-matches" "rg --no-ignore --files-with-matches TOKEN"
allow "-l" "rg --no-ignore -l TOKEN"
allow "-c" "rg --no-ignore -c TOKEN"
allow "--files" "rg --no-ignore --files"
allow "-q" "rg --no-ignore -q TOKEN"
allow "piped into wc" "rg --no-ignore TOKEN | wc --lines"
allow "piped into redact.py" "rg --no-ignore TOKEN | python3 -I ~/bin/redact.py"
allow "placeholders only" "rg --no-ignore TOKEN" "$t/placeholder"
allow "deeper than the depth limit" "rg --no-ignore TOKEN deep" "$t"
allow "rg in quoted text" "echo 'rg --no-ignore TOKEN'"
allow "not rg" "grep --recursive TOKEN ."

# --- GUARD_RG_NOIGNORE_NAMES ---
allow "an unlisted custom name" "rg --no-ignore TOKEN" "$t/custom"
GUARD_RG_NOIGNORE_NAMES='vault-*,other' refuse "a custom name listed" "rg --no-ignore TOKEN" "$t/custom"
GUARD_RG_NOIGNORE_NAMES=',,' allow "empty entries match nothing" "rg --no-ignore TOKEN" "$t/custom"

# --- robustness ---
err=$(printf 'not json' | python3 -I "$script" 2>&1); check "allow: garbage stdin" "0/" "$?/$err"
feed "rg --no-ignore 'oops"; check "allow: unterminated quote" 0 "$rc"
feed "rg --no-ignore TOKEN" "$t/missing"; check "allow: a cwd that does not exist" 0 "$rc"
err=$(jq --null-input '{tool_name:"Write",tool_input:{command:"rg --no-ignore x"}}' | python3 -I "$script" 2>&1); check "allow: non-Bash tool" "0/" "$?/$err"

echo "SUMMARY pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
