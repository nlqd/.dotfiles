#!/usr/bin/env bash
# guard-bus.test.sh: pins guard-bus.py, the PreToolUse hook that refuses (inside a bus lane) shell and message shapes
# that standing rules forbid: a bare `&`, a claude-bus drain/wait whose stdout goes to /dev/null, log-error.sh output
# to /dev/null, a reply id that is not on the bus, and the configured message rules.
# Why: each rule lived only in memory and broke again.
# A temp bus root, a temp config, stub tools and a stub ledger writer; the live bus is never read.
# Run: bash tests/guard-bus.test.sh                  .claude/hooks/guard-bus.py
#      bash tests/guard-bus.test.sh --script FILE    another copy (a missing or no-op stand-in shows the cases red)
#      bash tests/guard-bus.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_BUS_SCRIPT:-$here/../.claude/hooks/guard-bus.py}
[ "${1:-}" = --script ] && script=$2
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$here/../.claude/hooks/guard-zsh.py}
[ -f "$GUARD_ZSH_PATH" ] || { echo "no tokenizer at $GUARD_ZSH_PATH (set GUARD_ZSH_PATH)"; exit 1; }
# a temp bus root where lane-a is a registered lane; the live bus is never read
broot=$(mktemp --directory); trap 'rm --recursive --force "$broot"' EXIT
mkdir --parents "$broot/meta" && printf '{"name":"lane-a"}\n' > "$broot/meta/lane-a.json"
export GUARD_BUS_ROOT=$broot
unset GUARD_BUS_CONFIG GUARD_BUS_WORKERS GUARD_BUS_OFF_ROSTER GUARD_BUS_HOST_OK GUARD_POLICY_CLAIMS_PATH GUARD_BUS_INSTALL_LINT
# The project knowledge the configured rules need, at the default config path <root>/guard-bus.json.
cat > "$broot/guard-bus.json" <<EOF
{
  "user_inbox": "boss",
  "user_tag": "BOSS",
  "coordinator": "lead",
  "report_lanes": ["lead", "boss", "audit"],
  "roster_file": "$broot/workers.tsv",
  "green": {"hint": "Run python3 -I ~/bin/pr_green.py OWNER/REPO PR first."},
  "live_read": {"repos": {"runners": "\\\\b(?:ci-)?runners\\\\b", "core-lang": "\\\\bcore-lang\\\\b"},
                "hint": "Run bash ~/bin/live-read.sh <repo-dir> <path> and cite its @sha."},
  "host": {"names": ["bastion-01", "jump-01", "203.0.113.9"], "shell_ports": [22, 2222],
           "no_host_lanes": ["lead", "audit"], "hint": "The coordinator adds the BOSS-ok id with ~/bin/host-ok-add.py."},
  "cause": {"lanes": ["ci", "fixer"], "report_dir": "build-why",
            "hint": "Run python3 -I ~/bin/build-why.py <job> <build> and cite the path it prints."},
  "reroute": {"source_dirs": ["~", "lanes", "notes"]},
  "due": {"tracker": "tracker.sh", "hint": "Run bash ~/bin/tracker.sh add <lane> --due <HH:MM> <what>."},
  "restart": {"launchers": ["spawn-lane.sh", "relaunch-lane", "change-driver.sh", "lead-restart.sh", "lead-restart-op.sh"],
              "hint": "bash ~/bin/spawn-lane.sh <lane>."},
  "red_owner": {"base": "dev", "rule": "BOSS: base reds are FYI only", "hint": "Run python3 -I ~/bin/red_owner.py OWNER/REPO <breaking sha>."},
  "policy": {"module": "$broot/policy_claims.py"},
  "park": {"hint": "Or park with bash ~/bin/park-lanes.sh park --until <HH:MM> <lane>."},
  "local_build": {"hint": "Use the CI build."},
  "merge_base": {"branch": "dev", "rule": "R1", "exempt": ["backport/"]}
}
EOF
# A refusal writes a ledger row through a stub writer into a temp ledger.
export GUARD_BUS_ERRORS=$broot/errors.tsv
# Belt: if a hook ever drops the LOG_ERROR_LEDGER override, the writer writes here instead.
export LOG_ERROR_LEDGER=$broot/belt.tsv
cat > "$broot/log-error.sh" <<'EOF'
[ -s "$LOG_ERROR_LEDGER" ] || printf 'when\twho\tcategory\twhat\twhy\n' > "$LOG_ERROR_LEDGER"
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %H:%M')" "$1" "$2" "$3" "$4" >> "$LOG_ERROR_LEDGER"
EOF
export GUARD_BUS_LOG_ERROR=$broot/log-error.sh
printf '#!/usr/bin/env bash\nsleep 10\n' > $broot/hang-log-error.sh
whats() { tail --lines=+2 "$GUARD_BUS_ERRORS" 2>/dev/null | cut --fields=4; }
# real message ids: one drained into a log, one still in an inbox, one a bridge moved to .posted
mkdir --parents "$broot/log/lead" "$broot/inbox/fixer" "$broot/inbox/boss/.posted"
logged=1793606078905682604-207273459 queued=1793603370774545714-3266025154 posted=1793600000000000000-1
: > "$broot/log/lead/$logged.from-fixer.msg"; : > "$broot/inbox/fixer/$queued.from-lead.msg"
: > "$broot/inbox/boss/.posted/$posted.from-audit.msg"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { DBOX_LANE=${LANE-lane-a} feed "$2"; check "refuse: $1" 2 "$rc"; }
allow() { DBOX_LANE=${LANE-lane-a} feed "$2"; check "allow: $1" 0 "$rc"; }
# --- a bare & backgrounds a process the harness cannot see ---
refuse "a trailing &" 'sleep 5 &'
refuse "& between two commands" 'python3 sampler.py & echo started'
refuse "& inside a subshell" '( ./proc-sampler.sh & ) ; sleep 1'
refuse "nohup with redirects and &" 'nohup ./w.sh > /tmp/w.log 2>&1 &'
refuse "& at the end of the first line" $'./w.sh &\necho next'
DBOX_LANE=lane-a feed 'sleep 5 &'
check "the reason names run_in_background" 1 "$(grep -c 'run_in_background' <<<"$err")"
allow "&& is not background" 'make && make test'
allow "2>&1 is a redirect" 'cargo-free 2>&1 | tail'
allow ">&2 is a redirect" 'echo oops >&2'
allow "&>file is a redirect" 'x &>/tmp/x.log'
allow "|& is a pipe" 'x |& tee /tmp/x.log'
allow "& inside quotes" 'echo "a & b"'
allow "& inside a quoted tmux command (a host window)" "tmux new-window -d -t claude-watchers 'bash w.sh &'"
allow "& in a heredoc body" $'cat > notes.md <<\'EOF\'\nrun it &\nEOF'
allow "& in a comment" '# start it with & later'

# --- a drain or wait whose stdout is thrown away loses the mail it printed ---
refuse "drain >/dev/null" 'claude-bus drain audit >/dev/null'
refuse "drain > /dev/null 2>&1, full path" '/opt/x/.claude/skills/claude-bus/claude-bus drain audit > /dev/null 2>&1'
refuse "drain 1>/dev/null" 'claude-bus drain audit 1>/dev/null'
refuse "wait &>/dev/null" 'claude-bus wait audit &>/dev/null'
refuse "drain after cd &&" 'cd /tmp && claude-bus drain lead >/dev/null'
refuse "drain after a |& pipe" 'echo x |& claude-bus drain lead >/dev/null'
DBOX_LANE=lane-a feed 'claude-bus drain audit >/dev/null'
check "the reason says where the output should go" 1 "$(grep -c 'drain' <<<"$err")"
allow "send >/dev/null (its stdout is only the next: hint)" 'claude-bus send lead audit "hi" >/dev/null'
allow "drain 2>/dev/null (stderr is only hints)" 'claude-bus drain audit 2>/dev/null'
allow "drain into a file" 'claude-bus drain audit > /tmp/drain.log'
allow "drain into tee" 'claude-bus drain audit | tee /tmp/drain.log'
allow "drain in a quoted string" "echo 'claude-bus drain audit >/dev/null'"
refuse "log-error.sh >/dev/null 2>&1" 'bash ~/bin/log-error.sh lead security "x" >/dev/null 2>&1'
refuse "log-error.sh 2>/dev/null" 'bash /opt/tools/log-error.sh lead verify "x" 2>/dev/null; echo logged'
refuse "log-error.sh &>/dev/null" 'log-error.sh fixer verify "x" &>/dev/null'
refuse "log-error.sh 2> /dev/null with a space" 'log-error.sh fixer verify "x" 2> /dev/null'
refuse "log-error.sh after cd &&" 'cd /tmp && bash log-error.sh lead measure "x" >/dev/null'
DBOX_LANE=lane-a feed 'bash log-error.sh lead measure "x" >/dev/null'
check "the reason says to let it print" 1 "$(grep -c "logged (N total)" <<<"$err")"
allow "log-error.sh printing" 'bash ~/bin/log-error.sh audit tooling "x" "y"'
allow "log-error.sh into a file" 'bash log-error.sh audit tooling "x" > /tmp/le.out 2>&1'
allow "another command next to it to /dev/null" 'git fetch origin >/dev/null; bash log-error.sh audit tooling "x"'
allow "log-error.sh named in a grep" 'grep log-error.sh notes.md >/dev/null'
# Bypasses a review found.
refuse "log-error.sh >>/dev/null" 'bash log-error.sh audit tooling "x" >>/dev/null'
refuse "log-error.sh 2>>/dev/null" 'bash log-error.sh audit tooling "x" 2>>/dev/null'
refuse "log-error.sh &>>/dev/null" 'bash log-error.sh audit tooling "x" &>>/dev/null'
refuse "redirect before the command" '>/dev/null bash log-error.sh audit tooling "x"'
refuse "/dev//null spelling" 'bash log-error.sh audit tooling "x" >/dev//null'
refuse "/dev/./null spelling" 'bash log-error.sh audit tooling "x" 2>/dev/./null'
refuse "under timeout 10" 'timeout 10 bash log-error.sh audit tooling "x" >/dev/null'
refuse "under nice -n 5" 'nice -n 5 log-error.sh audit tooling "x" >/dev/null'
refuse "under env -i" 'env -i bash log-error.sh audit tooling "x" >/dev/null'
refuse "under sudo" 'sudo log-error.sh audit tooling "x" >/dev/null'
refuse "inside if" 'if log-error.sh audit tooling "x" >/dev/null; then echo ok; fi'
refuse "after !" '! log-error.sh audit tooling "x" 2>/dev/null'
allow "command -v log-error.sh" 'command -v log-error.sh >/dev/null'
allow "cat log-error.sh" 'cat ~/bin/log-error.sh >/dev/null'
allow "a reader after a leading redirect" '>/dev/null grep log-error.sh notes.md'
allow "log-error.sh 2>&1 into a file" 'bash log-error.sh audit tooling "x" >/tmp/le.out 2>&1'
allow "another command's stdout to /dev/null" 'git fetch origin >/dev/null'

