#!/usr/bin/env python3
"""board: a needs_user text names no internal id. Why: a Needs-you line once named another item's id ("A1000 retry
...") instead of its subject, and the user could not tell what it meant.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-plain.test.py  (BOARD_SCRIPT=<path>)"""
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


def item(item_id, state, text, **extra):
    return {"id": item_id, "text": text, "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


stored = stored_items


def new_needs(text):
    tmp = board()
    return tmp, run(tmp, "new", "--state", "needs_user", "--owner", "lead", "--core", "knowledge", text)


def test_a_text_that_starts_with_another_id_is_refused():
    tmp, r = new_needs("A1000 retry with a longer timeout. pick: retry / stay")
    assert r.returncode != 0 and "A1000" in r.stderr and stored(tmp) == [], r


def test_an_id_inside_the_text_is_refused():
    tmp, r = new_needs("The demo app needs a reinstall (outside A2000 scope). pick: install / hold")
    assert r.returncode != 0 and stored(tmp) == [], r


def test_a_lowercase_or_suffixed_id_is_refused():
    for text in ("Tell Sam the demo page has a typo (draft: a3000 file). pick: I post / you post",
                 "A1500b v2.0.1 is out. pick: ship / hold", "E-2000 host read. pick: go"):
        tmp, r = new_needs(text)
        assert r.returncode != 0 and stored(tmp) == [], (text, r)


def test_a_file_path_or_hardware_name_is_not_an_internal_id():
    tmp, r = new_needs("Brief in lanes/alpha/a3000-cache.md; the X200 box is full. pick: go / wait")
    assert r.returncode == 0, r


def test_a_pr_number_is_not_an_internal_id():
    tmp, r = new_needs("PR #4000: 8 reds, no quota to fix; owners note drafted. pick: post / edit / hold")
    assert r.returncode == 0, r


def test_a_promise_hook_auto_item_with_an_id_is_filed():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", "auto: lead owes user the A3000 sudo step. pick: go")
    assert r.returncode == 0, r


def test_an_id_in_an_item_outside_needs_user_is_filed():
    tmp = board()
    r = run(tmp, "new", "--state", "executing", "--owner", "lead", "A1000 retry after the practice run")
    assert r.returncode == 0, r


def test_moving_an_item_with_an_id_into_needs_user_is_refused():
    tmp = board(item("A1", "executing", "E2000 host read. pick: go"))
    r = run(tmp, "set", "A1", "state=needs_user", "core=host")
    assert r.returncode != 0 and stored(tmp)[0]["state"] == "executing", r


def test_another_field_of_an_old_needs_user_item_with_an_id_still_changes():
    tmp = board(item("A1", "needs_user", "A1000 retry. pick: go", core="knowledge"))
    r = run(tmp, "set", "A1", "owner=beta")
    assert r.returncode == 0 and stored(tmp)[0]["owner"] == "beta", r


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
