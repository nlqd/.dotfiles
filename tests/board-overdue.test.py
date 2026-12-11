#!/usr/bin/env python3
"""board overdue: lists open items past their due, once per due, so the sweep can tell each owner once. Writing the
told mark must not bump `updated`: a review metric counts items not updated in 24 h, and a bookkeeping write would
fake it. Runs the board on a temp dir, never the real board. Run: python3 tests/board-overdue.test.py  (BOARD_SCRIPT=<path>)"""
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
NOW = "2026-11-26T11:00:00+07:00"
PAST = "2026-11-26T10:00:00+07:00"
LATER = "2026-11-26T12:00:00+07:00"


def item(item_id, state, **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "alpha", **extra}


def go(tmp, *args):
    return run(tmp, *args, at=NOW)


def ids(r):
    return [line.split("\t")[0] for line in r.stdout.splitlines() if line.strip()]


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def test_a_passed_due_is_listed():
    assert ids(go(board(item("A1", "executing", due=PAST)), "overdue")) == ["A1"]


def test_a_future_due_is_not_listed():
    assert ids(go(board(item("A1", "executing", due=LATER)), "overdue")) == []


def test_the_row_names_owner_and_due():
    assert go(board(item("A1", "executing", due=PAST)), "overdue").stdout.split("\t")[1:3] == ["alpha", PAST]


def test_closed_states_are_not_listed():
    tmp = board(*(item(f"A{n}", s, due=PAST) for n, s in enumerate(["done", "cleaned", "dropped", "info"], 1)))
    assert ids(go(tmp, "overdue")) == []


def test_blocked_and_verifying_are_listed():
    tmp = board(item("A1", "blocked", due=PAST), item("A2", "verifying", due=PAST))
    assert ids(go(tmp, "overdue")) == ["A1", "A2"]


def test_mark_lists_it_once():
    tmp = board(item("A1", "executing", due=PAST))
    go(tmp, "overdue", "--mark")
    assert ids(go(tmp, "overdue")) == []


def test_moving_the_due_rearms_it():
    tmp = board(item("A1", "executing", due=PAST))
    go(tmp, "overdue", "--mark")
    go(tmp, "check", "A1", "--evidence", "still running")  # a past due moves only after a fresh check
    go(tmp, "set", "A1", "due=2026-11-26T10:30:00+07:00")
    assert ids(go(tmp, "overdue")) == ["A1"]


def test_mark_does_not_bump_updated():
    tmp = board(item("A1", "executing", due=PAST))
    go(tmp, "overdue", "--mark")
    assert stored(tmp, "A1")["updated"] == STAMP


def test_a_due_without_offset_reads_as_local_time():
    tmp = board(item("A1", "executing", due="2026-11-26T10:00"))
    assert ids(go(tmp, "overdue")) == ["A1"]


def test_count_prints_items_and_owners():
    tmp = board(item("A1", "executing", due=PAST), item("A2", "asked", due=PAST, owner="beta"),
                item("A3", "executing", due=LATER))
    assert go(tmp, "overdue", "--count").stdout.split()[:2] == ["2", "2"]


def test_count_ignores_the_told_mark():
    tmp = board(item("A1", "executing", due=PAST))
    go(tmp, "overdue", "--mark")
    assert go(tmp, "overdue", "--count").stdout.split()[0] == "1"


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