# --- a reply's <id> must be a real message (typed id suffixes went out as reply refs) ---
refuse "reply with a typed id suffix" 'claude-bus reply lead fixer 1793606078905682604-2600541290 decision "ok"'
refuse "reply with a typed id suffix" 'claude-bus reply lead ops 1793603370774545714-3266322290 decision "done"'
refuse "claude-bus by full path" '/opt/x/.claude/skills/claude-bus/claude-bus reply lead audit 1793606078905682604-99 done "x"'
allow "reply with the real id from a log" "claude-bus reply lead fixer $logged decision ok"
# Some lanes write every bus call as "bash <path>/claude-bus ..."; bus_args once did not skip the bash word.
refuse "reply with a typed id, bash form" 'bash ~/.claude/skills/claude-bus/claude-bus reply lead fixer 1793606078905682604-2600541290 decision "ok"'
refuse "drain to /dev/null, bash form" 'bash ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
refuse "drain to /dev/null, sh form" 'sh /opt/x/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
allow "reply with the real id, bash form" "bash ~/.claude/skills/claude-bus/claude-bus reply lead fixer $logged decision ok"
refuse "reply with a typed id, sh form" 'sh ~/.claude/skills/claude-bus/claude-bus reply lead fixer 1793606078905682604-2600541290 decision "ok"'
refuse "drain to /dev/null, bash -x form" 'bash -x ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
refuse "drain to /dev/null, bash -x -e form" 'bash -x -e ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
refuse "drain to /dev/null, bash -- form" 'bash -- ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
refuse "drain to /dev/null, /bin/bash form" '/bin/bash ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
refuse "drain to /dev/null, zsh form" 'zsh ~/.claude/skills/claude-bus/claude-bus drain lead > /dev/null'
allow "bash -c is one string, not read as the bus (unchanged)" "bash -c '~/.claude/skills/claude-bus/claude-bus drain lead' > /dev/null"
allow "reply to an id still in an inbox" "claude-bus reply lead audit $queued done ok"
allow "reply to an id a bridge moved to boss/.posted" "claude-bus reply boss audit $posted done ok"
allow "a send whose whole body is a number" 'claude-bus send lead audit 42'
allow "a body that quotes a wrong id" 'claude-bus send lead audit "the typed id was 1793606078905682604-2600541290"'
allow "a missing id outside a bus command" 'rg 1793606078905682604-2600541290 ~/.cache/claude-bus/log/lead'
DBOX_LANE=lane-a feed 'claude-bus reply lead audit 1793606078905682604-99 done "x"'
check "the refusal names the missing id" yes "$(case "$err" in *1793606078905682604-99*) echo yes ;; *) echo "no: $err" ;; esac)"

# --- rule 5: a green claim needs a fresh green-checker stamp (a checks list read green before every check posted) ---
mkdir --parents "$broot/pr-green"
touch "$broot/pr-green/core-lang-25055"
touch --date='-20 minutes' "$broot/pr-green/core-lang-25001"
glog=$broot/guard-bus-green.log
logged_for() { : > "$glog"; DBOX_LANE=lane-a feed "$1"; check "$2" "$3" "$(cut --fields=4 "$glog")"; }
allow "log-only: a green claim with no stamp still sends" 'claude-bus send lead lane-a "#25057 is green"'
logged_for 'claude-bus send lead lane-a "#25057 is green"' "a green claim with no stamp is logged" 25057
logged_for "claude-bus reply lead lane-a $logged done '#25001 mergeable'" "a stamp older than 10 min is logged" 25001
logged_for 'claude-bus send lead lane-a "#25055 green"' "a fresh stamp is not logged" ""
logged_for 'claude-bus send lead lane-a "#25055 and #25057 ready to merge"' "only the unstamped PR is logged" 25057
logged_for 'claude-bus send lead lane-a "#25057 still red"' "no green word, nothing logged" ""
logged_for 'claude-bus send lead lane-a "pipeline is green"' "no PR number, nothing logged" ""
logged_for "echo '#25057 is green'" "not a bus send, nothing logged" ""
GUARD_BUS_GREEN_REFUSE=1 refuse "with refusing on, a green claim with no stamp" 'claude-bus send lead lane-a "#25057 green"'
GUARD_BUS_GREEN_REFUSE=1 allow "with refusing on, a fresh stamp sends" 'claude-bus send lead lane-a "#25055 green"'
ln --symbolic "$broot/nonexistent" "$broot/pr-green/core-lang-25099"
refuse "a dangling stamp does not skip the later rules" \
    'claude-bus send lead lane-a "#25099 green"; claude-bus reply lead audit 1793606078905682604-99 done "x"'
logged_for 'claude-bus send lead lane-a "#25099 green"' "a dangling stamp counts as no stamp" 25099
GUARD_BUS_GREEN_LOG=/nonexistent/dir/x.log allow "an unwritable log never blocks" 'claude-bus send lead lane-a "#25057 green"'
# Only a whole-PR claim stated as fact counts: most logged sends in a sample were conditions, denials or test results.
# Wording from real sends, PR numbers made up.
logged_for 'claude-bus send lead lane-a "#25057 all 7 checks green (MEASURED)"' "all N checks green" 25057
logged_for 'claude-bus send lead lane-a "PR-25057 #2 5/5 green, build still running"' "a build N/N green, by PR- name" 25057
logged_for 'claude-bus send lead lane-a "#25057 READY TO MERGE: head abc, b3 SUCCESS"' "ready to merge, any case" 25057
logged_for 'claude-bus send lead lane-a "Correction: #25057 build 1 was not final. It is now: 7 of 7 green."' \
    "a claim sentence with no PR is about the message's PRs" 25057
logged_for 'claude-bus send lead lane-a "#25057 green, but it still needs a rebase"' "but starts a new clause" 25057
logged_for 'claude-bus send lead lane-a "#25057 build 4 all 8 final green"' "all N final green" 25057
logged_for 'claude-bus send lead lane-a "#25057: all 7 checks on abc are SUCCESS"' "all checks are SUCCESS" 25057
logged_for 'claude-bus send lead lane-a "#25057 waits. #25058 is green."' "only the PR in the claim sentence" 25058
logged_for 'claude-bus send lead lane-a "#25057 all 7 checks green, merge when you like"' \
    "a guard word in another clause does not hide the claim" 25057
logged_for 'claude-bus send lead lane-a "#25057 is green but needs a rebase"' "but with no comma starts a new clause" 25057
logged_for 'claude-bus send lead lane-a "#25057 green, #25058 green, #25059 running."' "only the PRs the claim names" \
    "25057,25058"
logged_for 'claude-bus send lead lane-a "#25057 is green by gh pr checks."' "by with no time is no guard" 25057
logged_for 'claude-bus send lead lane-a "#25057: green"' "a colon form" 25057
logged_for 'claude-bus send lead lane-a "#25057 went green"' "went green" 25057
logged_for 'claude-bus send lead lane-a "PR 25057 is green"' "a PR-space name" 25057
logged_for 'claude-bus send lead lane-a "#25057 all 7 required checks passed"' "all N required checks passed" 25057
logged_for 'claude-bus send lead lane-a "#25057 7/7 statuses are green"' "N/N statuses are green" 25057
logged_for 'claude-bus send lead lane-a "#25057 READY-TO-MERGE"' "ready-to-merge hyphenated" 25057
logged_for 'claude-bus send lead lane-a "Is #25057 green?"' "a question is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 green, merge?"' "a question in a later clause keeps the claim" 25057
logged_for 'claude-bus send lead lane-a "#25057 is green, OK to merge?"' "a merge ask after the claim keeps it" 25057
logged_for 'claude-bus send lead lane-a "#25057 is green BUT #25058 red"' "an upper-case BUT splits too" 25057
logged_for 'claude-bus send lead lane-a "pr-25057 is green"' "a lower-case pr- name" 25057
logged_for 'claude-bus send lead lane-a "#25057 merged by 14:55, 7/7 green by then"' "a target time is no claim" ""
logged_for 'claude-bus send lead lane-a "I will send #25057 ready-to-merge the minute it ends"' "a promise is no claim" ""
logged_for 'claude-bus send lead lane-a "merge #25057 once it is green"' "a condition is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 ready to merge once green"' "a once on a claim form is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 is not 7/7 green yet"' "a not on a claim form is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 NOT green: integration failure"' "a denial is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057: 5/7 green, 2 pending"' "a partial count is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057: lint green, integration pending"' "a lane is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 ellipses check green on the CI svg, 14 fault mutants red"' \
    "a test check is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 red/green proof is in the log"' "a red/green proof is no claim" ""
logged_for 'claude-bus send lead lane-a "Order: #25057 green and merged first, then the rest"' "a plan is no claim" ""
logged_for 'claude-bus send lead lane-a "PR-25057 #1 ended FAILURE, though GitHub shows all 5 statuses green"' \
    "a though clause is no claim" ""
logged_for 'claude-bus send lead lane-a "#25057 merge refused (you said 5/5 green at 11:57)"' "a quote is no claim" ""
logged_for 'claude-bus send lead lane-a "keep #25057 (draft) and runners#74 (MERGEABLE)"' "a gh state in brackets is no claim" ""
logged_for 'claude-bus send lead lane-a "Target: #25057 merged by 14:55, release green fast"' "a target is no claim" ""
logged_for 'claude-bus send lead lane-a "master #15 + release #1 green, #25057 merged"' "a build number is no PR" ""
GUARD_BUS_GREEN_REFUSE=1 allow "with refusing on, a condition still sends" 'claude-bus send lead lane-a "merge #25057 once green"'

