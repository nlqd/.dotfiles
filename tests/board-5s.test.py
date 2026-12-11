#!/usr/bin/env python3
"""board: active and info text over 160 chars is reported by lint as one summary line, never refused (callers such as
expect.sh file longer text and would fail silently). Why: long lines made the board slow to read.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-5s.test.py  (BOARD_SCRIPT=<path>)"""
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
LONG = "L" * 161


def item(item_id, state, text="Short line"):
    return {"id": item_id, "text": text, "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead"}


def new(tmp, state, text):
    return run(tmp, "new", "--state", state, "--owner", "lead", "--by", "lead", text)


def test_lint_reports_long_lines_in_one_line():
    out = run(board(item("A1", "executing", LONG), item("A2", "info", LONG)), "lint").stdout
    assert [l for l in out.splitlines() if "over 160" in l] == ["2 active lines over 160 chars: A1 A2"], out


def test_lint_counts_info_lines():
    out = run(board(item("A1", "info", LONG)), "lint").stdout
    assert "1 active lines over 160 chars: A1" in out, out


def test_lint_leaves_160_chars():
    out = run(board(item("A1", "executing", "L" * 160)), "lint").stdout
    assert "over 160" not in out, out


def test_new_still_accepts_long_active_text():
    r = new(board(), "executing", LONG)
    assert r.returncode == 0, r


def test_lint_leaves_long_done_text():
    out = run(board(item("A1", "done", LONG)), "lint").stdout
    assert "over 160" not in out, out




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
