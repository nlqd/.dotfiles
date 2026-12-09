#!/usr/bin/env python3
"""deadline-hook.py: Claude Code hook for the lead lane's session. Turns deadlines that live only in prose into tracker
lines (expect.sh add).

Why: a lead agent that hands out work writes most of its deadlines into messages, and a deadline in prose is
forgotten; few of them ever reach the tracker by hand. A reminder on every send is noise, so the hook registers
silently-ish (one line) and speaks otherwise only when a task has no deadline. The bus is not touched; this watches
what the lead DOES, whatever the channel.

Events (hook JSON on stdin):
  PostToolUse Bash   claude-bus send / send-path / dispatch from the lead, tmux send-keys;
                     claude-bus drain (output carries peers' replies: close the matching id); gh pr merge / close
  PostToolUse Agent  a subagent prompt
  Stop               the lead's own last reply: "I'll ... by 17:00" is a commitment owed to the human
Output: PostToolUse prints {"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "..."}};
Stop prints {"systemMessage": "..."}. Never fails the session: any error is logged to $TRACKER_DIR/errors and exits 0.

settings.json is shared by every session, so "the lead's session only" lives here: the tracker part runs only when
DBOX_LANE equals DEADLINE_HOOK_LEAD. Two parts run in every lane: stale_binds.check() (imported from this hook's dir)
and the sequence-review booking below.

Config (env):
  DEADLINE_HOOK_LEAD      the lane name of the lead session. Unset: the tracker part never runs.
  DEADLINE_HOOK_HUMAN     the human's peer name on the bus. A send to it is news, not a task, so it is not tracked;
                          the lead's Stop promises are booked under "<lead>-owes-<human>" ("<lead>-owes-user" when unset).
  DEADLINE_HOOK_REVIEWER  the lane that reviews command sequences. A send-path to it of a file holding a
                          "tier: reversible-host" line books a SEQ_REVIEW_MIN expect on it; the reviewer's next bus
                          send naming that file closes it. Unset: no reviews are booked.
  EXPECT_SH               the tracker CLI (default: expect.sh next to this file). The hook calls it as
                            add <peer> <due> <what>   prints the new id on stdout, a warning on stderr; exit != 0 refuses
                            list                      one line per item: "<id> <peer> due <due> (open|done) <what>"
                            done <id>                 exit 0 closed; exit 3 the item stays open (say why on stderr)
  TRACKER_DIR             hook state (default ~/.cache/claude-bus/deadline-hook).
Env seams for tests: TRACKER_NOW (epoch), CLAUDE_BUS_ROOT, TRACKER_SENDER (default the lead), TRACKER_HOME (for ~ in
send-path).
"""
import glob
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import time
import traceback

STATE_DIR = os.environ.get("TRACKER_DIR", os.path.expanduser("~/.cache/claude-bus/deadline-hook"))
EXPECT_SH = os.environ.get("EXPECT_SH") or os.path.join(os.path.dirname(os.path.realpath(__file__)), "expect.sh")
LEAD = os.environ.get("DEADLINE_HOOK_LEAD", "")
HUMAN = os.environ.get("DEADLINE_HOOK_HUMAN", "")
REVIEWER = os.environ.get("DEADLINE_HOOK_REVIEWER", "")
SENDER = os.environ.get("TRACKER_SENDER") or LEAD
OWED_PEER = f"{LEAD}-owes-{HUMAN or 'user'}"
WHAT_CHARS = 60

