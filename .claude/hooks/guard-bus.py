#!/usr/bin/env python3
"""guard-bus.py: PreToolUse hook for Bash. Inside a bus lane, refuses (or logs) shell and message shapes that standing
rules forbid. Each rule below once broke while it lived only in memory.

Always on (they need no project knowledge):
1. A bare `&` (background job). The harness cannot see or stop it, and its output is lost; use the Bash tool's
   run_in_background, or a tmux window for a host watcher. `&&`, `2>&1`, `>&2`, `&>file` and `|&` are not background.
2. `claude-bus drain` or `wait` with stdout sent to /dev/null: drain prints the mail it deletes (a drain to /dev/null
   once swallowed a task). `send >/dev/null` is fine (its stdout is only a hint) and so is `2>/dev/null`.
3. `log-error.sh` with stdout or stderr sent to /dev/null: its warning and its "logged (N total)" are the only sign a
   row landed (rows were once lost behind >/dev/null 2>&1 while the user was told they were logged).
4. `claude-bus reply` whose <id> is in no inbox or log under the bus root: the reply goes out with a wrong ref (typed
   id suffixes were the only misses among hundreds of hand-written ids). Ids quoted in a message body are not checked.
12. A send, dispatch, send-path, reply or forward that sets a UTC time (01:30Z, 2026-11-15T01:30:00Z, 01:30 UTC) beside
   a clock time with no zone (15:44, not 15:44+07 or 15:44 CET); a stamp in the first two words is the sender's own,
   local. A lane once read local stamps as UTC and called live builds hung for hours. Refuses by default;
   GUARD_BUS_TZ_REFUSE=0 logs only.

On when the config names what they need (see Config below). "Message" means a send, dispatch, send-path, reply or
forward; "the coordinator", "the user's inbox" and "the user's tag" come from the config.
5. [green] A send or reply that states a #PR green, mergeable or ready to merge as fact (not a condition, a lane or a
   test result; see GREEN_CLAIM) with no GREEN stamp for it under the stamp dir from the last 10 min. Log-only unless
   GUARD_BUS_GREEN_REFUSE=1.
6. [live_read] A send or reply that says MEASURED about a file of a configured repo with no @<sha> matching that
   repo's live-read stamp from the last 30 min (a stale worktree once became a security finding). Log-only unless
   GUARD_BUS_LIVE_READ_REFUSE=1.
7. [host] A message to a lane that runs host commands (not the user's inbox, not host.no_host_lanes) with a sentence
   naming a protected host and a command word, that cites no unexpired id the user OK'd for that host in the ok file.
   Log-only unless GUARD_BUS_HOST_REFUSE=1.
8. [cause] A message from a cause lane whose sentence names a CI build (PR-N #M, staging #M, build #M) and a cause word
   (timeout, killed, OOM, exit 137) not negated, or a state word (stuck, hung, not started, got the seat, requeued)
   negated or not, that cites no existing build-why report (a timeout claim was once relayed for a build CI had
   recorded as superseded). UNVERIFIED in the message logs instead. Log-only unless GUARD_BUS_CAUSE_REFUSE=1.
9. [coordinator + roster_file / user_tag] A message from the coordinator (not to the user's inbox) that orders a
   raise, re-route or revert on a number another roster lane claimed ("ci MEASURED", "per ops") with no source (that
   lane's message id or a file under reroute.source_dirs), or that changes course on a user line ("CHANGE per <tag>
   07:19") without quoting the user and naming the item. Log-only unless GUARD_BUS_REROUTE_REFUSE=1.
10. [due] A send, dispatch, send-path or forward whose text gives a due time ("by 13:30", "due 11-17 12:00") with no
   tracker `add` Bash call earlier in the turn (or in the same command). A reply, a past fact ("by 14:07:19", "done by
   13:30"), quoted text, and a tracker id printed earlier in the turn are exempt. Log-only unless
   GUARD_BUS_DUE_REFUSE=1.
11. [restart] A message that says a lane was restarted ("Restarted ... by <coordinator>", "restarted <lane>",
   "/restart") with no launcher call earlier in the turn (an in-app /restart once dropped a lane's launch flags for
   days). Log-only unless GUARD_BUS_RESTART_REFUSE=1.
13. [red_owner] A message that hands out a fix for a red on the base branch ("fix it" with "dev red", "red on dev",
   "blocks our dev PRs") and cites no sha with a red-owner stamp from the last 30 min saying OURS or RELEASE (another
   team's red was once fixed twice). A release target, a stand-down ("do not fix", "FYI only") and a quoted user line
   are let through; the user quote is logged. Log-only unless GUARD_BUS_RED_OWNER_REFUSE=1.
14. [policy] A message that states a policy fact the user corrected, per the policy module's problems(body). A missing
   or broken module is logged and never blocks a send. Log-only unless GUARD_BUS_POLICY_REFUSE=1.
15. [roster_file] A send, dispatch, send-path or forward to a name whose roster row is commented out ("#old-lane (dead
   since ...)") or missing, unless the name is in the off-roster list (the user's inbox, script inboxes). A commented
   row refuses by default (GUARD_BUS_ROSTER_REFUSE=0 logs only); a missing name is log-only unless
   GUARD_BUS_ROSTER_MISSING_REFUSE=1. No readable roster: allowed.
16. [install_lint] A send-path of a file named INSTALL*.md that the install lint refuses (exit 1). Refuses by default;
   GUARD_BUS_INSTALL_REFUSE=0 logs only. A missing or broken lint is logged and never blocks a send.
17. [coordinator] A send or dispatch from the coordinator that parks a lane (park now, park for, park(ed) until; not
   "stay(s) parked", "still parked", "the park") and does not name BUS_WATCH_ONCE, so the parked lane keeps a 30-min
   Monitor that wakes it for nothing. Refuses by default; GUARD_BUS_PARK_REFUSE=0 logs only.
18. [local_build] A send, dispatch or reply whose sentence pairs "locally"/"local build" with cargo/build/rebuild,
   outside quotes and with no negation in the 40 chars before either word, on a host where builds are not allowed.
   Refuses by default; GUARD_BUS_LOCAL_BUILD_REFUSE=0 logs only.
19. [merge_base] A send, dispatch or reply to a lane (not the user's inbox) whose sentence says "merge [origin/]<base>
   in" or "merge <base> into" ("merging" too), where the target after "into" is not itself a base (dev, main, master,
   release-*, the configured branch) or an exempt prefix. Quotes of the rule pass: text in quotes, a negation or a
   report of speech in the 40 chars before (never, don't, not, instead of, rather than; said, told, wrote, mistake),
   a forbidding word in the 40 chars after (is not, forbidden, wrong), or the rule's id in the sentence. Refuses by
   default; GUARD_BUS_MERGE_BASE_REFUSE=0 logs only.
Rules 10 and 11 read the last 4 MiB of the session transcript (transcript_path) for the turn's earlier Bash calls,
only when the message text already matches. With no readable transcript they log "no-transcript" and never refuse.
Each hit appends a line to <root>/guard-bus-<rule>.log (or GUARD_BUS_<RULE>_LOG); a bug in a rule logs an error and
never blocks a send.

Only in a bus lane: DBOX_LANE set AND registered on the bus (meta/<lane>.json under GUARD_BUS_ROOT, default
~/.cache/claude-bus). Host shells and the user's own sandboxed sessions (never `claude-bus init`) are not judged.
Tokenizing is guard-zsh.py's scan (GUARD_ZSH_PATH, default next to this file), so quotes, comments and heredoc bodies
never count. Exit 2 + stderr refuses; anything unexpected allows.

Config: a JSON file, GUARD_BUS_CONFIG (default <root>/guard-bus.json). Missing or unreadable: only the always-on rules
run. Every key is optional; a rule whose keys are absent does nothing.
  user_inbox        the user's bus inbox name (never a host lane; no report lane needs a fix handed to it)
  user_tag          how lanes cite the user in text: "per <tag>", "<tag> 07:19"
  coordinator       the lane that orders the others (rules 9, 11, 17; left out of rule 9's claimants)
  report_lanes      rule 13: messages to these hand nothing out (default: coordinator and user_inbox)
  item_id           regex of an item or approval id (default: a capital letter and 3-5 digits, or a bus message id)
  roster_file       TSV, lane name in column 1, "#name" for a commented-out lane (env GUARD_BUS_WORKERS wins)
  off_roster_file   one name per line, # comments (env GUARD_BUS_OFF_ROSTER wins); off_roster_names is used when it
                    cannot be read (default: user_inbox)
  green             {"stamp_dir": "<root>/pr-green", "hint": "<command that writes the stamp>"}
  live_read         {"repos": {"<repo>": "<regex naming it>"}, "stamp_dir": "<root>/live-read", "hint": "..."}
  host              {"names": ["bastion-01", "203.0.113.9"], "shell_ports": [22], "no_host_lanes": [...],
                     "ok_file": "<root>/host-ok.tsv", "hint": "..."}; ok_file rows are id, host (names[0]), time,
                     quote, scope, expires (YYYY-MM-DD HH:MM), tab-separated
  cause             {"lanes": [...], "report_dir": "build-why", "hint": "..."}
  reroute           {"source_dirs": ["~", "notes"]}: a file under one of these is a source
  due               {"tracker": "tracker.sh", "id": "\\bE\\d{1,6}\\b", "hint": "..."}
  restart           {"launchers": ["relaunch-lane.sh", ...], "hint": "..."}
  red_owner         {"base": "dev", "stamp_dir": "<root>/red-owner", "hint": "...", "rule": "<the user's rule>"}
  policy            {"module": "<path to a module with problems(body) -> [(rule, sentence, right fact)]>"}
                    (env GUARD_POLICY_CLAIMS_PATH wins)
  install_lint      {"script": "<python lint: exit 0 ok, 1 refused with reasons on stdout>", "hint": "..."}
                    (env GUARD_BUS_INSTALL_LINT wins)
  park              {"hint": "<how the coordinator parks a lane with a script>"}
  local_build       {"hint": "<where builds run instead>"}
  merge_base        {"branch": "dev", "rule": "<rule id that, cited, marks a quote>", "exempt": ["backport/"]}
Optional ledger: when GUARD_BUS_LOG_ERROR names a script, each refusal runs `script LANE process WHAT WHY` with
LOG_ERROR_LEDGER set to GUARD_BUS_ERRORS (when set).
"""
import importlib.util
import json
import glob
import os
import re
import sys
import time

