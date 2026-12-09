#!/usr/bin/env bash
# stale_binds.test.sh: pins stale_binds.py, which finds bus lanes whose sandbox still sees an old inode of a
# single-file bind (settings.json, CLAUDE.md) after the host saved it by atomic rename.
# A file that a lane sees with nlink 0 is simulated by /proc/<pid>/fd/N of an open, unlinked file: stat follows it to
# the deleted inode, exactly like a sandbox's single-file bind after a host rename. Every path is a temp dir; the real
# bus is never touched.
# Run: bash tests/stale_binds.test.sh                  .claude/hooks/stale_binds.py and deadline-hook.py (HOOKS_DIR overrides the dir)
#      bash tests/stale_binds.test.sh --script FILE    another copy of stale_binds.py
#      bash tests/stale_binds.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
hooks=${HOOKS_DIR:-$here/../.claude/hooks}
SCRIPT=$hooks/stale_binds.py
hook=$hooks/deadline-hook.py
CASES=(marker_on_nlink0 no_marker_on_live_file marker_once marker_cleared_after_relaunch other_lane_kept
       unregistered_lane_skipped no_lane_skipped missing_file_skipped report_lists_lanes report_once
       report_again_on_change report_silent_when_cleared report_repeats_until_ack report_after_restale race_marker_during_send
       unregistered_marker_dropped stray_file_ignored same_lane_remove_race report_empty_dir default_files_next_to_hooks
       hook_writes_marker hook_never_fails)
while [ $# -gt 0 ]; do
  case "$1" in
    --script) SCRIPT="$2"; shift 2 ;;
    --list) printf '%s\n' "${CASES[@]}"; echo "${#CASES[@]} cases"; exit 0 ;;
    *) echo "usage: $0 [--script path] [--list]" >&2; exit 2 ;;
  esac
done
[ -f "$SCRIPT" ] || { echo "no such script: $SCRIPT"; exit 1; }

T="$(mktemp --directory)"
trap 'exec 3<&- 2>/dev/null; rm --recursive --force "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1: $2"; }

setup() {
  rm --recursive --force "$T/m" "$T/bus" "$T/live"
  mkdir --parents "$T/bus/meta" "$T/live"
  echo '{}' > "$T/bus/meta/w1.json"
  echo '{}' > "$T/bus/meta/w2.json"
  echo new > "$T/live/settings.json"
  echo old > "$T/old-settings.json"
  exec 3<&- 2>/dev/null
  exec 3< "$T/old-settings.json"
  rm "$T/old-settings.json"
  STALE="/proc/$$/fd/3"
}
# The stale path's basename must look like the bound file, so link a named path to the fd.
stale_named() { mkdir --parents "$T/stale"; ln --symbolic --force "$STALE" "$T/stale/settings.json"; echo "$T/stale/settings.json"; }
run() { # run <lane> <files> <cmd> [arg]
  env -u DBOX_LANE ${1:+DBOX_LANE=$1} STALE_BINDS_DIR="$T/m" STALE_BINDS_BUS_ROOT="$T/bus" STALE_BINDS_FILES="$2" \
    python3 -I "$SCRIPT" "${@:3}"
}
sent() { local l; l="$(run "" "$1" report)"; run "" "$1" ack "$l"; }  # report, then ack what was sent
markers() { ls "$T/m" 2>/dev/null | grep --invert-match '^\.' | sort | tr '\n' ' '; }

setup; f="$(stale_named)"; run w1 "$f" check
[[ "$(markers)" == w1.settings.json.* ]] && ok marker_on_nlink0 || bad marker_on_nlink0 "markers='$(markers)'"

setup; run w1 "$T/live/settings.json" check
[ -z "$(markers)" ] && ok no_marker_on_live_file || bad no_marker_on_live_file "markers='$(markers)'"

setup; f="$(stale_named)"; run w1 "$f" check; run w1 "$f" check
[ "$(ls "$T/m" | grep --count '^w1\.')" -eq 1 ] && ok marker_once || bad marker_once "markers='$(markers)'"

setup; f="$(stale_named)"; run w1 "$f" check; ln --symbolic --force "$T/live/settings.json" "$f"; run w1 "$f" check
[ -z "$(markers)" ] && ok marker_cleared_after_relaunch || bad marker_cleared_after_relaunch "markers='$(markers)'"

setup; f="$(stale_named)"; run w1 "$f" check; run w2 "$f" check; ln --symbolic --force "$T/live/settings.json" "$f"; run w1 "$f" check
[[ "$(markers)" == w2.settings.json.* ]] && ok other_lane_kept || bad other_lane_kept "markers='$(markers)'"

setup; f="$(stale_named)"; run w3 "$f" check
[ -z "$(markers)" ] && ok unregistered_lane_skipped || bad unregistered_lane_skipped "markers='$(markers)'"

setup; f="$(stale_named)"; run "" "$f" check
[ -z "$(markers)" ] && ok no_lane_skipped || bad no_lane_skipped "markers='$(markers)'"

setup; f="$(stale_named)"; run w1 "$T/nope.json:$f" check; rc=$?
[ "$rc" -eq 0 ] && [[ "$(markers)" == w1.settings.json.* ]] && ok missing_file_skipped || bad missing_file_skipped "rc=$rc markers='$(markers)'"

setup; f="$(stale_named)"; run w1 "$f" check; run w2 "$f" check; out="$(run "" "" report)"
[[ "$out" == *"w1 (settings.json); w2 (settings.json)"* && "$out" == *"-r"* ]] && ok report_lists_lanes || bad report_lists_lanes "out='$out'"

setup; f="$(stale_named)"; run w1 "$f" check; sent ""; out="$(run "" "" report)"
[ -z "$out" ] && ok report_once || bad report_once "out='$out'"

