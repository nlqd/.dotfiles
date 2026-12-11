#!/usr/bin/env python3
"""board backfill-due: for a board that predates dues, give every open item with no due a slot over the next working
days, stalest first, so the first overdue sweep is not a flood. Dry run by default; `updated` stays as it was.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-backfill-due.test.py  (BOARD_SCRIPT=<path>)"""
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
import collections

NOW = "2026-11-26T11:00:00+07:00"


def item(n, state="executing", **extra):
    stamp = f"2026-11-{1 + n % 20:02d}T10:{n % 60:02d}:00+07:00"
    return {"id": f"A{n}", "text": f"A{n} text", "state": state, "created": stamp, "updated": stamp,
            "checked": {"at": stamp, "by": "lead", "evidence": "x"}, "owner": "alpha", **extra}


def backfill(tmp, *extra):
    return run(tmp, "backfill-due", "--working-days", "3", *extra, at=NOW)


def stored(tmp):
    return {i["id"]: i for i in stored_items(tmp)}


def test_dry_run_writes_nothing():
    tmp = board(*(item(n) for n in range(1, 31)))
    before = stored(tmp)
    backfill(tmp)
    assert stored(tmp) == before


def test_apply_gives_every_open_item_a_due():
    tmp = board(*(item(n, "executing" if n % 2 else "asked") for n in range(1, 31)))
    backfill(tmp, "--apply")
    assert all("due" in i for i in stored(tmp).values())


def test_closed_items_get_none():
    tmp = board(item(1, "done"), item(2, "cleaned"), item(3, "dropped"))
    backfill(tmp, "--apply")
    assert not any("due" in i for i in stored(tmp).values())


def test_an_existing_due_is_kept():
    tmp = board(item(1, due="2026-12-10T10:00:00+07:00"))
    backfill(tmp, "--apply")
    assert stored(tmp)["A1"]["due"] == "2026-12-10T10:00:00+07:00"


def test_spread_covers_three_working_days_skipping_the_weekend():
    tmp = board(*(item(n) for n in range(1, 31)))
    backfill(tmp, "--apply")
    days = collections.Counter(i["due"][:10] for i in stored(tmp).values())
    assert sorted(days) == ["2026-11-27", "2026-11-30", "2026-12-01"] and max(days.values()) <= 10, days


def test_slots_are_within_10_to_17():
    tmp = board(*(item(n) for n in range(1, 31)))
    backfill(tmp, "--apply")
    hours = {int(i["due"][11:13]) for i in stored(tmp).values()}
    assert min(hours) >= 10 and max(hours) <= 17, hours


def test_stalest_gets_the_earliest_due():
    tmp = board(item(5), item(1), item(3))
    backfill(tmp, "--apply")
    s = stored(tmp)
    assert s["A1"]["due"] <= s["A3"]["due"] <= s["A5"]["due"], s


def test_apply_does_not_bump_updated():
    tmp = board(item(1))
    before = stored(tmp)["A1"]["updated"]
    backfill(tmp, "--apply")
    assert stored(tmp)["A1"]["updated"] == before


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