ERRORS = os.environ.get("GUARD_BUS_ERRORS", "")
LOG_ERROR = os.environ.get("GUARD_BUS_LOG_ERROR", "")
SEPARATORS = {";", "|", "|&", "||", "&&", "\n", "(", ")", ";;"}
PREFIXES = {"env", "timeout", "nice", "nohup", "command", "exec", "time"}
BUS_NAMES = ("claude-bus", "claude-bus.sh")
SHELLS = ("bash", "sh", "zsh", "dash")
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
DEVNULL_STDOUT = re.compile(r"(?:1)?>(?:\|)?/dev/null$")
REDIRECT = re.compile(r"\d*>>?\|?(.*)")
MSG_ID = re.compile(r"[0-9-]+")   # what claude-bus's id_ok accepts
NEVER = re.compile(r"(?!)")
# Inboxes first: a drain moves a file from inbox to log, so this order cannot miss it mid-move. inbox/<user>/.posted
# holds messages a bridge already posted.
ID_HOMES = ("inbox/*", "inbox/*/*", "inbox/*/.*", "log/*")
READERS = {"grep", "rg", "cat", "head", "tail", "sed", "awk", "less", "wc", "diff", "cmp", "ls", "cp", "mv", "stat",
           "md5sum", "sha256sum", "file", "vim", "nvim", "chmod", "type", "which", "git"}
# Rule 5 counts only a whole-PR claim stated as fact. A bare "green" also names test checks, lanes, targets and
# conditions: most logged sends in a sample were those.
PASSED = r"(?:green|success|passed)"
CHECKS = r"(?:(?:final |required )?(?:checks|statuses|contexts|lanes) (?:are )?)?"
GREEN_CLAIM = re.compile(
    rf"\ball (?:\d+ )?{CHECKS}(?:final )?{PASSED}\b"
    rf"|\ball (?:\d+ )?(?:checks|statuses|lanes)\b[^.;]{{0,40}}\b{PASSED}\b"
    r"|\bgreen on all\b"
    rf"|\b(\d+)(?:/| of )\1 {CHECKS}{PASSED}\b"
    r"|\bready[ -](?:to|for(?: your)?)[ -]merge\b"
    r"|\bis mergeable\b"
    r"|(?:#\d{4,6}|PR[- ]\d{4,6}(?: #\d+)?):? (?:is |are |went |turned )?(?:now )?(?:green|mergeable)\b",
    re.IGNORECASE)
# A guard word in the claim's own comma clause makes it a condition, a target, a denial or a quote.
NOT_A_CLAIM = re.compile(
    r"\b(?:when|once|until|if|after|before|needs?|only|not|wait|by \d|target|expect|though|then|said|first|will|ll|minute|moment)\b",
    re.IGNORECASE)
# ", but" starts a new sentence: "#N green, but it still needs a rebase" is still a claim.
CLAIM_SENTENCE_END = re.compile(r"(?<=[.;!?])\s+|\n|,?\s+but\s+", re.IGNORECASE)
PR_REF = re.compile(r"(?:#|PR[- ])(\d{4,6})\b", re.IGNORECASE)
GREEN_STAMP_MAX_AGE_S = 10 * 60
# Log-only by default: a bug here must not block every lane's sends. GUARD_BUS_GREEN_REFUSE=1 turns refusing on.
GREEN_REFUSES = os.environ.get("GUARD_BUS_GREEN_REFUSE") == "1"
REPO_FILE = re.compile(r"\b[\w.-]+\.(?:json|ya?ml|groovy|sh|py|toml|tf)\b|\bJenkinsfile\b")
CITED_SHA = re.compile(r"@([0-9a-f]{7,40})\b")
LIVE_STAMP_MAX_AGE_S = 30 * 60
LIVE_READ_REFUSES = os.environ.get("GUARD_BUS_LIVE_READ_REFUSE") == "1"
# Rule 7: a command word in the same sentence is what turns a finding about the host into a request to act on it.
COMMAND_WORD = re.compile(r"\b(?:ssh|scp|rsync|sudo|systemctl|journalctl|nft|iptables|ufw|apt|apt-get|dpkg|reboot|"
                          r"shutdown|uname|uptime|cat|ls|ss|netstat|ps|df|kill|restart|install|run|execute|read|probe|"
                          r"check|grab|look|get|collect|pull|query|inspect|fetch|dump|tail|grep|head|lsof|docker|kubectl|"
                          r"curl|nc|ping|tcpdump|verify|test|find|free|top)\b", re.IGNORECASE)
# A newline after ":" or before a list item does not end the request ("on host:\n- uname -r").
SENTENCE_END = re.compile(r"(?<=[.!?;])\s+|(?<!:)\n(?![ \t]*(?:[-*]|\d+[.)])\s)")
# "host. Run uname there.": a next sentence that points back at the host joins the one before it.
THERE = re.compile(r"\b(?:there|on it|that host|that box|the same host)\b", re.IGNORECASE)
HOST_REFUSES = os.environ.get("GUARD_BUS_HOST_REFUSE") == "1"
CAUSE_WORD = re.compile(r"\b(?:time[ds]? ?out|timeouts?|killed|oom(?:killed|-killed)?|out of memory|sigkill|"
                        r"exit (?:code )?137|superseded|aborted|cancell?ed|stopped after \d+ ?min)\b",
                        re.IGNORECASE)
# A state read is a claim either way ("was not stuck", "is NOT hung"), so NEGATED does not excuse these words.
# The hyphen guards keep names like "stuck-pr-watch" out.
STATE_WORD = re.compile(r"(?<![\w-])(?:stuck|hung|not (?:yet )?started|got (?:the|a) seat|re-?queued?|"
                        r"waiting for (?:a |the )?seat)(?![\w-])", re.IGNORECASE)
# "timeout 200 bash ..." in a message is a command, not a cause.
TIMEOUT_COMMAND = re.compile(r"\btimeout\s+(?:--\S+\s+)*\d+[smh]?\s", re.IGNORECASE)
CI_BUILD = re.compile(r"\b(?:PR[- ]?\d+|staging|build|release[\w.-]{0,40}|checkpoint|hotfix)\s*#\d+", re.IGNORECASE)
# "no OOMKilled", "not timeouts", "0 OOM kills": a cause ruled out is not a cause claimed.
# Matched on the 40 characters before the cause word only: bounded, so a 64 KiB sentence cannot stall the hook.
NEGATED = re.compile(r"(?:\b(?:no|not|zero|without|never|nor|any)|(?<![\w.])0)\b[^.;]{0,25}$", re.IGNORECASE)
CAUSE_SENTENCE_END = re.compile(r"(?<=[.!?;])\s+|\n")
# A sender who must relay before a report exists says so: the claim is logged, never refused.
UNVERIFIED = re.compile(r"\bUNVERIFIED\b")
CAUSE_REFUSES = os.environ.get("GUARD_BUS_CAUSE_REFUSE") == "1"
# Rule 9. "rollback" (a noun) is not an order; "roll back" is.
ORDER = re.compile(r"\b(?:raise|bump|increase|re-?route|redirect|revert|roll back)\b", re.IGNORECASE)
# "NOT a baseline bump" forbids the order, "a margin bump needs the review" asks about it. Matched on the 30
# characters before the order word, inside its sentence.
ORDER_HELD = re.compile(r"\b(?:no|not|never|without|needs?|if|whether|would|could|may|might|don'?t|do not)\b[^.;?]{0,25}$",
                        re.IGNORECASE)
# A lane name alone is often a plain word; a claim is attributed: "ci MEASURED", "per ops", "fixer says".
CLAIM_BY = (r"(?:\b(?:per|from|by)\s+(?P<a>{0})\b|(?<![\w-])(?P<b>{0})(?:'s)?\s+(?:MEASURED|INFERRED|says|said|reports?|"
            r"reported|found|measured|saw|shows?|confirmed|corrected)\b)")
