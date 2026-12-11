#!/usr/bin/env python3
"""board: an agent once ran `board set <id> state=done` on the live board only to see whether it would be refused.
--dry-run answers that and writes nothing, and a write to the live board (the default BOARD_DIR) under the tests'
clock (BOARD_NOW) is refused.
Runs the board on a temp dir, never the real board (HOME is the temp dir, so the default BOARD_DIR is inside it).
Run: python3 tests/board-dry-run.test.py  (BOARD_SCRIPT=<path>)"""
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
import pathlib

STAMP = "2026-11-09T10:00:00+07:00"
ITEM = {"id": "A1", "text": "water the office plants", "state": "executing", "created": STAMP,
        "updated": STAMP, "text_at": STAMP, "owner": "lead", "checked": {"at": STAMP, "by": "lead", "evidence": "x"}}


def one_item_board():
    tmp = board(ITEM)
    items = pathlib.Path(tmp, "items.jsonl")
    return tmp, items, items.read_bytes()


def live_board():
    """HOME is the temp dir in run(), so the default BOARD_DIR, the live board, is a dir inside it."""
    home = board()
    live = pathlib.Path(home, ".local/share/agent-circle/board")
    live.mkdir(parents=True)
    items = live / "items.jsonl"
    items.write_text(json.dumps(ITEM) + "\n")
    return home, items, items.read_bytes()


def run_live(home, *args, **env):
    return run(home, *args, BOARD_DIR="", **env)


def test_a_good_set_is_accepted_and_not_written():
    tmp, items, before = one_item_board()
    r = run(tmp, "set", "A1", "state=done", "evidence=df read", "--dry-run")
    assert (r.returncode, items.read_bytes()) == (0, before) and "A1 would be accepted as done" in r.stdout, r


def test_a_refused_set_is_still_refused():
    tmp, items, before = one_item_board()
    r = run(tmp, "set", "A1", "state=done", "--dry-run")
    assert (r.returncode, items.read_bytes()) == (1, before) and "needs its why" in r.stderr, r


def test_a_new_item_is_not_written():
    tmp, items, before = one_item_board()
    r = run(tmp, "new", "read the backup log", "--owner", "lead", "--dry-run")
    assert (r.returncode, items.read_bytes()) == (0, before), r


def test_without_the_flag_the_set_is_written():
    tmp, items, _ = one_item_board()
    r = run(tmp, "set", "A1", "state=done", "evidence=df read")
    assert r.returncode == 0 and json.loads(items.read_text())["state"] == "done", r


def test_the_test_clock_cannot_write_the_live_board():
    home, items, before = live_board()
    r = run_live(home, "set", "A1", "note=x", BOARD_NOW=STAMP)
    assert (r.returncode, items.read_bytes()) == (1, before) and "live board" in r.stderr, r


def test_the_live_board_takes_a_normal_write():
    home, items, _ = live_board()
    r = run_live(home, "set", "A1", "note=x")
    assert r.returncode == 0 and json.loads(items.read_text())["note"] == "x", r


def test_the_test_clock_writes_a_temp_board():
    tmp, _, _ = one_item_board()
    assert run(tmp, "set", "A1", "note=x", at=STAMP).returncode == 0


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
