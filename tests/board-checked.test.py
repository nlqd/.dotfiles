#!/usr/bin/env python3
"""board: `set <id> checked=<text>` once stored a string where every reader expects the {at, by, evidence} object
that `board check` writes, and `board lint` crashed on it, so the sweep lost its lint rows. set refuses checked=,
and lint reports a check that is not an object instead of crashing.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-checked.test.py  (BOARD_SCRIPT=<path>)"""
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

STAMP = "2026-11-09T10:00:00+07:00"
STRING_CHECK = "#100 merged abc1234"


def item(item_id, state, **extra):
    return {"id": item_id, "text": "a task", "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


def test_set_checked_is_refused():
    tmp = board(item("A1", "executing"))
    r = run(tmp, "set", "A1", f"checked={STRING_CHECK}")
    assert r.returncode != 0 and "board check" in r.stderr, r


def test_set_checked_leaves_the_check_as_it_was():
    tmp = board(item("A1", "executing"))
    run(tmp, "set", "A1", f"checked={STRING_CHECK}")
    assert stored_items(tmp)[0]["checked"] == {"at": STAMP, "by": "lead", "evidence": "x"}


def test_lint_reports_a_check_that_is_not_an_object():
    tmp = board(item("A1", "done", checked=STRING_CHECK))
    r = run(tmp, "lint")
    assert "A1: checked is not a check" in r.stdout and "Traceback" not in r.stderr, r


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