SOURCE_ID = re.compile(r"\b\d{19}-\d+\b")
CHANGE = re.compile(r"\b(?:CHANGE|change of plan|instead|re-?route|redirect|switch(?:es|ed)? to|reverse|override)\b")
# Quotes open after a non-word character, so the apostrophes in "don't ... it's" are no quote.
USER_QUOTE = re.compile(r"(?<!\w)\"[^\"]{8,}\"|(?<!\w)'[^']{8,}'(?!\w)")
ITEM_ID_DEFAULT = r"\b[A-Z]\d{3,5}\b|\b\d{19}-\d+\b"
ORDER_HELD_AFTER = re.compile(r"^[^.;?]{0,20}\b(?:needs?|would|could|might|may|is not|isn'?t)\b", re.IGNORECASE)
REROUTE_REFUSES = os.environ.get("GUARD_BUS_REROUTE_REFUSE") == "1"
# Rules 10 and 11. A turn begins at the newest user record that is neither a tool result nor isMeta; api-request-blob
# records repeat older calls, so only user and assistant records count. The tail bound keeps a 100 MB transcript cheap;
# an add further back than that in one turn is missed, which only adds a log row.
TURN_TAIL_BYTES = 4 << 20
# Seconds mean a time already passed ("drained by 14:07:19").
DUE_AT = re.compile(r"\b(?:by|due)[:=]?\s+~?(?:(?:\d{4}-)?\d\d-\d\d\s+|(?:today|tomorrow|tonight|mon|tue|wed|thu|fri|"
                    r"sat|sun)\w*\s+)?(\d{1,2}:\d\d)(?![:\d])", re.IGNORECASE)
DONE_BEFORE = re.compile(r"\bdone\s*$", re.IGNORECASE)
# Bounded spans, so a 64 KiB body of quote marks stays linear. A '>' line is a quoted mail.
QUOTED = re.compile(r"(?<!\w)\"[^\"\n]{0,2000}\"|“[^”\n]{0,2000}”|`[^`\n]{0,2000}`|(?<!\w)'[^'\n]{0,2000}'(?!\w)"
                    r"|^[ \t]*>.*$", re.MULTILINE)
DUE_REFUSES = os.environ.get("GUARD_BUS_DUE_REFUSE") == "1"
SLASH_RESTART = r"(?<![\w./~-])/restart(?![\w-])"
# "restarted ci-agent-1" is a host, and "restarted 10:30" would match a numeric meta name.
RESTARTED_LANE = r"\brestarted\s+(?:the\s+)?(?:{0})(?![\w:.-])"
RESTART_REFUSES = os.environ.get("GUARD_BUS_RESTART_REFUSE") == "1"
# rule 12: a UTC stamp next to a clock time that names no zone
CLOCK = r"(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?"
DATED = r"(?:\d{4}-)?\d\d-\d\d[T ]"
UTC_TIME = re.compile(rf"(?<![\w:.])(?:{DATED})?{CLOCK}(?:Z|\s?UTC)(?![\w:])")
ZONED_TIME = re.compile(rf"(?<![\w:.])(?:{DATED})?{CLOCK}\s?(?:[+-]\d\d(?::?\d\d)?|[A-Z]{{1,4}}T|GMT[+-]?\d*)(?![\w:])")
BARE_TIME = re.compile(rf"(?<![\w:.+-])(?:{DATED})?{CLOCK}(?![\w:.])")
# The sender's own stamp in the first two words ("15:44 lead: ...", "ci 14:33 ...") is local by convention.
LEAD_TIME = re.compile(rf"^\s*(?:[\w-]+\s+)?{CLOCK}(?![\w:.])")
TZ_REFUSES = os.environ.get("GUARD_BUS_TZ_REFUSE") != "0"
# Rule 13.
# The release word must say where the fix goes: "do not touch master" is no target. It counts anywhere in the
# message: a brief once named the branch ("off release-2026-11-19") one sentence before "fix it".
RELEASE_TARGET = re.compile(r"\b(?:on|off|to|into|onto|for|in)\s+(?:the\s+)?(?:release[- ](?:20\d\d-\d\d-\d\d|branch|fix|PR)|"
                            r"master|hotfix)\b", re.IGNORECASE)
STOOD_DOWN = re.compile(r"\b(?:don'?t|do not|never|no need to) fix\b|\bFYI only\b", re.IGNORECASE)
# Known hole, accepted: any cited 7+ hex word that prefixes a fresh OURS stamp passes, even an unrelated one.
# Each order is judged in its own sentence: a stand-down, release target or user quote elsewhere does not cover it.
RED_SENTENCE_END = re.compile(r"(?<=[.!?;])\s+|\n")
# A question about state ("did the merge fix them?") hands nothing out; a polite one ("can you fix it?") does.
STATE_QUESTION = re.compile(r"\b(?:did|does|do|has|have|had|was|were|is|are|whether)\b", re.IGNORECASE)
POLITE = re.compile(r"\b(?:can|could|would|will|pls|please)\b", re.IGNORECASE)
SHA_WORD = re.compile(r"\b[0-9a-f]{7,40}\b", re.IGNORECASE)
# At most this many cited shas are tried: a 64 KiB send-path file of hex words must not stall the hook.
RED_OWNER_MAX_CITED = 20
RED_OWNER_MAX_AGE_S = 30 * 60
RED_OWNER_OK = ("OURS", "RELEASE")
RED_OWNER_REFUSES = os.environ.get("GUARD_BUS_RED_OWNER_REFUSE") == "1"
POLICY_REFUSES = os.environ.get("GUARD_BUS_POLICY_REFUSE") == "1"
# "#name" right at the start of a tab row is a commented-out lane; "# worker" (a header) and "# ..." notes have a space.
COMMENTED_ROW = re.compile(r"#([A-Za-z][\w-]*)(?:[ (]|$)")
ROSTER_REFUSES = os.environ.get("GUARD_BUS_ROSTER_REFUSE") != "0"
ROSTER_MISSING_REFUSES = os.environ.get("GUARD_BUS_ROSTER_MISSING_REFUSE") == "1"
INSTALL_REFUSES = os.environ.get("GUARD_BUS_INSTALL_REFUSE") != "0"
INSTALL_NAME = re.compile(r"INSTALL[\w.-]*\.md")
# Rule 17. "stay parked" follow-ups are left alone: the lane already got the first park mail.
# One lookbehind per phrase: re needs each to be fixed-width. "stays parked until" (a PR), "still parked until" (a
# follow-up) and "under the park for #N" (a noun) were the false hits in a replay.
PARK_MAIL = re.compile(r"(?<!stay )(?<!stays )(?<!still )(?<!the )\bpark(?:ed)?\s+(?:now|for|until)\b", re.IGNORECASE)
PARK_REFUSES = os.environ.get("GUARD_BUS_PARK_REFUSE") != "0"
# rule 18: a bus brief that asks for a build on a host where builds are not allowed.
LOCAL_BUILD = re.compile(r"\blocally\b|\blocal (?:re-?)?builds?\b", re.IGNORECASE)
BUILD_WORD = re.compile(r"\b(?:cargo|re-?build(?:s|ing)?|build(?:s|ing)?)\b", re.IGNORECASE)
LOCAL_NEGATED = re.compile(r"\b(?:no|not|never|without|nor|don'?t|do not|instead of)\b", re.IGNORECASE)
LOCAL_BUILD_REFUSES = os.environ.get("GUARD_BUS_LOCAL_BUILD_REFUSE") != "0"
# rule 19: a bus brief that tells a lane to merge the base into its PR branch. The target after "into" must not be a
# base ("merge dev into release-x" is base into base) or an exempt branch.
MERGE_BASE_NEGATED = re.compile(r"\b(?:no|not|never|nor|don'?t|do not|instead of|rather than|avoid|without"
                                r"|said|told|asked|wrote|error|mistake)\b", re.IGNORECASE)
MERGE_BASE_FORBIDDEN = re.compile(r"\b(?:(?:is|are|was) not|isn'?t|forbidden|not allowed|banned|wrong|mistake)\b",
                                  re.IGNORECASE)
MERGE_BASE_REFUSES = os.environ.get("GUARD_BUS_MERGE_BASE_REFUSE") != "0"


def load_config(root):
    try:
        with open(os.environ.get("GUARD_BUS_CONFIG") or os.path.join(root, "guard-bus.json")) as f:
            config = json.load(f)
    except (OSError, ValueError):
        return {}
    return config if isinstance(config, dict) else {}


def section(config, name):
    value = config.get(name)
    return value if isinstance(value, dict) else None


def names_pattern(names):
    return "|".join(map(re.escape, names)) or "(?!)"


def user_inbox(config):
    return config.get("user_inbox") or None


def user_tag_patterns(config):
    """(a cite of a user line, a user time quote), or NEVER for both with no user_tag."""
    tag = config.get("user_tag")
    if not tag:
        return NEVER, NEVER
    t = re.escape(tag)
    return re.compile(rf"\b{t}(?:'s)?\s+\d\d:\d\d\b|\bper {t}\b"), re.compile(rf"\b{t} \d{{1,2}}:\d\d\b")