setup; f="$(stale_named)"; run w1 "$f" check; sent ""; run w2 "$f" check; out="$(run "" "" report)"
[[ "$out" == *"w1 (settings.json); w2 (settings.json)"* ]] && ok report_again_on_change || bad report_again_on_change "out='$out'"

setup; f="$(stale_named)"; run w1 "$f" check; sent ""
ln --symbolic --force "$T/live/settings.json" "$f"; run w1 "$f" check; out="$(run "" "" report)"
[ -z "$out" ] && ok report_silent_when_cleared || bad report_silent_when_cleared "out='$out'"

setup; f="$(stale_named)"; run w1 "$f" check; run "" "" report >/dev/null; out="$(run "" "" report)"
[[ "$out" == *"w1 (settings.json)"* ]] && ok report_repeats_until_ack || bad report_repeats_until_ack "out='$out'"

# Relaunched (cleared, reported as empty), then stale again after the next host rename: that must be reported again.
setup; f="$(stale_named)"; run w1 "$f" check; sent ""
ln --symbolic --force "$T/live/settings.json" "$f"; run w1 "$f" check; run "" "" report >/dev/null
ln --symbolic --force "$STALE" "$f"; run w1 "$f" check; out="$(run "" "" report)"
[[ "$out" == *"w1 (settings.json)"* ]] && ok report_after_restale || bad report_after_restale "out='$out'"

# A lane that writes its marker while the bus send runs is reported next time (ack stores the sent line, not the set).
setup; f="$(stale_named)"; run w1 "$f" check; l="$(run "" "" report)"; run w2 "$f" check; run "" "" ack "$l"; out="$(run "" "" report)"
[[ "$out" == *"w2 (settings.json)"* ]] && ok race_marker_during_send || bad race_marker_during_send "out='$out'"

# A lane that was stopped instead of relaunched (meta gone) drops out of the alert.
setup; f="$(stale_named)"; run w1 "$f" check; run w2 "$f" check; rm "$T/bus/meta/w2.json"; out="$(run "" "" report)"
[[ "$out" == *"w1 (settings.json)"* && "$out" != *"w2 ("* ]] && ok unregistered_marker_dropped || bad unregistered_marker_dropped "out='$out'"

# A stray file in the marker dir neither breaks the report nor shows up in it.
setup; f="$(stale_named)"; run w1 "$f" check; : > "$T/m/README"; : > "$T/m/w1.settings.json.tmp"; : > "$T/m/.settings.json.7"; out="$(run "" "" report)"; rc=$?
[ "$rc" -eq 0 ] && [[ "$out" == *"in: w1 (settings.json);"* ]] && ok stray_file_ignored || bad stray_file_ignored "rc=$rc out='$out'"

# Two hooks of one lane clear the same marker at once: the loser finds it gone and must not raise.
setup; f="$(stale_named)"
out="$(DBOX_LANE=w1 STALE_BINDS_DIR="$T/m" STALE_BINDS_BUS_ROOT="$T/bus" STALE_BINDS_FILES="$T/live/settings.json" python3 -I - "$SCRIPT" <<'PY' 2>&1
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("stale_binds", sys.argv[1]); m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
os.makedirs(m.MARKERS, exist_ok=True)
real = os.listdir
os.listdir = lambda d: real(d) + ["w1.settings.json.12345"]  # listed, then already removed by the other hook
try:
    m.check(); print("no-raise")
except Exception as e:
    print("raised", type(e).__name__)
PY
)"
[ "$out" = no-raise ] && ok same_lane_remove_race || bad same_lane_remove_race "out='$out'"

setup; out="$(run "" "" report)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok report_empty_dir || bad report_empty_dir "rc=$rc out='$out'"

# With no STALE_BINDS_FILES, the bound files are looked up in STALE_BINDS_SRC_DIR.
setup; mkdir --parents "$T/src"; ln --symbolic --force "$STALE" "$T/src/CLAUDE.md"
env -u STALE_BINDS_FILES DBOX_LANE=w1 STALE_BINDS_DIR="$T/m" STALE_BINDS_BUS_ROOT="$T/bus" STALE_BINDS_SRC_DIR="$T/src" \
  python3 -I "$SCRIPT" check
[[ "$(markers)" == w1.CLAUDE.md.* ]] && ok default_files_next_to_hooks || bad default_files_next_to_hooks "markers='$(markers)'"

# Through the real hook: a stale file in a lane that is not the lead gets a marker, and a broken marker dir (a file
# where the dir should be) is logged to the hook's errors file while the hook still exits 0 with no output.
hook_run() { env -u DEADLINE_HOOK_LEAD -u DEADLINE_HOOK_REVIEWER DBOX_LANE=w1 STALE_BINDS_DIR="$1" STALE_BINDS_BUS_ROOT="$T/bus" \
  STALE_BINDS_FILES="$2" TRACKER_DIR="$T/tracker" CLAUDE_BUS_ROOT="$T/bus" \
  python3 -I "$hook" <<<'{"hook_event_name":"PostToolUse","tool_name":"Bash"}'; }

setup; f="$(stale_named)"; out="$(hook_run "$T/m" "$f" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && [[ "$(markers)" == w1.settings.json.* ]] && ok hook_writes_marker || bad hook_writes_marker "rc=$rc out='$out' markers='$(markers)'"

setup; rm --recursive --force "$T/tracker"; mkdir --parents "$T/tracker"; f="$(stale_named)"; : > "$T/broken"
out="$(hook_run "$T/broken" "$f" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && grep --quiet "Error" "$T/tracker/errors" 2>/dev/null && ok hook_never_fails \
  || bad hook_never_fails "rc=$rc out='$out' errors='$(head -c 200 "$T/tracker/errors" 2>/dev/null)'"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