# --- rule 6: a MEASURED claim about a configured repo's file cites the live-read sha ---
mkdir --parents "$broot/live-read"
printf '23e8361aaaabbbbccccddddeeeeffff000011112\n' > "$broot/live-read/runners"
printf 'deadbee0aaaabbbbccccddddeeeeffff00001111\n' > "$broot/live-read/core-lang"
touch --date='-40 minutes' "$broot/live-read/core-lang"
audit_finding="AUDIT finding: the PR policy denies v*-cargo-release-*, which the PR allow v*-cargo-* covers (MEASURED: runners pr-policy.json:17,22"
glog=$broot/guard-bus-live-read.log
logged_for "claude-bus send lead fixer \"$audit_finding @bb506c3)\"" "the stale bb506c3 read is logged" runners
logged_for "claude-bus send lead fixer \"$audit_finding @23e8361)\"" "the live 23e8361 read is not logged" ""
logged_for "claude-bus send lead fixer \"$audit_finding)\"" "no @sha at all is logged" runners
logged_for 'claude-bus send lead ci "core-lang Jenkinsfile:380 MEASURED @deadbee0"' "a stamp older than 30 min is logged" core-lang
logged_for 'claude-bus send lead ci "runners pr-policy.json:17 says deny (INFERRED)"' "no MEASURED, nothing logged" ""
logged_for 'claude-bus send lead ci "MEASURED: runners pod restarted 3 times"' "no file named, nothing logged" ""
GUARD_BUS_LIVE_READ_REFUSE=1 refuse "with refusing on, the stale read" "claude-bus send lead fixer \"$audit_finding @bb506c3)\""
GUARD_BUS_LIVE_READ_REFUSE=1 allow "with refusing on, the live read" "claude-bus send lead fixer \"$audit_finding @23e8361)\""
allow "log-only: the stale read still sends" "claude-bus send lead fixer \"$audit_finding @bb506c3)\""

# --- rule 7: a send asking a lane to run commands on a protected host cites a user-ok id from the ok file. A
# coordinator once sent a lane host reads before the user had named them. ---
okfile=$broot/host-ok.tsv
printf 'id\thost\tok_time\tquote\tscope\texpires\n' > "$okfile"
printf 'A4264\tbastion-01\t2026-11-11 17:35\t"4264 ok"\tread-only as sent\t2999-12-31 23:59\n' >> "$okfile"
printf 'A4000\tbastion-01\t2026-11-01 10:00\t"4000 ok"\tread-only\t2026-11-01 23:59\n' >> "$okfile"
printf 'A4100\tserver-02\t2026-11-11 10:00\t"4100 ok"\tread-only\t2999-12-31 23:59\n' >> "$okfile"
printf 'A4200\tbastion-01\t2026-11-11 10:00\t"4200 ok"\tread-only\tsoon\n' >> "$okfile"
printf 'A4300 bastion-01 spaces-not-tabs 2999-12-31 23:59\n' >> "$okfile"
export GUARD_BUS_HOST_OK=$okfile GUARD_BUS_HOST_LOG=$broot/host.log
reads='run these 7 reads on bastion-01: uname -r, uptime, systemctl list-units'
on() { GUARD_BUS_HOST_REFUSE=1 "$@"; }
on refuse "17:23 shape, reads on bastion-01 with no id" "claude-bus send ops lead \"$reads\""
on allow "the same with a BOSS-ok id in host-ok.tsv" "claude-bus send ops lead \"$reads (A4264, BOSS 17:35)\""
on refuse "an id not in host-ok.tsv" "claude-bus send ops lead \"$reads (A9999)\""
on refuse "an expired id" "claude-bus send ops lead \"$reads (A4000)\""
on refuse "an id BOSS gave for another host" "claude-bus send ops lead \"$reads (A4100)\""
on refuse "an id whose expiry cannot be read" "claude-bus send ops lead \"$reads (A4200)\""
on refuse "a ledger line without tabs does not count" "claude-bus send ops lead \"$reads (A4300)\""
on allow "two ids, one of them ok" "claude-bus send ops lead \"$reads (A9999, A4264)\""
on refuse "the IP form" "claude-bus send ops lead 'ssh -J jump ops@203.0.113.9 uname -r please'"
on refuse "the port 2222 form" "claude-bus send ops lead 'ssh -p 2222 ops@jump cat /etc/hosts'"
on refuse "jump-01" "claude-bus send ops lead 'please check nft rules on jump-01'"
on refuse "case does not matter" "claude-bus send ops lead 'run uname on Bastion-01'"
on refuse "dispatch" "claude-bus dispatch ops lead \"$reads\""
on refuse "reply" "claude-bus reply ops lead $logged done \"$reads\""
on refuse "send-path note" "claude-bus send-path ops lead /tmp/x.md \"$reads\""
on refuse "forward note" "claude-bus forward lead $logged ops \"$reads\""
on allow "a finding that only names the host" "claude-bus send lead ops 'bastion-01 kernel 6.8.0-39, up since 2024-07-26 (MEASURED)'"
on allow "host and command word in different sentences" "claude-bus send ops lead 'bastion-01 is jump only. Please run the tests on server-02.'"
on allow "a message to the user's inbox is left to the user" "claude-bus send boss lead \"$reads\""
on allow "a report to lead (it runs no host commands)" "claude-bus send lead ops \"$reads\""
on allow "a task to audit (it has no host access)" "claude-bus send audit lead \"$reads\""
on refuse "a task to ci" "claude-bus send ci lead \"$reads\""
on allow "a drain is not a send" 'claude-bus drain ops'
on allow "an rg for the host in notes" "rg 'uname.*bastion-01' notes.md"
on refuse "a paraphrase: grab ... from bastion-01" "claude-bus send ops lead 'grab the kernel version from bastion-01'"
on refuse "host in one sentence, the command in the next that says there" "claude-bus send ops lead 'Next is bastion-01. Run uname there.'"
on refuse "a list under a colon" "claude-bus send ops lead \"reads on bastion-01:
- uname -r
- uptime\""
on refuse "a plain line under a colon" "claude-bus send ops lead \"on bastion-01:
uname -r and uptime\""
printf 'Please run these on bastion-01: uname -r, uptime.\n' > "$broot/req.md"
on refuse "send-path whose file holds the request" "claude-bus send-path ops lead $broot/req.md 'see file'"
on allow "an ssh hop through bastion-01 to another host" "claude-bus send ops lead 'run uptime on server-02: ssh -J ops@bastion-01 server-02 uptime'"
on allow "a port probe from another host" "claude-bus send ops lead 'check from nat-01: one connect to 203.0.113.9:2223, expect no banner'"
on refuse "a shell port on the IP still counts" "claude-bus send ops lead 'run uname via ssh to 203.0.113.9:22'"
on allow "--ref before the recipient: a report to lead" "claude-bus send --ref $logged lead ops \"$reads\""
printf 'A4264\tbastion-01\tx\t\377\tx\t2999-12-31 23:59\n' > "$broot/bad-utf8.tsv"
GUARD_BUS_HOST_OK=$broot/bad-utf8.tsv on refuse "a non-UTF-8 ledger reads as no ids" "claude-bus send ops lead \"$reads (A4264)\""
GUARD_BUS_HOST_OK=$broot/bad-utf8.tsv LANE=lane-a refuse "and rules for later commands still run" "claude-bus send ops lead \"$reads (A4264)\"; claude-bus drain lane-a >/dev/null"
GUARD_BUS_HOST_OK=$broot/no-such.tsv on refuse "no ledger file: no id is ok" "claude-bus send ops lead \"$reads (A4264)\""
GUARD_BUS_HOST_REFUSE=1 DBOX_LANE=lane-a feed "claude-bus send ops lead \"$reads (A9999)\""
check "the refusal names host-ok.tsv and the cited id" 1 "$(grep --count 'host-ok.tsv.*A9999\|A9999.*host-ok.tsv' <<<"$err")"
: > "$broot/host.log"
allow "log-only by default: the request still sends" "claude-bus send ops lead \"$reads\""
check "log-only writes one 'logged' row naming the lane and recipient" 1 "$(grep --count $'\tlane-a\tlogged\tto=ops,no-id' "$broot/host.log")"
allow "log-only: an ok request writes no row" "claude-bus send ops lead \"$reads (A4264)\""
check "no row for the ok request" 1 "$(wc --lines < "$broot/host.log")"