def item_id(config):
    return re.compile(config.get("item_id") or ITEM_ID_DEFAULT)


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def text(tok):
    return tok if isinstance(tok, str) else tok.text


def is_word(tok):
    return not isinstance(tok, str)


def background_at(tokens, i):
    """tokens[i] is "&": background unless it is part of a redirect (2>&1, >&2, &>f). (`|&` comes as one token.)"""
    prev = tokens[i - 1] if i > 0 else None
    nxt = tokens[i + 1] if i + 1 < len(tokens) else None
    if prev is not None and is_word(prev) and text(prev).endswith(">"):
        return False
    if nxt is not None and is_word(nxt) and text(nxt).startswith(">"):
        return False
    return True


def split_commands(tokens):
    """Lists of words, one per simple command; a background & ends a command too."""
    out, cur = [], []
    for i, tok in enumerate(tokens):
        if tok in SEPARATORS or (tok == "&" and background_at(tokens, i)):
            out.append(cur)
            cur = []
        else:
            cur.append(tok)
    out.append(cur)
    return [c for c in out if c]


def stdout_to_devnull(cmd):
    for i, tok in enumerate(cmd):
        t = text(tok)
        if not is_word(tok):
            continue   # &>/dev/null comes as "&" then the word >/dev/null, which the next match catches
        if DEVNULL_STDOUT.match(t):
            return True
        if t in (">", "1>", ">|") and i + 1 < len(cmd) and text(cmd[i + 1]) == "/dev/null":
            return True
    return False


def any_to_devnull(cmd):
    """Any fd, append or clobber, attached or spaced, any spelling of the path (>>, /dev//null once got by)."""
    for i, tok in enumerate(cmd):
        if not is_word(tok):
            continue
        m = REDIRECT.fullmatch(text(tok))
        if not m:
            continue
        target = m.group(1)
        if not target and i + 1 < len(cmd) and is_word(cmd[i + 1]):
            target = text(cmd[i + 1])
        if target.startswith("/") and os.path.normpath(target) == "/dev/null":
            return True
    return False


def runs_log_error(cmd):
    """log-error.sh anywhere in the command, unless a reader runs first. A prefix list missed timeout 10, nice -n 5,
    sudo, if and !; a reader list is shorter and fails towards refusing."""
    words = [text(t) for t in cmd if is_word(t) and not REDIRECT.fullmatch(text(t))]
    if not any(os.path.basename(w) == "log-error.sh" for w in words):
        return False
    first = next((w for w in words if not ASSIGNMENT.match(w)), "")
    return os.path.basename(first) not in READERS and words[:2] != ["command", "-v"]


def bus_args(cmd):
    """The words after claude-bus (verb first), or []."""
    words = [text(t) for t in cmd if is_word(t)]
    i = 0
    while i < len(words) and (ASSIGNMENT.match(words[i]) or words[i] in PREFIXES):
        i += 1
    # "bash <path>/claude-bus send ..." is the bus too; the test below still needs claude-bus next.
    # "bash -c '...'" stays unread: the bus words are one quoted word whose basename is never claude-bus.
    if i < len(words) and os.path.basename(words[i]) in SHELLS:
        i += 1
        while i < len(words) and words[i].startswith("-"):
            i += 1
    if i + 1 < len(words) and os.path.basename(words[i]) in BUS_NAMES:
        return words[i + 1:]
    return []


def bus_verb(cmd):
    args = bus_args(cmd)
    return args[0] if args else None


def missing_reply_ref(cmd, root):
    """reply <orch> <from> <id> ...: the <id> if it is a literal id with no message file, else None."""
    args = bus_args(cmd)
    if args[:1] != ["reply"] or len(args) < 4 or not MSG_ID.fullmatch(args[3]):
        return None
    ref = args[3]
    if any(glob.glob(os.path.join(root, home, glob.escape(ref) + ".*")) for home in ID_HOMES):
        return None
    return ref


def message_text(cmd):
    """The words of a send or reply after the verb, joined; '' for any other command."""
    args = bus_args(cmd)
    return " ".join(args[1:]) if args[:1] in (["send"], ["reply"]) else ""


def clause_at(sentence, start, end):
    """The comma-separated part of the sentence that holds sentence[start:end]."""
    left = sentence.rfind(",", 0, start) + 1
    right = sentence.find(",", end)
    return sentence[left:right if right >= 0 else len(sentence)]


def claimed_green_prs(body):
    """PR numbers a whole-PR green or ready claim stated as fact is about.

    The claim is about the PRs in its own comma clause ("#A green, #B running" blames only A), else in its sentence,
    else in the whole message ("It is now: 7 of 7 green"). A claim clause that is a question is no claim; a question in
    a later clause ("#A green, merge?") keeps it.
    """
    prs = set()
    for sentence in CLAIM_SENTENCE_END.split(body):
        for claim in GREEN_CLAIM.finditer(sentence):
            clause = clause_at(sentence, claim.start(), claim.end())
            if not clause.rstrip().endswith("?") and not NOT_A_CLAIM.search(clause):
                prs.update(PR_REF.findall(clause) or PR_REF.findall(sentence) or PR_REF.findall(body))
    return sorted(prs)


def unstamped_green_prs(cmd, root, now, green):
    """send/reply text that calls a #PR green with no GREEN stamp for it in the last 10 min."""
    stamp_dir = green.get("stamp_dir") or os.path.join(root, "pr-green")
    missing = []
    for pr in claimed_green_prs(message_text(cmd)):
        stamps = glob.glob(os.path.join(stamp_dir, "*-" + pr))
        if not any(now - stamp_mtime(s) < GREEN_STAMP_MAX_AGE_S for s in stamps):
            missing.append(pr)
    return missing


def stamp_mtime(path):
    """A stamp that cannot be read is no stamp. A raise here would end check() early and skip the later rules."""
    try:
        return os.path.getmtime(path)
    except OSError:
        return float("-inf")


def unread_live_repos(cmd, root, now, live):
    """send/reply text that says MEASURED about a configured repo's file without an @<sha> matching a live-read stamp
    from the last 30 min for that repo."""
    body = message_text(cmd)
    if "MEASURED" not in body or not REPO_FILE.search(body):
        return []
    cited = CITED_SHA.findall(body)
    stamp_dir = live.get("stamp_dir") or os.path.join(root, "live-read")
    missing = []
    for repo, named in (live.get("repos") or {}).items():
        if not re.search(named, body):
            continue
        stamp = os.path.join(stamp_dir, repo)
        content = ""
        if now - stamp_mtime(stamp) < LIVE_STAMP_MAX_AGE_S:
            try:
                with open(stamp) as f:
                    content = f.read().strip()
            except OSError:
                pass  # an unreadable stamp is no stamp
        if not (content and any(content.startswith(sha) for sha in cited)):
            missing.append(repo)
    return missing


def bus_message(cmd):
    """(recipient, text) of a send, dispatch, send-path, reply or forward; (None, "") for anything else."""
    args = bus_args(cmd)
    while len(args) >= 3 and args[1] in ("--ref", "--relay-of"):   # claude-bus takes these right after the verb
        args = args[:1] + args[3:]
    verb = args[0] if args else None
    if verb == "send-path" and len(args) >= 4:   # the request may sit in the file, not the note
        try:
            with open(os.path.expanduser(args[3]), errors="replace") as f:
                head = f.read(65536)
        except OSError:
            head = ""
        return args[1], head + "\n" + " ".join(args[4:])
    if verb in ("send", "dispatch") and len(args) >= 3:
        return args[1], " ".join(args[3:])
    if verb == "reply" and len(args) >= 2:
        return args[1], " ".join(args[5:])
    if verb == "forward" and len(args) >= 4:
        return args[3], " ".join(args[4:])
    return None, ""


def unlinted_install(cmd, script):
    """The lint's lines for a send-path of an INSTALL*.md it refuses; [] otherwise. Raises when the lint cannot run."""
    args = bus_args(cmd)
    while len(args) >= 3 and args[1] in ("--ref", "--relay-of"):
        args = args[:1] + args[3:]
    if len(args) < 4 or args[0] != "send-path":
        return []
    path = os.path.expanduser(args[3])
    if not INSTALL_NAME.fullmatch(os.path.basename(path)) or not os.path.isfile(path):
        return []
    import subprocess  # here, not at the top: this module loads on every Bash call
    r = subprocess.run(["python3", "-I", "-B", script, path], capture_output=True, text=True, timeout=5,
                       stdin=subprocess.DEVNULL)
    if r.returncode == 0:
        return []
    if r.returncode != 1:
        raise RuntimeError(f"install-lint rc {r.returncode}")
    return r.stdout.splitlines() or ["install-lint rc 1"]


def unguided_park(cmd, lane, coordinator):
    """The recipient of a coordinator send or dispatch that parks a lane without naming BUS_WATCH_ONCE; else None."""
    if not coordinator or lane != coordinator or bus_verb(cmd) not in ("send", "dispatch"):
        return None
    to, body = bus_message(cmd)
    return to if PARK_MAIL.search(body) and "BUS_WATCH_ONCE" not in body else None


