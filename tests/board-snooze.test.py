#!/usr/bin/env python3
"""board: a due on a Saturday or Sunday is refused unless that day is marked as worked, and the 4th re-date of an
overdue item is refused unless the same call hands it on, closes it or puts it on Needs you. Why: items once went
overdue on a weekend nobody worked, and overdue items were re-dated again and again with no decision.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-snooze.test.py  (BOARD_SCRIPT=<path>)"""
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

STAMP = "2026-11-20T10:00:00+07:00"
THURSDAY = "2026-12-03T11:00:00+07:00"
PAST_DUE = "2026-12-02T10:00:00+07:00"
SATURDAY_DUE = "2026-12-05T12:00:00+07:00"
SUNDAY_DUE = "2026-12-06T09:00:00+07:00"
MONDAY_DUE = "2026-12-07T12:00:00+07:00"


def item(item_id, state="executing", **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "alpha", **extra}


def go(tmp, *args):
    return run(tmp, *args, at=THURSDAY, BOARD_WEEKEND_OK_DIR=os.path.join(tmp, "worked"))


def mark_worked(tmp, day):
    os.makedirs(os.path.join(tmp, "worked"), exist_ok=True)
    open(os.path.join(tmp, "worked", f"weekend-ok-{day}"), "w").close()


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def test_set_refuses_a_saturday_due():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", f"due={SATURDAY_DUE}")
    assert r.returncode != 0 and "weekend" in r.stderr, r


def test_set_refuses_a_sunday_due():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", f"due={SUNDAY_DUE}")
    assert r.returncode != 0 and "weekend" in r.stderr, r


def test_new_refuses_a_weekend_due():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "--due", SATURDAY_DUE, "build the thing")
    assert r.returncode != 0 and "weekend" in r.stderr, r


def test_set_takes_a_due_on_a_weekend_marked_as_working():
    tmp = board(item("A1"))
    mark_worked(tmp, "2026-12-05")
    r = go(tmp, "set", "A1", f"due={SATURDAY_DUE}")
    assert r.returncode == 0 and stored(tmp, "A1")["due"] == SATURDAY_DUE, r


def test_a_working_saturday_does_not_open_the_sunday():
    tmp = board(item("A1"))
    mark_worked(tmp, "2026-12-05")
    r = go(tmp, "set", "A1", f"due={SUNDAY_DUE}")
    assert r.returncode != 0 and "weekend" in r.stderr, r


def test_set_takes_a_weekday_due():
    tmp = board(item("A1"))
    r = go(tmp, "set", "A1", f"due={MONDAY_DUE}")
    assert r.returncode == 0 and stored(tmp, "A1")["due"] == MONDAY_DUE, r


def test_third_redate_of_an_overdue_item_still_goes_through():
    tmp = board(item("A1", due=PAST_DUE, snoozes=2))
    r = go(tmp, "set", "A1", f"due={MONDAY_DUE}", "note=waiting on the run")
    assert r.returncode == 0 and stored(tmp, "A1")["snoozes"] == 3, r


def test_fourth_redate_of_an_overdue_item_is_refused():
    tmp = board(item("A1", due=PAST_DUE, snoozes=3))
    r = go(tmp, "set", "A1", f"due={MONDAY_DUE}", "note=still waiting")
    assert r.returncode != 0 and "4th" in r.stderr and stored(tmp, "A1")["due"] == PAST_DUE, r


def test_fourth_redate_goes_through_when_the_item_is_handed_on():
    tmp = board(item("A1", due=PAST_DUE, snoozes=3))
    r = go(tmp, "set", "A1", f"due={MONDAY_DUE}", "owner=beta", "note=handed to beta")
    assert r.returncode == 0 and stored(tmp, "A1")["owner"] == "beta", r


def test_redate_of_an_item_not_yet_due_is_not_a_snooze():
    tmp = board(item("A1", due=MONDAY_DUE, snoozes=5))
    r = go(tmp, "set", "A1", "due=2026-12-08T12:00:00+07:00")
    assert r.returncode == 0 and stored(tmp, "A1")["snoozes"] == 5, r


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
