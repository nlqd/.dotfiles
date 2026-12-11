#!/usr/bin/env bash
# worker-death-watch.test.sh: pins worker-death-watch.sh, the host watch that tells the coordinator when a Claude
# window stops running Claude or vanishes, pages the user and restarts the coordinator when it is the coordinator,
# alerts on memory near the cap, and logs OOM kills.
# Why (alive): a pane whose command is `bash` is ALIVE when Claude runs below it (a lane launched as
# `bash -c '<launcher> -r <id>; ...'`); it is dead only when it is a bare shell, or bash with no claude/bwrap below.
# Why (coordinator): an alert about the coordinator's own death once sat in its dead inbox for over an hour.
# Stubs only: a fixture process table, fixture pane listings, a tmux stub on PATH, a bus, pager, restart and logger
# that append to files, cgroup and /proc trees in a temp dir. The script is sourced with WDW_TEST, so no loop runs.
# Run: bash tests/worker-death-watch.test.sh                  .claude/skills/agent-circle/scripts/worker-death-watch.sh
#      bash tests/worker-death-watch.test.sh --script FILE    another copy
#      AGENT_CIRCLE_SCRIPTS=DIR bash tests/worker-death-watch.test.sh   the scripts in DIR
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${AGENT_CIRCLE_SCRIPTS:-$here/../.claude/skills/agent-circle/scripts}/worker-death-watch.sh
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/wdw-test.XXXXXX"); trap 'rm -rf "$W"' EXIT
# Safety first: sourcing must stop before the loop, and the process table must be replaceable. Otherwise it would run the real watcher.
for seam in WDW_TEST proc_table pane_runs_claude list_panes is_listed gone_confirmed; do
  grep --quiet "$seam" "$script" || { echo "FAIL worker-death-watch.sh has no $seam: not sourcing it (it would run the real loop)"; echo "0 passed, 1 failed"; exit 1; }
