#!/usr/bin/env python3
"""promise-hook.py: Claude Code Stop hook for the lead lane's session. Keeps promises and the user's decisions on a board.

Why: a lead agent said "I'll close the runners issue once the fix PR is up" and forgot until the user asked. A private
promises list plus a re-printed reminder was brittle, so promises live on a board (a task-board CLI whose own sweeps do
the follow-up). This hook only notices when the board was skipped, and files the item itself. No gh, no lists, no
polling.

On Stop, two checks over "this turn" (the transcript from the last real user message to the end):
  promise-board  the lead's last reply holds a first-person CONDITIONAL promise ("I'll X once/when/after Y") and no
                 `<board> new|set` command ran this turn. Each promise sentence, at most CAP, is filed on the board
                 (blocked, group auto-filed), then "+N more". A PR named in the condition clause (not the action)
                 adds a gh_pr probe to the item.
  decision-board the user's last message holds a decision phrase and the turn left no durable record (a
                 `<board> new|set` command, or a Write/Edit of a file under /memory/). At most one line.
Not promises: questions, quoted text, code blocks, other people's "will", "if" hypotheticals, sentences under 5 words,
sentences with a clock deadline (deadline-hook.py owns those), sentences with no condition.

Never fails the session: a hook error goes to stderr and the exit code is 0. A transcript that cannot be read means the
turn cannot be checked, so the hook stays silent. Besides the board, it writes only its append-only log.

Config (env); the hook does nothing unless both of the first two are set:
  PROMISE_HOOK_LEAD   the lane name of the lead session (DBOX_LANE); settings.json is shared by every session.
  PROMISE_BOARD       the board CLI, run as argv (no shell): `new <text> --state blocked --owner <lead> --by promise-hook`
                      must print the new item id (A123 or N123); `set <id> key=value ...` sets fields.
  PROMISE_BOARD_NAME  the command word that counts as a board write in a Bash call (default: PROMISE_BOARD's basename).
  PROMISE_ITEMS       the board's items.jsonl, read to skip a sentence filed in the last DEDUPE_HOURS. Unset: no check.
  PROMISE_REPOS       "owner/repo" names, space or comma separated: a bare "repo#N" in a condition probes that repo.
  PROMISE_HOOK_LOG    the log (default ~/.cache/claude-bus/promise-hook.log).
  PROMISE_BOARD_TIMEOUT, PROMISE_TIME_BUDGET  seconds per board call (5) and per Stop (8).
  PROMISE_SHOW=1      print the lines as a systemMessage (debugging, tests); silent otherwise.
"""
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import traceback

CAP = 3
MIN_WORDS = 5
CLIP = 100

LEAD = os.environ.get("PROMISE_HOOK_LEAD", "")
BOARD = os.environ.get("PROMISE_BOARD", "")
BOARD_NAME = os.environ.get("PROMISE_BOARD_NAME") or os.path.basename(BOARD)


def known_repos():
    """{repo: owner/repo} from PROMISE_REPOS."""
    names = re.split(r"[\s,]+", os.environ.get("PROMISE_REPOS", "").strip())
    return {n.split("/", 1)[1]: n for n in names if n.count("/") == 1}


# A bare #N with no repo named in the sentence: the repo is never guessed (a probe on the wrong repo watches the wrong
# PR, and two repos can share a number range), so the line carries a placeholder for the lead to fill.
DEFAULT_REPO = "<repo>"

DEDUPE_HOURS = 24
# The verb right after "I'll" says whether it is an action. These are states or speech, not things to do later.
STATE_VERBS = {"know", "see", "think", "be", "hope", "guess", "expect", "wonder", "say", "mention", "note", "learn", "notice",
               "realize", "understand", "remember"}
# Not this turn: counts as the condition when the sentence has no once/when/after clause.
DEFER_RE = re.compile(r"\b(?:later|tomorrow|tonight|in the morning|next week|next release|next turn)\b", re.I)

DECISION_MIN_WORDS = 8
DECISION_PHRASES = (
    "we dont need", "dont need", "do not need", "not needed", "from now on", "i decided", "decision", "instead of",
    "stop doing", "forget", "drop the", "only apply", "is the goal", "must always", "never again",
)
# User entries that are Claude Code's own notices, not the user typing.
NOTICE_PREFIXES = ("<task-notification", "<system-reminder", "[SYSTEM NOTIFICATION", "UserPromptSubmit hook", "<command-")

