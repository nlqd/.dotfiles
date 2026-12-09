#!/usr/bin/env python3
"""PreToolUse guard for Slack posts an agent makes under the user's own account.

Human attention is the scarce resource, so:
- never a top-level message in a channel: only thread replies (thread_ts set, reply_broadcast not true);
  a DM to the user themself is allowed (SLACK_GUARD_SELF_ID: the user's Slack user id or self-DM channel id;
  unset, no channel is exempt);
- at most one post per thread per 15 minutes (fold anything else into the next reply, or draft it for the user);
- no count claim ("all 9 shards") without a source on its line, self DMs included (agents once sent several
  counts built from one sample or a proxy in a single day): claim-lint.py next to this file;
- brief, terse, verified, effective: comms_lint.py next to this file, thread replies only.
Wire it as a PreToolUse hook on the Slack send-message tool. The message is tool_input.message or .text.
Refusal = exit 2 with the reason on stderr (Claude Code shows it to the model). State: one line per post in
SLACK_GUARD_STATE, default ~/.cache/claude-bus/slack-post-guard.tsv. SLACK_GUARD_WINDOW_S sets the window (900);
SLACK_GUARD_NOW fixes the clock for tests. CLAIM_LINT and COMMS_LINT override the two lint paths.
"""
import importlib.util
import json
import os
import sys
import time

SELF_ID = os.environ.get("SLACK_GUARD_SELF_ID", "")
WINDOW_S = int(os.environ.get("SLACK_GUARD_WINDOW_S", "900"))
STATE = os.environ.get("SLACK_GUARD_STATE", os.path.expanduser("~/.cache/claude-bus/slack-post-guard.tsv"))


def refuse(reason):
    print(f"slack-post-guard: {reason}", file=sys.stderr)
    sys.exit(2)


def last_post(key):
    try:
        with open(STATE) as f:
            times = [float(line.split("\t")[1]) for line in f if line.split("\t")[0] == key]
    except FileNotFoundError:
        return None
    return max(times) if times else None


def claim_problems(text):
    """claim-lint.py's findings for text; [] when the lint is missing or broken, so a lint fault never blocks a post."""
    path = os.environ.get("CLAIM_LINT", os.path.join(os.path.dirname(os.path.abspath(__file__)), "claim-lint.py"))
    try:
        spec = importlib.util.spec_from_file_location("claim_lint", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.problems(text)
    except Exception as e:
        sys.stderr.write(f"slack-post-guard: claim-lint not run ({path}: {type(e).__name__}); post allowed\n")
        return []


def comms_lint():
    """comms_lint.py as a module; None when it is missing or broken, so a lint fault never blocks a post."""
    path = os.environ.get("COMMS_LINT", os.path.join(os.path.dirname(os.path.abspath(__file__)), "comms_lint.py"))
    try:
        spec = importlib.util.spec_from_file_location("comms_lint", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    except Exception as e:
        sys.stderr.write(f"slack-post-guard: comms-lint not run ({path}: {type(e).__name__}); post allowed\n")
        return None


def main():
    payload = json.load(sys.stdin)
    args = payload.get("tool_input") or {}
    text = str(args.get("message") or args.get("text") or "")
    comms = comms_lint()
    # Outward posts may not carry MEASURED (encapsulation), so a plain-words source ("from Jenkins") also satisfies a count claim.
    found = [(n, line) for n, line in claim_problems(text) if not (comms and comms.has_source(line))]
    if found:
        refuse("a count claim needs a source on the same line, in plain words ('from Jenkins'): "
               + "; ".join(f"line {n}: {line}" for n, line in found[:3]))
    channel = str(args.get("channel_id") or "")
    thread = str(args.get("thread_ts") or "")
    now = float(os.environ.get("SLACK_GUARD_NOW") or time.time())
    if SELF_ID and channel == SELF_ID:
        return
    if not thread:
        refuse("no top-level channel posts under the user's name; reply in a thread the user put you in, "
               "or draft it for the user")
    if str(args.get("reply_broadcast")).lower() == "true":
        refuse("reply_broadcast posts to the channel too; send it as a plain thread reply")
    problems = comms.problems(text) if comms else []
    if problems:
        refuse("post is not brief/terse/verified/effective/encapsulated: " + "; ".join(problems[:5]))
    key = f"{channel}/{thread}"
    last = last_post(key)
    if last is not None and now - last < WINDOW_S:
        wait = int((WINDOW_S - (now - last)) // 60) + 1
        refuse(f"already posted in this thread {int((now - last) // 60)} min ago (limit 1 per {WINDOW_S // 60} min); "
               f"fold this into the next reply in ~{wait} min, or draft it for the user")
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE, "a") as f:
        f.write(f"{key}\t{now}\n")


if __name__ == "__main__":
    main()
