#!/usr/bin/env python3
"""board: a close (open -> done, cleaned or dropped) carries its why in the same call: evidence= or note= (a note is
stamped as the evidence), or a real check under 60 min old. done -> cleaned is archiving and passes as before.
Why: a bulk close with plain state=done once left every item with the evidence "created", so an audit could not tell
a close by check from a close by age.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-done-evidence.test.py  (BOARD_SCRIPT=<path>)"""
import atexit
import json
import os
import shutil
import subprocess
import sys
import tempfile

SRC = os.environ.get("BOARD_SCRIPT") or os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", ".claude",
                                                     "skills", "agent-circle", "scripts", "board")
if not os.path.isfile(SRC):
    sys.exit(f"no such script: {SRC} (set BOARD_SCRIPT)")
ROSTER = ("# lane\tpane\tkind\tlauncher\tsession\tcwd\n"
          "lead\tcircle:1.1\tlong\tclaude --model opus\t-\t-\n"
          "alpha\tcircle:2.1\ttask\tclaude --model sonnet\t-\t-\n"
          "beta\tcircle:3.1\ttask\tclaude --model sonnet\t-\t-\n")


def board(*items, roster=ROSTER, people="# name\nAlex\n"):
    """A temp board dir holding these items, a roster and a people file; never the real board."""
    tmp = tempfile.mkdtemp(prefix="board-test-")
    atexit.register(shutil.rmtree, tmp, True)
    with open(os.path.join(tmp, "items.jsonl"), "w") as f:
        f.writelines(json.dumps(i) + "\n" for i in items)
    with open(os.path.join(tmp, "roster.tsv"), "w") as f:
        f.write(roster)
    with open(os.path.join(tmp, "people.tsv"), "w") as f:
        f.write(people)
    return tmp


def run(tmp, *args, at=None, **env):
    base = {k: v for k, v in os.environ.items() if not k.startswith(("BOARD_", "AGENT_CIRCLE_"))}
    base.update(HOME=tmp, TZ="Etc/GMT-7", BOARD_DIR=tmp, AGENT_CIRCLE_ROSTER=os.path.join(tmp, "roster.tsv"),
                BOARD_PEOPLE=os.path.join(tmp, "people.tsv"), AGENT_CIRCLE_USER_INBOX="user",
                AGENT_CIRCLE_COORDINATOR="lead")
    if at:
        base["BOARD_NOW"] = at
    base.update(env)
    return subprocess.run([sys.executable, "-I", SRC, *args], capture_output=True, text=True,
                          stdin=subprocess.DEVNULL, timeout=60, env=base)


def stored_items(tmp):
    with open(os.path.join(tmp, "items.jsonl")) as f:
        return [json.loads(line) for line in f if line.strip()]
import datetime as dt

NOW = "2026-12-07T10:00:00+07:00"
STAMP = "2026-12-01T10:00:00+07:00"


def ago(minutes):
    return (dt.datetime.fromisoformat(NOW) - dt.timedelta(minutes=minutes)).isoformat()


def item(item_id, state="executing", check_min=600, evidence="pod running", by="lead", **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": state, "created": STAMP, "updated": STAMP,
            "text_at": STAMP, "checked": {"at": ago(check_min), "by": by, "evidence": evidence}, "owner": "alpha",
            "due": "2026-12-08T10:00:00+07:00", **extra}


def go(tmp, *args):
    return run(tmp, *args, at=NOW)


def stored(tmp, item_id="A1"):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def test_done_without_evidence_or_note_is_refused():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", "state=done")
    assert r.returncode != 0 and stored(tmp)["state"] == "executing", r


def test_dropped_without_evidence_or_note_is_refused():
    tmp = board(item("A1", "asked"))
    r = go(tmp, "set", "A1", "state=dropped")
    assert r.returncode != 0 and stored(tmp)["state"] == "asked", r


def test_cleaned_straight_from_an_open_state_is_refused():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", "state=cleaned")
    assert r.returncode != 0 and stored(tmp)["state"] == "executing", r


def test_the_refusal_names_both_ways_out():
    r = go(board(item("A1")), "set", "A1", "state=done")
    assert "evidence=" in r.stderr and "note=" in r.stderr, r


def test_the_bulk_close_shape_is_refused():
    auto = item("A1", "blocked", check_min=0, evidence="created", by="promise-hook", waiting_on="lead",
                group="auto-filed", text="auto: I'll check the run [ph:abc]")
    tmp = board(auto)
    r = go(tmp, "set", "A1", "state=done")
    assert r.returncode != 0 and stored(tmp)["checked"]["evidence"] == "created", r