# An apostrophe inside a word (don't, the fix's) never opens a quote.
QUOTED_RE = re.compile(r"(?<!\w)'[^'\n]*'(?!\w)|\"[^\"]*\"|“[^”]*”|‘[^’]*’")
CODE_BLOCK_RE = re.compile(r"```.*?(?:```|\Z)", re.S)
CLOCK_RE = re.compile(r"\b(?:due|by|deadline)\b[:\s]+(?:\d{2}-\d{2}[\sT]+)?[0-2]?\d:[0-5]\d\b", re.I)
IF_RE = re.compile(r"\bif\b", re.I)
FIRST_PERSON_RE = re.compile(r"\b(?:i'll|i will|i am going to|i'm going to|we'll|we will|we are going to|we're going to)\b", re.I)
COND_RE = re.compile(r"\b(?:once|when|after|as soon as|the moment)\b", re.I)
SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?])\s+|\n+")
PR_REF_RE = re.compile(r"(?:(?P<owner>[\w.-]+)/)?(?P<repo>[\w.-]*)#(?P<n>\d+)")


def board_cmd_re():
    """`<board> new|set` as a shell word, with or without a path prefix (./board, /x/board)."""
    return re.compile(rf"(?:^|[\s;&|(])(?:\S*/)?{re.escape(BOARD_NAME)}\s+(?:new|set)\b")


def tidy(text):
    return " ".join(text.replace("\t", " ").split())


def clip(text):
    return text if len(text) <= CLIP else text[:CLIP - 3] + "..."


# ---- parsing a promise sentence ----

def split_promise(sentence):
    """(action, condition) of a first-person conditional or deferred sentence, or None."""
    s = sentence.replace("’", "'").strip()
    promise = FIRST_PERSON_RE.search(s)
    if not promise:
        return None
    verb = s[promise.end():].split()[:1]
    if verb and verb[0].strip(",;:.!").lower() in STATE_VERBS:
        return None
    clean = lambda x: x.strip().strip(",;:.!").strip()
    cond = COND_RE.search(s)
    if not cond:
        defer = DEFER_RE.search(s)
        if not defer or defer.start() < promise.end():
            return None
        action = clean(s[promise.end():defer.start()] + " " + s[defer.end():])
        return (action, defer.group(0)) if action else None
    if cond.start() > promise.start():
        action, condition = s[promise.end():cond.start()], s[cond.end():]
    else:
        action, condition = s[promise.end():], s[cond.end():promise.start()]
    action, condition = clean(action), clean(condition)
    return (action, condition) if action and condition else None


def promises_in(text):
    text = QUOTED_RE.sub(" ", CODE_BLOCK_RE.sub(" ", text))
    found = []
    for sentence in SENTENCE_SPLIT_RE.split(text):
        sentence = sentence.strip()
        if (not sentence or sentence.endswith("?") or len(sentence.split()) < MIN_WORDS
                or IF_RE.search(sentence) or CLOCK_RE.search(sentence)):
            continue
        if split_promise(sentence):
            found.append(tidy(sentence))
    return found


def qualify(owner, repo):
    if owner:
        return f"{owner}/{repo}"
    return known_repos().get(repo, "")


def condition_ref(sentence):
    """(repo, number) of the first PR named in the condition clause, or None. A bare #N borrows the repo named earlier."""
    parts = split_promise(sentence)
    if not parts:
        return None
    condition = parts[1]
    earlier_repo = ""
    for m in PR_REF_RE.finditer(sentence):
        if sentence.find(condition) <= m.start():
            break
        if m.group("repo"):
            earlier_repo = qualify(m.group("owner"), m.group("repo"))
    for m in PR_REF_RE.finditer(condition):
        repo = qualify(m.group("owner"), m.group("repo")) if m.group("repo") else (earlier_repo or DEFAULT_REPO)
        return (repo, int(m.group("n"))) if repo else None
    return None


def sentence_hash(sentence):
    return hashlib.sha1(" ".join(sentence.lower().split()).encode()).hexdigest()[:8]


def existing_item(digest):
    """Id of a board item made for this sentence in the last DEDUPE_HOURS (any state), or None. An unreadable board means none."""
    tag = f"[ph:{digest}]"
    cutoff = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=DEDUPE_HOURS)
    try:
        with open(os.environ.get("PROMISE_ITEMS", ""), errors="replace") as f:
            lines = f.readlines()
    except OSError:
        return None
    for line in reversed(lines):
        if tag not in line:
            continue
        try:
            rec = json.loads(line)
            created = datetime.datetime.fromisoformat(str(rec.get("created")))
        except ValueError:
            continue
        if created.tzinfo is None:
            created = created.replace(tzinfo=datetime.timezone.utc)
        if created >= cutoff:
            return rec.get("id")
    return None