# A time only counts when it sits right after a due/by/deadline word: "10-21 16:25" in a header is not a deadline.
DEADLINE_RE = re.compile(r"\b(due|by|until|before|deadline)\b[:\s]+(?:(\d{2}-\d{2})[\sT]+)?([0-2]?\d:[0-5]\d)\b", re.I)
# Quoted text is somebody else's older words ("... mail green by 23:30." quoted back): not this message's deadline.
# An apostrophe inside a word (don't) never opens a quote.
QUOTED_RE = re.compile(r"(?<!\w)'[^'\n]*'(?!\w)|\"[^\"]*\"|\u201c[^\u201d]*\u201d|\u2018[^\u2019]*\u2019")
# A due said in the past tense ("your answer was due 09:00", in a chase) is a fact about an old ask, not this
# message's deadline: booking it once made a new due for the next day.
PAST_DUE_RE = re.compile(r"\b(?:was|were|had been|has been)\s+(?:(?:due|deadline)(?:\s+(?:by|at|until|before))?"
                         r"|by|until|before)\b[:\s]+"
                         r"(?:\d{2}-\d{2}[\sT]+)?[0-2]?\d:[0-5]\d\b", re.I)
WEAK_WORDS = {"by", "until", "before"}
ASK_RE = re.compile(r"\b(measure|build|fix|diagnose|review|report|mail me|open a pr|check)\b", re.I)
# messages that are answers or news, not tasks
SILENT_RE = re.compile(r"^\s*(?:fyi|ack|ok|okay|thanks|thank you|noted|got it|done|ready|merged|lgtm)\b", re.I)
CLOSE_RE = re.compile(r"\b(done|ready|merged|report)\b", re.I)
PROMISE_RE = re.compile(r"\b(?:i'll|i will|i am going to|i'm going to|will)\b", re.I)
BLOCK_RE = re.compile(r"^===== (\S+) \[(\w*)\](?: ref:(\S+))? from (\S+) =====\n(.*?)\n===== end =====$", re.M | re.S)


def deadline_of(text):
    """The deadline as expect.sh takes it ("HH:MM" or "MM-DD HH:MM"), or None.

    Quoted spans and past-tense dues ("was due 09:00") are ignored. A due/deadline match beats the weak words by/until/before (common in prose); then the first wins.
    """
    found = list(DEADLINE_RE.finditer(PAST_DUE_RE.sub(" ", QUOTED_RE.sub(" ", text))))
    if not found:
        return None
    pick = next((m for m in found if m.group(1).lower() not in WEAK_WORDS), found[0])
    _word, day, hm = pick.groups()
    hm = hm.zfill(5)
    return f"{day} {hm}" if day else hm


def looks_like_task(text):
    return bool(ASK_RE.search(text)) and not SILENT_RE.search(text)


def state_path(name):
    os.makedirs(STATE_DIR, exist_ok=True)
    return os.path.join(STATE_DIR, name)


def read_lines(name):
    try:
        with open(state_path(name)) as f:
            return [line.rstrip("\n") for line in f if line.strip()]
    except FileNotFoundError:
        return []


def append_line(name, line):
    with open(state_path(name), "a") as f:
        f.write(line + "\n")


def expect(*args):
    out = subprocess.run(["bash", EXPECT_SH, *args], capture_output=True, text=True)
    return out.returncode, (out.stdout.strip() or out.stderr.strip()), out.stderr.strip()


def digest(peer, text):
    return hashlib.sha1(f"{peer}\0{text}".encode()).hexdigest()[:16]


def tomorrow_if_past(dl):
    """A bare HH:MM that has already passed today means that time tomorrow: expect.sh would refuse it."""
    if not re.fullmatch(r"\d\d:\d\d", dl):
        return dl
    now = float(os.environ.get("TRACKER_NOW") or time.time())
    today = time.localtime(now)
    due = time.mktime(today[:3] + (int(dl[:2]), int(dl[3:]), 0, 0, 0, -1))
    if due > now:
        return dl
    return time.strftime("%m-%d ", time.localtime(due + 86400)) + dl