done
export WDW_TEST=1 AGENT_CIRCLE_COORDINATOR=coord AGENT_CIRCLE_SESSION=circle AGENT_CIRCLE_SECRETARY=secretary
export AGENT_CIRCLE_STATE=$W/state AGENT_CIRCLE_ROSTER=$W/no-roster WDW_SUPERVISORS="coord secretary" WDW_SKIP_NAMES='probe-*'
unset AGENT_CIRCLE_USER_INBOX WDW_PAGE WDW_COORDINATOR_RESTART
# shellcheck disable=SC1090
source "$script"
pass=0; fail=0
check() { if "${@:2}" >/dev/null 2>&1; then echo "ok   $1"; pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
alive() { pane_runs_claude "$1" "$2"; }
dead() { ! pane_runs_claude "$1" "$2"; }
# pane 100 runs bash -c; below it the launcher (bash), then bwrap, then claude
PROC_TABLE=$'1 0 systemd\n100 1 bash\n101 100 bash\n102 101 bwrap\n103 102 claude\n200 1 bash\n201 200 sleep\n300 1 zsh\n301 300 claude\n400 1 bash\n401 1 claude'
check "claude as the pane command is alive"                          alive claude 999
check "bwrap as the pane command is alive"                           alive bwrap 999
check "bash with claude three levels down is alive (the bash -c launch shape)" alive bash 100
check "bash whose only child is sleep is dead"                       dead bash 200
check "a bare zsh is dead"                                           dead zsh 300
check "bash with no children at all is dead"                         dead bash 999
check "a claude that belongs to another pane's tree does not keep bash 400 alive" dead bash 400
PROC_TABLE=$'100 1 bash\n101 100 bwrap'
check "bash with a bwrap child is alive"                             alive bash 100
PROC_TABLE=$'100 1 bash\n101 100 bash\n102 101 bash\n103 102 bash\n104 103 bash\n105 104 bash\n106 105 claude'
check "a claude six levels down is still found"                      alive bash 100
PROC_TABLE=$'100 1 bash\n101 100 bash\n102 101 bash'
check "a deep chain with no claude is dead"                          dead bash 100
cycle=$'100 1 bash\n101 100 bash\n102 101 bash\n101 102 bash'
check "a loop in the table does not hang (timeout 5 s)"              timeout 5 bash -c "$(declare -f pane_runs_claude); PROC_TABLE=\$1; pane_runs_claude bash 100; exit 0" _ "$cycle"
check "the tmux list-panes format carries #{pane_pid}"               grep --quiet 'pane_pid' "$script"
# GONE: windows relinked into another session were once called gone. A window still listed in the hub, under any
# home, is not gone; and gone needs a second read.
export WDW_RECHECK_S=0
# list_panes runs inside a pipe (a subshell), so the fixture counts reads in a file, not a variable.
row() { printf '%s\t%s\t%s\tbash\t%%1\t100\n' "$1" "$2" "$3"; }
gone_with() {  # gone_with <id> <first listing> <second listing>: exit 0 when gone_confirmed calls <id> gone
  printf '%s' "$2" > "$W/l1"; printf '%s' "$3" > "$W/l2"; echo 0 > "$W/n"
  list_panes() { n=$(( $(cat "$W/n") + 1 )); echo "$n" > "$W/n"; cat "$W/l$n" 2>/dev/null; }
  gone_confirmed "$1"
}
check "a window relinked into another session is not gone"          bash -c "W=$W; $(declare -f is_listed gone_confirmed gone_with); ! gone_with @79 \"\$1\" \"\$1\"" _ "$(row @79 w2 mine,claude-hub)"
check "a window missing on one read but back on the second is not gone" bash -c "W=$W; $(declare -f is_listed gone_confirmed gone_with); ! gone_with @80 '' \"\$1\"" _ "$(row @80 w3 claude-hub)"
check "a window absent on both reads is gone"                           bash -c "W=$W; $(declare -f is_listed gone_confirmed gone_with); gone_with @689 \"\$1\" \"\$1\"" _ "$(row @1 other claude-hub)"

# ---- the coordinator: its own death alert would land in its own dead inbox ----
set +u   # the watcher runs without -u (it reads unset array slots on purpose)
# Stubs: tmux prints nothing (never the real server), the bus and the pager append to files, the restart is a stub.
mkdir -p "$W/bin" "$W/proc/103" "$W/cg/user.slice/run-coord.scope" "$W/cg/user.slice/run-secretary.scope"
# tmux stub: list-windows prints $W/server-windows (the window ids the whole server holds); anything else prints nothing.
printf '#!/bin/sh\ncase "$1" in list-windows) cat %s/server-windows 2>/dev/null ;; esac\nexit 0\n' "$W" > "$W/bin/tmux"; chmod +x "$W/bin/tmux"; PATH="$W/bin:$PATH"
printf '#!/bin/sh\nto=$2; shift 3; echo "to=$to $*" >> %s/bus\n' "$W" > "$W/cb"; chmod +x "$W/cb"; CB=$W/cb
printf '#!/bin/sh\necho "$1" >> %s/page\n' "$W" > "$W/page.sh"; chmod +x "$W/page.sh"; PAGE=$W/page.sh
printf '#!/bin/sh\necho run >> %s/restart\nexit ${STUB_RESTART_RC:-0}\n' "$W" > "$W/restart.sh"; chmod +x "$W/restart.sh"; COORD_RESTART=$W/restart.sh
RESTART_STAMP=$W/stamp; ERR=$W/err; IGNORE=$W/none; export WDW_HEARTBEAT=$W/hb
# Every poll_once writes memory-high.tsv and oom-state and may call the logger: all of them stay in $W.
MEM_LOG=$W/memory-high.tsv; OOM_STATE=$W/oom-state; LOG_ERROR=$W/log-error.sh; journal_since() { :; }
for v in MEM_LOG OOM_STATE LOG_ERROR ERR WDW_HEARTBEAT RESTART_STAMP; do
  case "${!v}" in "$W"/*) ;; *) echo "FAIL $v=${!v} is outside the test dir: not running"; echo "0 passed, 1 failed"; exit 1 ;; esac
done
COORD_HOLD=$W/hold; BACK_WITHIN=600
reset() { rm -f "$W/bus" "$W/page" "$W/restart" "$W/stamp" "$W/hold" "$W/server-windows"; seen=(); reported=(); was_claude=(); down_polls=(); mem_told=(); coord_back_by=; }
count() { cat "$W/$1" 2>/dev/null | grep --count "$2"; }   # grep prints 0 itself on no match
pane() { printf '%s\t%s\t%s,claude-hub\t%s\t%%1\t%s\n' "$1" "$2" "$3" "$4" "$5"; }   # id name home cmd pid
PROC_TABLE_FIX=$'100 1 bash\n101 100 bwrap\n103 1 bash'
proc_table() { printf '%s\n' "$PROC_TABLE_FIX"; }
listing() { printf '%s' "$1" > "$W/listing"; list_panes() { cat "$W/listing"; }; }

# GONE: the coordinator's window vanishes.
reset; listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @2 w1 circle bash 100)"; poll_once
check "coordinator window gone: the user is paged"               test "$(count page 'coord is gone')" -eq 1
check "coordinator window gone: the restart runs once"           test "$(count restart run)" -eq 1
check "coordinator window gone: the GONE line still goes to it"  test "$(count bus 'WORKER GONE: circle:coord')" -eq 1
# GONE: any other worker is the coordinator's to handle.
reset; listing "$(pane @7 w1 circle bash 100)"; poll_once
listing "$(pane @2 secretary circle bash 100)"; poll_once
check "worker window gone: no page"                        test "$(count page .)" -eq 0
check "worker window gone: no restart"                     test "$(count restart run)" -eq 0
check "worker window gone: the GONE line goes to the coordinator" test "$(count bus 'to=coord WORKER GONE: circle:w1')" -eq 1
# Windows named by WDW_SKIP_NAMES (probe windows that run one prompt and close by design) are never watched.
reset; listing "$(pane @90 probe-a circle bash 100)"; poll_once
listing "$(pane @2 secretary circle bash 100)"; poll_once
check "a skipped-name window closes: no GONE line"         test "$(count bus 'probe-a')" -eq 0
reset; listing "$(pane @90 probe-a circle bash 100)"; poll_once
listing "$(pane @90 probe-a circle zsh 103)"; poll_once
check "a skipped-name window drops to a shell: no DOWN line" test "$(count bus 'probe-a')" -eq 0
reset; listing "$(pane @91 prober circle bash 100)"; poll_once
listing "$(pane @2 secretary circle bash 100)"; poll_once
check "a lane whose name only starts like the glob still alerts" test "$(count bus 'WORKER GONE: circle:prober')" -eq 1
# The user's own sessions are never watched; helper sessions are watched for DOWN but never reported GONE.
reset; WDW_SKIP_SESSIONS_SAVED=$SKIP_SESSIONS; SKIP_SESSIONS=mine HELPER_SESSIONS=helpers
listing "$(pane @60 shell mine bash 100; pane @61 oneshot helpers bash 100)"; poll_once
listing "$(pane @60 shell mine zsh 103)"; poll_once
check "a window in a skipped session: no DOWN or GONE"     test "$(count bus 'mine:shell')" -eq 0
check "a helper window that closes: no GONE"               test "$(count bus 'helpers:oneshot')" -eq 0
reset; listing "$(pane @61 oneshot helpers bash 100)"; poll_once; listing "$(pane @61 oneshot helpers zsh 103)"; poll_once
check "a helper window that stops running Claude: DOWN"    test "$(count bus 'WORKER DOWN: helpers:oneshot')" -eq 1
SKIP_SESSIONS=$WDW_SKIP_SESSIONS_SAVED HELPER_SESSIONS=
# DOWN: the coordinator's pane stops running Claude; one poll can be an account switch, two in a row is a death.
reset; listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @115 coord circle zsh 103)"; poll_once
check "coordinator down for one poll: no restart yet"      test "$(count restart run)" -eq 0
poll_once
check "coordinator down for two polls: the user is paged"  test "$(count page 'coord is down')" -eq 1
check "coordinator down for two polls: the restart runs"   test "$(count restart run)" -eq 1
poll_once
check "coordinator still down: no second restart (reported)" test "$(count restart run)" -eq 1
# A crash loop pages instead of restarting again inside 10 minutes.
reset; date +%s > "$W/stamp"; coordinator_lost "is gone (test)"
check "second loss within 10 min: no restart"              test "$(count restart run)" -eq 0
check "second loss within 10 min: the user is paged to act" test "$(count page 'by hand')" -eq 1
reset; STUB_RESTART_RC=3 coordinator_lost "is gone (test)"
check "a restart that fails pages the user with its exit code" test "$(count page 'exit 3')" -eq 1
# A one-poll gap, then Claude again, then another one-poll gap: two separate switches, not a death.
reset; listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @115 coord circle zsh 103)"; poll_once
listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @115 coord circle zsh 103)"; poll_once
check "two separate one-poll gaps: no restart"             test "$(count restart run)" -eq 0
# coordinator_lost writes its own stamp, so a second loss right after the first does not restart again.
reset; coordinator_lost "is gone (test)"; coordinator_lost "is gone (test)"
check "two losses back to back: one restart"               test "$(count restart run)" -eq 1
check "two losses back to back: the second pages 'by hand'" test "$(count page 'by hand')" -eq 1
# A garbled stamp reads as no stamp instead of stopping the watcher.
reset; echo 'abc def' > "$W/stamp"
check "garbled stamp: the restart still runs"              bash -c "$(declare -f coordinator_lost page_user); PAGE=$PAGE ERR=$ERR RESTART_STAMP=$W/stamp COORD_HOLD=$W/hold COORD_RESTART=$COORD_RESTART BACK_WITHIN=1 COORD=coord; coordinator_lost x; grep --quiet run $W/restart"
# The hold file (a planned /exit or move) pages but never restarts.
reset; touch "$W/hold"; coordinator_lost "is gone (test)"
check "hold set: no restart"                               test "$(count restart run)" -eq 0
check "hold set: the user is paged that the hold is on"    test "$(count page 'hold file is set')" -eq 1
# No restart command configured: page only.
reset; COORD_RESTART= coordinator_lost "is gone (test)"
check "no restart command: no restart, the user restarts by hand" test "$(count restart run) $(count page 'WDW_COORDINATOR_RESTART.*by hand')" = "0 1"
# No pager: the page goes to the user's inbox; neither: to the err log.
reset; PAGE= USER_INBOX=human-inbox page_user "test page"
check "no WDW_PAGE: the page goes to AGENT_CIRCLE_USER_INBOX" test "$(count bus 'to=human-inbox test page')" -eq 1
reset; rm -f "$W/err"; PAGE= USER_INBOX= page_user "lost page"
check "no pager and no user inbox: the page is kept in the err log" test "$(count err 'PAGE (set WDW_PAGE.*lost page')" -eq 1
# The coordinator's window left the hub but still exists on the server (the hub relinking): not gone.
reset; listing "$(pane @115 coord circle bash 100)"; poll_once
echo @115 > "$W/server-windows"; listing "$(pane @2 w1 circle bash 100)"; poll_once
check "coordinator window still on the server: no restart" test "$(count restart run)" -eq 0
# After an automatic restart the user hears again if the coordinator is not back by the deadline, and not if it is.
reset; BACK_WITHIN=0; listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @2 w1 circle bash 100)"; poll_once; poll_once
check "restart ran but the coordinator is not back: paged again" test "$(count page 'not back')" -eq 1
poll_once
check "not-back page is sent once"                         test "$(count page 'not back')" -eq 1
reset; BACK_WITHIN=600; listing "$(pane @115 coord circle bash 100)"; poll_once
listing "$(pane @2 w1 circle bash 100)"; poll_once
listing "$(pane @2 w1 circle bash 100; pane @300 coord circle bash 100)"; poll_once
check "restart ran and the coordinator is back: the deadline is cleared" test -z "$coord_back_by"
coord_back_by=1; listing "$(pane @2 w1 circle bash 100; pane @300 coord circle bash 100)"; poll_once
check "coordinator running at the deadline: no not-back page" test "$(count page 'not back')" -eq 0
BACK_WITHIN=600
# Memory: long lanes alert at MEM_HIGH, read from the cgroup of the pane's Claude.
CGROUP_ROOT=$W/cg; PROC_ROOT=$W/proc; MEM_HIGH=1000
# The pane pid sits in the uncapped tmux login scope (max=max); its bwrap child sits in the capped sandbox scope.
# Only the capped scope counts.
mkdir -p "$W/proc/100" "$W/proc/101" "$W/proc/200" "$W/proc/201" "$W/cg/user.slice/session.scope"
for pid in 100 200; do echo '0::/user.slice/session.scope' > "$W/proc/$pid/cgroup"; done
echo max > "$W/cg/user.slice/session.scope/memory.max"; echo 21474836480 > "$W/cg/user.slice/session.scope/memory.current"
echo '0::/user.slice/run-coord.scope' > "$W/proc/101/cgroup"; echo '0::/user.slice/run-secretary.scope' > "$W/proc/201/cgroup"
echo 12884901888 > "$W/cg/user.slice/run-coord.scope/memory.max"; echo 12884901888 > "$W/cg/user.slice/run-secretary.scope/memory.max"
PROC_TABLE_FIX=$'100 1 bash\n101 100 bwrap\n200 1 bash\n201 200 bwrap'
reset; echo 1200 > "$W/cg/user.slice/run-coord.scope/memory.current"; echo 500 > "$W/cg/user.slice/run-secretary.scope/memory.current"
listing "$(pane @115 coord circle bash 100; pane @3 secretary circle bash 200)"; poll_once
check "coordinator over MEM_HIGH: the secretary gets MEMORY HIGH (the coordinator is the one dying)" test "$(count bus 'to=secretary MEMORY HIGH: coord')" -eq 1
check "coordinator over MEM_HIGH: the coordinator itself is not told" test "$(count bus 'to=coord MEMORY HIGH: coord')" -eq 0
check "coordinator over MEM_HIGH: the user is paged"       test "$(count page 'MEMORY HIGH: coord')" -eq 1
check "secretary under MEM_HIGH: no alert"                 test "$(count bus 'MEMORY HIGH: secretary')" -eq 0
poll_once
check "coordinator still high next poll: no second alert"  test "$(count bus 'MEMORY HIGH: coord')" -eq 1
echo 1200 > "$W/cg/user.slice/run-secretary.scope/memory.current"; poll_once
check "secretary over MEM_HIGH: the coordinator gets MEMORY HIGH" test "$(count bus 'to=coord MEMORY HIGH: secretary')" -eq 1
check "secretary over MEM_HIGH: the user is not paged (the coordinator is alive)" test "$(count page 'MEMORY HIGH: secretary')" -eq 0
MEM_HIGH=$((2 * 1073741824)); echo 10 > "$W/cg/user.slice/run-coord.scope/memory.current"; poll_once
echo $((3 * 1073741824)) > "$W/cg/user.slice/run-coord.scope/memory.current"; poll_once
check "the coordinator drops 1 GiB below and climbs again: alerts again" test "$(count bus 'MEMORY HIGH: coord')" -eq 2
reset; MEM_HIGH=1000; SECRETARY=; echo 1200 > "$W/cg/user.slice/run-coord.scope/memory.current"
listing "$(pane @115 coord circle bash 100)"; poll_once
check "no secretary set: the coordinator's MEMORY HIGH only pages the user" test "$(count bus 'MEMORY HIGH') $(count page 'MEMORY HIGH: coord')" = "0 1"
SECRETARY=secretary
reset; MEM_HIGH=1000; echo 10 > "$W/cg/user.slice/run-coord.scope/memory.current"
listing "$(pane @115 coord circle bwrap 100)"; poll_once
check "the uncapped login scope over MEM_HIGH does not count (pane pid, max=max)" test "$(count bus 'MEMORY HIGH')" -eq 0
echo 1200 > "$W/cg/user.slice/run-coord.scope/memory.current"; poll_once
check "the alert text quotes 12.0 GiB, read from memory.max" test "$(count bus 'of its 12.0 GiB cap')" -eq 1
# Page cache the kernel can drop first (inactive_file) does not count toward MEM_HIGH.
reset; MEM_HIGH=1000; echo 1500 > "$W/cg/user.slice/run-coord.scope/memory.current"; printf 'anon 100\ninactive_file 900\n' > "$W/cg/user.slice/run-coord.scope/memory.stat"
listing "$(pane @115 coord circle bash 100)"; poll_once
check "mostly reclaimable cache: no alert"                 test "$(count bus 'MEMORY HIGH')" -eq 0
printf 'anon 1400\ninactive_file 100\n' > "$W/cg/user.slice/run-coord.scope/memory.stat"; poll_once
check "little cache: alert"                                test "$(count bus 'MEMORY HIGH')" -eq 1
rm -f "$W/cg/user.slice/run-coord.scope/memory.stat"
reset; MEM_HIGH=1000; echo 5000 > "$W/cg/user.slice/run-coord.scope/memory.current"
listing "$(pane @9 w1 circle bash 100)"; poll_once
check "a lane that is not long-lived over MEM_HIGH: no alert" test "$(count bus 'MEMORY HIGH')" -eq 0
reset; listing "$(pane @115 coord elsewhere bash 100)"; poll_once
check "a long lane's name in another session: no alert"    test "$(count bus 'MEMORY HIGH')" -eq 0
# Empty listing (tmux busy): the pass is skipped and seen is kept, so nothing is called gone.
reset; listing "$(pane @115 coord circle bash 100)"; poll_once; listing ''
check "empty listing: poll_once returns 1"                 bash -c "$(declare -f); list_panes() { :; }; proc_table() { :; }; declare -A seen; ! poll_once"
poll_once
check "empty listing: the coordinator is not called gone"  test "$(count restart run)" -eq 0

# ---- A move respawned a worker, the hub unlinked its window while Claude restarted, and GONE fired for a live
# worker. GONE reads the roster pane by index, not the window name. ----
printf '# lane\tpane\tkind\tlauncher\tsession\tcwd\nw1\tcircle:10.1\ttask\tclaude\t-\t-\n' > "$W/roster.tsv"; ROSTER=$W/roster.tsv; MOVE_DIR=$W
# tmux stub: list-windows prints $W/slots; list-panes -t <target> prints $W/pane-<target>; nothing else.
printf '#!/bin/sh\ncase "$1" in list-windows) cat %s/slots 2>/dev/null ;; list-panes) cat "%s/pane-$3" 2>/dev/null ;; esac\nexit 0\n' "$W" "$W" > "$W/bin/tmux"
printf '@7\tcircle:10\n@7\tclaude-hub:9\n' > "$W/slots"
gone_w1() { reset; rm -f "$W/err"; listing "$(pane @7 mvw1 circle bash 100)"; poll_once; listing "$(pane @2 secretary circle bash 100)"; poll_once; }
printf 'bash\t100\n' > "$W/pane-circle:10.1"; gone_w1
check "window left the hub but the roster pane at its index runs Claude: no GONE"  test "$(count bus 'WORKER GONE')" -eq 0
check "and the held alert is logged with the roster pane"                          test "$(count err 'GONE held: .*circle:10.1 (w1)')" -eq 1
printf 'bash\t103\n' > "$W/pane-circle:10.1"; gone_w1
check "roster pane runs no Claude: GONE names the roster lane, not the window"     test "$(count bus 'WORKER GONE: w1 (roster pane circle:10.1')" -eq 1
echo $(( $(date +%s) - 120 )) > "$W/.move-worker-w1.last"; gone_w1
check "a move 2 min ago is named in the GONE line, with ask-first"                 test "$(count bus 'move-worker moved w1 at .*ask w1 on the bus before another move')" -eq 1
echo $(( $(date +%s) - 3600 )) > "$W/.move-worker-w1.last"; gone_w1
check "a move an hour ago is not named"                                            test "$(count bus 'move-worker moved')" -eq 0
printf '@7\tcircle:12\n' > "$W/slots"; gone_w1
check "a window at an index no roster row names: the plain GONE line"              test "$(count bus 'WORKER GONE: circle:mvw1 (@7) left claude-hub. Closed')" -eq 1
# ---- OOM kills at the cap once reached the error ledger days late, by hand. ----
# memory.stat at each MEMORY HIGH tells Claude's own growth (anon) from page cache (file) and tmpfs such as /tmp (shmem).
G=1073741824
reset; MEM_HIGH=1000; MEM_LOG=$W/memory-high.tsv; rm -f "$MEM_LOG"
echo $((4 * G)) > "$W/cg/user.slice/run-coord.scope/memory.current"
printf 'anon %s\nfile %s\nshmem %s\n' $((3 * G)) $((G / 2)) $((G / 4)) > "$W/cg/user.slice/run-coord.scope/memory.stat"
listing "$(pane @115 coord circle bash 100)"; poll_once
check "MEMORY HIGH names anon, file and shmem from memory.stat" test "$(count bus 'anon 3.0, file 0.5, shmem 0.2 GiB')" -eq 1
check "MEMORY HIGH appends one memory-high.tsv row"         test "$(count memory-high.tsv .)" -eq 1
check "the row holds the scope and the raw anon/file/shmem bytes" grep --quiet -P "\tcoord\t@115\trun-coord.scope\t$((4 * G))\t12884901888\t$((3 * G))\t$((G / 2))\t$((G / 4))$" "$MEM_LOG"
rm -f "$W/cg/user.slice/run-coord.scope/memory.stat"; reset
echo 1200 > "$W/cg/user.slice/run-coord.scope/memory.current"; poll_once
check "no memory.stat: the alert still goes, with ? for the three" test "$(count bus 'anon ?, file ?, shmem ?')" -eq 1

# OOM kills: the journal line names the sandbox scope; the lane is the window whose Claude ran in that scope.
printf '#!/bin/sh\nprintf "%%s|" "$@" >> %s/errlog; echo >> %s/errlog\n' "$W" "$W" > "$W/log-error.sh"; chmod +x "$W/log-error.sh"; LOG_ERROR=$W/log-error.sh
OOM_STATE=$W/oom-state; JOURNAL=$W/journal
journal_since() { cat "$JOURNAL" 2>/dev/null; }
kill_line() { printf '%s host systemd[3855]: %s: The kernel OOM killer killed some processes in this unit.\n' "$1" "$2"; }
fail_line() { printf '%s host systemd[3855]: %s: Failed with result '"'"'oom-kill'"'"'.\n' "$1" "$2"; }
mkdir -p "$W/proc/301" "$W/cg/user.slice/run-p301-i7.scope"
echo '0::/user.slice/run-p301-i7.scope' > "$W/proc/301/cgroup"; echo 12884901888 > "$W/cg/user.slice/run-p301-i7.scope/memory.max"
PROC_TABLE_FIX=$'100 1 bash\n101 100 bwrap\n300 1 bash\n301 300 bwrap'
reset; rm -f "$OOM_STATE" "$W/errlog"; scope_lane=()
kill_line 1000.5 run-p301-i7.scope > "$JOURNAL"
listing "$(pane @115 coord circle bash 100; pane @9 w1 circle bash 300)"; poll_once
check "first run: a kill from before the watch started is not backfilled" test "$(count errlog .)" -eq 0
echo "1000.5 1000" > "$OOM_STATE"
{ kill_line 2000.25 run-p301-i7.scope; fail_line 2000.30 run-p301-i7.scope; } > "$JOURNAL"
listing "$(pane @115 coord circle bash 100; pane @9 w1 circle bash 999)"; poll_once
check "a kill in w1's scope is logged once, who = w1"       test "$(count errlog '^w1|')" -eq 1
check "it is logged as category measure"                    grep --quiet '^w1|measure|' "$W/errlog"
check "the text names the scope"                            grep --quiet 'run-p301-i7.scope' "$W/errlog"
check "the fix names the mechanism (a logger may refuse an empty fix)" grep --quiet -E '^w1\|measure\|[^|]+\|[^|]+\|$' "$W/errlog"
poll_once
check "the same journal line next poll is not logged again" test "$(count errlog .)" -eq 1
kill_line 3000.75 run-p999-i9.scope >> "$JOURNAL"; poll_once
check "a kill in a scope no pane was seen in: who = unknown" test "$(count errlog '^unknown|measure|.*run-p999-i9.scope')" -eq 1
printf '4000.1 host kernel: Memory cgroup out of memory: Killed process 5 (node)\n' >> "$JOURNAL"; fail_line 4000.2 run-p301-i7.scope >> "$JOURNAL"; poll_once
check "lines that are not a scope's OOM line are ignored"   test "$(count errlog .)" -eq 2
check "the state keeps the last logged kill time"           test "$(cut --delimiter=' ' --fields=1 "$OOM_STATE")" = 3000.75
check "the journal is read from the last read minus 120 s, not from the last kill" bash -c "$(declare -f log_oom_kills); OOM_STATE=$W/oom-state; journal_since() { echo \"\$1\" > $W/since; }; declare -A scope_lane; log_oom_kills; [ \"\$(cat $W/since)\" -gt 3000 ]"
WDW_SCOPE_GLOB_SAVED=$SCOPE_GLOB; SCOPE_GLOB='box-*.scope'; : > "$W/errlog"
kill_line 4500.5 box-w1.scope >> "$JOURNAL"; poll_once
check "WDW_SCOPE_GLOB names another sandbox's scopes"       test "$(count errlog '^unknown|measure|OOM kill at the sandbox memory cap: scope box-w1.scope')" -eq 1
SCOPE_GLOB=$WDW_SCOPE_GLOB_SAVED
: > "$W/errlog"; LOG_ERROR=; rm -f "$W/err"
kill_line 4600.5 run-p301-i7.scope >> "$JOURNAL"; poll_once
check "no logger set: the OOM line is kept in the err log"  test "$(count err 'LOG	w1	measure	OOM kill')" -eq 1
LOG_ERROR=$W/log-error.sh

# ---- A long lane in its login session scope (memory.max = max): no cap alert and no scope OOM line otherwise. ----
# A global OOM writes one line per slice it reached, from the user manager.
: > "$W/errlog"
{ printf '5000.100 host systemd[3855]: app.slice: The kernel OOM killer killed some processes in this unit.\n'
  printf '5000.400 host systemd[3855]: -.slice: The kernel OOM killer killed some processes in this unit.\n'; } >> "$JOURNAL"; poll_once
check "a global OOM (app.slice line) is logged, who = unknown"   test "$(count errlog '^unknown|measure|global OOM: .* in app.slice')" -eq 1
check "its -.slice line 0.3 ms later is the same OOM, not logged again" test "$(count errlog .)" -eq 1
printf '5100.000 host systemd[3855]: -.slice: The kernel OOM killer killed some processes in this unit.\n' >> "$JOURNAL"; poll_once
check "a global OOM 100 s later is a new one"                     test "$(count errlog 'global OOM')" -eq 2
# An uncapped long lane: RSS of its pane tree against MEM_HIGH, and memory.events oom_kill of its scope.
K=1048576   # kB per GiB in /proc status
mkdir -p "$W/proc/500" "$W/proc/501" "$W/proc/502" "$W/cg/user.slice/session-9.scope"
echo '0::/user.slice/session-9.scope' > "$W/proc/501/cgroup"; echo max > "$W/cg/user.slice/session-9.scope/memory.max"
printf 'VmRSS:\t%s kB\nRssAnon:\t%s kB\nRssFile:\t%s kB\nRssShmem:\t%s kB\n' $((3 * K)) $((2 * K)) $((K / 2)) $((K / 2)) > "$W/proc/501/status"
printf 'VmRSS:\t%s kB\nRssAnon:\t%s kB\nRssFile:\t0 kB\nRssShmem:\t0 kB\n' $((3 * K / 2)) $((3 * K / 2)) > "$W/proc/502/status"
printf 'VmRSS:\t4 kB\n' > "$W/proc/500/status"
PROC_TABLE_FIX=$'500 1 bash\n501 500 claude\n502 501 node'
reset; MEM_HIGH=$((4 * G)); rm -f "$MEM_LOG"; : > "$W/errlog"; oom_count=()
listing "$(pane @115 coord circle bash 500)"; poll_once
check "uncapped coordinator over MEM_HIGH by tree RSS: the secretary gets MEMORY HIGH" test "$(count bus 'to=secretary MEMORY HIGH: coord (@115) holds 4.5 GiB RSS with no memory cap')" -eq 1
check "the alert names the scope it runs in"                      test "$(count bus 'runs in session-9.scope, not a sandbox scope')" -eq 1
check "anon, file and shmem are summed over the pane tree"        test "$(count bus '/proc anon 3.5, file 0.5, shmem 0.5 GiB')" -eq 1
check "uncapped coordinator over MEM_HIGH: the user is paged"     test "$(count page 'MEMORY HIGH: coord')" -eq 1
check "the memory-high.tsv row says max = max"                    grep --quiet -P "\tcoord\t@115\tsession-9.scope\t$((9 * G / 2 + 4096))\tmax\t$((7 * G / 2))\t$((G / 2))\t$((G / 2))$" "$MEM_LOG"
reset; listing "$(pane @9 w1 circle bash 500)"; poll_once
check "an uncapped lane that is not long-lived over MEM_HIGH: no alert" test "$(count bus 'MEMORY HIGH')" -eq 0
reset; MEM_HIGH=$((5 * G)); listing "$(pane @115 coord circle bash 500)"; poll_once
check "uncapped coordinator under MEM_HIGH: no alert"             test "$(count bus 'MEMORY HIGH')" -eq 0
printf 'oom 0\noom_kill 2\n' > "$W/cg/user.slice/session-9.scope/memory.events"; poll_once
check "memory.events first read: kills from before are not backfilled" test "$(count errlog .)" -eq 0
printf 'oom 1\noom_kill 3\n' > "$W/cg/user.slice/session-9.scope/memory.events"; poll_once
check "oom_kill up by 1 in the coordinator's uncapped scope: logged, who = unknown" test "$(count errlog '^unknown|measure|global OOM: 1 process(es) OOM-killed in session-9.scope.*oom_kill 2 -> 3')" -eq 1
poll_once
check "the same count next poll is not logged again"              test "$(count errlog .)" -eq 1

# ---- Config: the roster's long lanes are the memory-watched ones; a run without the required roles stops. ----
printf 'coord\tcircle:1.1\tlong\tclaude\t-\t-\n#old\tcircle:2.1\tlong\tclaude\t-\t-\nhelper\tcircle:3.1\tlong\tclaude\t-\t-\nw1\tcircle:4.1\ttask\tclaude\t-\t-\n' > "$W/roster2.tsv"
check "unset WDW_SUPERVISORS: the roster's long lanes, commented ones left out" test "$(env --unset=WDW_SUPERVISORS AGENT_CIRCLE_ROSTER=$W/roster2.tsv bash -c 'source "$1"; echo "$SUPERVISORS"' _ "$script")" = "coord helper "
check "no coordinator set: exit 2, says what to set"       bash -c "env --unset=WDW_TEST AGENT_CIRCLE_COORDINATOR= timeout 5 bash '$script' 2>&1 >/dev/null | grep --quiet AGENT_CIRCLE_COORDINATOR; [ \"\${PIPESTATUS[0]}\" = 2 ]"
check "no session set: exit 2, says what to set"           bash -c "env --unset=WDW_TEST AGENT_CIRCLE_SESSION= timeout 5 bash '$script' 2>&1 >/dev/null | grep --quiet AGENT_CIRCLE_SESSION; [ \"\${PIPESTATUS[0]}\" = 2 ]"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
