#!/usr/bin/env python3
"""board: `set <id> text=` used for a status line once wiped titles three times in one day, each restored from git by
hand. text= has to keep half of the old title's words unless --retitle, and a status goes in note=, shown after
the title on the board line.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-retitle.test.py  (BOARD_SCRIPT=<path>)"""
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
TITLE = ("demo app follow-up: STOP the nightly photo export when photos/ has untracked or hidden files "
         "(ls --all --recursive photos in export_photos.sh)")


def item(item_id, text=TITLE, **extra):
    return {"id": item_id, "text": text, "state": "executing", "created": STAMP, "updated": STAMP, "text_at": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


def stored(tmp):
    return {i["id"]: i for i in stored_items(tmp)}


def test_a_status_line_in_text_is_refused():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "text=moved: demo folder move in progress (step 1 waits on the printer), resume after")
    assert r.returncode != 0, r


def test_a_refused_text_leaves_the_title():
    tmp = board(item("A1"))
    run(tmp, "set", "A1", "text=moved: demo folder move in progress (step 1 waits on the printer), resume after")
    assert stored(tmp)["A1"]["text"] == TITLE


def test_the_refusal_names_note_and_retitle():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "text=moved: demo folder move in progress, resume after")
    assert "note=" in r.stderr and "--retitle" in r.stderr, r


def test_a_title_cut_to_a_prefix_plus_a_note_is_refused():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "text=demo app follow-up: STOP the nightly photo export when (moved: #100 folder move)")
    assert r.returncode != 0, r


def test_an_empty_text_is_refused():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "text=")
    assert r.returncode != 0 and "Traceback" not in r.stderr and stored(tmp)["A1"]["text"] == TITLE, r


def test_a_reworded_prefix_passes():
    tmp = board(item("A1"))
    new = "photo follow-up: STOP the nightly photo export when photos/ has untracked or hidden files (export_photos.sh)"
    r = run(tmp, "set", "A1", f"text={new}")
    assert r.returncode == 0 and stored(tmp)["A1"]["text"] == new, r


def test_an_appended_status_passes():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", f"text={TITLE} (auto-closed after 72 h, never claimed)")
    assert r.returncode == 0, r


def test_retitle_replaces_the_title():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "--retitle", "text=Dropped: nobody owns the demo export any more")
    assert r.returncode == 0 and stored(tmp)["A1"]["text"].startswith("Dropped: nobody"), r


def test_retitle_without_text_exits_2_and_changes_nothing():
    tmp = board(item("A1"))
    before = stored(tmp)
    r = run(tmp, "set", "A1", "--retitle", "note=a new title by mistake")
    assert r.returncode == 2 and "needs text=" in r.stderr and stored(tmp) == before, r


def test_note_keeps_the_title():
    tmp = board(item("A1"))
    r = run(tmp, "set", "A1", "note=moved: #100 folder move")
    got = stored(tmp)["A1"]
    assert r.returncode == 0 and got["text"] == TITLE and got["note"] == "moved: #100 folder move", r


def test_the_board_line_shows_the_note_after_the_title():
    tmp = board(item("A1", note="moved: #100 folder move"))
    r = run(tmp, "render")
    line = next(l for l in r.stdout.splitlines() if "A1." in l)
    assert line.index("STOP the nightly") < line.index("moved: #100 folder move"), r.stdout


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
