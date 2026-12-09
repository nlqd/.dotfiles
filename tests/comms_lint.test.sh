#!/usr/bin/env bash
# comms_lint.test.sh: pins comms_lint.py, the lint that keeps a chat post brief, terse, verified, effective and
# encapsulated (no inner workings of the agents in text meant for people outside).
# No side effects: the lint only reads its stdin; the internal-words file is a temp fixture.
# Run: bash tests/comms_lint.test.sh                  .claude/hooks/comms_lint.py
#      bash tests/comms_lint.test.sh --script FILE    another copy (COMMS_LINT_HOOK=FILE works too)
#      bash tests/comms_lint.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(clean|flags) "\K[^"]+' "$0"; exit 0; }
script=${COMMS_LINT_HOOK:-$here/../.claude/hooks/comms_lint.py}
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
printf '%s\n' '# lane names and board ids of a made-up project' 'ops' 'triage' '(?<!\d )(?<!\d)min' 'T\d{3,5}' > "$t/internal.txt"
export COMMS_LINT_INTERNAL=$t/internal.txt
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
lint() { out=$(printf '%s' "$1" | python3 -I "$script" 2>&1); rc=$?; }
# clean "name" 'text'          the lint finds nothing
# flags "name" 'text' KIND     the lint names KIND (brief, terse, verified, encapsulated, effective)
clean() { lint "$2"; check "clean: $1" "0|" "$rc|$out"; }
flags() { lint "$2"; check "flags: $1" "1|yes" "$rc|$(grep --quiet "^$3:" <<<"$out" && echo yes || echo no)"; }

GOOD=$'#1170 engine stage passed on the 12Gi pod, peak 8.8 GiB from Prometheus.\nOK to merge?'
clean "a short sourced post with a last-line ask" "$GOOD"
flags "a post over the word limit" "Stage passed from the console. $(printf 'word %.0s' $(seq 120))" brief
flags "a post over the line limit" "$(printf 'point %s\n' 1 2 3 4 5 6 7 8 9)" brief
flags "filler" 'Stage passed. Please let me know if you need more.' terse
flags "a hedge" 'The failure is likely a flake.' verified
clean "saying plainly what is not checked yet" 'The cause is not checked yet.'
flags "a number with a unit and no source" 'Peak was 8.8 GiB.' verified
clean "a source on line 1 covers the numbers under it" $'Result from the Jenkins console:\n- peak 8.8 GiB\n- 203 of 206 passed'
flags "an evidence label" 'Peak 8.8 GiB (MEASURED).' encapsulated
flags "a lane name from the internal-words file" 'ops ran the re-read; triage agrees.' encapsulated
flags "maybe is a hedge" 'Maybe the cache.' verified
flags "a board id shape from the internal-words file" 'Tracked as T6309.' encapsulated
clean "a unit after a number is not the lane of the same name" 'It timed out after 30 min in the console.'
flags "the lane of the same name alone is internal" 'min agrees.' encapsulated
flags "a greeting opener" 'Hi Sam, the stage passed.' effective
flags "two questions" $'Can we merge?\nShould I re-run?' effective
flags "a question before the last line" $'Can we merge?\nThe stage passed.' effective
clean "quoted lines are someone else's words" $'> hi, is it likely 8 GiB? and why?\nStage passed.'
clean "a thanks opener" 'Thanks Sam, merged #1170.'
clean "an OK opener" 'OK, merging now.'
clean "a date is not a count" 'Merged on 11/20.'
clean "code block lines do not count toward the line limit" "Error from the console:"$'\n```\n'"$(printf 'l%s\n' $(seq 10))"$'\n```'
clean "a quoted question is not our ask" 'Sam asked "is it memory?" and it is not: no OOM in the console.'
clean "plain CI words: an agent pod" 'The Jenkins agent pod was OOMKilled.'
clean "plain CI words: worker nodes" 'Two worker nodes were drained.'
clean "plain CI words: test lanes" 'Test lanes are green.'
clean "plain CI words: could not start" 'The build could not start.'
clean "plain CI words: a date" 'Last login was May 12.'
clean "plain CI words: every run" 'The error appears in every run.'
flags "Gi units need a source" 'Limit is 12Gi.' verified
flags "a code span is not a source" 'Peak was 8.8 GiB in `pod-x`.' verified
flags "a curly-apostrophe filler" $'It’s worth noting the stage passed.' terse

COMMS_LINT_INTERNAL= lint 'ops ran the re-read.'
check "no internal-words file: only the built-in words count" "0|" "$rc|$out"
COMMS_LINT_INTERNAL=$t/missing.txt lint 'ops ran the re-read.'
check "a missing internal-words file: only the built-in words count" "0|" "$rc|$out"
COMMS_LINT_INTERNAL= lint 'Sent over claude-bus to two subagents.'
check "the built-in words need no file" "1|yes" "$rc|$(grep --quiet '^encapsulated:' <<<"$out" && echo yes || echo no)"
printf 'Peak was 8.8 GiB.' > "$t/post.txt"
out=$(python3 -I "$script" "$t/post.txt"); rc=$?
check "a FILE argument is linted like stdin" "1|yes" "$rc|$(grep --quiet '^verified:' <<<"$out" && echo yes || echo no)"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
