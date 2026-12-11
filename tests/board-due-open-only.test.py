#!/usr/bin/env python3
"""board due(): the sweep digest must not list closed items (done, cleaned, dropped); the CLI default is unchanged.
Pure functions on synthetic items, then the CLI on a temp dir; never the real board.
Run: python3 tests/board-due-open-only.test.py  (BOARD_SCRIPT=<path>)"""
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
import importlib.machinery
import importlib.util

LONG_AGO = "2026-10-20T06:00:00+07:00"
AT = dt.datetime(2026, 10, 22, 12, 0, tzinfo=dt.timezone(dt.timedelta(hours=7)))


def load_board_module():
    os.environ["BOARD_DIR"] = tempfile.mkdtemp(prefix="board-test-")
    atexit.register(shutil.rmtree, os.environ["BOARD_DIR"], True)
    sys.dont_write_bytecode = True  # no __pycache__ in the scripts dir, a git checkout
    loader = importlib.machinery.SourceFileLoader("board_under_test", SRC)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


BOARD = load_board_module()


def item(item_id, state, **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": state, "created": LONG_AGO, "updated": LONG_AGO,
            "checked": {"at": LONG_AGO, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


ITEMS = [
    item("A1", "executing"),
    item("A2", "done", recheck_min=480),     # done, with its own short recheck window
    item("A3", "done"),                       # done, default 1440-minute window
    item("A4", "cleaned"),
    item("A5", "dropped"),
    item("A6", "blocked"),
]


def ids(rows):
    return [r["id"] for r in rows]


def test_default_still_lists_a_done_item_whose_window_passed():
    assert {"A2", "A3"} <= set(ids(BOARD.due(ITEMS, at=AT)))


def test_open_only_drops_a_done_item_with_its_own_recheck_min():
    assert "A2" not in ids(BOARD.due(ITEMS, at=AT, open_only=True))


def test_open_only_drops_a_done_item_on_the_default_window():
    assert "A3" not in ids(BOARD.due(ITEMS, at=AT, open_only=True))


def test_open_only_has_no_cleaned_or_dropped_item():
    only_open = ids(BOARD.due(ITEMS, at=AT, open_only=True))
    assert "A4" not in only_open and "A5" not in only_open


def test_open_only_keeps_the_active_items():
    assert {"A1", "A6"} <= set(ids(BOARD.due(ITEMS, at=AT, open_only=True)))


def cli_due(*extra):
    tmp = board(*ITEMS)
    return [line.split("\t")[0] for line in run(tmp, "due", "--limit", "10", *extra).stdout.splitlines()]


def test_the_cli_without_the_flag_lists_the_done_items():
    assert "A2" in cli_due()


def test_the_cli_with_open_only_lists_no_done_item():
    out = cli_due("--open-only")
    assert "A2" not in out and "A1" in out, out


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