def register(peer, text, msg_id):
    """One line for the model. Registers (peer, text) once; a repeat of the same text says nothing."""
    key = digest(peer, text)
    if any(line.split("\t")[0] == key for line in read_lines("seen.tsv")):
        return []
    dl = deadline_of(text)
    if dl is None:
        return []
    dl = tomorrow_if_past(dl)
    what = " ".join(text.split())[:WHAT_CHARS]
    rc, out, warn = expect("add", peer, dl, what)
    if rc != 0:
        return [f"not registered: {peer} due {dl}: {out}"]
    append_line("seen.tsv", key)
    append_line("items.tsv", "\t".join([msg_id or "-", out, peer, what]))
    # expect.sh may warn on stderr (a due far out) and still print the id on stdout.
    return [f"{out} registered: {peer} due {dl}"] + ([warn] if warn else [])


OVER_CAP = 3


def open_items(peer):
    rc, out, _ = expect("list")
    items = []
    for line in out.splitlines():
        f = line.split()
        if len(f) >= 5 and f[1] == peer and f[2] == "due" and "(open)" in line:
            due = f[3] if f[4] == "(open)" else f"{f[3]} {f[4]}"
            items.append(f"{f[0]} {due}")
    return items


def with_load(peer, lines):
    """A task sent to a worker shows how loaded it already is; at OVER_CAP, say so loudly."""
    if not lines:
        return lines
    mine = {w for line in lines for w in line.split()}
    items = [i for i in open_items(peer) if i.split()[0] not in mine]
    if not items:
        return lines
    lines = [lines[0] + f" ({peer}: {len(items)} other open)"] + lines[1:]
    if len(items) >= OVER_CAP:
        lines.append(f"OVER CAP {peer}: {', '.join(items)}: move work, launch a worker, or have it spawn subagents")
    return lines


def nudge_or_register(peer, text, msg_id, nudge=True):
    # A message to the human that names a time is news for the human, not a task the human owes.
    if HUMAN and peer == HUMAN:
        return []
    lines = register(peer, text, msg_id)
    if lines:
        return lines
    key = digest(peer, text)
    if nudge and deadline_of(text) is None and looks_like_task(text):
        if any(line.split("\t")[0] == key for line in read_lines("nudged.tsv")):
            return []
        append_line("nudged.tsv", key)
        return [f"no deadline found: add one? (expect.sh add {peer} HH:MM ...)"]
    return []


def response_text(payload):
    r = payload.get("tool_response", "")
    if isinstance(r, dict):
        return "\n".join(str(r.get(k, "")) for k in ("stdout", "output", "content", "stderr"))
    return str(r)


def sent_id(payload):
    m = re.search(r"^sent (\S+) -> ", response_text(payload), re.M)
    if m:
        return m.group(1)
    first = response_text(payload).strip().split("\n")[0]
    return first if re.fullmatch(r"[0-9]+-[0-9]+", first) else None


def file_text(path):
    home = os.environ.get("TRACKER_HOME", os.path.expanduser("~"))
    p = path.replace("~", home, 1) if path.startswith("~") else path
    try:
        with open(p, errors="replace") as f:
            return f.read(20000)
    except OSError:
        return ""