# --- rule 8: a cause lane naming a build's cause cites a build-why report. A timeout claim was once relayed for a
# build CI had recorded as "Superseded by #3". ---
for l in ci fixer; do printf '{"name":"%s"}\n' "$l" > "$broot/meta/$l.json"; done
export GUARD_BUS_CAUSE_LOG=$broot/cause.log
jdir=$broot/jbw
mkdir --parents "$jdir/.cache/ops/build-why" && : > "$jdir/.cache/ops/build-why/core-lang-pr-checks-PR-25741-2.txt"
report=$jdir/.cache/ops/build-why/core-lang-pr-checks-PR-25741-2.txt
cause() { GUARD_BUS_CAUSE_REFUSE=1 LANE=${2:-ci} "$1" "$3" "$4"; }
claim='09:01 ci: PR-25741 #2 (695f31b132c) shards 2+4 = TIMEOUT, not test fails (MEASURED, node logs 304/413).'
cause refuse ci "a build called a TIMEOUT, no report" "claude-bus send lead ci '$claim'"
cause refuse fixer "fixer 09:02 shape: the limit that killed a build" "claude-bus send ci fixer 'the 60-min step limit that killed PR-25741 #2 shards 2+4'"
cause refuse ci "OOMKilled on a staging build" "claude-bus reply lead ci $logged done 'staging #17 test-default OOMKilled at 01:57'"
cause refuse ci "exit 137 on build #N, via send-path note" "claude-bus send-path lead ci $report 'build #12 exit 137 on shard 3'"
cause allow ci "the same claim citing an existing build-why report" "claude-bus send lead ci '$claim $report'"
cause refuse ci "a cited report path that does not exist is no citation" "claude-bus send lead ci '$claim $jdir/.cache/ops/build-why/nope-1.txt'"
cause allow ci "a negated cause: no OOMKilled" "claude-bus send lead ci 'PR-25793 #3 working set 18.64 GiB, RSS 4.53 GiB; no OOMKilled, no alert.'"
cause allow ci "a negated cause: real test reds, not timeouts" "claude-bus send lead ci 'PR-25597 #9 MEASURED from consoleText: real test reds, not timeouts.'"
cause allow ci "a cause word with no build in its sentence" "claude-bus send lead ci 'the sccache upload hit its 300 s timeout. PR-25741 #2 is green.'"
cause allow ci "timeout as a command in the message" "claude-bus send lead ci 'ran timeout 200 bash test.sh for PR-25741 #2, 12/12 pass'"
cause allow lane-a "another lane is not this rule's business" "claude-bus send lead lane-a '$claim'"
cause allow ci "a drain is not a message" "claude-bus drain ci"
cause refuse ci "superseded named as the cause" "claude-bus send lead ci 'PR-25741 #2 was superseded by #3 at 01:57'"
cause refuse fixer "aborted" "claude-bus send lead fixer 'PR-25597 #9 most likely aborted by the new run'"
cause refuse ci "stopped after N min" "claude-bus send lead ci 'staging #18 integration-2 stopped after 99 min'"
cause refuse ci "the build in one sentence, the cause in the next" "claude-bus send lead ci 'PR-25741 #2 went red. Shards 2+4 timed out at 01:57.'"
cause refuse ci "PR with a space before the number" "claude-bus send lead ci 'PR 25741 #2 shards timed out'"
cause refuse ci "a not further back does not hide the claim" "claude-bus send lead ci 'build #3 is not green on any of the shards, because shard 4 timed out'"
cause refuse ci "a version number is not a negation" "claude-bus send lead ci 'release-v1.0 #3 killed at 02:00'"
export GB_TEST_ROOT=$broot
cause allow ci "a report cited through a variable (\$HOME/...) counts" "claude-bus send lead ci '$claim \$GB_TEST_ROOT${report#$broot}'"
cause allow ci "UNVERIFIED lets an urgent claim through" "claude-bus send lead ci 'staging #17 OOMKilled, deploy at risk, UNVERIFIED'"
check "the UNVERIFIED claim is logged, not refused" 1 "$(grep --count $'\tci\tlogged\tstaging #17' "$broot/cause.log")"
big=$(head --bytes 60000 /dev/zero | tr '\0' 'x')
start=$(date +%s)
cause allow ci "a 60 KB word with no build stays fast" "claude-bus send lead ci 'PR-1 #2 ok $big'"
cause allow ci "a 60 KB run of negations stays fast" "claude-bus send lead ci 'PR-1 #2 $(for i in $(seq 6000); do printf 'no killed '; done)'"
check "both big messages took under 5 s" yes "$([ $(( $(date +%s) - start )) -lt 5 ] && echo yes || echo no)"
LANE=ci allow "log-only by default: the claim still sends" "claude-bus send lead ci '$claim'"
check "log-only writes one 'logged' row naming the lane and build" 1 "$(grep --count $'\tci\tlogged\tPR-25741 #2$' "$broot/cause.log")"
# Build-state reads (stuck, seat, requeue, hung) were retracted several times in one day.
cause refuse ci "stuck, no report" "claude-bus send lead ci 'PR-1141 #2 stuck since 19:20'"
cause allow ci "stuck, citing a report" "claude-bus send lead ci 'PR-1141 #2 stuck since 19:20 $report'"
now_report=$jdir/.cache/ops/build-why/web_pr-checks_PR-1141-2-2012.txt   # build-why --now names it <job>-<build>-<HHMM>
: > "$now_report"
cause allow ci "a --now report name counts" "claude-bus send lead ci 'PR-1141 #2 got the seat at 19:45 $now_report'"
cause refuse ci "a NOT state read is still a claim" "claude-bus send lead ci 'PR-1141 #2 is NOT hung, it got its node at 19:45'"
cause refuse ci "not stuck" "claude-bus send lead ci 'build #4583 was not stuck'"
cause refuse ci "got the seat" "claude-bus send lead ci 'PR-1142 #1 got the seat at 16:59'"
cause refuse ci "requeue" "claude-bus send lead ci 'the 18:26 re-scan did NOT requeue PR-1134 #3'"
cause refuse fixer "waiting for a seat" "claude-bus send lead fixer 'PR-1141 #2 waiting for a seat since 19:20'"
cause refuse ci "not started" "claude-bus send lead ci 'staging #19 has not started yet'"
cause allow ci "stuck-pr-watch is a name, not a state" "claude-bus send lead ci 'stuck-pr-watch mailed about PR-1138 #3, the red is jenkins-internal'"
cause allow ci "a state word with no build before it" "claude-bus send lead ci 'the seat sweep is stuck on disk. PR-1141 #2 is green.'"

# --- rule 9: the coordinator orders a raise, re-route or revert on another lane's claim with no source, or
# changes course on a user line without quoting it. A timeout claim was relayed as a "raise to 90 min", and two
# lanes were re-routed on a misread user line. ---
printf '{"name":"lead"}\n' > "$broot/meta/lead.json"
printf '# worker\tpane\nlead\t1\nci\t2\nops\t3\nfixer\t4\n#iso\t5\n' > "$broot/workers.tsv"
export GUARD_BUS_REROUTE_LOG=$broot/reroute.log
rr() { GUARD_BUS_REROUTE_REFUSE=1 LANE=${2:-lead} "$1" "$3" "$4"; }
fold='Fold into #25756 (ci MEASURED 09:01): shards 2 and 4 were killed at the 60-min limit. A rerun hits the same wall. Raise the integration step timeout to 90 min.'
rr refuse lead "a raise on ci's claim, no source" "claude-bus send fixer lead '$fold'"
rr allow lead "the same citing ci's message id" "claude-bus send fixer lead '$fold (ci $logged)'"
rr allow lead "the same citing a lanes/ file" "claude-bus send fixer lead '$fold See lanes/ci/build2-why.md'"
rr refuse lead "per ops, revert" "claude-bus send fixer lead 'Per ops the node lost 40 GiB at 02:00. Revert #25717.'"
rr refuse lead "a reply counts" "claude-bus reply fixer lead $logged done '$fold'"
rr refuse lead "a dispatch counts" "claude-bus dispatch fixer lead '$fold'"
rr allow lead "the order goes to the lane that made the claim" "claude-bus send ci lead '$fold'"
rr allow lead "no raise, re-route or revert" "claude-bus send fixer lead 'ci MEASURED 3 reds on #25717 at 09:01; keep watching.'"
rr allow lead "rollback as a noun is no order" "claude-bus send fixer lead 'read MISSED by ci: 2 hosts, no rollback guard built.'"
rr allow lead "rollback as a noun, with no negation before it" "claude-bus send fixer lead 'ci MEASURED 2 hosts at 09:00; the rollback plan is in review.'"
rr allow lead "a lane name as a plain word is no claim" "claude-bus send fixer lead 'raise the disk floor to 40 GiB on the ops host plan, 2 nodes'"
rr allow lead "a commented-out roster line is no lane" "claude-bus send fixer lead 'iso MEASURED 2 reds; revert #1'"
rr allow lane-a "only lead's orders are checked" "claude-bus send fixer lane-a '$fold'"
rr allow lead "a send to the user's inbox is not judged here" "claude-bus send boss lead '$fold'"
boss='07:21 CHANGE per BOSS 07:19: dev first. Open the hardened fix as a PR into dev.'
rr refuse lead "CHANGE per BOSS, no quote, no item" "claude-bus send old-model lead '$boss'"
rr allow lead "the change quoting BOSS with the item id" "claude-bus send old-model lead \"07:21 CHANGE per BOSS 07:19 (A4427): 'the backport merges into dev first'. Open the PR.\""
rr refuse lead "a BOSS quote with no item id" "claude-bus send old-model lead \"07:21 CHANGE per BOSS 07:19: 'the backport merges into dev first'. Open the PR.\""
rr refuse lead "an item id with no BOSS quote" "claude-bus send old-model lead '07:21 CHANGE per BOSS 07:19 (A4427): dev first.'"
rr refuse lead "instead, citing BOSS's time" "claude-bus send fixer lead 'BOSS 07:19 wants the dev PR instead of the release PR.'"
rr allow lead "a BOSS line with no change of course" "claude-bus send tester lead 'BOSS 07:19: #25740 must merge into dev before the release moves.'"
rr allow lead "NOT a bump forbids the order" "claude-bus send fixer lead 'ci MEASURED 3 sites at 21:20. Is it simple (route those 3 sites through the helper, NOT a baseline bump)?'"
rr allow lead "a bump that needs review is a question" "claude-bus send fixer lead 'peak 257 MB > 250M (MEASURED by ops). A margin bump needs the review. Not a push yet.'"
rr refuse lead "a typed message id that is not on the bus is no source" "claude-bus send fixer lead '$fold (ci 1111111111111111111-1)'"
rr refuse lead "apostrophes are no BOSS quote" "claude-bus send fixer lead \"CHANGE per BOSS 07:19: don't deploy, it's A4427 first.\""
rr allow lead "UNVERIFIED lets an urgent order through" "claude-bus send fixer lead '$fold UNVERIFIED'"
check "the UNVERIFIED order is logged, not refused" 1 "$(grep --count $'\tlead\tlogged\tto=fixer,relay:ci$' "$broot/reroute.log")"
GUARD_BUS_REROUTE_REFUSE=1 DBOX_LANE=lead feed "claude-bus send fixer lead '$fold'"
check "the refusal names the lane in plain words, no raw tag" "1 0" "$(grep --count 'a number ci claimed' <<<"$err") $(grep --count 'relay:' <<<"$err")"
: > "$broot/reroute.log"
LANE=lead allow "log-only by default: the order still sends" "claude-bus send fixer lead '$fold'"
check "log-only writes one 'logged' row naming the recipient and the claimant" 1 "$(grep --count $'\tlead\tlogged\tto=fixer,relay:ci$' "$broot/reroute.log")"
LANE=lead allow "log-only: the BOSS change is logged too" "claude-bus send fixer lead '$boss'"
check "and its row says user-change" 1 "$(grep --count $'\tlead\tlogged\tto=fixer,user-change$' "$broot/reroute.log")"
GUARD_BUS_WORKERS=/nonexistent rr allow lead "no roster file: no lane can be a claimant" "claude-bus send fixer lead '$fold'"

# --- rules 10 and 11 read the session transcript for earlier Bash calls in the same turn ---
# mk_tx FILE ITEM...: a synthetic transcript. ITEM is prompt:TEXT, meta:TEXT (an isMeta user record), junk:TEXT (a
# line that is not JSON), blob:COMMAND (an api-request-blob copy of a call) or bash:COMMAND=>OUTPUT.
mk_tx() { python3 -I - "$@" <<'PY'
import json, sys
out, n = [], 0
for item in sys.argv[2:]:
    kind, _, rest = item.partition(":")
    if kind == "junk":
        out.append(rest)
        continue
    if kind in ("prompt", "meta"):
        out.append(json.dumps({"type": "user", "isMeta": kind == "meta", "message": {"role": "user", "content": rest}}))
        continue
    n += 1
    use = {"type": "tool_use", "id": f"tu{n}", "name": "Bash", "input": {"command": rest.partition("=>")[0]}}
    if kind == "blob":
        out.append(json.dumps({"type": "api-request-blob", "message": {"role": "assistant", "content": [use]}}))
        continue
    out.append(json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [use]}}))
    out.append(json.dumps({"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": f"tu{n}", "content": [{"type": "text", "text": rest.partition("=>")[2]}]}]}}))
