#!/usr/bin/env python3
"""ask-user-hook.py: UserPromptSubmit hook. In the coordinating lane, each prompt the user types becomes a tracker row
due in 2 h, so an ask that was only answered in chat, or not at all, shows up as overdue instead of being lost.

Why: a user's question once got answered in chat only, never reached the board, and nothing could see it was dropped.
Skipped: short acks, "done for X" reports, slash commands, and text a script typed into the pane or the harness
injected (UserPromptSubmit fires for those too). Run it async, so it never delays the prompt; it prints nothing
unless it has something for the lane, and then one hook-JSON line per message.

A prompt that reads as a correction ("i thought", "really?", "i told u", "why are they still ...") also gets one
ledger row, fix PENDING, and a line telling the lane to log the mechanism. Why: a user corrected the coordinator
many times in one day and none of it reached the ledger, so the review could not see it. A plain "why do we need
X?" is left out.
Config:
  ASK_USER_LANE       the DBOX_LANE whose prompts are tracked (exact match). Unset: the hook does nothing.
  ASK_USER_TRACKER    the command that files a row, split like a shell line; the hook appends two arguments, the due
                      (HH:MM today, else MM-DD HH:MM) and the text. Example: "/path/to/tracker add --owner lead".
                      Unset: the hook does nothing.
  ASK_USER_REDACT     a filter that strips secrets from the prompt (stdin to stdout) before it is filed.
                      Default: redact.py next to the tracker. Missing or failing: no row, and the lane is told.
  ASK_USER_LOG_ERROR  the ledger writer for correction rows, run as `script LANE comms WHAT FIX`. Unset: no
                      correction rows.
  ASK_USER_SURFACE    a regex; a tracker stderr line that matches it is passed on to the lane even when the row was
                      filed (for example a board that took the row but refused the item). Unset: nothing is passed on.
  ASK_USER_STATE      the last due handed out (default ~/.cache/claude-bus/ask-user-hook.last).
  ASK_USER_NOW        "YYYY-MM-DD HH:MM", a seam for tests.
"""
import datetime
import json
import os
import re
import shlex
import subprocess
import sys

STATE = os.environ.get("ASK_USER_STATE", os.path.expanduser("~/.cache/claude-bus/ask-user-hook.last"))
LOG_ERROR = os.environ.get("ASK_USER_LOG_ERROR", "")
# A new pane typer needs its fixed prefix here.
TYPED = re.compile(r"\s*(<system-reminder>\s*)?(<|/|\[SYSTEM|\[[a-z][a-z-]*\]|<task-notification>|bus wake:|"
                   r"monitor-check:|HOST LOAD is|Resumed after|You just refreshed|You were just restarted|Unparked|"
                   r"[\w.-]+: you have \d+ bus messages|This session is being continued|\[Request interrupted)")
CORRECTION = re.compile(r"\b(i thought|thought (we|u|you)|remind (u|you)|no,? no|really\?|i (told|said)|as i said|"
                        r"check (old|again)|not what i (mean|meant|said)|what i mean(t)? is|i did ask|"
                        r"we did (it|that) (on|before)|why (are|is) (we|u|you|they|it) still|why \w+ (has|have) to|"
                        r"why the slip|so slow)", re.IGNORECASE)
ACKS = {"ok", "okay", "y", "yes", "thanks", "thank", "you", "tks", "lgtm", "cont", "continue", "done"}


def is_ask(prompt):
    if TYPED.match(prompt):
        return False
    words = re.findall(r"[a-z]+", prompt.lower())
    if "?" in prompt:
        return bool(words)
    return bool(words) and not set(words) <= ACKS and words[0] != "done"


def due_for(now):
    due = (now + datetime.timedelta(hours=2)).replace(second=0, microsecond=0)
    if due.isoweekday() > 5:  # no weekend dues: Monday 09:00 instead
        due = (due + datetime.timedelta(days=8 - due.isoweekday())).replace(hour=9, minute=0)
    # A tracker may merge rows filed close together with one due, so asks in one minute each take the next minute.
    try:
        last = datetime.datetime.strptime(open(STATE).read().strip(), "%Y-%m-%d %H:%M")
        due = max(due, last + datetime.timedelta(minutes=1))
    except (OSError, ValueError):
        pass
    with open(STATE, "w") as f:
        f.write(f"{due:%Y-%m-%d %H:%M}\n")
    return due


def redact(text, redactor):
    return subprocess.run([redactor], input=" ".join(text.split()) + "\n", capture_output=True, text=True,
                          timeout=10, check=True).stdout.strip()


def row(prompt, now, redactor):
    due = due_for(now)
    deadline = due.strftime("%H:%M") if due.date() == now.date() else due.strftime("%m-%d %H:%M")
    return [deadline, f"User asked {now:%H:%M}: {redact(prompt, redactor)[:100]}"]


def log_correction(prompt, now, lane, redactor):
    what = f"User correction {now:%H:%M}: {redact(prompt, redactor)[:160]}"
    fix = f"PENDING: {lane} logs the mechanism (script, check, brief rule) in a new row"
    subprocess.run([LOG_ERROR, lane, "comms", what, fix], capture_output=True, text=True, timeout=30, check=True,
                   stdin=subprocess.DEVNULL)
    return (f"ask-user-hook: the user's {now:%H:%M} prompt reads as a correction; the ledger has a row with fix PENDING. "
            f"Log what will stop a repeat: log-error.sh {lane} <category> \"<what the user corrected>\" \"<mechanism>\"")


def main():
    lane = os.environ.get("ASK_USER_LANE")
    tracker = shlex.split(os.environ.get("ASK_USER_TRACKER", ""))
    if not lane or os.environ.get("DBOX_LANE") != lane or not tracker:
        return
    redactor = os.environ.get("ASK_USER_REDACT") or os.path.join(os.path.dirname(tracker[0]), "redact.py")
    surface = os.environ.get("ASK_USER_SURFACE")
    now = datetime.datetime.now()
    try:
        prompt = json.load(sys.stdin).get("prompt") or ""
        if not is_ask(prompt):
            return
        stamp = os.environ.get("ASK_USER_NOW")
        now = datetime.datetime.strptime(stamp, "%Y-%m-%d %H:%M") if stamp else now
        if LOG_ERROR and CORRECTION.search(prompt):
            try:
                print(json.dumps({"systemMessage": log_correction(prompt, now, lane, redactor)}))
            except Exception as error:  # the tracker row below must still be filed
                print(json.dumps({"systemMessage": f"ask-user-hook: no ledger row for the user's {now:%H:%M} "
                                                    f"correction ({type(error).__name__}). Log it: log-error.sh "
                                                    f"{lane} comms ..."}))
        r = subprocess.run([*tracker, *row(prompt, now, redactor)], capture_output=True, text=True, timeout=60,
                           stdin=subprocess.DEVNULL)
        if r.returncode != 0:
            raise RuntimeError(f"{os.path.basename(tracker[0])} exit {r.returncode}: {r.stderr.strip()[:200]}")
        # The row is filed but something downstream refused part of it: the lane must see that, or it is lost again.
        passed_on = [line for line in r.stderr.splitlines() if surface and re.search(surface, line)]
        if passed_on:
            print(json.dumps({"systemMessage": f"ask-user-hook: {passed_on[0]}"}))
    except Exception as error:  # the user's prompt goes through whatever breaks; the lane files the row by hand
        message = (f"ask-user-hook: no row for the user's {now:%H:%M} prompt ({type(error).__name__}: {error}). "
                   f"File it: {shlex.join(tracker)} <due> <what>")
        print(json.dumps({"systemMessage": message}))


main()
sys.exit(0)