def words(s):
    """Shell words up to the first command separator, so a quoted multi-line message stays whole."""
    lex = shlex.shlex(s, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    out = []
    try:
        for tok in lex:
            if tok in ("&&", "||", ";", "|", "&", ";;"):
                break
            out.append(tok)
    except ValueError:
        out = s.split()
    return out


def bus_cmd_re(command):
    """Regex for the ways a command can name claude-bus: the script name, or a variable the same command set to it
    (`B=/path/to/claude-bus; $B send ...` is a common way to call it)."""
    names = re.findall(r"\b(\w+)=\S*claude-bus(?:\.sh)?(?=[\s;&|]|$)", command)
    alts = [r"claude-bus(?:\.sh)?"] + [rf"\$\{{?{re.escape(n)}\}}?" for n in names]
    return "(?:" + "|".join(alts) + ")"


def expand_dates(command):
    """The command with each $(date ...) outside single quotes replaced by the time, as bash sends it.

    Read from the command line, "$(date +%H:%M) ..." looked unexpanded, so expect.sh refused it and the deadline was
    lost. Only single quotes keep it literal on the bus; there expect.sh still refuses it.
    """
    now = time.strftime("%H:%M", time.localtime(float(os.environ.get("TRACKER_NOW") or time.time())))
    out, i, single, double = [], 0, False, False
    while i < len(command):
        c = command[i]
        if c == "\\" and not single:
            out.append(command[i:i + 2])
            i += 2
            continue
        if c == "'" and not double:
            single = not single
        elif c == '"' and not single:
            double = not double
        elif not single and command.startswith("$(date", i):
            depth, j = 0, i + 1
            while j < len(command):
                depth += {"(": 1, ")": -1}.get(command[j], 0)
                if depth == 0:
                    break
                j += 1
            out.append(now)
            i = j + 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def bus_sends(command):
    """(verb, peer, from, rest-words) for each claude-bus send / send-path / dispatch in the command."""
    command = expand_dates(command)
    starts = list(re.finditer(bus_cmd_re(command) + r"\s+(send-path|send|dispatch)\s+", command))
    found = []
    for i, m in enumerate(starts):
        end = starts[i + 1].start() if i + 1 < len(starts) else len(command)
        w = words(command[m.end():end])
        if len(w) >= 3:
            found.append((m.group(1), w[0], w[1], w[2:]))
    return found


VAR_RE = re.compile(r"\$\{?(\w+)\}?")


def peers_of(peer, command):
    """The peer names a send addresses. `for p in alpha beta; do $B send $p lead ...` is one send per list item;
    a variable the command does not set in a for-list cannot be resolved (None)."""
    m = VAR_RE.fullmatch(peer)
    if not m:
        return [peer]
    loop = re.search(rf"\bfor\s+{m.group(1)}\s+in\s+([^;\n]+?)\s*;?\s*\bdo\b", command)
    items = words(loop.group(1)) if loop else []
    # a list built by $(...), a glob or another variable is not a list of names
    return items if items and all(re.fullmatch(r"[\w.:-]+", i) for i in items) else None


def sent_envelopes(payload):
    """(id, peer, from, text) of every message the command really sent, read from the bus by the ids in its output.

    The command text cannot say what was sent when the message came from a shell variable, a heredoc or a $(...);
    the envelope on disk always can, and `sent <id> -> <peer>` is printed once per send. The file is named
    <id>.from-<sender>.msg and sits in the peer's mailbox, or in its delegate's, hence the glob over every mailbox.
    """
    root = os.environ.get("CLAUDE_BUS_ROOT", os.path.expanduser("~/.cache/claude-bus"))
    found = []
    for msg_id, peer in re.findall(r"^sent (\S+) -> (\S+)$", response_text(payload), re.M):
        hits = [h for box in ("inbox", "log") for h in glob.glob(os.path.join(root, box, "*", f"{msg_id}.from-*.msg"))]
        for hit in hits[:1]:
            try:
                with open(hit) as f:
                    env = json.load(f)
            except (OSError, ValueError):
                continue
            body = env.get("body", "")
            m = re.match(r"\[path\] (\S+)\nnote: (.*)", body, re.S)
            text = m.group(2) + "\n" + file_text(m.group(1)) if m else body
            found.append((msg_id, peer, env.get("from", ""), text))
    return found


def on_bash(payload):
    command = payload.get("tool_input", {}).get("command", "")
    out = []
    sent = sent_envelopes(payload)
    if sent:
        for msg_id, peer, sender, text in sent:
            if sender == SENDER:
                out += with_load(peer, nudge_or_register(peer, text, msg_id))
    else:
        for verb, peer, sender, rest in bus_sends(command):
            if sender != SENDER:
                continue
            text = " ".join(rest)
            if verb == "send-path":
                text = " ".join(rest[1:]) + "\n" + file_text(rest[0])
            peers = peers_of(peer, command)
            if peers is None:
                if deadline_of(text) or looks_like_task(text):
                    out.append(f"not tracked: peer {peer} is a variable I cannot resolve (expect.sh add <peer> HH:MM ...)")
                continue
            for one in peers:
                out += with_load(one, nudge_or_register(one, text, sent_id(payload)))
    for m in re.finditer(r"\btmux\s+send-keys\b\s+(.*?)(?:\n|$)", command):
        w = words(m.group(1))
        target = next((w[i + 1] for i, x in enumerate(w) if x == "-t" and i + 1 < len(w)), "pane")
        text = " ".join(x for x in w if not x.startswith("-") and x not in ("Enter", target))
        out += nudge_or_register(target, text, None)
    if re.search(bus_cmd_re(command) + r"\s+drain\b", command):
        out += close_from_drain(response_text(payload))
    out += close_from_pr(command, response_text(payload))
    return out


def close_item(e_id):
    rc, out, _ = expect("done", e_id)
    if rc == 0:
        return [f"closed {e_id}"]
    # 3: an item the tracker keeps open (one owed to the human closes only by hand); say so rather than drop it.
    return [f"not closed {e_id}: {out}"] if rc == 3 else []


def close_from_drain(text):
    items = [line.split("\t") for line in read_lines("items.tsv")]
    out = []
    for _id, kind, ref, sender, body in BLOCK_RE.findall(text):
        if not ref or kind == "ack":
            continue
        if not (kind in ("done", "path") or CLOSE_RE.search(body)):
            continue
        for item in items:
            if item[0] == ref and item[2] == sender:
                out += close_item(item[1])
    return out


def close_from_pr(command, text):
    m = re.search(r"gh\s+pr\s+(?:merge|close)\s+(\d+)", command)
    if not m:
        return []
    n = m.group(1)
    out = []
    for item in (line.split("\t") for line in read_lines("items.tsv")):
        if re.search(rf"#{n}\b", item[3]):
            out += close_item(item[1])
    return out


def on_agent(payload):
    ti = payload.get("tool_input", {})
    peer = ti.get("description") or ti.get("subagent_type") or "subagent"
    return nudge_or_register(peer, ti.get("prompt", ""), None)


def last_assistant_text(payload):
    if payload.get("last_assistant_message"):
        return payload["last_assistant_message"]
    texts = []
    try:
        with open(payload.get("transcript_path", "")) as f:
            for line in f:
                rec = json.loads(line)
                msg = rec.get("message", {})
                if rec.get("type") == "assistant" and isinstance(msg.get("content"), list):
                    t = [c.get("text", "") for c in msg["content"] if c.get("type") == "text"]
                    if t:
                        texts = t
    except (OSError, ValueError):
        pass
    return "\n".join(texts)


def on_stop(payload):
    out = []
    for sentence in re.split(r"(?<=[.!?])\s+|\n+", last_assistant_text(payload)):
        if PROMISE_RE.search(sentence) and deadline_of(sentence):
            out += register(OWED_PEER, sentence, None)
    return out


def check_stale_binds():
    """Every lane, before the lead-only gate: this hook runs in all lanes, so a lane with an old settings.json still runs it."""
    try:
        sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
        import stale_binds
        stale_binds.check()
    except Exception:
        try:
            append_line("errors", traceback.format_exc())
        except OSError:
            pass


# A reviewer once read a sequence 40 min after it landed. Any lane's send-path of a `tier: reversible-host` sequence
# to the reviewer books a SEQ_REVIEW_MIN expect on the reviewer; the reviewer's next bus send naming the file closes it.
SEQ_REVIEW_MIN = 10
REVERSIBLE_HOST_RE = re.compile(r"^\s*tier:\s*reversible-host\b", re.I | re.M)


def sent_paths(payload):
    """(peer, sender, path) of each send-path the command made; the envelope on disk first, else the command text."""
    root = os.environ.get("CLAUDE_BUS_ROOT", os.path.expanduser("~/.cache/claude-bus"))
    found = []
    for msg_id, peer in re.findall(r"^sent (\S+) -> (\S+)$", response_text(payload), re.M):
        for hit in [h for box in ("inbox", "log") for h in glob.glob(os.path.join(root, box, "*", f"{msg_id}.from-*.msg"))][:1]:
            try:
                with open(hit) as f:
                    env = json.load(f)
            except (OSError, ValueError):
                continue
            m = re.match(r"\[path\] (\S+)\n", env.get("body", ""))
            if m:
                found.append((peer, env.get("from", ""), m.group(1)))
    if found:
        return found
    command = payload.get("tool_input", {}).get("command", "")
    return [(one, sender, rest[0]) for verb, peer, sender, rest in bus_sends(command) if verb == "send-path" and rest
            for one in peers_of(peer, command) or []]


def book_seq_reviews(payload):
    out = []
    now = float(os.environ.get("TRACKER_NOW") or time.time())
    for peer, sender, path in sent_paths(payload):
        if peer != REVIEWER or sender == REVIEWER or not REVERSIBLE_HOST_RE.search(file_text(path)):
            continue
        name = os.path.basename(path)
        key = digest("seq-review", name)
        if any(line.split("\t")[0] == key for line in read_lines("seen.tsv")):
            continue
        due = time.strftime("%m-%d %H:%M", time.localtime(now + SEQ_REVIEW_MIN * 60))
        rc, e_id, _ = expect("add", REVIEWER, due, f"review reversible-host seq {name} from {sender}"[:WHAT_CHARS])
        if rc != 0:
            out.append(f"seq review not booked: {REVIEWER} due {due}: {e_id}")
            continue
        append_line("seen.tsv", key)
        append_line("seq-reviews.tsv", f"{e_id}\t{name}")
        out.append(f"{e_id} booked: {REVIEWER} reviews {name} by {due}")
    return out


def close_seq_reviews(payload):
    """The reviewer's own bus send (text or send-path file) that names a booked seq file closes its expect."""
    command = payload.get("tool_input", {}).get("command", "")
    sends = [s for s in bus_sends(command) if s[2] == REVIEWER]
    if not sends:
        return []
    text = command + "".join("\n" + file_text(rest[0]) for verb, _, _, rest in sends if verb == "send-path" and rest)
    out, keep = [], []
    for line in read_lines("seq-reviews.tsv"):
        e_id, name = (line.split("\t") + [""])[:2]
        if name and name in text:
            rc, msg, _ = expect("done", e_id)
            out.append(msg if rc == 0 else f"{e_id} not closed: {msg}")
            if rc == 0:
                continue
        keep.append(line)
    with open(state_path("seq-reviews.tsv"), "w") as f:
        f.writelines(line + "\n" for line in keep)
    return out


def seq_review_lines(payload):
    if not REVIEWER or payload.get("hook_event_name") != "PostToolUse" or payload.get("tool_name") != "Bash":
        return []
    if "send" not in payload.get("tool_input", {}).get("command", ""):
        return []
    return book_seq_reviews(payload) + close_seq_reviews(payload)


def is_lead():
    return bool(LEAD) and os.environ.get("DBOX_LANE") == LEAD


def main():
    check_stale_binds()
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        if not is_lead():
            return
        raise
    seq_lines = seq_review_lines(payload)
    if not is_lead():
        if seq_lines:
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": "\n".join(seq_lines)}}))
        return
    event = payload.get("hook_event_name", "")
    tool = payload.get("tool_name", "")
    if event == "Stop":
        lines = on_stop(payload)
    elif event == "PostToolUse" and tool == "Bash":
        lines = on_bash(payload)
    elif event == "PostToolUse" and tool in ("Agent", "Task"):
        lines = on_agent(payload)
    else:
        lines = []
    lines = seq_lines + lines
    if not lines:
        return
    msg = "\n".join(lines)
    if event == "Stop":
        print(json.dumps({"systemMessage": msg}))
    else:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": msg}}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        try:
            append_line("errors", traceback.format_exc())
        except OSError:
            pass
    sys.exit(0)
