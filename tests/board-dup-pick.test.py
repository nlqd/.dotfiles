#!/usr/bin/env python3
"""board: the user once re-answered picks already made. A new needs_user item that shares 3 or more content words with
a pick (an item with core set) of the last 14 days is refused, and the matches are printed, unless
--not-dup "<id> <why>" says why it is a new pick.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-dup-pick.test.py  (BOARD_SCRIPT=<path>)"""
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

PRIOR = "Demo printer secret: keep the admin password on the spare laptop, or move it? pick: keep / move"
AGAIN = "Printer secret for the demo: keep the admin password where it is? pick: keep / move"
OTHER = "Office plant order: open a ticket with facilities? pick: yes / no"


def ago(days):
    return (dt.datetime.now(dt.timezone(dt.timedelta(hours=7))) - dt.timedelta(days=days)).isoformat()


def item(n, text, state="done", days_old=3, core="secret"):
    stamp = ago(days_old)
    row = {"id": f"A{n}", "text": text, "state": state, "created": stamp, "updated": stamp, "text_at": stamp,
           "checked": {"at": stamp, "by": "lead", "evidence": "x"}, "owner": "lead"}
    if core:
        row["core"] = core
    return row


def file_pick(tmp, text, *extra):
    return run(tmp, "new", "--state", "needs_user", "--owner", "lead", "--core", "secret", *extra, text)


def ids(tmp):
    return [i["id"] for i in stored_items(tmp)]


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def test_a_pick_like_a_decided_one_is_refused():
    tmp = board(item(10, PRIOR))
    r = file_pick(tmp, AGAIN)
    assert (r.returncode != 0, ids(tmp)) == (True, ["A10"]), r.stderr


def test_the_refusal_names_the_earlier_pick():
    tmp = board(item(10, PRIOR))
    assert "A10" in file_pick(tmp, AGAIN).stderr


def test_not_dup_with_an_id_and_a_reason_files_it():
    tmp = board(item(10, PRIOR))
    r = file_pick(tmp, AGAIN, "--not-dup", "A10 the laptop changed after the move")
    assert stored(tmp, r.stdout.strip())["not_dup"] == "A10 the laptop changed after the move", r


def test_not_dup_without_a_reason_is_refused():
    tmp = board(item(10, PRIOR))
    r = file_pick(tmp, AGAIN, "--not-dup", "A10")
    assert (r.returncode != 0, ids(tmp)) == (True, ["A10"]), r.stderr


def test_an_unrelated_pick_is_filed():
    tmp = board(item(10, PRIOR))
    assert file_pick(tmp, OTHER).returncode == 0


def test_two_shared_words_are_not_enough():
    tmp = board(item(10, PRIOR))
    assert file_pick(tmp, "Laptop secret for the office plant: rotate it? pick: rotate / keep").returncode == 0


def test_a_pick_older_than_14_days_does_not_count():
    tmp = board(item(10, PRIOR, days_old=15))
    assert file_pick(tmp, AGAIN).returncode == 0


def test_an_item_that_was_never_a_pick_does_not_count():
    tmp = board(item(10, PRIOR, state="executing", core=None))
    assert file_pick(tmp, AGAIN).returncode == 0


def test_a_non_pick_item_is_not_checked():
    tmp = board(item(10, PRIOR))
    r = run(tmp, "new", "--state", "executing", "--owner", "beta", "Demo printer secret: keep the admin password, check it")
    assert r.returncode == 0, r.stderr


def test_at_most_three_matches_are_printed():
    tmp = board(*(item(n, PRIOR) for n in range(10, 15)))
    printed = [i for i in ("A10", "A11", "A12", "A13", "A14") if i in file_pick(tmp, AGAIN).stderr]
    assert len(printed) == 3, printed


def test_an_auto_item_is_not_checked():
    tmp = board(item(10, PRIOR))
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", "auto: " + AGAIN)
    assert r.returncode == 0, r.stderr


def test_four_letter_words_do_not_count():
    tmp = board(item(10, PRIOR))
    assert file_pick(tmp, "Demo move for the plant: keep it? pick: keep / move").returncode == 0


def test_common_words_do_not_count():
    tmp = board(item(10, "Please say today what we should do about the backup? pick: run / wait"))
    assert file_pick(tmp, "Please say today what the office should send? pick: send / hold").returncode == 0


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