def host_patterns(host):
    """(the host named, a phrase about the host that runs nothing on it) from the host config."""
    names = [str(n) for n in host.get("names") or []]
    ports = [int(p) for p in host.get("shell_ports") or [22]]
    hosts = names_pattern(names)
    port_flags = [rf"-p\s*{p}\b" for p in ports if p != 22]
    named = re.compile("|".join([hosts] + port_flags), re.IGNORECASE)
    # These do not run a shell on the host: traffic to one of its service ports (not a shell port), a probe from
    # another machine to it, and the host as an ssh hop.
    shells = "|".join(str(p) for p in sorted(set(ports) | {22}))
    not_on_host = re.compile(rf"(?:{hosts}):(?!(?:{shells})\b)\d+"
                             rf"|\bfrom\s+(?!{hosts})[\w.-]+\s+to\s+(?:{hosts})"
                             rf"|(?:-J\s*|ProxyJump[= ]\s*)\S*(?:{hosts})\S*", re.IGNORECASE)
    return named, not_on_host


def host_ok_ids(host, root, now):
    """Ids in the ok file (id, host, time, quote, scope, expires as YYYY-MM-DD HH:MM) for the host, unexpired."""
    path = os.environ.get("GUARD_BUS_HOST_OK") or host.get("ok_file") or os.path.join(root, "host-ok.tsv")
    canonical = str((host.get("names") or [""])[0])
    try:
        with open(path) as f:
            rows = [line.split("\t") for line in f.read().splitlines()]
    except (OSError, ValueError):   # ValueError: a ledger that is not UTF-8
        return set()
    ok = set()
    for row in rows:
        if len(row) < 6 or row[1].strip() != canonical:
            continue
        try:
            expires = time.mktime(time.strptime(row[5].strip(), "%Y-%m-%d %H:%M"))
        except ValueError:
            continue
        if now < expires:
            ok.add(row[0].strip())
    return ok


def host_request(cmd, root, now, host, config):
    """For a message asking a lane to run commands on the host with no ok'd id: [to=<lane>, <cited ids or no-id>]."""
    to, body = bus_message(cmd)
    skip = set(host.get("no_host_lanes") or []) | {user_inbox(config)}
    named, not_on_host = host_patterns(host)
    if not to or to in skip or not named.search(body):
        return []
    parts = [not_on_host.sub(" ", part) for part in SENTENCE_END.split(body)]
    windows = parts + [a + " " + b for a, b in zip(parts, parts[1:]) if THERE.search(b)]
    if not any(named.search(w) and COMMAND_WORD.search(w) for w in windows):
        return []
    cited = set(item_id(config).findall(body))
    if cited & host_ok_ids(host, root, now):
        return []
    return [f"to={to}"] + (sorted(cited) or ["no-id"])


def local_build_brief(cmd):
    """The first sentence of a send, dispatch or reply that asks for a build on this host ("locally" or "local build"
    with cargo/build/rebuild), outside quotes, with no negation in the 40 chars before either word; '' when none."""
    if bus_verb(cmd) not in ("send", "dispatch", "reply"):
        return ""
    _, body = bus_message(cmd)
    for sentence in CAUSE_SENTENCE_END.split(QUOTED.sub(" ", body)):
        local, build = LOCAL_BUILD.search(sentence), BUILD_WORD.search(sentence)
        if not (local and build):
            continue
        if not any(LOCAL_NEGATED.search(sentence[max(0, m.start() - 40):m.start()]) for m in (local, build)):
            return sentence.strip()[:120]
    return ""


def base_merge_brief(cmd, merge, config):
    """The first sentence of a send, dispatch or reply to a lane that tells it to merge the base branch into a branch,
    outside quotes, not negated before, not called wrong after, not citing the rule; '' when none."""
    if bus_verb(cmd) not in ("send", "dispatch", "reply"):
        return ""
    to, body = bus_message(cmd)
    if to == user_inbox(config):
        return ""
    branch = re.escape(merge.get("branch") or "dev")
    bases = rf"(?:[\w.-]+/)?(?:{branch}|dev|main|master|release-[\w.-]+)\b"
    exempt = "".join(f"|{re.escape(p)}" for p in merge.get("exempt") or [])
    pattern = re.compile(rf"\bmerg(?:e|ing)\s+(?:the\s+)?(?:latest\s+)?(?:[\w.-]+/)?{branch}\s+(?:branch\s+)?(?:back\s+)?"
                         rf"(?:into\b(?!\s+(?:the\s+)?(?:{bases}{exempt}))|in\b)", re.IGNORECASE)
    rule = merge.get("rule")
    for sentence in CAUSE_SENTENCE_END.split(QUOTED.sub(" ", body)):
        if rule and re.search(rf"\b{re.escape(rule)}\b", sentence):
            continue
        for m in pattern.finditer(sentence):
            if not (MERGE_BASE_NEGATED.search(sentence[max(0, m.start() - 40):m.start()])
                    or MERGE_BASE_FORBIDDEN.search(sentence[m.end():m.end() + 40])):
                return sentence.strip()[:120]
    return ""


def uncited_cause(cmd, lane, cause):
    """The build named by a cause lane's message that gives it a cause or a state with no build-why report cited;
    '' when there is none."""
    if lane not in (cause.get("lanes") or []):
        return ""
    _, body = bus_message(cmd)
    report = re.compile(rf"[^\s'\"`()]{{0,200}}/{re.escape(cause.get('report_dir') or 'build-why')}/[\w.@%-]{{1,160}}\.txt")
    if any(os.path.isfile(os.path.expanduser(os.path.expandvars(p))) for p in report.findall(body)):
        return ""
    build = None   # "PR-1 #2 went red. Shards 2+4 timed out.": the build named just before still counts
    for sentence in CAUSE_SENTENCE_END.split(TIMEOUT_COMMAND.sub(" ", body)):
        named = CI_BUILD.search(sentence)
        build = named.group(0) if named else build
        if not build:
            continue
        if STATE_WORD.search(sentence):
            return build
        for word in CAUSE_WORD.finditer(sentence):
            if not NEGATED.search(sentence[max(0, word.start() - 40):word.start()]):
                return build
    return ""


def roster_path(config):
    return os.environ.get("GUARD_BUS_WORKERS") or config.get("roster_file")


def roster(config):
    """Lane names from the roster, the coordinator left out; [] when it cannot be read."""
    path = roster_path(config)
    if not path:
        return []
    try:
        with open(os.path.expanduser(path)) as f:
            names = [line.split("\t")[0].strip() for line in f if line.strip()]
    except OSError:
        return []
    return [n for n in names if n and n != config.get("coordinator") and re.fullmatch(r"[\w-]+", n)]


def off_roster_targets(config):
    """Names from the off-roster file, one per line, # comments; the configured list when it cannot be read."""
    try:
        with open(os.path.expanduser(os.environ.get("GUARD_BUS_OFF_ROSTER") or config.get("off_roster_file") or "")) as f:
            return {line.split("#", 1)[0].strip() for line in f} - {""}
    except (OSError, ValueError):
        return set(config.get("off_roster_names") or [user_inbox(config)]) - {None}


def roster_rows(config):
    """(live names, commented names) from the roster; None when it cannot be read."""
    path = roster_path(config)
    if not path:
        return None
    try:
        with open(os.path.expanduser(path)) as f:
            first = [line.split("\t")[0].strip() for line in f if "\t" in line]
    except (OSError, ValueError):
        return None
    live = {n for n in first if n and not n.startswith("#")}
    commented = {m.group(1) for m in map(COMMENTED_ROW.match, first) if m}
    return live, commented - live


def off_roster_target(cmd, config):
    """[to=<lane>, commented|missing] for a send to a name with no live roster row; [] otherwise."""
    if bus_verb(cmd) == "reply":   # a reply goes to whoever wrote, which the roster does not decide
        return []
    to, _ = bus_message(cmd)
    if not to or not re.fullmatch(r"[\w.-]+", to):   # $p and the like are not names
        return []
    rows = roster_rows(config)
    if rows is None or to in rows[0]:
        return []
    if to in rows[1]:   # a commented row is refused even when listed: restore the row instead
        return [f"to={to}", "commented"]
    return [] if to in off_roster_targets(config) else [f"to={to}", "missing"]


def source_file_pattern(config):
    dirs = (section(config, "reroute") or {}).get("source_dirs") or ["~"]
    alts = "|".join("~" if d == "~" else rf"\b{re.escape(d)}" for d in dirs)
    return re.compile(rf"(?:{alts})/[\w./@-]+\.(?:md|txt|tsv|log|json)\b")


