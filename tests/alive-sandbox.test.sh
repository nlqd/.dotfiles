#!/usr/bin/env bash
# alive-sandbox.test.sh: pins what alive.sh prints and returns beyond the count: one stderr line per match (pid, ppid,
# etime, comm, never args), and exit 3 for a 0 seen inside a pid-namespace sandbox, with a host line to run instead.
# alive.test.sh pins the count itself.
# Targets are sleeps this test starts (argv0 set to a unique marker) and kills on exit. The host line is parsed with
# python shlex, never run: no rm, no tmux.
# Run: bash tests/alive-sandbox.test.sh                  .claude/skills/agent-circle/scripts/alive.sh
#      bash tests/alive-sandbox.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/alive-sandbox.test.sh   the scripts in DIR
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/alive.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
marker="alive-sandbox-target-$$-$RANDOM"
work=$(mktemp --directory)
printf 'systemd\n' > "$work/host"
printf 'bwrap\n' > "$work/sandbox"
export AGENT_CIRCLE_DIR=$work/install AGENT_CIRCLE_STATE=$work/state AGENT_CIRCLE_SESSION=circle-test
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
targets=()
start_target() { bash -c 'exec -a "$1" sleep 60' _ "$marker" & targets+=($!); sleep 0.3; }
stop_targets() { [ ${#targets[@]} -eq 0 ] || { kill "${targets[@]}" 2>/dev/null; wait "${targets[@]}" 2>/dev/null; }; targets=(); }
trap 'stop_targets; rm --recursive --force -- "$work"' EXIT
# run INIT_COMM_FILE: stdout to $out, stderr to $err, exit code to $rc
run() { ALIVE_INIT_COMM_FILE=$1 bash "$script" "$marker" > "$work/out" 2> "$work/err"; rc=$?; out=$(cat "$work/out"); err=$(cat "$work/err"); }
pid_lines() { grep --count '^pid=' <<<"$err"; }
sandbox_lines() { grep --count --fixed-strings 'sandbox: sees only' <<<"$err"; }

run "$work/host"
check "host, down: exit 1" 1 "$rc"
check "host, down: stdout is 0" 0 "$out"
check "host, down: stderr is empty" "" "$err"

start_target
run "$work/host"
check "host, one up: exit 0" 0 "$rc"
check "host, one up: stdout is the count only" 1 "$out"
check "host, one up: one match line" 1 "$(pid_lines)"
check "host, one up: the line names the target pid" 1 "$(grep --count "^pid=${targets[0]} " <<<"$err")"
check "host, one up: the line names its ppid" 1 "$(grep --count " ppid=$$ " <<<"$err")"
check "host, one up: the line has an etime" 1 "$(grep --count --extended-regexp ' etime=([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+ ' <<<"$err")"
check "host, one up: comm, the program name" 1 "$(grep --count ' comm=sleep$' <<<"$err")"
check "host, one up: args never printed" 0 "$(grep --count --fixed-strings "$marker" <<<"$err")"
check "host, one up: no sandbox line" 0 "$(sandbox_lines)"

start_target
run "$work/host"
check "host, two up: stdout 2" 2 "$out"
check "host, two up: two match lines" 2 "$(pid_lines)"

run "$work/sandbox"
check "sandbox, two up: exit 0" 0 "$rc"
check "sandbox, two up: stdout 2" 2 "$out"
check "sandbox, two up: says it sees only the sandbox" 1 "$(sandbox_lines)"
check "sandbox, two up: no host line (it is up)" 0 "$(grep --count --fixed-strings 'host: rm' <<<"$err")"
stop_targets

run "$work/sandbox"
check "sandbox, down: exit 3, unknown not dead" 3 "$rc"
check "sandbox, down: stdout still 0" 0 "$out"
check "sandbox, down: says to run on the host" 1 "$(grep --count --fixed-strings 'run on the host (tmux window) for host truth' <<<"$err")"
OUT=$AGENT_CIRCLE_STATE/alive.out
prefix() { echo "host: rm --force -- $OUT && tmux new-window ${1:+-t $1 }-d -n alive "; }
# host_argv [SESSION]: the host line in $err split by python shlex (never eval: the line comes from the script under
# test), checked for its exact shape, then its inner command without the redirect split again; prints the inner argv
# one per line, or BAD and why.
host_argv() {
  grep --fixed-strings "$(prefix "${1:-}")" <<<"$err" | python3 -I -c '
import shlex, sys
out, session = sys.argv[1], sys.argv[2]
lines = sys.stdin.read().splitlines()
if len(lines) != 1:
    sys.exit(print("BAD lines", len(lines)))
words = shlex.split(lines[0][len("host: "):])
want = ["rm", "--force", "--", out, "&&", "tmux", "new-window"] + (["-t", session] if session else []) + ["-d", "-n", "alive"]
if words[:len(want)] != want or len(words) != len(want) + 1:
    sys.exit(print("BAD shape", words))
suffix = " > " + out + " 2>&1"
if not words[-1].endswith(suffix):
    sys.exit(print("BAD redirect"))
print("\n".join(shlex.split(words[-1][:-len(suffix)])))
' "$OUT" "${1:-}"
}
check "sandbox, down: one host line" 1 "$(grep --count --fixed-strings "$(prefix circle-test)" <<<"$err")"
check "sandbox, down: the read step is its own line" 1 "$(grep --count --line-regexp --fixed-strings "then read $OUT (no file = the window did not run)" <<<"$err")"
check "sandbox, down: no shell comment on the host line" 0 "$(grep --fixed-strings "$(prefix circle-test)" <<<"$err" | grep --count --fixed-strings '#')"
check "sandbox, down: host line runs alive.sh from AGENT_CIRCLE_DIR on the pattern" \
  "bash|$AGENT_CIRCLE_DIR/alive.sh|$marker" "$(host_argv circle-test | paste --serial --delimiters='|')"
hard="$marker x'y \$z \"w\` !"
ALIVE_INIT_COMM_FILE=$work/sandbox bash "$script" "$hard" > "$work/out" 2> "$work/err"; rc=$?; err=$(cat "$work/err")
check "sandbox, hard pattern: exit 3" 3 "$rc"
check "sandbox, hard pattern: host line quotes it back exactly" "$hard" "$(host_argv circle-test | sed --quiet '3p')"
AGENT_CIRCLE_SESSION='' ALIVE_INIT_COMM_FILE=$work/sandbox bash "$script" "$marker" > "$work/out" 2> "$work/err"; err=$(cat "$work/err")
check "sandbox, no session set: the host line names none" \
  "bash|$AGENT_CIRCLE_DIR/alive.sh|$marker" "$(host_argv | paste --serial --delimiters='|')"
AGENT_CIRCLE_DIR='' ALIVE_INIT_COMM_FILE=$work/sandbox bash "$script" "$marker" > "$work/out" 2> "$work/err"; err=$(cat "$work/err")
check "sandbox, no AGENT_CIRCLE_DIR: the host line runs the script from its own dir" \
  "bash|$(cd "$(dirname "$script")" && pwd)/alive.sh|$marker" "$(host_argv circle-test | paste --serial --delimiters='|')"
ALIVE_INIT_COMM_FILE=$work/host bash "$script" '(' > "$work/out" 2> "$work/err"; rc=$?
check "host, pgrep regex error: exit 2, not dead" 2 "$rc"
check "host, pgrep regex error: no count on stdout" "" "$(cat "$work/out")"
ALIVE_INIT_COMM_FILE=$work/sandbox bash "$script" '(' > "$work/out" 2> "$work/err"; rc=$?; err=$(cat "$work/err")
check "sandbox, pgrep regex error: exit 2, no host line" "2 0" "$rc $(grep --count --fixed-strings 'host: rm' <<<"$err")"
run "$work/host"
check "host, down: no host line" 0 "$(grep --count --fixed-strings 'host: rm' <<<"$err")"
run "$work/no-such-file"
check "unreadable pid 1 comm, down: exit 3" 3 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