def run_board(*args):
    """(stdout, "") on success, (None, reason) otherwise. argv list, no shell, a timeout, and a total time budget per Stop."""
    left = BUDGET_END[0] - time.monotonic()
    if left <= 0:
        return None, "time budget used up"
    timeout = min(float(os.environ.get("PROMISE_BOARD_TIMEOUT") or 5), left)
    try:
        p = subprocess.run([BOARD, *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None, "board timed out"
    except OSError as e:
        return None, f"cannot run the board: {e.strerror}"
    if p.returncode != 0:
        return None, ((p.stderr.strip().splitlines() or [f"exit {p.returncode}"])[-1])[:80]
    return p.stdout, ""


BUDGET_END = [0.0]


def file_promise(sentence):
    """(kind, id, why): fire = filed now, exists = already on the board, error = could not file."""
    digest = sentence_hash(sentence)
    found = existing_item(digest)
    if found:
        return "exists", found, ""
    out, why = run_board("new", f"auto: {clip(sentence)} [ph:{digest}]", "--state", "blocked", "--owner", LEAD,
                         "--by", "promise-hook")
    m = re.search(r"\b[AN]\d+\b", out or "")
    if not m:
        return "error", "-", why or "the board printed no item id"
    item = m.group(0)
    fields = ["group=auto-filed"]
    ref = condition_ref(sentence)
    if ref and ref[0] != DEFAULT_REPO:
        fields.append("probe=" + json.dumps({"type": "gh_pr", "repo": ref[0], "number": ref[1]}, separators=(",", ":")))
    run_board("set", item, *fields)   # the item exists either way; a failed group/probe can be added by hand
    return "fire", item, ""


def filed_line(sentence, item):
    return (f'promise-board: filed {item} for "{clip(sentence)}" (auto, group auto-filed). '
            f"Claim it: {BOARD_NAME} set {item} owner=<who> waiting_on=<who>")


# ---- the transcript ----

# Parsing a long session's whole transcript (hundreds of MB) once took over 4 GiB and pushed the session to its memory
# cap. Only this turn is used, so read the tail.
TAIL_BYTES = 8 << 20


def read_records(path):
    """The JSON records in the last TAIL_BYTES of the transcript, or None when it cannot be read. A turn longer than
    that is cut to its tail."""
    try:
        with open(path, "rb") as f:
            start = max(0, os.path.getsize(path) - TAIL_BYTES)
            f.seek(start)
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return None
    if start and lines:
        lines = lines[1:]  # the first line was cut in the middle
    records = []
    for line in lines:
        try:
            records.append(json.loads(line))
        except ValueError:
            continue
    return records


def content_of(rec):
    return (rec.get("message") or {}).get("content")


def is_turn_start(rec):
    """A user entry that is a real message: string content, or a list holding anything but tool_result blocks."""
    if rec.get("type") != "user":
        return False
    content = content_of(rec)
    if isinstance(content, str):
        return True
    return isinstance(content, list) and any(b.get("type") != "tool_result" for b in content if isinstance(b, dict))


def this_turn(records):
    starts = [i for i, r in enumerate(records) if is_turn_start(r)]
    return records[starts[-1]:] if starts else records


def tool_uses(span):
    for rec in span:
        content = content_of(rec)
        if rec.get("type") == "assistant" and isinstance(content, list):
            for block in content:
                if isinstance(block, dict) and block.get("type") == "tool_use":
                    yield block.get("name", ""), block.get("input") or {}


def last_assistant_text(payload, records):
    if payload.get("last_assistant_message"):
        return payload["last_assistant_message"]
    texts = []
    for rec in records:
        content = content_of(rec)
        if rec.get("type") == "assistant" and isinstance(content, list):
            t = [c.get("text", "") for c in content if c.get("type") == "text"]
            if t:
                texts = t
    return "\n".join(texts)


# ---- did the turn record anything ----

def scrub(command):
    """The command with quoted spans and comments blanked, so only real shell words are left to match."""
    out, quote, i = [], None, 0
    while i < len(command):
        ch = command[i]
        if quote:
            if ch == "\\" and quote == '"':
                i += 2
                continue
            if ch == quote:
                quote = None
                out.append(" ")
            i += 1
        elif ch == "\\":
            out.append(" ")
            i += 2
        elif ch in "'\"":
            quote = ch
            i += 1
        elif ch == "#" and (i == 0 or command[i - 1].isspace()):
            while i < len(command) and command[i] != "\n":
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def board_command_ran(span):
    board_re = board_cmd_re()
    return any(board_re.search(scrub(inp.get("command", "")))
               for name, inp in tool_uses(span) if name == "Bash")


def memory_written(span):
    return any("/memory/" in str(inp.get("file_path", "")) for name, inp in tool_uses(span) if name in ("Write", "Edit"))


# ---- the decision check ----

def user_decision(span):
    """The user's message text when the turn opened with a real string message holding a decision, else None."""
    if not span or not is_turn_start(span[0]):
        return None
    text = content_of(span[0])
    if not isinstance(text, str) or text.lstrip().startswith(NOTICE_PREFIXES):
        return None
    text = tidy(text)
    lowered = text.lower()
    if len(text.split()) >= DECISION_MIN_WORDS and any(p in lowered for p in DECISION_PHRASES):
        return text
    return None


def decision_line(text):
    return (f'decision-board: the user decided: "{clip(text)}". Record it so it survives '
            f"({BOARD_NAME} new '<text>' --state info --owner {LEAD}, or a memory file).")


# ---- hook ----

def advice(payload, records):
    """(lines to print, events to log). event = (kind, check, id, text)."""
    span = this_turn(records)
    board = board_command_ran(span)
    lines, events = [], []
    found = promises_in(last_assistant_text(payload, records))
    if board:
        events += [("ok", "promise-board", "-", sentence) for sentence in found[:10]]
    else:
        for sentence in found[:CAP]:
            kind, item, why = file_promise(sentence)
            if kind == "fire":
                lines.append(filed_line(sentence, item))
            events.append((kind, "promise-board", item, sentence if kind != "error" else f"{why} | {sentence}"))
        if len(found) > CAP:
            lines.append(f"+{len(found) - CAP} more")
    decision = user_decision(span)
    if decision and not (board or memory_written(span)):
        lines.append(decision_line(decision))
        events.append(("fire", "decision-board", "-", decision))
    return lines, events


# ---- log: is the nudge followed? ----
# One line per check that fires, and at the next Stop one line per unanswered fire saying whether THAT turn ran a board
# new/set. Append-only; the hook reads nothing else back. A log that cannot be written is reported on stderr only.

def log_path():
    return os.environ.get("PROMISE_HOOK_LOG") or os.path.expanduser("~/.cache/claude-bus/promise-hook.log")


def stamp():
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def unanswered_fires(path):
    """Check names of the fire lines at the end of the log that no follow-up line has answered yet."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 2048))
            tail = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    names = []
    for line in reversed(tail):
        parts = line.split("\t")
        if len(parts) < 3 or parts[1] != "fire":
            break
        names.append(parts[2])
    return names[::-1]


def log_rows(path, board, events):
    rows = [f"{stamp()}\tfollowup\t{name}\tnext_board={'yes' if board else 'no'}\n" for name in unanswered_fires(path)]
    return rows + [f"{stamp()}\t{kind}\t{check}\t{item}\t{tidy(text)[:CLIP + 20]}\n" for kind, check, item, text in events]


def append_log(path, rows):
    if not rows:
        return
    try:
        with open(path, "a") as f:
            f.write("".join(rows))
    except OSError as e:
        print(f"promise-hook: cannot write {path}: {e}", file=sys.stderr)


def main():
    if not (LEAD and BOARD) or os.environ.get("DBOX_LANE") != LEAD:
        return
    payload = json.load(sys.stdin)
    if payload.get("hook_event_name") != "Stop":
        return
    records = read_records(payload.get("transcript_path", ""))
    if records is None:
        return
    BUDGET_END[0] = time.monotonic() + float(os.environ.get("PROMISE_TIME_BUDGET") or 8)
    lines, events = advice(payload, records)
    append_log(log_path(), log_rows(log_path(), board_command_ran(this_turn(records)), events))
    # Silent by default: a Stop hook's systemMessage is drawn in the user's transcript. The filing and the log are the
    # hook's work; the lead finds the ids on the board.
    if lines and os.environ.get("PROMISE_SHOW") == "1":
        print(json.dumps({"systemMessage": "\n".join(lines)}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        traceback.print_exc(file=sys.stderr)
    sys.exit(0)