def unsourced_order(cmd, lane, root, config):
    """Tags for a coordinator order on another lane's unsourced claim (relay:<lane>) or an unquoted user change
    (user-change)."""
    coordinator = config.get("coordinator")
    if not coordinator or lane != coordinator:
        return []
    to, body = bus_message(cmd)
    if not to or to == user_inbox(config):
        return []
    tags = []
    names = roster(config)
    ordered = any(not ORDER_HELD.search(body[max(0, m.start() - 30):m.start()])
                  and not ORDER_HELD_AFTER.search(body[m.end():m.end() + 30]) for m in ORDER.finditer(body))
    # A message id counts only when it is on the bus: a typed one checks nothing.
    sourced = source_file_pattern(config).search(body) or any(
        glob.glob(os.path.join(root, home, glob.escape(i) + ".*")) for i in SOURCE_ID.findall(body) for home in ID_HOMES)
    if names and ordered and re.search(r"\d", body) and not sourced:
        claim_by = re.compile(CLAIM_BY.format("|".join(map(re.escape, names))), re.IGNORECASE)
        by = sorted({x for m in claim_by.finditer(body) for x in m.groups() if x and x != to})
        if by:
            tags.append("relay:" + "+".join(by))
    user_cite, _ = user_tag_patterns(config)
    cites_user = any(user_cite.search(s) and CHANGE.search(s) for s in CAUSE_SENTENCE_END.split(body))
    if cites_user and not (USER_QUOTE.search(body) and item_id(config).search(body)):
        tags.append("user-change")
    return tags


def result_text(content):
    if isinstance(content, str):
        return content
    return " ".join(i.get("text", "") for i in content if isinstance(i, dict)) if isinstance(content, list) else ""


def turn_bash_calls(path):
    """[(command, output)] of the Bash calls in this turn so far, oldest first; None when the transcript tail has no
    JSON record (no path, unreadable, or not JSON)."""
    if not path:
        return None
    try:
        with open(path, "rb") as f:
            size = f.seek(0, os.SEEK_END)
            f.seek(max(0, size - TURN_TAIL_BYTES))
            data = f.read()
    except OSError:
        return None
    lines = data.split(b"\n")[1 if size > TURN_TAIL_BYTES else 0:]   # a cut first line is not a record
    uses, results, parsed = [], {}, 0
    for raw in reversed(lines):
        if b'"user"' not in raw and b'"tool_use"' not in raw:
            continue
        try:
            rec = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(rec, dict):
            continue
        parsed += 1
        content = (rec.get("message") or {}).get("content")
        items = [i for i in content if isinstance(i, dict)] if isinstance(content, list) else []
        if rec.get("type") == "user" and not rec.get("isMeta"):
            tool_results = [i for i in items if i.get("type") == "tool_result"]
            if not tool_results:
                break
            for i in tool_results:
                results[i.get("tool_use_id")] = result_text(i.get("content"))
        elif rec.get("type") == "assistant":
            uses += [(i.get("id"), (i.get("input") or {}).get("command") or "") for i in reversed(items)
                     if i.get("type") == "tool_use" and i.get("name") == "Bash"]
    if not parsed:
        return None
    return [(cmd, results.get(uid, "")) for uid, cmd in reversed(uses) if isinstance(cmd, str)]


def timed_ask(cmd, command, calls, due_config):
    """[to=<lane>, due=<HH:MM>(, no-transcript)] for a timed ask with no tracker add earlier in the turn, else []."""
    if bus_verb(cmd) == "reply":
        return []
    to, body = bus_message(cmd)
    if not to:
        return []
    tracker = re.escape(due_config["tracker"])
    tracker_add = re.compile(rf"{tracker}['\"]?\s+add\b")
    unquoted = QUOTED.sub(" ", body)
    due = next((m for m in DUE_AT.finditer(unquoted)
                if not DONE_BEFORE.search(unquoted[max(0, m.start() - 12):m.start()])), None)
    if not due or tracker_add.search(command):
        return []
    tags = [f"to={to}", f"due={due.group(1)}"]
    turn = calls()
    if turn is None:
        return tags + ["no-transcript"]
    if any(tracker_add.search(c) for c, _ in turn):
        return []
    ids = re.compile(due_config.get("id") or r"\bE\d{1,6}\b")
    printed = {i for c, out in turn if re.search(rf"{tracker}\b", c) for i in ids.findall(out)}
    if printed & set(ids.findall(body)):
        return []
    return tags


def bus_lanes(root):
    return [os.path.basename(p)[:-5] for p in glob.glob(os.path.join(root, "meta", "*.json"))
            if re.fullmatch(r"[A-Za-z][\w-]*", os.path.basename(p)[:-5])]


def unlaunched_restart(cmd, command, root, calls, restart, config):
    """[to=<lane>(, no-transcript)] for a message saying a lane was restarted with no launcher call in the turn."""
    to, body = bus_message(cmd)
    if not to:
        return []
    coordinator = config.get("coordinator")
    said_re = SLASH_RESTART + (rf"|\brestarted\b[^;\n]{{0,60}}?\bby {re.escape(coordinator)}\b" if coordinator else "")
    launcher = re.compile(rf"(?<![\w-])(?:{names_pattern(restart.get('launchers') or [])})(?![\w-])")
    unquoted = QUOTED.sub(" ", body)
    lanes = bus_lanes(root)
    said = re.search(said_re, unquoted, re.IGNORECASE) or (
        lanes and re.search(RESTARTED_LANE.format("|".join(map(re.escape, lanes))), unquoted, re.IGNORECASE))
    if not said or launcher.search(command):
        return []
    turn = calls()
    if turn is None:
        return [f"to={to}", "no-transcript"]
    if any(launcher.search(c) for c, _ in turn):
        return []
    return [f"to={to}"]


def owned_red_stamp(body, stamps, now):
    """True when a sha in the message has a red-owner stamp younger than 30 min that says OURS or RELEASE."""
    try:
        names = [n for n in os.listdir(stamps) if SHA_WORD.fullmatch(n)]
    except OSError:
        return False
    cited = {c.lower() for c in SHA_WORD.findall(body)[:RED_OWNER_MAX_CITED]}
    # Either may be the short one: the stamp is named by the sha the checker was given.
    for name in (n for n in names if any(n.startswith(c) or c.startswith(n) for c in cited)):
        path = os.path.join(stamps, name)
        if 0 <= now - stamp_mtime(path) < RED_OWNER_MAX_AGE_S:   # a future mtime is no fresh stamp
            try:
                with open(path) as f:
                    words = f.read(400).split()
            except OSError:
                continue  # an unreadable stamp is no stamp
            if len(words) >= 2 and words[1] in RED_OWNER_OK:
                return True
    return False


def red_patterns(base):
    b = re.escape(base)
    fix_order = re.compile(rf"\bfix (?:it|them|this|that|both|these|those|the [\w ()]{{0,25}}?(?:reds?|failures?)(?:\(s\))?)\b"
                           rf"|\b(?:open|write|make|send) (?:our |a |an |the )?(?:small(?:est)? |quick |one-line )?"
                           rf"(?:{b} )?fix(?: PR)?\b|\ba small(?:est)? (?:{b} )?PR\b", re.IGNORECASE)
    base_red = re.compile(rf"\b{b}[- ](?:reds?|fail\w*|break\w*|regression)\b|\bred on (?:clean |the )?{b}\b"
                          rf"|\bfails? on (?:clean |the )?{b}\b|\bblocks? our (?:{b} )?PRs\b", re.IGNORECASE)
    return fix_order, base_red


def base_red_fix(cmd, root, now, red, config):
    """[to=<lane>, why] when the message hands out a fix for a base-branch red with no OURS/RELEASE stamp cited."""
    to, body = bus_message(cmd)
    coordinator, inbox = config.get("coordinator"), user_inbox(config)
    report_lanes = {x.lower() for x in (config.get("report_lanes") or [coordinator, inbox]) if x}
    fix_order, base_red = red_patterns(red.get("base") or "dev")
    if not to or to.lower() in report_lanes or not base_red.search(body) or RELEASE_TARGET.search(body):
        return []
    sentences = RED_SENTENCE_END.split(body)
    # "If it is in your diff, fix it. If it is a dev red, do not fix it.": a red named only where it is stood down
    # gives the other sentences' orders no red context.
    live_red = any(base_red.search(x) and not STOOD_DOWN.search(x) for x in sentences)
    orders = [sentence for sentence in sentences if live_red or base_red.search(sentence)
              for order in fix_order.finditer(sentence) if not excused_order(sentence, order.start())]
    if not orders or owned_red_stamp(body, red.get("stamp_dir") or os.path.join(root, "red-owner"), now):
        return []
    _, user_quoted = user_tag_patterns(config)
    return ["to=" + to, "user-quoted" if all(user_quoted.search(o) for o in orders) else "no-stamp"]


