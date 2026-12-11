#!/usr/bin/env bash
# claude-bus lane checks: what a sandboxed lane (DBOX_LANE) sends is checked for unlabelled numbers, clock stamps ahead
# of now, missing files, wrong addressees and wrong senders. Everything runs in a temp bus root with a fixed clock.
# Run: bash tests/claude-bus-lane-checks.test.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
bus_cmd=${BUS_SCRIPT:-$here/../.claude/skills/claude-bus/claude-bus}
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
export HOME=$t/home TZ=UTC CLAUDE_BUS_ROOT=$t/bus CLAUDE_BUS_LIVE_ROOT=$t/bus DBOX_LANE=build
export CLAUDE_BUS_NOW; CLAUDE_BUS_NOW=$(date --date="2030-01-15 14:00" +%s)
unset CLAUDE_BUS_SHARED_DIRS CLAUDE_BUS_ROUTE_CONF CLAUDE_BUS_PRIVATE_DIRS
shared=$HOME/shared; mkdir --parents "$shared"; touch "$shared/report.md"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
send_rc() { bash "$bus_cmd" send "$@" >/dev/null 2>"$t/err"; echo $?; }
last_body() { find "$CLAUDE_BUS_ROOT/inbox/lead" -name '*.msg' | sort | tail --lines=1 | xargs jq --raw-output .body; }

check "a number with a unit and no label is refused" 3 "$(send_rc lead build "the cache is 12 GB")"
check "with a label it sends" 0 "$(send_rc lead build "MEASURED the cache is 12 GB")"
check "a plain count needs no label" 0 "$(send_rc lead build "12 tests pass")"
check "host scripts are not checked" 0 "$(DBOX_LANE='' send_rc lead watcher "the cache is 12 GB")"

check "a stamp ahead of the clock is refused" 3 "$(send_rc lead build "14:20 done")"
check "a stamp in the past sends" 0 "$(send_rc lead build "13:55 done")"
check "a plan for later sends" 0 "$(send_rc lead build "the report is due 14:20")"
check "{now} becomes the send time" "14:00 done" "$(send_rc lead build "{now} done" >/dev/null; last_body)"

check "the path check is off when no shared dir is set" 0 "$(send_rc lead build "see $shared/missing.md")"
export CLAUDE_BUS_SHARED_DIRS=$t/other:$shared
check "a missing file in a shared dir is refused" 4 "$(send_rc lead build "see $shared/missing.md")"
check "the same path written with ~ is refused" 4 "$(send_rc lead build "see ~/shared/missing.md.")"
check "an existing file sends, with a line number" 0 "$(send_rc lead build "see ~/shared/report.md:12, then reply")"
check "a line number before a full stop is not part of the path" 0 "$(send_rc lead build "see ~/shared/report.md:12.")"
check "nor is a line range" 0 "$(send_rc lead build "see ~/shared/report.md:10-20: typo")"
check "a missing file in a question is refused" 4 "$(send_rc lead build "did you read ~/shared/missing.md?")"
check "a missing file in bold is refused" 4 "$(send_rc lead build "read **~/shared/missing.md**.")"
check "a glob sends" 0 "$(send_rc lead build "see $shared/logs-*")"
check "a shared dir written with a literal ~ is checked" 4 \
  "$(CLAUDE_BUS_SHARED_DIRS='~/shared' send_rc lead build "see $shared/missing.md")"
check "a missing file elsewhere sends" 0 "$(send_rc lead build "see /nowhere/missing.md")"
check "a dir that only shares the prefix is not checked" 0 "$(send_rc lead build "see ${shared}-old/missing.md")"
check "a template path sends" 0 "$(send_rc lead build "write to $shared/<lane>/notes.md")"
check "PATH-OK passes a file written later" 0 "$(send_rc lead build "PATH-OK $shared/later.md")"

check "routing is off with no route.conf" 0 "$(send_rc web build "restart the deployment")"
printf 'web\tops\tdeploy|release\nlead\tops\tpager' > "$CLAUDE_BUS_ROOT/route.conf"
check "work for another peer is refused" 3 "$(send_rc web build "restart the deployment")"
check "the refusal names the right peer" 1 "$(grep --count 'work for ops' "$t/err")"
check "a last line with no newline counts" 3 "$(send_rc lead build "the pager fired")"
check "other work for that peer sends" 0 "$(send_rc web build "fix the button")"
check "the right peer gets it" 0 "$(send_rc ops build "restart the deployment")"
check "ROUTE-OK passes it" 0 "$(send_rc web build "ROUTE-OK restart the deployment")"

printf 'web\tops\tdeploy\r\n' > "$CLAUDE_BUS_ROOT/route.conf"
check "a route.conf with Windows line ends still works" 3 "$(send_rc web build "restart the deployment")"
for bad in 'web\tops\tdeploy(' 'web\tops\tdeploy|' 'web ops deploy'; do
  printf "$bad\n" > "$CLAUDE_BUS_ROOT/route.conf"
  check "a broken rule lets the message through ($bad)" 0 "$(send_rc web build "restart the deployment")"
  check "and says it was skipped" 1 "$(grep --count 'rule skipped' "$t/err")"
done
rm "$CLAUDE_BUS_ROOT/route.conf"

check "a lane cannot send as another name" 9 "$(send_rc lead web "hello")"
echo expect > "$CLAUDE_BUS_ROOT/senders.allow"
check "a listed service name can" 0 "$(send_rc lead expect "hello")"

touch "$t/private.txt"
check "send-path refuses a file in the sandbox's own tmp" 4 \
  "$(CLAUDE_BUS_PRIVATE_DIRS=$t bash "$bus_cmd" send-path lead build "$t/private.txt" >/dev/null 2>"$t/err"; echo $?)"
check "and names the shared dirs" 1 "$(grep --count --fixed-strings "shared dir ($t/other, $shared)" "$t/err")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
