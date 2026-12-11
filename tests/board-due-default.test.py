#!/usr/bin/env python3
"""board: an item that goes into an open state gets a due time unless one is given (next working day 10:00; blocked
two days), so no open item sits without a time someone will look at it again.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-due-default.test.py  (BOARD_SCRIPT=<path>)"""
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
THURSDAY = "2026-11-26T11:00:00+07:00"
FRIDAY = "2026-11-27T11:00:00+07:00"


def item(item_id, state, **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "alpha", **extra}


def go(tmp, *args, at=THURSDAY):
    return run(tmp, *args, at=at)


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def test_new_executing_gets_next_working_day_10():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "build the thing")
    assert stored(tmp, r.stdout.strip())["due"] == "2026-11-27T10:00:00+07:00", r


def test_new_asked_gets_a_default_due():
    tmp = board()
    r = go(tmp, "new", "--state", "asked", "--owner", "alpha", "look at the thing")
    assert stored(tmp, r.stdout.strip()).get("due") == "2026-11-27T10:00:00+07:00", r


def test_friday_rolls_to_monday():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "build the thing", at=FRIDAY)
    assert stored(tmp, r.stdout.strip())["due"] == "2026-11-30T10:00:00+07:00", r


def test_stdout_is_still_only_the_id():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "build the thing")
    assert r.stdout.strip() == "A1", r


def test_the_default_is_printed_on_stderr():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "build the thing")
    assert "A1 due 2026-11-27T10:00:00+07:00 (default" in r.stderr, r


def test_new_blocked_gets_two_working_days():
    tmp = board()
    r = go(tmp, "new", "--state", "blocked", "--owner", "alpha", "--waiting-on", "alpha", "wait on the thing")
    assert stored(tmp, r.stdout.strip())["due"] == "2026-11-30T10:00:00+07:00", r


def test_new_with_an_explicit_due_keeps_it():
    tmp = board()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "--due", "2026-12-01T15:00+07:00", "build the thing")
    assert stored(tmp, r.stdout.strip())["due"] == "2026-12-01T15:00+07:00", r


def test_set_into_executing_gets_a_default_due():
    tmp = board(item("A1", "blocked"))
    r = go(tmp, "set", "A1", "state=executing")
    assert stored(tmp, "A1").get("due") == "2026-11-27T10:00:00+07:00", r


def test_set_with_due_in_the_same_call_wins():
    tmp = board(item("A1", "blocked"))
    r = go(tmp, "set", "A1", "state=executing", "due=2026-12-02T09:00+07:00")
    assert stored(tmp, "A1")["due"] == "2026-12-02T09:00+07:00", r


def test_set_keeps_a_due_already_on_the_item():
    tmp = board(item("A1", "blocked", due="2026-12-03T10:00:00+07:00"))
    r = go(tmp, "set", "A1", "state=executing")
    assert stored(tmp, "A1")["due"] == "2026-12-03T10:00:00+07:00", r


def test_set_without_a_state_change_adds_no_due():
    tmp = board(item("A1", "executing"))
    r = go(tmp, "set", "A1", "owner=beta")
    assert "due" not in stored(tmp, "A1"), r


def test_a_bad_due_is_refused():
    tmp = board(item("A1", "executing"))
    r = go(tmp, "set", "A1", "due=tomorrow")
    assert r.returncode != 0 and "due" not in stored(tmp, "A1"), r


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