def policy_claims(cmd, path):
    """[(rule id, right fact)] for each sentence of the message that states a policy fact the user corrected."""
    to, body = bus_message(cmd)
    if not to:
        return []
    spec = importlib.util.spec_from_file_location("policy_claims", path)
    if not spec or not spec.loader:
        raise ImportError(path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    hits, first = {}, ""
    for rule, sentence, fact in module.problems(body):
        hits.setdefault(rule, fact)
        first = first or sentence
    if not hits:
        return []
    # The sentence, cut and flattened, so the log-only phase can judge each hit.
    excerpt = "s=" + re.sub(r"[\t\n,]+\s*", " ", first)[:80]
    return [("to=" + to, "")] + list(hits.items()) + [(excerpt, "")]


def excused_order(sentence, at):
    """The order's own sentence stands it down or only asks about state."""
    if STOOD_DOWN.search(sentence):
        return True
    before = sentence[:at]
    return sentence.rstrip().endswith("?") and bool(STATE_QUESTION.search(before)) and not POLITE.search(before)


def mixed_zones(cmd):
    """[utc time, bare time] when a message sets a UTC time beside a clock time that names no zone; [] otherwise."""
    _, body = bus_message(cmd)
    utc = UTC_TIME.search(body)
    if not utc:
        return []
    bare = BARE_TIME.search(LEAD_TIME.sub(" ", ZONED_TIME.sub(" ", UTC_TIME.sub(" ", body)), count=1))
    return [utc.group(0), bare.group(0)] if bare else []


def local_offset():
    """This host's UTC offset as +HH, or +HH:MM when it has minutes."""
    z = time.strftime("%z")
    return z[:3] if z.endswith("00") else f"{z[:3]}:{z[3:]}"


def log_hit(root, rule, refused, lane, items):
    """One line per hit in <root>/guard-bus-<rule>.log (or GUARD_BUS_<RULE>_LOG)."""
    env = "GUARD_BUS_" + rule.upper().replace("-", "_") + "_LOG"
    try:
        with open(os.environ.get(env) or os.path.join(root, f"guard-bus-{rule}.log"), "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\t{lane}\t{'refused' if refused else 'logged'}\t"
                    f"{','.join(items)}\n")
    except OSError:
        pass  # the log only counts; it must never block a send


def hint(conf, default=""):
    value = (conf or {}).get("hint")
    return f" {value}" if value else default


def check(command, lane, tok, root, transcript_path=None, config=None):
    config = config or {}
    turn = []

    def calls():
        """The turn's Bash calls, read once and only when a rule needs them."""
        if not turn:
            turn.append(turn_bash_calls(transcript_path))
        return turn[0]

    tokens = tok.scan(command)
    for i, t in enumerate(tokens):
        if t == "&" and background_at(tokens, i):
            return (f"Refused by guard-bus: a bare `&` starts a background job in the {lane} sandbox that the harness cannot "
                    f"see, stop or read. Run it with the Bash tool's run_in_background instead (one tracked job, its output "
                    f"kept), or start a host watcher in its own tmux window: tmux new-window -d -t <session> -n <name> "
                    f"'<command> > <log> 2>&1'.")
    green, live, host = section(config, "green"), section(config, "live_read"), section(config, "host")
    cause, due, restart = section(config, "cause"), section(config, "due"), section(config, "restart")
    red, merge, local_build = section(config, "red_owner"), section(config, "merge_base"), section(config, "local_build")
    policy_path = os.environ.get("GUARD_POLICY_CLAIMS_PATH") or (section(config, "policy") or {}).get("module")
    lint = section(config, "install_lint") or {}
    lint_script = os.environ.get("GUARD_BUS_INSTALL_LINT") or lint.get("script")
    coordinator = config.get("coordinator")
    for cmd in split_commands(tokens):
        verb = bus_verb(cmd)
        if verb in ("drain", "wait") and stdout_to_devnull(cmd):
            return (f"Refused by guard-bus: `claude-bus {verb}` with stdout to /dev/null throws away the mail it prints "
                    f"(drain deletes what it shows, so a task can be lost this way). Let it print, or send it to a file "
                    f"you read: claude-bus {verb} <me> > <file> 2>&1. Stderr (2>/dev/null) is only hints and is fine.")
        if runs_log_error(cmd) and any_to_devnull(cmd):
            return ("Refused by guard-bus: log-error.sh with output to /dev/null hides whether the row landed (rows have "
                    "been lost this way while the user was told they were logged). Let it print its 'logged (N total)' "
                    "line and any category warning.")
        ref = missing_reply_ref(cmd, root)
        if ref:
            return (f"Refused by guard-bus: reply id {ref} is not in any inbox or log under {root}, so it was "
                    f"probably typed (replies have gone out with a typed id suffix). Copy the id from the "
                    f"'===== <id> [kind] from <peer>' line of your drain output.")
        try:
            tags = off_roster_target(cmd, config)
        except Exception as e:  # noqa: BLE001  a bug in rule 15 must not block a send
            log_hit(root, "roster", False, lane, ["error=" + type(e).__name__])
            tags = []
        if tags:
            refuses = ROSTER_MISSING_REFUSES if tags[1] == "missing" else ROSTER_REFUSES
            log_hit(root, "roster", refuses, lane, tags)
            if refuses:
                to = tags[0][3:]
                why = "its row is commented out" if tags[1] == "commented" else "it has no row"
                return (f"Refused by guard-bus: this sends to {to}, and {why} in {roster_path(config)}, so no live "
                        f"lane reads that mail (asks once went to a lane whose row said it was dead). If you "
                        f"relaunched it, restore its row first. If the name is a typo, use the roster name. If it is a "
                        f"script inbox, add it to the off-roster list"
                        f"{' (' + config['off_roster_file'] + ')' if config.get('off_roster_file') else ''}.")
        if lint_script:
            try:
                lines = unlinted_install(cmd, lint_script)
            except Exception as e:  # noqa: BLE001  a missing or broken lint must not block a send
                log_hit(root, "install", False, lane, ["error=" + type(e).__name__])
                lines = []
            if lines:
                log_hit(root, "install", INSTALL_REFUSES, lane, ["to=" + bus_message(cmd)[0], "missing=" + str(len(lines))])
                if INSTALL_REFUSES:
                    return ("Refused by guard-bus: this sends an INSTALL that install-lint refuses (an INSTALL that "
                            "named only one copy of a file has gone out twice). " + " ".join(lines[:5]) + " Name every "
                            f"live copy in the files table, then run python3 -I -B {lint_script} <INSTALL.md> until it "
                            f"exits 0.{hint(lint)}")
        try:
            parked = unguided_park(cmd, lane, coordinator)
        except Exception as e:  # noqa: BLE001  a bug in rule 17 must not block a send
            log_hit(root, "park", False, lane, ["error=" + type(e).__name__])
            parked = None
        if parked:
            log_hit(root, "park", PARK_REFUSES, lane, ["to=" + parked])
            if PARK_REFUSES:
                return (f"Refused by guard-bus: this parks {parked} by hand and does not tell it to use the once-watch "
                        f"(hand parks that kept the 30-min Monitor cost dozens of idle re-arm turns). Add: arm "
                        f"BUS_WATCH_ONCE=1 bash ~/.claude/skills/claude-bus/bus-watch.sh {parked} with run_in_background, "
                        f"re-arm after each drain.{hint(section(config, 'park'))}")
        if local_build is not None:
            try:
                local = local_build_brief(cmd)
            except Exception as e:  # noqa: BLE001  a bug in rule 18 must not block a send
                log_hit(root, "local-build", False, lane, ["error=" + type(e).__name__])
                local = ""
            if local:
                log_hit(root, "local-build", LOCAL_BUILD_REFUSES, lane, [])
                if LOCAL_BUILD_REFUSES:
                    return (f"Refused by guard-bus: this briefs a build on this host (\"{local}\"). No builds on this "
                            f"host (local builds have exhausted its memory and disk).{hint(local_build)} If the "
                            f"sentence forbids it, say so before the word: 'not locally', 'no local build'.")
        if merge is not None:
            try:
                merged = base_merge_brief(cmd, merge, config)
            except Exception as e:  # noqa: BLE001  a bug in rule 19 must not block a send
                log_hit(root, "merge-base", False, lane, ["error=" + type(e).__name__])
                merged = ""
            if merged:
                log_hit(root, "merge-base", MERGE_BASE_REFUSES, lane, ["to=" + (bus_message(cmd)[0] or "")])
                if MERGE_BASE_REFUSES:
                    branch = merge.get("branch") or "dev"
                    return (f"Refused by guard-bus: this orders a merge of the base into a branch (\"{merged}\"). Never "
                            f"merge {branch} into a PR, rebase. Write: git fetch origin && git rebase origin/<base>, then "
                            f"git push --force-with-lease origin <branch>. If you are quoting the mistake, put it in "
                            f"quotes or say 'never merge {branch} into'.")
        if green is not None:
            prs = unstamped_green_prs(cmd, root, time.time(), green)
            if prs:
                log_hit(root, "green", GREEN_REFUSES, lane, prs)
                if GREEN_REFUSES:
                    return (f"Refused by guard-bus: this calls #{', #'.join(prs)} green with no GREEN stamp in the last "
                            f"10 min (a checks list can read green before every required check has posted)."
                            f"{hint(green, ' Run your green checker first.')}")
        if live is not None:
            repos = unread_live_repos(cmd, root, time.time(), live)
            if repos:
                log_hit(root, "live-read", LIVE_READ_REFUSES, lane, repos)
                if LIVE_READ_REFUSES:
                    return (f"Refused by guard-bus: this says MEASURED about a {', '.join(repos)} file with no @<sha> "
                            f"from a live read in the last 30 min (a stale worktree once became a security finding)."
                            f"{hint(live, ' Read the file at the live head and cite its @sha.')}")
        if host is not None:
            try:
                asked = host_request(cmd, root, time.time(), host, config)
            except Exception:  # noqa: BLE001  a bug in rule 7 must not skip the rules for later commands
                asked = []
            if asked:
                log_hit(root, "host", HOST_REFUSES, lane, asked)
                if HOST_REFUSES:
                    name = (host.get("names") or ["the host"])[0]
                    ok_file = os.environ.get("GUARD_BUS_HOST_OK") or host.get("ok_file") or os.path.join(root, "host-ok.tsv")
                    return (f"Refused by guard-bus: this asks {asked[0][3:]} to run commands on {name} (the user "
                            f"names every command run there) and cites no unexpired {name} id in {ok_file} (cited: "
                            f"{', '.join(asked[1:])}). If you need the commands, get the user's OK, add it to that "
                            f"file, then cite the id.{hint(host)} If this is a report, or a hop (-J) or a port probe "
                            f"from another host, word it so no command word sits in the sentence that names {name}.")
        if cause is not None:
            try:
                claim = uncited_cause(cmd, lane, cause)
            except Exception:  # noqa: BLE001  a bug in rule 8 must not block a send
                claim = ""
            if claim:
                unverified = bool(UNVERIFIED.search(bus_message(cmd)[1]))
                log_hit(root, "cause", CAUSE_REFUSES and not unverified, lane, [claim])
                if CAUSE_REFUSES and not unverified:
                    return (f"Refused by guard-bus: this gives {claim} a cause (timeout, killed, OOM, aborted, "
                            f"superseded) or a state with no build-why report cited (a timeout claim was once relayed "
                            f"for a build CI had recorded as superseded).{hint(cause)} Put the report's path in the "
                            f"message. If it cannot wait, write UNVERIFIED in the message: it is logged and sent.")
        try:
            tags = unsourced_order(cmd, lane, root, config)
        except Exception:  # noqa: BLE001  a bug in rule 9 must not block a send
            tags = []
        if tags:
            unverified = bool(UNVERIFIED.search(bus_message(cmd)[1]))
            log_hit(root, "reroute", REROUTE_REFUSES and not unverified, lane, ["to=" + bus_message(cmd)[0]] + tags)
            if REROUTE_REFUSES and not unverified:
                said = [f"a number {t[6:]} claimed, with no message id or file of theirs" for t in tags if t != "user-change"]
                said += ["a line of the user's, without quoting it or naming the item"] * ("user-change" in tags)
                return (f"Refused by guard-bus: this tells {bus_message(cmd)[0]} to change course on "
                        f"{' and on '.join(said)} (a limit was once raised on a lane's word when the real cause was "
                        f"different, and lanes were re-routed on a misread user line). Cite the lane's message id or "
                        f"the file it wrote; for the user, quote their words and name the item. If it cannot wait, "
                        f"write UNVERIFIED in the message: it is logged and sent.")
        if due is not None and due.get("tracker"):
            try:
                tags = timed_ask(cmd, command, calls, due)
            except Exception as e:  # noqa: BLE001  a bug in rule 10 must not block a send
                log_hit(root, "due", False, lane, ["error=" + type(e).__name__])
                tags = []
            if tags:
                refuses = DUE_REFUSES and "no-transcript" not in tags
                log_hit(root, "due", refuses, lane, tags)
                if refuses:
                    return (f"Refused by guard-bus: this gives {tags[0][3:]} a due time ({tags[1][4:]}) with no "
                            f"{due['tracker']} add earlier in this turn (timed asks with no tracker row were never "
                            f"chased). Add the row first and put the id it prints in the message.{hint(due)} A new due "
                            f"on an existing row: name its id from {due['tracker']} output in this turn.")
        if restart is not None and restart.get("launchers"):
            try:
                tags = unlaunched_restart(cmd, command, root, calls, restart, config)
            except Exception as e:  # noqa: BLE001  a bug in rule 11 must not block a send
                log_hit(root, "restart", False, lane, ["error=" + type(e).__name__])
                tags = []
            if tags:
                refuses = RESTART_REFUSES and "no-transcript" not in tags
                log_hit(root, "restart", refuses, lane, tags)
                if refuses:
                    return (f"Refused by guard-bus: this says a lane was restarted, with no "
                            f"{', '.join(restart['launchers'])} call in this turn (an in-app /restart once dropped a "
                            f"lane's launch flags for days). Relaunch through the launcher, then send.{hint(restart)}")
        try:
            pair = mixed_zones(cmd)
        except Exception as e:  # noqa: BLE001  a bug in rule 12 must not block a send
            log_hit(root, "tz", False, lane, ["error=" + type(e).__name__])
            pair = []
        if pair:
            log_hit(root, "tz", TZ_REFUSES, lane, pair)
            if TZ_REFUSES:
                return (f"Refused by guard-bus: this mixes a UTC time ({pair[0]}) with a time that names no zone "
                        f"({pair[1]}) (local stamps read as UTC once made live builds look hung for hours). Put the "
                        f"zone on every time: {pair[1]}{local_offset()} or {pair[1]}Z, or turn the UTC one into local time.")
        if red is not None:
            try:
                tags = base_red_fix(cmd, root, time.time(), red, config)
            except Exception as e:  # noqa: BLE001  a bug in rule 13 must not block a send
                log_hit(root, "red-owner", False, lane, ["error=" + type(e).__name__])
                tags = []
            if tags:
                refuses = RED_OWNER_REFUSES and "user-quoted" not in tags
                log_hit(root, "red-owner", refuses, lane, tags)
                if refuses:
                    rule = f" ({red['rule']})" if red.get("rule") else ""
                    return (f"Refused by guard-bus: this hands out a fix for a {red.get('base') or 'dev'} red with no "
                            f"red-owner stamp saying the breaking change is ours{rule}.{hint(red)} Put the sha in the "
                            f"message when the stamp says OURS or RELEASE. Otherwise send it as FYI only: wait for the "
                            f"owner's fix, then cherry-pick it.")
        if policy_path:
            try:
                hits = policy_claims(cmd, policy_path)
            except Exception as e:  # noqa: BLE001  a missing or broken policy module must not block a send
                log_hit(root, "policy", False, lane, ["error=" + type(e).__name__])
                hits = []
            if hits:
                log_hit(root, "policy", POLICY_REFUSES, lane, [tag for tag, _ in hits])
                if POLICY_REFUSES:
                    facts = "; ".join(fact for _, fact in hits if fact)
                    return ("Refused by guard-bus: this states a policy fact the user corrected. "
                            f"The right fact: {facts}. Rewrite the line, or quote the wrong one in \"...\" if you are "
                            "correcting it.")
    return None


def rule_label(reason):
    """A fixed label per rule: the reason quotes the command, which may hold a secret, and a fixed text keeps a ledger
    writer's dedupe stable."""
    for start, label in RULE_LABELS:
        if reason.startswith(start):
            return label
    return "other"


def ledger_row(lane, reason):
    """One row through the GUARD_BUS_LOG_ERROR script, so refusals are counted without a lane having to log them.
    Never raises: a refusal must still refuse."""
    import subprocess  # here, not at the top: this module loads on every Bash call
    env = {**os.environ, "LOG_ERROR_LEDGER": ERRORS} if ERRORS else None
    try:
        r = subprocess.run(["bash", LOG_ERROR, lane, "process", f"guard-bus refused: {rule_label(reason)}",
                            "caught by the guard-bus hook"],
                           capture_output=True, timeout=2, stdin=subprocess.DEVNULL, env=env)
        note = "" if r.returncode in (0, 3) else f"rc={r.returncode}"  # 3: the writer's dedupe skipped the row
    except Exception as e:
        note = type(e).__name__
    if note:
        try:
            with open(os.path.join(os.path.dirname(ERRORS or LOG_ERROR), "hook-ledger-row.log"), "a") as f:
                f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')}\tguard-bus\t{lane}\t{note}\n")
        except OSError:
            pass


RULE_LABELS = [
    ("a bare `&`", "bare-ampersand"), ("`claude-bus ", "bus-output-devnull"),
    ("log-error.sh with output", "log-error-devnull"), ("reply id ", "unknown-reply-id"), ("this calls #", "pr-claim"),
    ("this says MEASURED about", "measured-unit"), ("this asks ", "ask"), ("this gives ", "gives"),
    ("this tells ", "tells"), ("this says a lane was restarted", "restart-claim"),
    ("this mixes a UTC time", "tz-mix"),
    ("this hands out a fix for a ", "base-red-fix"),
    ("this states a policy fact", "policy-claim"),
    ("this sends to ", "off-roster-target"),
    ("this sends an INSTALL", "install-lint"),
    ("this parks ", "park-no-once-watch"),
    ("this briefs a build on this host", "local-build"),
    ("this orders a merge of the base", "base-merge"),
]


def main():
    lane = os.environ.get("DBOX_LANE", "")
    root = os.environ.get("GUARD_BUS_ROOT") or os.path.expanduser("~/.cache/claude-bus")
    if not lane or not os.path.isfile(os.path.join(root, "meta", lane + ".json")):
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or not any(k in command for k in ("&", "null", "claude-bus")):   # /dev//null too
        return 0
    # any error below falls to the catch-all: allow
    reason = check(command, lane, load_tokenizer(), root, payload.get("transcript_path"), load_config(root))
    if reason:
        if LOG_ERROR:
            ledger_row(lane, reason.removeprefix("Refused by guard-bus: "))
        sys.stderr.write(reason + "\n")
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