open(sys.argv[1], "w").write("\n".join(out) + "\n")
PY
}
feedt() { err=$(jq --null-input --arg c "$2" --arg t "$1" \
                  '{hook_event_name:"PreToolUse",tool_name:"Bash",transcript_path:$t,tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
trefuse() { DBOX_LANE=${LANE-lead} feedt "$2" "$3"; check "refuse: $1" 2 "$rc"; }
tallow() { DBOX_LANE=${LANE-lead} feedt "$2" "$3"; check "allow: $1" 0 "$rc"; }
for l in ops audit; do printf '{"name":"%s"}\n' "$l" > "$broot/meta/$l.json"; done
tx=$broot/tx && mkdir --parents "$tx"
add='bash ~/bin/tracker.sh add ops 13:30 counter watch=>E3925'
mk_tx "$tx/none.jsonl" 'prompt:check the counters' 'bash:ls=>a b'
mk_tx "$tx/add.jsonl" 'prompt:check the counters' "bash:$add" 'bash:ls=>a b'
mk_tx "$tx/prev.jsonl" 'prompt:earlier turn' "bash:$add" 'prompt:a new turn' 'bash:ls=>a b'
mk_tx "$tx/meta.jsonl" 'prompt:check the counters' "bash:$add" 'meta:skill text loaded mid-turn' 'bash:ls=>a b'
mk_tx "$tx/ack.jsonl" 'prompt:check' 'bash:bash ~/bin/tracker.sh ack E3925=>acked'
mk_tx "$tx/list.jsonl" 'prompt:check' $'bash:bash ~/bin/tracker.sh list=>E3921\tops\topen'
mk_tx "$tx/otherids.jsonl" 'prompt:check' $'bash:cat notes.md=>E3921 is in the notes'
mk_tx "$tx/blob.jsonl" 'prompt:check' "blob:$add" 'bash:ls=>a b'
mk_tx "$tx/junk.jsonl" 'junk:{not json' 'junk:also not json'
mk_tx "$tx/partial.jsonl" 'junk:{"type":"user","mess' 'prompt:check' "bash:$add"
mk_tx "$tx/spawn.jsonl" 'prompt:upgrade fixer' 'bash:bash ~/bin/spawn-lane.sh fixer=>spawned'
mk_tx "$tx/spawnprev.jsonl" 'prompt:upgrade fixer' 'bash:bash ~/bin/spawn-lane.sh fixer=>spawned' 'prompt:now tell it'
mk_tx "$tx/relaunch.jsonl" 'prompt:x' 'bash:bash ~/bin/relaunch-lane.sh fixer=>ok'
mk_tx "$tx/driver.jsonl" 'prompt:x' 'bash:bash ~/bin/change-driver.sh acct2 fixer=>ok'
mk_tx "$tx/leadrestart.jsonl" 'prompt:x' 'bash:bash ~/bin/lead-restart.sh=>ok'
mk_tx "$tx/leadrestartop.jsonl" 'prompt:x' 'bash:bash ~/bin/lead-restart-op.sh=>ok'

# --- rule 10: a timed ask needs a tracker add earlier in the turn. Timed asks with no tracker row were never
# chased. ---
export GUARD_BUS_DUE_LOG=$broot/due.log
due() { GUARD_BUS_DUE_REFUSE=1 "$@"; }
ask='Run the counter watch and report by 13:30.'
due trefuse "a timed ask with no tracker.sh add in the turn" "$tx/none.jsonl" "claude-bus send ops lead '$ask'"
due trefuse "due MM-DD HH:MM" "$tx/none.jsonl" "claude-bus send ops lead 'probe reads, due 11-17 12:00'"
due trefuse "due HH:MM in a dispatch" "$tx/none.jsonl" "claude-bus dispatch ops lead 'plan the fixes, due 12:45'"
due trefuse "by HH:MM in a send-path note" "$tx/none.jsonl" "claude-bus send-path ops lead /tmp/x.md 'read it, by 13:30'"
due trefuse "a forward note" "$tx/none.jsonl" "claude-bus forward lead $logged ops 'answer by 13:30'"
due tallow "the same ask after an tracker.sh add in the turn" "$tx/add.jsonl" "claude-bus send ops lead '$ask'"
due tallow "tracker.sh add in the same command" "$tx/none.jsonl" "id=\$(bash ~/bin/tracker.sh add ops 13:30 x) && claude-bus send ops lead '$ask'"
due trefuse "an add in the turn before does not count" "$tx/prev.jsonl" "claude-bus send ops lead '$ask'"
due tallow "an isMeta user record does not start a turn" "$tx/meta.jsonl" "claude-bus send ops lead '$ask'"
due trefuse "an tracker.sh call that is not add does not count" "$tx/ack.jsonl" "claude-bus send ops lead '$ask'"
due trefuse "an api-request-blob copy of an add does not count" "$tx/blob.jsonl" "claude-bus send ops lead '$ask'"
due tallow "an E id from tracker.sh output in the turn: a new due on that row" "$tx/list.jsonl" "claude-bus send ops lead 'E3921: new due by 13:30'"
due trefuse "an E id that no tracker.sh output gave" "$tx/list.jsonl" "claude-bus send ops lead 'E9999: new due by 13:30'"
due trefuse "an E id from another command's output" "$tx/otherids.jsonl" "claude-bus send ops lead 'E3921: new due by 13:30'"
due tallow "a reply answers an existing task" "$tx/none.jsonl" "claude-bus reply lead ops $logged progress 'the watch lands by 13:30'"
due tallow "by HH:MM:SS is a past fact" "$tx/none.jsonl" "claude-bus send lead ops 'inbox drained by 14:07:19, 3 mails'"
due tallow "done by HH:MM is a past fact" "$tx/none.jsonl" "claude-bus send lead ops 'counter watch done by 13:30'"
due tallow "a due time inside double quotes is quoted text" "$tx/none.jsonl" "claude-bus send ops lead 'BOSS 09:12 said \"ship it by 13:30\", noted'"
due tallow "a due time inside backticks is quoted text" "$tx/none.jsonl" "claude-bus send ops lead 'the brief template says \`report by 13:30\`'"
due tallow "a time with no by or due" "$tx/none.jsonl" "claude-bus send ops lead 'the bridge stalled at 13:30'"
due tallow "not a bus command" "$tx/none.jsonl" "echo 'report by 13:30'"
due tallow "a drain is no ask" "$tx/none.jsonl" "claude-bus drain lead"
due tallow "a partial first line is skipped, the add after it counts" "$tx/partial.jsonl" "claude-bus send ops lead '$ask'"
due trefuse "a timed ask, bash ~/ form" "$tx/none.jsonl" "bash ~/.claude/skills/claude-bus/claude-bus send ops lead '$ask'"
due trefuse "a send-path note, bash /abs form" "$tx/none.jsonl" "bash /opt/x/.claude/skills/claude-bus/claude-bus send-path ops lead /tmp/x.md 'read it, by 13:30'"
due trefuse "a timed ask, bash form piped to rg" "$tx/none.jsonl" "bash ~/.claude/skills/claude-bus/claude-bus send ops lead '$ask' 2>&1 | rg --invert-match '^next:'"
due tallow "the bash form after an tracker.sh add in the turn" "$tx/add.jsonl" "bash ~/.claude/skills/claude-bus/claude-bus send ops lead '$ask'"
due tallow "bash running another script is not the bus" "$tx/none.jsonl" "bash ./notbus.sh send ops lead '$ask'"
: > "$broot/due.log"
due tallow "a transcript with no JSON record is no evidence: logged, never refused" "$tx/junk.jsonl" "claude-bus send ops lead '$ask'"
check "and its row says no-transcript" 1 "$(grep --count $'\tlead\tlogged\tto=ops,due=13:30,no-transcript$' "$broot/due.log")"
: > "$broot/due.log"
DBOX_LANE=lead GUARD_BUS_DUE_REFUSE=1 feed "claude-bus send ops lead '$ask'"
check "no transcript_path: logged, never refused" 0 "$rc"
check "and its row says no-transcript" 1 "$(grep --count $'\tlead\tlogged\tto=ops,due=13:30,no-transcript$' "$broot/due.log")"
due tallow "a transcript_path that does not exist: logged, never refused" "$tx/nope.jsonl" "claude-bus send ops lead '$ask'"
: > "$broot/due.log"
jq --null-input --arg c "claude-bus send ops lead '$ask'; claude-bus drain lead >/dev/null" \
   '{hook_event_name:"PreToolUse",tool_name:"Bash",transcript_path:["not","a","path"],tool_input:{command:$c}}' \
  | DBOX_LANE=lead GUARD_BUS_DUE_REFUSE=1 python3 -I "$script" >/dev/null 2>&1
check "a rule-10 error allows its send, and later commands are still checked" 2 "$?"
check "and the error is logged" 1 "$(grep --count $'\tlead\tlogged\terror=TypeError$' "$broot/due.log")"
DBOX_LANE=lead GUARD_BUS_DUE_REFUSE=1 feedt "$tx/none.jsonl" "claude-bus send ops lead '$ask'"
check "the refusal names tracker.sh add" 1 "$(grep --count 'tracker.sh add' <<<"$err")"
: > "$broot/due.log"
tallow "log-only by default: the ask still sends" "$tx/none.jsonl" "claude-bus send ops lead '$ask'"
check "log-only writes one 'logged' row naming the recipient and the due" 1 "$(grep --count $'\tlead\tlogged\tto=ops,due=13:30$' "$broot/due.log")"
check "the row never holds the body" 0 "$(grep --count 'counter' "$broot/due.log")"

# --- rule 11: a restart claim needs the launcher earlier in the turn. An in-app /restart once dropped a lane's
# launch flags and it ran on for days. ---
export GUARD_BUS_RESTART_LOG=$broot/restart.log
rs() { GUARD_BUS_RESTART_REFUSE=1 "$@"; }
rs trefuse "Restarted on 2.1.323 by lead" "$tx/none.jsonl" "claude-bus send fixer lead 'Restarted on 2.1.323 by lead. Carry on.'"
rs trefuse "restarted <lane>" "$tx/none.jsonl" "claude-bus send boss lead 'restarted fixer on 2.1.323'"
rs trefuse "restarted the <lane> lane" "$tx/none.jsonl" "claude-bus send boss lead 'I restarted the ops lane at 12:50'"
rs trefuse "/restart" "$tx/none.jsonl" "claude-bus send boss lead 'did /restart in the fixer pane'"
rs trefuse "a reply counts" "$tx/none.jsonl" "claude-bus reply boss lead $logged done 'restarted fixer'"
rs trefuse "a launcher in the turn before does not count" "$tx/spawnprev.jsonl" "claude-bus send boss lead 'restarted fixer'"
rs tallow "after spawn-lane.sh in the turn" "$tx/spawn.jsonl" "claude-bus send boss lead 'restarted fixer'"
rs tallow "after relaunch-lane.sh in the turn" "$tx/relaunch.jsonl" "claude-bus send boss lead 'restarted fixer'"
rs tallow "after change-driver.sh in the turn" "$tx/driver.jsonl" "claude-bus send boss lead 'restarted fixer'"
rs tallow "after lead-restart.sh in the turn" "$tx/leadrestart.jsonl" "claude-bus send boss lead 'Restarted on 2.1.325 by lead'"
rs tallow "after lead-restart-op.sh in the turn" "$tx/leadrestartop.jsonl" "claude-bus send boss lead 'Restarted on 2.1.325 by lead'"
rs tallow "the launcher in the same command" "$tx/none.jsonl" "bash ~/bin/spawn-lane.sh fixer && claude-bus send boss lead 'restarted fixer'"
rs tallow "restarted a thing that is not a lane" "$tx/none.jsonl" "claude-bus send lead ops 'restarted the bridge at 09:14'"
rs tallow "a host named after a lane is not the lane" "$tx/none.jsonl" "claude-bus send lead ops 'the rollout restarted ci-agent-1 buildkitd'"
printf '{"name":"10"}\n' > "$broot/meta/10.json"
rs tallow "a numeric meta name is no lane: restarted 10:30" "$tx/none.jsonl" "claude-bus send lead ops 'the watchdog restarted 10:30, clean'"
rs tallow "a path with restart in it is no /restart" "$tx/none.jsonl" "claude-bus send lead ops 'tools/restart-watchdog.sh ran clean'"
rs tallow "/restart inside backticks is quoted text" "$tx/none.jsonl" "claude-bus send lead audit 'ban \`/restart\` for upgrades'"
rs tallow "a drain is no claim" "$tx/none.jsonl" "claude-bus drain lead"
rs trefuse "restarted <lane>, bash form" "$tx/none.jsonl" "bash ~/.claude/skills/claude-bus/claude-bus send boss lead 'restarted fixer'"
: > "$broot/restart.log"
DBOX_LANE=lead GUARD_BUS_RESTART_REFUSE=1 feed "claude-bus send boss lead 'restarted fixer'"
check "no transcript_path: logged, never refused" 0 "$rc"
check "and its row says no-transcript" 1 "$(grep --count $'\tlead\tlogged\tto=boss,no-transcript$' "$broot/restart.log")"
: > "$broot/restart.log"
jq --null-input --arg c "claude-bus send boss lead 'restarted fixer'; claude-bus drain lead >/dev/null" \
   '{hook_event_name:"PreToolUse",tool_name:"Bash",transcript_path:["not","a","path"],tool_input:{command:$c}}' \
  | DBOX_LANE=lead GUARD_BUS_RESTART_REFUSE=1 python3 -I "$script" >/dev/null 2>&1
check "a rule-11 error allows its send, and later commands are still checked" 2 "$?"
check "and the error is logged" 1 "$(grep --count $'\tlead\tlogged\terror=TypeError$' "$broot/restart.log")"
DBOX_LANE=lead GUARD_BUS_RESTART_REFUSE=1 feedt "$tx/none.jsonl" "claude-bus send boss lead 'restarted fixer'"
check "the refusal names spawn-lane.sh" 1 "$(grep --count 'spawn-lane.sh' <<<"$err")"
: > "$broot/restart.log"
tallow "log-only by default: the claim still sends" "$tx/none.jsonl" "claude-bus send boss lead 'restarted fixer'"
check "log-only writes one 'logged' row naming the recipient" 1 "$(grep --count $'\tlead\tlogged\tto=boss$' "$broot/restart.log")"

# --- both rules stay fast: the hook runs on every Bash call (64 KiB body, 20 MB transcript) ---
python3 -I - "$tx/big.jsonl" <<'PY'
import json, sys
pad = "x" * 20000
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "user", "message": {"content": "start"}}) + "\n")
    for n in range(1000):
        f.write(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": f"t{n}", "name": "Bash", "input": {"command": "ls"}}]}}) + "\n")
        f.write(json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": f"t{n}", "content": pad}]}}) + "\n")
PY
bigask="claude-bus send ops lead 'report by 13:30 $(head --bytes 65536 /dev/zero | tr '\0' 'y')'"
bigrestart="claude-bus send boss lead 'restarted fixer $(head --bytes 65536 /dev/zero | tr '\0' 'y')'"
slowest=0
for c in "$bigask" "$bigrestart"; do
  t0=$(date +%s%N); DBOX_LANE=lead feedt "$tx/big.jsonl" "$c"; ms=$(( ($(date +%s%N) - t0) / 1000000 ))
  [ "$ms" -gt "$slowest" ] && slowest=$ms
done
check "a 64 KiB body with a 20 MB transcript takes under 500 ms (slowest ${slowest} ms)" yes "$([ "$slowest" -lt 500 ] && echo yes || echo no)"

# --- rule 12: a UTC time beside a time with no zone. Local stamps read as UTC once made live builds look hung.
# Refuses by default; GUARD_BUS_TZ_REFUSE=0 logs only.
export GUARD_BUS_TZ_LOG=$broot/tz.log
refuse "Z time beside a bare time" "claude-bus send lead lane-a 'build stuck since 08:53Z, checked 15:44'"
refuse "ISO Z stamp beside a bare time" "claude-bus send lead lane-a 'last line 2026-11-15T01:53:00Z, so stuck since 08:53'"
refuse "UTC word beside a bare time" "claude-bus send lead lane-a 'log says 01:53 UTC; now 08:53'"
refuse "a reply counts" "claude-bus reply lead lane-a $logged done 'since 01:53Z, checked 09:10'"
refuse "a dispatch counts" "claude-bus dispatch ops lane-a 'read the 01:53Z line, report at 09:30'"
refuse "the bash form counts" "bash ~/.claude/skills/claude-bus/claude-bus send lead lane-a 'since 01:53Z, checked 09:10'"
printf 'pod restarted 2026-11-15T01:53:00.123Z\nseen at 09:10\n' > "$broot/tz-note.md"
refuse "a send-path file counts" "claude-bus send-path lead lane-a $broot/tz-note.md 'see file'"
DBOX_LANE=lane-a feed "claude-bus send lead lane-a 'build stuck since 08:53Z, checked 15:44'"
check "the reason names both times" 1 "$(grep --count '08:53Z.*15:44' <<<"$err")"
off=$(python3 -I -c 'import time; z = time.strftime("%z"); print(z[:3] if z.endswith("00") else z[:3] + ":" + z[3:])')
check "the reason gives the fix with this host's offset" 1 "$(grep --count --fixed-strings "15:44$off" <<<"$err")"
allow "both times zoned (+07 and Z)" "claude-bus send lead lane-a '08:53+07 is 01:53Z'"
allow "ICT beside Z" "claude-bus send lead lane-a '08:53 ICT = 01:53Z'"
allow "ISO with offset beside Z" "claude-bus send lead lane-a '2026-11-15T08:53:00+07:00 = 2026-11-15T01:53:00Z'"
allow "+0700 beside Z" "claude-bus send lead lane-a '08:53 +0700 = 01:53Z'"
allow "only bare times" "claude-bus send lead lane-a '15:44 done, next at 16:00'"
allow "only a Z time" "claude-bus send lead lane-a 'pod restarted 01:53Z'"
allow "only a UTC-word time" "claude-bus send lead lane-a 'pod restarted 01:53 UTC'"
allow "the sender's lead stamp beside Z" "claude-bus send lead lane-a '15:44 lead: pod restarted 01:53Z'"
allow "a lane-first lead stamp beside Z" "claude-bus send lead lane-a 'ci 14:33 pod restarted 01:53Z'"
refuse "a lead stamp does not cover a later bare time" "claude-bus send lead lane-a '15:44 lead: restarted 01:53Z, seen 09:10'"
allow "a Z time in a non-bus command" "echo '08:53Z then 15:44' | claude-bus-format"
allow "a ratio or version is not a time" "claude-bus send lead lane-a 'at 01:53Z, ratio 3:1, v1.2:30'"
: > "$GUARD_BUS_TZ_LOG"
GUARD_BUS_TZ_REFUSE=0 allow "GUARD_BUS_TZ_REFUSE=0 logs only" "claude-bus send lead lane-a 'since 08:53Z, now 15:44'"
check "log-only writes a logged line" "logged" "$(cut --fields=3 "$GUARD_BUS_TZ_LOG")"
: > "$GUARD_BUS_TZ_LOG"
refuse "a refusal for the log case" "claude-bus send lead lane-a 'since 08:53Z, now 15:44'"
check "a refusal writes a refused line with both times" "refused 08:53Z,15:44" "$(cut --fields=3,4 --output-delimiter=' ' "$GUARD_BUS_TZ_LOG")"

# --- not in a sandbox, or not this hook's business ---
LANE= allow "no DBOX_LANE: a host shell may background" 'sleep 5 &'
LANE=own-session allow "a sandbox that is not a bus lane (the user's own session) may background" 'sleep 5 &'
LANE=own-session allow "and may drain anywhere" 'claude-bus drain audit >/dev/null'
LANE= allow "no DBOX_LANE: a host drain may go anywhere" 'claude-bus drain audit >/dev/null'
allow "empty command" ''
printf 'not json' | DBOX_LANE=lane-a python3 -I "$script" >/dev/null 2>&1; check "garbage stdin exits 0" 0 "$?"
jq --null-input '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:"x"}}' | DBOX_LANE=lane-a python3 -I "$script" >/dev/null 2>&1
check "a non-Bash tool is allowed" 0 "$?"
GUARD_ZSH_PATH=/nonexistent DBOX_LANE=lane-a feed 'sleep 5 &'
check "a missing tokenizer allows (a broken guard never blocks)" 0 "$rc"
DBOX_LANE=lane-a feed "sleep 5 & 'unterminated"
check "an unterminated quote never crashes (exit 0 or 2)" yes "$([ "$rc" = 0 ] || [ "$rc" = 2 ] && echo yes || echo "no:$rc")"

# --- rule 13: a message that hands out a fix for a base-branch red cites a red-owner stamp from the last 30 min
# saying OURS or RELEASE. Another team's red was once handed out as ours and fixed twice. ---
export GUARD_BUS_RED_OWNER_LOG=$broot/red-owner.log
mkdir --parents "$broot/red-owner"
ours=cafe110123456789abcdef0123456789abcdef01 theirs=dead0123456789abcdef0123456789abcdef0123 rel=beef0123456789abcdef0123456789abcdef01234
echo "$ours OURS #27704 author=me base=dev" > "$broot/red-owner/$ours"
echo "$theirs NOT-OURS #27704 author=someone base=dev" > "$broot/red-owner/$theirs"
echo "${rel:0:40} RELEASE #27698 author=someone base=release-2030-01-02" > "$broot/red-owner/${rel:0:40}"
stale=abad0123456789abcdef0123456789abcdef0123
echo "$stale OURS #1 author=me base=dev" > "$broot/red-owner/$stale"; touch --date '-31 minutes' "$broot/red-owner/$stale"
red() { GUARD_BUS_RED_OWNER_REFUSE=1 "$1" "$2" "$3"; }
f1330="13:30 good catch. It blocks our dev PRs, so it is ours (simple merge-blocker rule). Fix it: a small dev PR off the dev tip that keeps the guard goal."
red refuse "a fix for a dev red, no stamp" "claude-bus send tester lead '$f1330'"
red refuse "dispatch is a send too" "claude-bus dispatch tester lead '$f1330'"
red refuse "fix the open dev reds, in a send-path note" "claude-bus send-path fixer lead /nonexistent/brief.md 'fix the open dev red(s); list + our fix PR in 60 min'"
red refuse "fix them, red on clean dev" "claude-bus send fixer lead '02:59 These 2 would be red in the 07:00 cut: fix them. Confirm red on clean dev, find the breaking commit.'"
red refuse "open our smallest fix PR for a new dev red" "claude-bus send fixer lead 'on each new dev red you see, open our smallest fix PR to dev'"
red refuse "a cited sha whose stamp says NOT-OURS" "claude-bus send tester lead '$f1330 breaking commit ${theirs:0:11}'"
red refuse "a cited sha whose OURS stamp is 31 min old" "claude-bus send tester lead '$f1330 breaking commit ${stale:0:11}'"
red refuse "a cited sha with no stamp at all" "claude-bus send tester lead '$f1330 breaking commit 1234567890a'"
red refuse "dev failure plus fix it" "claude-bus send lane-a fixer 'dev failure in parser: fix it with a dev PR'"
red allow "a cited sha whose fresh stamp says OURS" "claude-bus send tester lead '$f1330 breaking commit ${ours:0:11}'"
echo "cafe115 OURS #27700 author=me base=dev" > "$broot/red-owner/cafe115"
red allow "a short-sha stamp matching a full sha in the message" "claude-bus send tester lead '$f1330 breaking commit cafe115abcdef0123456789abcdef0123456789'"
echo "facade1 OURS #27700 author=me base=dev" > "$broot/red-owner/facade1.new"
red refuse "a half-written .new stamp is no stamp" "claude-bus send tester lead '$f1330 breaking commit facade1'"
red allow "a short sha matching a RELEASE stamp" "claude-bus send tester lead '$f1330 breaking commit ${rel:0:12}'"
red allow "the fix goes on a release branch" "claude-bus send fixer lead 'dev red too, but fix it on release-2030-01-02 first, then back-port'"
red allow "a dev red stood down" "claude-bus send tester lead '14:58 If the fail is in your diff, fix it. If it is a dev red (not ours), do not fix it; wait for the owner fix.'"
red allow "a fix order with no dev red" "claude-bus send ci lead 'fix it: the jobs.yml typo on line 12'"
red allow "a dev red reported, nothing handed out" "claude-bus send ci tester 'new dev red from #27704 (parser), FYI only'"
red allow "a fix inside a question" "claude-bus send ci fixer 'do they still fail on dev 185423ec46e (did the merge fix them)? Which tests?'"
red refuse "a question elsewhere does not hide the order" "claude-bus send ci fixer 'Fix it: it is a dev red. Which commit?'"
red allow "a report to lead hands nothing out" "claude-bus send lead fixer 'ack: on each new dev red, if no fix PR is open, I open our smallest fix PR'"
red allow "a report to audit hands nothing out" "claude-bus send audit ci 'dev red on #27704; please fix it'"
red refuse "a polite question still hands it out" "claude-bus send tester lead 'Can you fix it? dev red from #123'"
red refuse "could you fix the dev red" "claude-bus send tester lead 'Could you fix the dev red when you have a minute?'"
red refuse "fix it now, ok?" "claude-bus send tester lead 'dev red. Fix it now, ok?'"
red refuse "a stand-down in another sentence covers nothing" "claude-bus send tester lead 'dev red on parser. Do not fix the docs. Fix it.'"
red refuse "master named but not as the target" "claude-bus send tester lead 'dev red: fix it, do not touch master'"
red refuse "a BOSS quote in another sentence does not excuse the order" "claude-bus send tester lead 'BOSS 14:50 spoke about reds. dev red on parser: fix it.'"
red refuse "a reply that hands a fix to a worker" "claude-bus reply tester lead $logged decision 'dev red on parser: fix it'"
red allow "a worker reply to lead is a report" "claude-bus reply lead tester $logged done 'dev red on parser: I can fix it'"
red allow "an upper-case sha matches its OURS stamp" "claude-bus send tester lead '$f1330 breaking commit $(tr a-f A-F <<<"${ours:0:11}")'"
future=fade0123456789abcdef0123456789abcdef0123
echo "$future OURS #1 author=me base=dev" > "$broot/red-owner/$future"; touch --date '+2 hours' "$broot/red-owner/$future"
red refuse "a stamp with a future mtime is no fresh stamp" "claude-bus send tester lead '$f1330 breaking commit ${future:0:11}'"
red refuse "an order with dev red in its own sentence, stand-down elsewhere" "claude-bus send tester lead 'FYI only for the docs. The dev red on parser: fix it.'"
red refuse "a state word does not excuse a polite ask" "claude-bus send tester lead 'Is it a dev red, and can you fix it?'"
red allow "the release branch named a sentence before the order" "claude-bus send fixer lead 'they are red on dev now. Start the fixes now, on a branch off release-2030-01-03. a_flaky_test is flaky: fix it only if it blocks.'"
red allow "a drain is not a message" "claude-bus drain lead"
red allow "BOSS quoted with a time: logged, sent" "claude-bus send fixer lead 'BOSS 06:33: fix the open dev red(s) this once'"
check "the BOSS-quoted order is logged, not refused" 1 "$(grep --count $'\tlane-a\tlogged\tto=fixer' "$broot/red-owner.log")"
allow "log-only by default: the 13:30 shape still sends" "claude-bus send tester lead '$f1330'"
check "the default send is logged" 1 "$(grep --count $'\tlane-a\tlogged\tto=tester,no-stamp' "$broot/red-owner.log")"
GUARD_BUS_RED_OWNER_REFUSE=1 DBOX_LANE=lane-a feed "claude-bus send tester lead '$f1330'"
check "the reason names red_owner.py" 1 "$(grep --count 'red_owner.py' <<<"$err")"
check "the reason quotes the BOSS rule" 1 "$(grep --count 'FYI only' <<<"$err")"
# --- rule 14: a message that states a policy fact the user corrected. The facts and the sentence rules live in
# the configured policy module (a stub here); these pin the wiring. ---
cat > "$broot/policy_claims.py" <<'PY'
import re
WRONG = re.compile(r"PR builds (?:run no|skip) integration|integration is off on PRs|test selection is ON", re.I)
QUOTED = re.compile(r'"[^"]*"')
def problems(body):
    for sentence in re.split(r"(?<=[.!?])\s+|\n", QUOTED.sub(" ", body)):
        if WRONG.search(sentence):
            yield "no-integration-on-prs", sentence, "integration runs on every PR; full suites never ran on base PRs"
PY
export GUARD_BUS_POLICY_LOG=$broot/policy.log
pol() { GUARD_BUS_POLICY_REFUSE=1 "$1" "$2" "$3"; }
w1313="13:13 PR builds run no integration, so the release rerun is the green proof for the 17 rows."
pol refuse "a wrong policy line to lead" "claude-bus send lead fixer '$w1313'"
pol refuse "a wrong line handed to a worker" "claude-bus dispatch ci lead 'integration is off on PRs, so skip that check'"
pol refuse "a wrong line in a send-path note" "claude-bus send-path ci lead /nonexistent/brief.md 'PR builds skip integration tests'"
pol refuse "selection said to be on" "claude-bus send ci lead 'test selection is ON for dev PRs'"
pol refuse "a reply that states it" "claude-bus reply lead fixer $logged done 'PR builds run no integration tests'"
pol allow "the right fact" "claude-bus send ci lead 'integration runs on every PR; full shards never ran on dev PRs'"
pol allow "a quoted wrong line in a correction" "claude-bus send ci lead 'My line \"PR builds run no integration tests\" was wrong.'"
pol allow "a drain is not a message" "claude-bus drain lead"
pol allow "a plain command that says the words" "echo 'PR builds run no integration tests'"
allow "log-only by default: the 13:13 shape still sends" "claude-bus send lead fixer '$w1313'"
check "the default send is logged with the rule id" 1 "$(grep --count $'\tlane-a\tlogged\tto=lead,no-integration-on-prs' "$broot/policy.log")"
check "the log keeps an 80-char excerpt of the sentence" 1 "$(grep --count $'	lane-a	logged	to=lead,no-integration-on-prs,s=13:13 PR builds run no integration so the release rerun is the green proof for t$' "$broot/policy.log")"
GUARD_BUS_POLICY_REFUSE=1 DBOX_LANE=lane-a feed "claude-bus send lead fixer '$w1313'"
check "the reason gives the right fact" 1 "$(grep --count 'integration runs on every PR' <<<"$err")"
check "the reason says the user corrected it" 1 "$(grep --count 'the user corrected' <<<"$err")"
GUARD_POLICY_CLAIMS_PATH=$broot/missing.py GUARD_BUS_POLICY_REFUSE=1 allow "a missing policy module never blocks a send" "claude-bus send lead fixer '$w1313'"
check "a missing policy module is logged as an error" 1 "$(grep --count 'error=' "$broot/policy.log")"
# --- rule 16: an INSTALL*.md sent by path must pass the install lint (an INSTALL that named only one copy of a
# file went out twice while the lint existed). The lint is a stub here. ---
il=$broot/il; mkdir --parents "$il/a" "$il/b"
touch "$il/a/guard-x.py" "$il/b/guard-x.py"
# The stub lint: exit 1 with no files table, or when a live copy listed in STUB_LIVE_COPIES is not named; else 0.
cat > "$broot/install-lint.py" <<'PY'
import os, sys
text = open(sys.argv[1]).read()
if "|" not in text:
    print("no files table")
    sys.exit(1)
missing = [p for p in os.environ.get("STUB_LIVE_COPIES", "").split() if p not in text]
for p in missing:
    print(f"live copy not named: {p}")
sys.exit(1 if missing else 0)
PY
export STUB_LIVE_COPIES="$il/a/guard-x.py $il/b/guard-x.py"
export GUARD_BUS_INSTALL_LINT=$broot/install-lint.py
printf '%s\n' "candidate: $il/a/guard-x.py, no table" > "$il/INSTALL.md"
printf '%s\n' "| $il/a/guard-x.py | guard-x.py | abc |" > "$il/INSTALL-one-copy.md"
printf '%s\n' "| $il/a/guard-x.py and $il/b/guard-x.py | guard-x.py | abc |" > "$il/INSTALL-both.md"
printf '%s\n' "a report with no table" > "$il/report.md"
refuse "an INSTALL.md with no files table" "claude-bus send-path lead lane-a $il/INSTALL.md 'install please'"
refuse "an INSTALL-*.md that leaves out a live copy" "claude-bus send-path lead lane-a $il/INSTALL-one-copy.md 'install please'"
DBOX_LANE=lane-a feed "claude-bus send-path lead lane-a $il/INSTALL-one-copy.md 'install please'"
check "the reason names the missing copy" 1 "$(grep --count --fixed-strings "$il/b/guard-x.py" <<<"$err")"
check "the reason names install-lint" 1 "$(grep --count 'install-lint' <<<"$err")"
allow "an INSTALL that names every copy" "claude-bus send-path lead lane-a $il/INSTALL-both.md 'install please'"
allow "a send-path of a file not named INSTALL" "claude-bus send-path lead lane-a $il/report.md 'see file'"
allow "a plain send that names an INSTALL.md" "claude-bus send lead lane-a 'see $il/INSTALL.md'"
GUARD_BUS_INSTALL_LINT=$broot/missing-lint.py allow "a missing install-lint never blocks a send" "claude-bus send-path lead lane-a $il/INSTALL.md 'install please'"
check "a missing install-lint is logged as an error" 1 "$(grep --count 'error=' "$broot/guard-bus-install.log" 2>/dev/null)"
GUARD_BUS_INSTALL_REFUSE=0 allow "GUARD_BUS_INSTALL_REFUSE=0 logs only" "claude-bus send-path lead lane-a $il/INSTALL.md 'install please'"
GUARD_BUS_INSTALL_LINT= GUARD_BUS_CONFIG=$broot/none.json allow "no lint configured: rule 16 is off" "claude-bus send-path lead lane-a $il/INSTALL.md 'install please'"
unset GUARD_BUS_INSTALL_LINT STUB_LIVE_COPIES
rows() { awk -F'\t' -v who="$1" 'NR > 1 && $2 == who' "$GUARD_BUS_ERRORS" 2>/dev/null | wc --lines; }
rm --force "$GUARD_BUS_ERRORS"
refuse "a refusal for the ledger case" 'sleep 5 &'
check "a refusal writes one errors.tsv row for the lane" 1 "$(rows lane-a)"
check "the row is a fixed label, not the command" "guard-bus refused: bare-ampersand" "$(whats)"
rm --force "$GUARD_BUS_ERRORS"
GUARD_BUS_RED_OWNER_REFUSE=1 refuse "a rule 13 refusal for the ledger case" "claude-bus send tester lead '$f1330'"
check "rule 13 rows carry their own label" "guard-bus refused: base-red-fix" "$(whats)"
rm --force "$GUARD_BUS_ERRORS"
GUARD_BUS_POLICY_REFUSE=1 refuse "a rule 14 refusal for the ledger case" "claude-bus send lead fixer '$w1313'"
check "rule 14 rows carry their own label" "guard-bus refused: policy-claim" "$(whats)"
rm --force "$GUARD_BUS_ERRORS"
allow "an allowed call for the ledger case" 'echo hello'
check "an allowed call writes no row" 0 "$(rows lane-a)"
GUARD_BUS_LOG_ERROR=$broot/missing-log-error.sh refuse "a broken ledger writer still refuses" 'sleep 5 &'
check "a broken writer is noted in hook-ledger-row.log" 1 "$(grep --count 'guard-bus' "$broot/hook-ledger-row.log" 2>/dev/null)"
s0=$(date +%s); GUARD_BUS_LOG_ERROR=$broot/hang-log-error.sh refuse "a hanging ledger writer still refuses" 'sleep 5 &'; s1=$(date +%s)
check "a hanging ledger writer costs under 4 s" yes "$([ $((s1 - s0)) -lt 4 ] && echo yes || echo no)"
check "the belt ledger stays empty (every row went to the seam)" 0 "$(cat "$LOG_ERROR_LEDGER" 2>/dev/null | wc --lines)"
# --- rule 17: a hand park from the coordinator must name the once-watch, or the lane keeps a 30-min Monitor ---
LANE=lead refuse "a hand park for quota" "claude-bus send lane-a lead '18:21+0700 PARK for quota: finish what you hold, then idle on bus watch only'"
LANE=lead refuse "a hand park now" "claude-bus send lane-a lead 'Day cap hit 18:30. Park now, not 21:00: bus watch stays on.'"
LANE=lead refuse "a hand PARKED until mail" "claude-bus send lane-a lead '[task] PARKED until 11-26 08:55 to save quota.'"
LANE=lead refuse "a dispatch parks too" "claude-bus dispatch lane-a lead 'park until 08:00'"
LANE=lead allow "a park that names the once-watch" "claude-bus send lane-a lead 'PARK for quota. Arm BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh lane-a with run_in_background.'"
LANE=lead allow "a stay-parked follow-up" "claude-bus send lane-a lead 'Stay parked until 13:00 +07.'"
LANE=lead allow "stays parked, about a PR" "claude-bus send fixer lead 'It stays parked until after the release.'"
LANE=lead allow "still parked, a follow-up" "claude-bus send lane-a lead 'Still parked until 13:00 +07.'"
LANE=lead allow "park as a noun" "claude-bus send ci lead 'under the park for #1097 nothing moves'"
LANE=lead allow "a word that only contains park" "claude-bus send lane-a lead 'unpark until noon is fine; the parking lot is for later'"
allow "a lane quoting a park mail to lead" "claude-bus send lead lane-a 'your 18:21 mail said PARK for quota'"
LANE=lead GUARD_BUS_PARK_REFUSE=0 allow "GUARD_BUS_PARK_REFUSE=0 turns rule 17 off" "claude-bus send lane-a lead 'Park now.'"
rm --force "$GUARD_BUS_ERRORS"
LANE=lead refuse "a rule 17 refusal for the ledger case" "claude-bus send lane-a lead 'Park now.'"
check "rule 17 rows carry their own label" "guard-bus refused: park-no-once-watch" "$(whats)"

# --- rule 18: a brief that asks for a build on this host ---
LANE=lead refuse "a rebuild locally on host" "claude-bus send fixer lead 'Rebuild locally on host and rerun the shard 5x.'"
LANE=lead refuse "a full suite locally" "claude-bus send olm lead 'Run the full suite locally with cargo test under 12G.'"
LANE=lead refuse "a dispatch" "claude-bus dispatch fixer lead 'cargo build locally, then report the timing'"
LANE=lead refuse "local build as a noun" "claude-bus send fixer lead 'Do a local build of core first, then compare.'"
LANE=lead refuse "a later sentence asks for it" "claude-bus send fixer lead 'Build 7 is green. Now rebuild it locally, no rush.'"
refuse "any lane, not only lead" "claude-bus send fixer lane-a 'can you build it locally for me?'"
LANE=lead allow "Jenkins, not locally" "claude-bus send fixer lead 'Rerun it on Jenkins, not locally.'"
LANE=lead allow "no local builds" "claude-bus send fixer lead 'No local builds; use the PR build on Jenkins.'"
LANE=lead allow "do not build locally" "claude-bus send fixer lead 'Do not cargo build locally.'"
LANE=lead allow "never rebuild locally" "claude-bus send fixer lead 'never rebuild locally, the node hit disk pressure'"
LANE=lead allow "quoting the bad brief" "claude-bus send audit lead 'my 19:24 mail said \"rebuild locally on host\" and was wrong'"
allow "passed locally is a report, not a build" "claude-bus send lead lane-a 'the unit tests passed locally'"
allow "built is past tense" "claude-bus send lead lane-a 'it was built locally by the hook test'"
allow "build and locally in different sentences" "claude-bus send lead lane-a 'Jenkins build 7 is green. Logs saved locally.'"
allow "not a bus message" "echo rebuild locally"
LANE=lead GUARD_BUS_LOCAL_BUILD_REFUSE=0 allow "GUARD_BUS_LOCAL_BUILD_REFUSE=0 turns rule 18 off" "claude-bus send fixer lead 'rebuild locally'"
DBOX_LANE=lead feed "claude-bus send fixer lead 'rebuild locally on host'"
check "rule 18 says no builds on this host" "1" "$(grep --count 'No builds on this host' <<<"$err")"
rm --force "$GUARD_BUS_ERRORS"
LANE=lead refuse "a rule 18 refusal for the ledger case" "claude-bus send fixer lead 'rebuild locally on host'"
check "rule 18 rows carry their own label" "guard-bus refused: local-build" "$(whats)"
# --- with no config file, only the always-on rules run ---
nocfg() { GUARD_BUS_CONFIG=$broot/none.json "$@"; }
nocfg refuse "no config: a bare & is still refused" 'sleep 5 &'
nocfg refuse "no config: a typed reply id is still refused" 'claude-bus reply lead audit 1793606078905682604-99 done "x"'
nocfg refuse "no config: a UTC time beside a bare one is still refused" "claude-bus send lead lane-a 'since 08:53Z, now 15:44'"
LANE=lead GUARD_BUS_WORKERS=$broot/workers.tsv nocfg refuse "no config but the env roster: a commented row is still refused" "claude-bus send iso lead 'x'"
GUARD_BUS_HOST_REFUSE=1 nocfg allow "no config: no protected host" "claude-bus send ops lead \"$reads\""
LANE=lead nocfg allow "no config: no coordinator, so no park rule" "claude-bus send lane-a lead 'Park now.'"
LANE=lead nocfg allow "no config: no local-build rule" "claude-bus send fixer lead 'rebuild locally on host'"
LANE=lead nocfg allow "no config: no merge-base rule" "claude-bus send ci lead 'merge dev into it'"
printf 'not json' > "$broot/bad.json"
GUARD_BUS_CONFIG=$broot/bad.json LANE=lead allow "a config that is not JSON: the configured rules are off" "claude-bus send lane-a lead 'Park now.'"
GUARD_BUS_CONFIG=$broot/bad.json refuse "a config that is not JSON: the always-on rules still run" 'sleep 5 &'
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
