#!/usr/bin/env bash
# claim-lint.test.sh: pins claim-lint.py, which flags count claims with no MEASURED label and no source.
# Why: count claims built from one sample kept reaching the user unchecked.
# The lint only reads stdin or a temp file; nothing else is touched.
# Run: bash tests/claim-lint.test.sh                  .claude/hooks/claim-lint.py (HOOKS_DIR overrides the dir)
#      bash tests/claim-lint.test.sh --script FILE    another copy (a no-op stand-in shows the flagged cases red)
#      bash tests/claim-lint.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(flagged|passes|check) "\K[^"]+' "$0"; exit 0; }
script=${HOOKS_DIR:-$here/../.claude/hooks}/claim-lint.py
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
lint() { printf '%s\n' "$1" | python3 -I "$script" >/dev/null 2>&1; echo $?; }
flagged() { check "flagged: $1" 1 "$(lint "$2")"; }
passes() { check "passes: $1" 0 "$(lint "$2")"; }

flagged "all + count" "the prep step is loaded in all 7 lanes"
flagged "every one of the + count" "every one of the 9 relaunches kept the bind"
flagged "none of the + count" "none of the 12 PRs touched the gate"
flagged "only + count" "only 2 tests were red"
flagged "a number word" "all nine lanes re-armed"
flagged "capitalised" "All 5 checks green"
flagged "both + two" "both two installers ran"
flagged "a claim on a later line" $'status follows\nall 6 shards passed'
passes "MEASURED on the line" "all 7 lanes have the env (MEASURED from each lane's shell)"
passes "a link" "all 7 checks green https://example.com/org/app/pull/41"
passes "a PR number" "all 7 checks green on #41"
passes "a path" "all 9 binds proven, see ~/notes/lanes/w1/proof.md"
passes "an absolute path" "none of the 12 rows in /var/tmp/errors.tsv repeat"
passes "a commit id" "all 3 fixes are in abc1234de"
passes "a code span" "all 4 stories read back with \`tracker get\`"
passes "the word source" "only 2 reds today (source: the error channel)"
passes "no count" "all lanes are fine"
passes "a count with no quantifier" "7 lanes re-armed"
passes "a quoted line" "> all 7 lanes loaded, per the lead"
passes "an empty draft" ""
passes "a rate, not a count" "w1 retries every 15 min until 18:30"
passes "a rate in hours" "check all 2 h"
flagged "a count next to a time word later" "all 7 lanes re-armed in 5 min"
check "flagged: a lowercase 'measured' is not the label" 1 "$(lint "all 7 lanes measured fine")"
check "flagged: INFERRED alone is not enough" 1 "$(lint "all 7 lanes loaded (INFERRED)")"
check "flagged: a plain number is not a commit id" 1 "$(lint "all 7 lanes, run 1234567")"
passes "'each one' is not a count" "each one has a PR"
passes "'the only one' is not a count" "the only one left is w2"
passes "a rate in months" "renew every 3 months"
flagged "'#1' is not a PR id" "we're #1: all 7 lanes loaded"
passes "a claim ending ':' sourced below" $'All 7 lanes loaded:\n- https://x/y'
flagged "a claim ending ':' with no source below" $'All 7 lanes loaded:\n- lane a\n- lane b'
flagged "a source after a blank line is not this claim's" $'All 7 lanes loaded:\n\nhttps://x/y'
flagged "only a ':' line takes sources from below" $'All 7 lanes loaded\nhttps://x/y'
out=$(printf 'ok line\nall 7 lanes loaded\n' | python3 -I "$script")
check "the output names the line number" 1 "$(grep --count --fixed-strings 'line 2:' <<<"$out")"
printf 'only 3 of 9 lanes\n' > "$t/draft.md"
python3 -I "$script" "$t/draft.md" >/dev/null 2>&1; check "flagged: a file argument" 1 "$?"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
