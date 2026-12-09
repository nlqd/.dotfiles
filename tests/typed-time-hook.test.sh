#!/usr/bin/env bash
# typed-time-hook.test.sh: pins typed-time-hook.py, which refuses clock stamps ahead of the clock in files under the
# shared roots (TYPED_TIME_ROOTS).
# Why: agents type the time instead of reading it: a resume file named 1605 at 16:02, "Follow-up 16:55" written at 16:53.
# Temp roots, a temp bus root and a pinned clock (CLAUDE_BUS_NOW, 16:53 today). Nothing real is written.
# The hook also runs claude-bus lint-clock; the repo's copy is used unless --bus names another.
# Run: bash tests/typed-time-hook.test.sh                  .claude/hooks/typed-time-hook.py (HOOKS_DIR overrides the dir)
#      bash tests/typed-time-hook.test.sh --script FILE    another copy
#      bash tests/typed-time-hook.test.sh --bus FILE       another claude-bus
#      bash tests/typed-time-hook.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^\s*check "\K[^"]+' "$0"; exit 0; }
script=${HOOKS_DIR:-$here/../.claude/hooks}/typed-time-hook.py bus=$here/../.claude/skills/claude-bus/claude-bus
while [ $# -gt 0 ]; do case "$1" in --script) script=$(realpath "$2"); shift 2 ;; --bus) bus=$(realpath "$2"); shift 2 ;; *) exit 2 ;; esac; done
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
# The hook fails open on a missing bus, so without this every refusal case would read as a hook bug.
[ -x "$bus" ] || { echo "no claude-bus at $bus; pass --bus"; exit 2; }
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
mkdir --parents "$t/shared/w1" "$t/elsewhere" "$t/share/lanes/w2" "$t/bus"
ln --symbolic "$t/share/lanes/w2" "$t/shared/w2"
export TYPED_TIME_ROOTS=$t/shared:$t/share CLAUDE_BUS_BIN=$bus CLAUDE_BUS_ROOT=$t/bus CLAUDE_BUS_NOW=$(date --date='16:53' +%s)
unset DBOX_LANE
today=$(date --date='16:53' +%Y%m%d) yesterday=$(date --date='yesterday 16:53' +%Y%m%d)
zone=$(date --date='16:53' +%z); z3=${zone:0:3}
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
hook() { err=$(printf '%s' "$1" | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
write() { hook "$(jq --null-input --compact-output --arg p "$1" --arg c "$2" '{tool_name:"Write",tool_input:{file_path:$p,content:$c}}')"; }
edit() { hook "$(jq --null-input --compact-output --arg p "$1" --arg c "$2" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"x",new_string:$c}}')"; }

write "$t/shared/w1/report.md" $'# report\n\n## Follow-up 16:55 (lead: estimate both)\n'
check "a heading stamp 2 min ahead in a shared file: refused" 2 "$rc"
check "the refusal names the stamp and the clock" 1 "$(grep --count --fixed-strings 'stamp 16:55 is ahead of the clock (now 16:53)' <<<"$err")"
write "$t/shared/w1/report.md" $'## Follow-up 16:53 (lead: estimate both)\n'
check "the real time: allowed" 0 "$rc"
write "$t/shared/w1/report.md" $'## Follow-up 16:54 (lead: estimate both)\n'
check "1 min ahead (the margin): allowed" 0 "$rc"
write "$t/shared/w1/report.md" $'next check due 17:30\n'
check "a plan: allowed" 0 "$rc"
write "$t/elsewhere/report.md" $'## Follow-up 16:55\n'
check "a file outside the roots: not judged" 0 "$rc"
edit "$t/shared/w1/report.md" $'16:58 merged #41\n'
check "an Edit's new text is judged" 2 "$rc"
hook "$(jq --null-input --compact-output --arg p "$t/shared/w1/r.md" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{old_string:"a",new_string:"ok"},{old_string:"b",new_string:"done at 17:00"}]}}')"
check "a MultiEdit's later edit is judged" 2 "$rc"
(unset TYPED_TIME_ROOTS; write "$t/shared/w1/report.md" $'## Follow-up 16:55\n'; echo "$rc" > "$t/rc")
check "TYPED_TIME_ROOTS unset: nothing is judged" 0 "$(cat "$t/rc")"

write "$t/shared/w1-RESUME-$today-1705.md" "resume"
check "a file name stamped 12 min ahead today: refused" 2 "$rc"
check "the name refusal says to name it from date" 1 "$(grep --count --fixed-strings 'date +%Y%m%d-%H%M' <<<"$err")"
write "$t/shared/w1-RESUME-$today-1653.md" "resume"
check "a file name stamped now: allowed" 0 "$rc"
write "$t/shared/w1-RESUME-$yesterday-2359.md" "resume"
check "a file name from yesterday: allowed" 0 "$rc"
write "$t/shared/w1-RESUME-$yesterday-1658.md" "resume"
check "yesterday's name 5 min past the clock time: allowed" 0 "$rc"
write "$t/shared/review-$today.md" "report"
check "a date-only file name: allowed" 0 "$rc"

printf '## Follow-up 16:58 (yesterday)\n' > "$t/shared/w1/log.md"
write "$t/shared/w1/log.md" $'## Follow-up 16:58 (yesterday)\n## Follow-up 16:53 (today)\n'
check "a rewrite keeping an old row: only the added line is judged" 0 "$rc"
write "$t/shared/w1/log.md" $'## Follow-up 16:58 (yesterday)\n17:00 merged #41\n'
check "a rewrite adding a stamp ahead: refused" 2 "$rc"
hook "$(jq --null-input --compact-output --arg p "$t/shared/w1/log.md" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"16:58 done\nx",new_string:"16:58 done\ny"}}')"
check "an Edit keeping a line from old_string: not judged" 0 "$rc"
write "$t/shared/w1/plan.md" $'- 17:30 poll the channel again\n'
check "a plan 37 min out, even shaped like a stamp: allowed" 0 "$rc"
write "$t/shared/remind-$today-1800.md" "x"
check "a file named for a later event (67 min out): allowed" 0 "$rc"
hook "$(jq --null-input --compact-output --arg p "$t/shared/w1-RESUME-$today-1705.md" '{tool_name:"Read",tool_input:{file_path:$p}}')"
check "another tool, even on a name stamped ahead: not judged" 0 "$rc"
mkdir --parents "$t/shared-old"
write "$t/shared-old/report.md" $'## Follow-up 16:55\n'
check "a sibling dir that only starts like the root: not judged" 0 "$rc"
hook "not json"
check "bad stdin: allowed" 0 "$rc"
CLAUDE_BUS_BIN=$t/missing write "$t/shared/w1/report.md" $'## Follow-up 16:55\n'
check "a missing claude-bus: allowed (fails open)" 0 "$rc"
ln --symbolic "$t/shared" "$t/link"
write "$t/link/w1/report.md" $'## Follow-up 16:55\n'
check "a path through a link into the root is judged" 2 "$rc"

write "$t/shared/w2/report.md" $'## Follow-up 16:55\n'
check "a lane dir that links into another root (w2/ -> share/lanes/w2) is judged" 2 "$rc"

# A typed stamp once came from a Bash heredoc, which a Write-only hook does not see.
bash_hook() { hook "$(jq --null-input --compact-output --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}')"; }
bash_hook "cat >> $t/shared/w2/notes.md <<'EOF'
- 16:58 pushed the fix
EOF"
check "a heredoc appended under the root with a stamp ahead: refused" 2 "$rc"
bash_hook "cat >> $t/shared/w2/notes.md <<'EOF'
- 16:53 pushed the fix
EOF"
check "the same heredoc with the real time: allowed" 0 "$rc"
bash_hook "cat <<EOF > $t/elsewhere/notes.md
- 16:58 pushed the fix
EOF"
check "a heredoc to a file outside the roots: not judged" 0 "$rc"
printf '## Follow-up 16:58 (yesterday)\n' > "$t/shared/w1/old.md"
bash_hook "cat > $t/shared/w1/old.md <<'EOF'
## Follow-up 16:58 (yesterday)
16:53 today
EOF"
check "an overwrite keeping an old row: only added lines judged" 0 "$rc"
bash_hook "echo 16:58 > $t/shared/w1/x.md"
check "a stamp outside any heredoc: not judged" 0 "$rc"
bash_hook "cat > $t/shared/w1-RESUME-$today-1705.md <<'EOF'
resume
EOF"
check "a Bash heredoc to a file named ahead: refused" 2 "$rc"
bash_hook "python3 - <<'EOF'
print('16:58')
EOF"
check "a heredoc fed to a program, not a file: not judged" 0 "$rc"
bash_hook "cat >> $t/shared/w1/log.md <<-'X'
	16:53 merged
	X
echo 16:58 done"
check "a <<- body ends at its tab-indented delimiter" 0 "$rc"
bash_hook "grep x <<<word
cat >> $t/shared/w1/log.md <<'EOF'
16:58 merged
EOF"
check "a here-string before a real heredoc does not hide it" 2 "$rc"
bash_hook "cat - 2>$t/shared/w1/err.md <<'EOF'
16:58 merged
EOF"
check "stderr (2>) sent to a file under the root is not a write target" 0 "$rc"

# Typed stamps once reached files through a $variable path.
bash_hook "F=$t/shared/w1/verdict.md
cat >> \"\$F\" <<'EOF'
- 16:58 verdict: pass
EOF"
check "a \$VAR path set to a literal earlier in the command, stamp ahead: refused" 2 "$rc"
bash_hook "F=\"$t/shared/w1/verdict.md\" && cat >> \${F} <<'EOF'
- 16:58 verdict: pass
EOF"
check "a quoted VAR= and a \${VAR} target on the heredoc line: refused" 2 "$rc"
check "the refusal names the stamp" 1 "$(grep --count --fixed-strings 'stamp 16:58 is ahead' <<<"$err")"
bash_hook "F=$t/shared/w1/verdict.md
cat >> \"\$F\" <<'EOF'
- 16:53 verdict: pass
EOF"
check "the same \$VAR write with the real time: allowed" 0 "$rc"
bash_hook "F=$t/elsewhere/notes.md
cat >> \"\$F\" <<'EOF'
- 16:58 pushed
EOF"
check "a \$VAR that resolves outside the roots: not judged" 0 "$rc"
printf -- '- 16:58 verdict: pass (yesterday)\n' > "$t/shared/w1/kept.md"
bash_hook "F=$t/shared/w1/kept.md
cat > \"\$F\" <<'EOF'
- 16:58 verdict: pass (yesterday)
EOF"
check "a resolved \$VAR keeps the dedupe (a line the file has is not judged)" 0 "$rc"
bash_hook "F=\$(bash new-file.sh w1 o/r 1)
cat >> \"\$F\" <<'EOF'
- 16:58 verdict: pass
EOF"
check "a \$VAR the hook cannot place (\$(...)), stamp ahead: refused" 2 "$rc"
bash_hook "F=\$(bash new-file.sh w1 o/r 1)
cat >> \"\$F\" <<'EOF'
- 16:53 verdict: pass
- due by 17:00
- 16:20 started
EOF"
check "an unplaced \$VAR with the real time, a plan and a past stamp: allowed" 0 "$rc"
bash_hook "F=$t/elsewhere/a.md
F=\$(bash new-file.sh w1 o/r 1)
cat >> \"\$F\" <<'EOF'
- 16:58 verdict: pass
EOF"
check "a later non-literal VAR= wins over an earlier literal (judged as unplaced): refused" 2 "$rc"
bash_hook "F=\"$t/elsewhere/q.md\" && cat >> \${F} <<'EOF'
- 16:58 pushed
EOF"
check "a quoted VAR= read through \${VAR} resolves (outside the roots: not judged, not treated as unplaced)" 0 "$rc"
bash_hook "cat <<'EOF' | python3 -
print('16:58 done')
EOF"
check "a heredoc into a pipe (no > target) is still not judged" 0 "$rc"
# A VAR= inside an earlier heredoc body is file text, not shell; it must not move the target.
bash_hook "F=$t/elsewhere/n.md
cat > $t/elsewhere/s.sh <<'EOF'
F=$t/shared/w1/verdict.md
EOF
cat >> \"\$F\" <<'EOF'
- 16:58 pushed
EOF"
check "a VAR= inside an earlier heredoc body is not read (target stays outside the roots)" 0 "$rc"
bash_hook "F=$t/elsewhere/n.md
F=$t/shared/w1/verdict.md
cat >> \"\$F\" <<'EOF'
- 16:58 verdict: pass
EOF"
check "two literal VAR= lines, the last wins (under the root): refused" 2 "$rc"
bash_hook "export F=$t/shared/w1/verdict.md
cat >> \"\$F\" <<'EOF'
- 16:58 verdict: pass
EOF"
check "export F=path is read: refused" 2 "$rc"
bash_hook "cat >> \${NEVER_SET}/x.md <<'EOF'
- 16:58 verdict: pass
EOF"
check "an unset \${VAR} is unplaced and judged: refused" 2 "$rc"
hook "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$t/shared/w1/s.md\",\"content\":\"## Follow-up 16:55 \\ud800\\n\"}}"
check "a lone surrogate in the text is still judged: refused" 2 "$rc"

# Rough HH:Mx stamps and HH:MM <local offset> stamps, which the bus lint never reads.
# Dates come from the pinned day and the offset from the local zone, so the cases hold on any day and in any zone.
ymd=$(date --date='16:53' +%F) md=$(date --date='16:53' +%m-%d) md_before=$(date --date='yesterday 16:53' +%m-%d)
write "$t/share/lanes/w2/INSTALL.md" "Candidate folder: x. Built $ymd 17:0x $zone by w1 (A1, due 18:00)."
check "a rough stamp whose first minute is 7 min ahead: refused" 2 "$rc"
check "the refusal names the rough stamp and says to copy it from date" 1 "$(grep --count --fixed-strings 'stamp 17:0x is ahead of the clock (now 16:53). Copy the time from date' <<<"$err")"
write "$t/share/lanes/w2/INSTALL.md" "Built $ymd 16:5x $zone by w1. MEASURED 16:5x"
check "a rough stamp for the current ten minutes: allowed" 0 "$rc"
write "$t/shared/w1/verdict.md" "# app #1 review (w1, $md 16:58 $z3)"
check "an exact stamp with the short offset, 5 min ahead, mid-line: refused" 2 "$rc"
write "$t/shared/w1/verdict.md" "# app #1 review (w1, $md 16:58 $zone)"
check "an exact stamp with the long offset, 5 min ahead: refused" 2 "$rc"
write "$t/shared/w1/verdict.md" "# app #1 review (w1, $md 16:54 $zone)"
check "an offset stamp 1 min ahead (the margin): allowed" 0 "$rc"
write "$t/shared/w1/verdict.md" "# app #1 review (w1, $md 16:58)"
check "an exact stamp with no offset is left to the bus lint: allowed" 0 "$rc"
write "$t/shared/w1/verdict.md" "## HANDOFF #21 ($md_before 16:58 $z3)"
check "another day's date next to the time (a quote): allowed" 0 "$rc"
write "$t/shared/w1/verdict.md" "Review (w1, 16:58 $z3 $md_before)"
check "another day's date after the time: allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- Owner: w1. Due Mon $md 17:00$z3 (no weekend dues)"
check "a due time with the offset: allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- Still due: item 45 Mon 17:00 $z3"
check "a weekday before the time (a plan): allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "Monitor armed 16:23$z3, expires 17:03$z3"
check "an expiry time: allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- Due 18:00. Built 16:58 $z3 by w1"
check "a due word in an earlier sentence does not cover a later stamp: refused" 2 "$rc"
write "$t/shared/w1/plan.md" "- next read by 17:0x"
check "a rough time after by: allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- due ${ymd}T16:58:00${z3}:00 (board)"
check "an ISO time with seconds is not a typed stamp: allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- review window 17:1x"
check "a rough time is judged by its first minute (17:10, 17 min out): allowed" 0 "$rc"
write "$t/shared/w1/plan.md" "- review window 17:2x $z3"
check "a rough time more than 15 min out reads as a plan: allowed" 0 "$rc"
bash_hook "cat > $t/shared/w1/fmea.md <<'EOF2'
# FMEA (rev 2, w1, $md 17:0x $z3)
EOF2"
check "a rough stamp in a heredoc to a shared file: refused" 2 "$rc"
write "$t/elsewhere/INSTALL.md" "Built $ymd 17:0x $zone by w1."
check "a rough stamp outside the roots: not judged" 0 "$rc"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
