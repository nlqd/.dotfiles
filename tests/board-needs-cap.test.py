#!/usr/bin/env python3
"""board: Needs-you lines stay within NEEDS_MAX_CHARS (100): lint reports them and new/set refuse them. Why: longer
lines made the list hard to read; detail goes in a linked file.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-needs-cap.test.py  (BOARD_SCRIPT=<path>)"""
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

# Half an hour after the items' stamp: the text is fresh and the check is recent, so only the length decides.
SOON = "2026-11-05T10:30:00+07:00"
SHORT = "Short ask. pick: go / no"
LONG = "Long ask " + "x" * 120 + " pick: go / no"


def item(item_id, state, text):
    stamp = "2026-11-05T10:00:00+07:00"
    return {"id": item_id, "text": text, "state": state, "created": stamp, "updated": stamp,
            "checked": {"at": stamp, "by": "lead", "evidence": "x"}, "owner": "lead"}


def test_new_refuses_a_long_needs_user_line():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--core", "secret", "--owner", "lead", "--by", "lead", LONG)
    assert r.returncode != 0 and "max 100" in r.stderr and stored_items(tmp) == [], r


def test_new_accepts_a_short_needs_user_line():
    r = run(board(), "new", "--state", "needs_user", "--core", "secret", "--owner", "lead", "--by", "lead", SHORT)
    assert r.returncode == 0, r


def test_new_accepts_a_long_line_outside_needs():
    r = run(board(), "new", "--state", "executing", "--owner", "lead", "--by", "lead", LONG)
    assert r.returncode == 0, r


def test_set_refuses_moving_a_long_item_into_needs():
    tmp = board(item("A1", "executing", LONG))
    r = run(tmp, "set", "A1", "state=needs_user", "core=host", at=SOON)
    assert r.returncode != 0 and "max 100" in r.stderr, r


def test_set_lets_a_long_needs_item_leave_needs():
    r = run(board(item("A1", "needs_user", LONG)), "set", "A1", "state=done", at=SOON)
    assert r.returncode == 0, r


def test_lint_reports_a_long_needs_line():
    r = run(board(item("A1", "needs_user", LONG)), "lint")
    assert "A1: Needs-you line is" in r.stdout, r


def test_the_limit_line_stays_readable_by_expect_sh():
    with open(SRC) as f:
        assert "NEEDS_MAX_CHARS = 100\n" in f.read()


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
