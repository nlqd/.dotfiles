#!/usr/bin/env python3
"""board: warn when a lane holds more than 25 active items (due within 48 h or none). Warn only, never refuse.
Why: one lane once carried a dozen asks while three others sat idle.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-wip.test.py  (BOARD_SCRIPT=<path>)"""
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

STAMP = "2026-11-29T09:00:00+07:00"
TEXT = "Build the ledger chart"


def item(n, owner, state="asked"):
    return {"id": f"A{n}", "text": TEXT, "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "beta", "evidence": "x"}, "owner": owner}


def full(owner, n=25):
    return [item(i, owner) for i in range(1, n + 1)]


def test_new_over_the_cap_warns_and_still_files():
    tmp = board(*full("alpha"))
    # a Tuesday: on a Friday the default due is Monday, past the 48 h horizon, so the new item would not count
    r = run(tmp, "new", "--state", "asked", "--owner", "alpha", TEXT, at="2026-12-01T09:00:00+07:00")
    assert "WIP cap" in r.stderr and len(stored_items(tmp)) == 26, r


def test_new_at_the_cap_is_quiet():
    tmp = board(*full("alpha", 24))
    r = run(tmp, "new", "--state", "asked", "--owner", "alpha", TEXT)
    assert "WIP cap" not in r.stderr, r


def test_new_for_another_lane_is_quiet():
    tmp = board(*full("alpha"))
    r = run(tmp, "new", "--state", "asked", "--owner", "beta", TEXT)
    assert "WIP cap" not in r.stderr, r


def test_needs_user_items_do_not_count():
    tmp = board(*[item(i, "alpha", "needs_user") for i in range(1, 30)])
    r = run(tmp, "new", "--state", "asked", "--owner", "alpha", TEXT)
    assert "WIP cap" not in r.stderr, r


def test_set_owner_onto_a_full_lane_warns():
    tmp = board(*full("alpha"), item(99, "beta"))
    r = run(tmp, "set", "A99", "owner=alpha")
    assert "WIP cap" in r.stderr and r.returncode == 0, r


def test_set_on_a_full_lane_that_changes_no_load_is_quiet():
    tmp = board(*full("alpha", 26))
    r = run(tmp, "set", "A1", "text=Build the ledger chart today")
    assert "WIP cap" not in r.stderr, r


def test_load_marks_the_lane_over_the_cap():
    tmp = board(*full("alpha", 26), *full("beta", 3))
    r = run(tmp, "load")
    lines = dict(line.split("\t", 1) for line in r.stdout.splitlines())
    assert "over" in lines["alpha"] and "over" not in lines["beta"], r


def load_at(tmp, at):
    r = run(tmp, "load", at=at)
    return dict(line.split("\t")[:2] for line in r.stdout.splitlines())


def test_load_skips_an_item_due_more_than_48_h_ahead():
    tmp = board(item(1, "beta"), dict(item(2, "beta"), due="2026-12-07T10:00:00+07:00"))
    assert load_at(tmp, "2026-11-29T09:00:00+07:00")["beta"] == "1"


def test_load_counts_an_item_due_within_48_h():
    tmp = board(item(1, "beta"), dict(item(2, "beta"), due="2026-12-01T08:00:00+07:00"))
    assert load_at(tmp, "2026-11-29T09:00:00+07:00")["beta"] == "2"


def test_load_counts_an_overdue_item():
    tmp = board(dict(item(1, "beta"), due="2026-11-20T10:00:00+07:00"))
    assert load_at(tmp, "2026-11-29T09:00:00+07:00")["beta"] == "1"


def test_the_warning_is_off_with_cap_zero():
    tmp = board(*full("alpha"))
    r = run(tmp, "new", "--state", "asked", "--owner", "alpha", TEXT, BOARD_WIP_CAP="0")
    assert "WIP cap" not in r.stderr, r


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