def test_evidence_in_the_call_closes_and_becomes_the_check():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=done", "evidence=PR 100 merged")
    assert stored(tmp)["checked"] == {"at": NOW, "by": "lead", "evidence": "PR 100 merged"}


def test_evidence_is_not_kept_as_a_loose_field():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=done", "evidence=PR 100 merged")
    assert "evidence" not in stored(tmp)


def test_by_names_who_gave_the_evidence():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", "state=done", "evidence=job 12 green", "--by", "alpha")
    assert stored(tmp)["checked"]["by"] == "alpha", r


def test_by_defaults_to_the_coordinator():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=done", "evidence=job 12 green")
    assert stored(tmp)["checked"]["by"] == "lead"


def test_note_alone_closes_and_is_stamped_as_the_evidence():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=done", "note=event has since passed")
    assert stored(tmp)["checked"] == {"at": NOW, "by": "lead", "evidence": "event has since passed"}


def test_note_alone_keeps_the_note():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=dropped", "note=overtaken by A12")
    assert stored(tmp)["note"] == "overtaken by A12"


def test_evidence_wins_over_note():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "state=done", "note=closing", "evidence=job 12 green")
    assert stored(tmp)["checked"]["evidence"] == "job 12 green"


def test_an_empty_note_does_not_count():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", "state=done", "note=")
    assert r.returncode != 0 and stored(tmp)["state"] == "executing", r


def test_an_empty_evidence_is_refused():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", "state=done", "evidence=")
    assert r.returncode != 0 and stored(tmp)["state"] == "executing", r


def test_a_check_under_60_min_is_the_evidence():
    tmp = board(item("A1", check_min=59, evidence="job 12 green"))
    r = go(tmp, "set", "A1", "state=done")
    assert r.returncode == 0 and stored(tmp)["checked"]["evidence"] == "job 12 green", r


def test_a_check_over_60_min_is_not_the_evidence():
    tmp = board(item("A1", check_min=61, evidence="job 12 green"))
    r = go(tmp, "set", "A1", "state=done")
    assert r.returncode != 0 and stored(tmp)["state"] == "executing", r


def test_a_note_does_not_replace_a_fresh_check():
    tmp = board(item("A1", check_min=5, evidence="job 12 green"))
    go(tmp, "set", "A1", "state=done", "note=done")
    assert stored(tmp)["checked"]["evidence"] == "job 12 green"


def test_done_to_cleaned_needs_nothing_new():
    tmp = board(item("A1", "done"))
    r = go(tmp, "set", "A1", "state=cleaned")
    assert r.returncode == 0 and stored(tmp)["state"] == "cleaned", r


def test_an_edit_of_a_closed_item_needs_nothing_new():
    tmp = board(item("A1", "done"))
    r = go(tmp, "set", "A1", "recheck_min=")
    assert r.returncode == 0, r


def test_evidence_without_a_close_is_written_as_the_check():
    tmp = board(item("A1"))
    go(tmp, "set", "A1", "evidence=pod still running")
    assert stored(tmp)["checked"]["evidence"] == "pod still running" and stored(tmp)["state"] == "executing"


def test_a_note_alone_still_cannot_take_an_item_off_needs_user():
    tmp = board(item("A1", "needs_user", check_min=120, core="host"))
    r = go(tmp, "set", "A1", "state=done", "note=user said go")
    assert r.returncode != 0 and stored(tmp)["state"] == "needs_user", r


def test_evidence_in_the_call_takes_an_item_off_needs_user():
    tmp = board(item("A1", "needs_user", check_min=120, core="host"))
    r = go(tmp, "set", "A1", "state=done", "evidence=user 09:58: go")
    assert r.returncode == 0 and stored(tmp)["state"] == "done", r


def test_ack_still_closes_without_evidence_in_the_call():
    tmp = board(item("A1", "needs_ack", check_min=6000))
    r = go(tmp, "ack", "A1")
    assert r.returncode == 0 and stored(tmp)["state"] == "done", r


def test_ack_is_stamped_by_the_user():
    tmp = board(item("A1", "needs_ack", check_min=6000))
    go(tmp, "ack", "A1")
    assert stored(tmp)["checked"]["by"] == "user"


if __name__ == "__main__":
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    failed = 0
    for name, fn in tests:
        try:
            fn()
            print(f"ok   {name}")
        except Exception as e:  # a crash in a test counts as a failure, not a stop
            failed += 1
            print(f"FAIL {name}: {str(e)[:300]}")
    print(f"{len(tests) - failed}/{len(tests)} passed")
    sys.exit(1 if failed else 0)
