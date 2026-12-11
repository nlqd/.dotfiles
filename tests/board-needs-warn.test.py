#!/usr/bin/env python3
"""board: a move onto needs_user past 15 items warns and names the 3 oldest to re-check first. It never refuses: every
pick goes on the list at once. Why: the list once grew past 20, most of it already decided.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-needs-warn.test.py  (BOARD_SCRIPT=<path>)"""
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

TEXT = "Pick the retry window for the nightly copy"


def ago(hours):
    return (dt.datetime.now(dt.timezone(dt.timedelta(hours=7))) - dt.timedelta(hours=hours)).isoformat()


def item(n, state="needs_user", hours_old=1):
    stamp = ago(hours_old)
    row = {"id": f"A{n}", "text": TEXT, "state": state, "created": stamp, "updated": stamp, "text_at": stamp,
           "checked": {"at": stamp, "by": "beta", "evidence": "x"}, "owner": "beta"}
    if state == "needs_user":
        row["core"] = "people"
    return row


def needs(n):
    """n needs_user items, A1 the oldest."""
    return [item(i, hours_old=n + 10 - i) for i in range(1, n + 1)]


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def move_in(tmp, **env):
    return run(tmp, "set", "A90", "state=needs_user", "core=people", f"text={TEXT}", **env)


def test_move_past_15_warns():
    tmp = board(*needs(15), item(90, state="asked"))
    assert "Needs you now holds 16" in move_in(tmp).stderr


def test_move_past_15_still_lands():
    tmp = board(*needs(15), item(90, state="asked"))
    r = move_in(tmp)
    assert (r.returncode, stored(tmp, "A90")["state"]) == (0, "needs_user"), r


def test_warning_names_the_3_oldest_oldest_first():
    tmp = board(*needs(15), item(90, state="asked"))
    line = move_in(tmp).stderr
    assert line.index("A1 ") < line.index("A2 ") < line.index("A3 ") and "A4 " not in line, line


def test_move_to_15_is_quiet():
    tmp = board(*needs(14), item(90, state="asked"))
    assert "Needs you now holds" not in move_in(tmp).stderr


def test_new_past_15_warns_and_files():
    tmp = board(*needs(15))
    # its own text: the same text 16 times is a re-ask, which the dup check refuses
    r = run(tmp, "new", "--state", "needs_user", "--core", "people", "Pick the owner for the plant watering rota")
    assert r.returncode == 0 and "Needs you now holds 16" in r.stderr, r


def test_other_moves_with_a_long_list_are_quiet():
    tmp = board(*needs(20), item(90, state="asked"))
    assert "Needs you now holds" not in run(tmp, "set", "A90", "state=executing").stderr


def test_zero_turns_it_off():
    tmp = board(*needs(15), item(90, state="asked"))
    assert "Needs you now holds" not in move_in(tmp, BOARD_NEEDS_WARN="0").stderr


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
