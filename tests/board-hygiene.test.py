#!/usr/bin/env python3
"""board: refuses the moves that hid the user's calls in blocked, snoozed overdue items and left items with no live
owner. text_at moves only with the words; Needs you takes only text read in the last day; blocked names what it
waits on; leaving Needs you needs a fresh check; every open state gets a due; a past due is not moved bare; owners
can act. Why: asks sat in blocked for days with stale text, then reached the user unread.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-hygiene.test.py  (BOARD_SCRIPT=<path>)"""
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

NOW = "2026-11-26T12:00:00+07:00"  # a Thursday
HYGIENE_ROSTER = ("# lane\tpane\tkind\tlauncher\tsession\tcwd\n"
                  "alpha\tcircle:2.1\ttask\tclaude\t-\t-\n"
                  "beta\tcircle:3.1\ttask\tclaude\t-\t-\n"
                  "#gone\tcircle:4.1\ttask\tclaude\t-\t-\n")


def ago(hours):
    return (dt.datetime.fromisoformat(NOW) - dt.timedelta(hours=hours)).isoformat()


def item(item_id, state, text_hours=1.0, check_hours=1.0, evidence="looked", **extra):
    out = {"id": item_id, "text": f"{item_id} text, pick: yes/no", "state": state, "created": ago(500),
           "updated": ago(1), "text_at": ago(text_hours), "owner": "alpha", "core": "host",
           "checked": {"at": ago(check_hours), "by": "lead", "evidence": evidence}}
    out.update(extra)
    return {k: v for k, v in out.items() if v is not None}


def make(*items):
    return board(*items, roster=HYGIENE_ROSTER)


def go(tmp, *args, at=NOW):
    return run(tmp, *args, at=at)


def stored(tmp, item_id):
    return next(i for i in stored_items(tmp) if i["id"] == item_id)


def refused(r):
    return r.returncode != 0 and "refused" in r.stderr


# Rule 1: text_at moves with the text and nothing else.

def test_new_stamps_text_at():
    tmp = make()
    r = go(tmp, "new", "--state", "executing", "--owner", "alpha", "build it")
    assert stored(tmp, r.stdout.strip()).get("text_at") == NOW, r


def test_new_text_stamps_text_at():
    tmp = make(item("A1", "executing", text_hours=30))
    go(tmp, "set", "A1", "--retitle", "text=new words")
    assert stored(tmp, "A1")["text_at"] == NOW


def test_same_text_keeps_text_at():
    tmp = make(item("A1", "executing", text_hours=30))
    go(tmp, "set", "A1", "text=A1 text, pick: yes/no")
    assert stored(tmp, "A1")["text_at"] == ago(30)


def test_owner_move_keeps_text_at():
    tmp = make(item("A1", "executing", text_hours=30))
    go(tmp, "set", "A1", "owner=beta")
    assert stored(tmp, "A1")["text_at"] == ago(30)


# Rule 2: Needs you gets only text read in the last day (new text, or a reread: check).

def test_stale_text_to_needs_user_refused():
    tmp = make(item("A1", "blocked", text_hours=25, waiting_on="alpha"))
    assert refused(go(tmp, "set", "A1", "state=needs_user"))


def test_fresh_text_to_needs_user_passes():
    tmp = make(item("A1", "blocked", text_hours=23, waiting_on="alpha"))
    r = go(tmp, "set", "A1", "state=needs_user")
    assert r.returncode == 0, r.stderr


def test_stale_text_with_new_text_passes():
    tmp = make(item("A1", "blocked", text_hours=25, waiting_on="alpha"))
    r = go(tmp, "set", "A1", "state=needs_user", "text=reworded, pick: yes/no")
    assert r.returncode == 0, r.stderr


def test_stale_text_with_reread_check_passes():
    tmp = make(item("A1", "blocked", text_hours=25, check_hours=23, evidence="reread: still true", waiting_on="alpha"))
    r = go(tmp, "set", "A1", "state=needs_user")
    assert r.returncode == 0, r.stderr


def test_plain_check_is_not_a_reread():
    tmp = make(item("A1", "blocked", text_hours=25, check_hours=1, evidence="looked", waiting_on="alpha"))
    assert refused(go(tmp, "set", "A1", "state=needs_user"))


def test_old_reread_check_does_not_count():
    tmp = make(item("A1", "blocked", text_hours=25, check_hours=25, evidence="reread: true", waiting_on="alpha"))
    assert refused(go(tmp, "set", "A1", "state=needs_user"))


def test_refused_move_writes_nothing():
    tmp = make(item("A1", "blocked", text_hours=25, waiting_on="alpha"))
    go(tmp, "set", "A1", "state=needs_user")
    assert stored(tmp, "A1")["state"] == "blocked"


# Rule 3: blocked says what it waits on; waits on the user go on Needs you.

def test_blocked_without_waiting_on_refused():
    tmp = make(item("A1", "executing"))
    assert refused(go(tmp, "set", "A1", "state=blocked"))


def test_blocked_with_waiting_on_passes():
    tmp = make(item("A1", "executing"))
    r = go(tmp, "set", "A1", "state=blocked", "waiting_on=alpha")
    assert r.returncode == 0, r.stderr


def test_blocked_item_keeping_its_waiting_on_passes():
    tmp = make(item("A1", "blocked", waiting_on="alpha"))
    r = go(tmp, "set", "A1", "--retitle", "text=more words")
    assert r.returncode == 0, r.stderr


def test_new_blocked_without_waiting_on_refused():
    tmp = make()
    assert refused(go(tmp, "new", "--state", "blocked", "--owner", "alpha", "stuck on x"))


def test_waiting_on_the_user_outside_needs_user_refused():
    tmp = make(item("A1", "executing"))
    assert refused(go(tmp, "set", "A1", "state=blocked", "waiting_on=user"))


# Rule 4: leaving Needs you needs a check under 60 min.

def test_leave_needs_user_with_old_check_refused():
    tmp = make(item("A1", "needs_user", check_hours=61 / 60))
    assert refused(go(tmp, "set", "A1", "state=executing"))


def test_leave_needs_user_with_fresh_check_passes():
    tmp = make(item("A1", "needs_user", check_hours=59 / 60, evidence="user 11:58: go"))
    r = go(tmp, "set", "A1", "state=done")
    assert r.returncode == 0, r.stderr


def test_created_is_not_a_check():
    tmp = make(item("A1", "needs_user", check_hours=0.1, evidence="created"))
    assert refused(go(tmp, "set", "A1", "state=done"))


def test_ack_still_closes_without_a_check():
    tmp = make(item("A1", "needs_ack", check_hours=50))
    r = go(tmp, "ack", "A1")
    assert r.returncode == 0 and stored(tmp, "A1")["state"] == "done", r.stderr


# Rule 5: every open state gets a due.

def test_default_dues_per_state():
    want = {"needs_user": "2026-11-27T10:00:00+07:00", "blocked": "2026-11-30T10:00:00+07:00",
            "verifying": "2026-11-27T10:00:00+07:00", "info": "2026-12-07T10:00:00+07:00"}
    got = {}
    for state in want:
        tmp = make()
        extra = ["--waiting-on", "alpha"] if state == "blocked" else []
        extra += ["--core", "host"] if state == "needs_user" else []
        r = go(tmp, "new", "--state", state, "--owner", "alpha", "a thing, pick: yes/no", *extra)
        got[state] = stored(tmp, r.stdout.strip()).get("due") if r.returncode == 0 else r.stderr
    assert got == want, got


def test_given_due_is_kept():
    tmp = make()
    r = go(tmp, "new", "--state", "info", "--owner", "alpha", "fyi", "--due", "2026-11-27T09:00:00+07:00")
    assert stored(tmp, r.stdout.strip())["due"] == "2026-11-27T09:00:00+07:00"


# Rule 6: no bare snooze of a past due.

def past_due(**extra):
    return item("A1", "executing", check_hours=2, due=ago(1), **extra)


def test_bare_redate_of_past_due_refused():
    tmp = make(past_due())
    assert refused(go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00"))


def test_redate_with_new_text_passes():
    tmp = make(past_due())
    r = go(tmp, "set", "A1", "--retitle", "due=2026-11-30T10:00:00+07:00", "text=moved: waits on the release")
    assert r.returncode == 0, r.stderr


def test_redate_with_a_new_note_passes():  # the why goes in note=, the title stays
    tmp = make(past_due())
    r = go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00", "note=moved: waits on the release")
    assert r.returncode == 0 and stored(tmp, "A1")["note"] == "moved: waits on the release", r.stderr


def test_redate_after_fresh_check_passes():
    tmp = make(item("A1", "executing", check_hours=29 / 60, due=ago(1)))
    r = go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00")
    assert r.returncode == 0, r.stderr


def test_redate_after_31_min_check_refused():
    tmp = make(item("A1", "executing", check_hours=31 / 60, due=ago(1)))
    assert refused(go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00"))


def test_redate_before_due_passes_bare():
    tmp = make(item("A1", "executing", check_hours=5, due="2026-11-27T10:00:00+07:00"))
    r = go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00")
    assert r.returncode == 0, r.stderr


def test_redates_of_past_due_are_counted():
    tmp = make(item("A1", "executing", check_hours=0.1, due=ago(1), snoozes=1))
    go(tmp, "set", "A1", "due=2026-11-30T10:00:00+07:00")
    assert stored(tmp, "A1").get("snoozes") == 2


# Rule 7: owners can act.

def test_live_lane_owner_passes():
    tmp = make(item("A1", "executing"))
    assert go(tmp, "set", "A1", "owner=beta").returncode == 0


def test_commented_lane_owner_refused():
    tmp = make(item("A1", "executing"))
    assert refused(go(tmp, "set", "A1", "owner=gone"))


def test_user_and_people_owners_pass():
    tmp = make(item("A1", "executing"), item("A2", "executing"))
    assert go(tmp, "set", "A1", "owner=user").returncode == 0 and go(tmp, "set", "A2", "owner=Alex").returncode == 0


def test_the_user_owner_follows_the_inbox_setting():
    tmp = make(item("A1", "executing"))
    assert run(tmp, "set", "A1", "owner=sam", at=NOW, AGENT_CIRCLE_USER_INBOX="sam").returncode == 0


def test_unknown_owner_on_new_refused():
    tmp = make()
    assert refused(go(tmp, "new", "--state", "executing", "--owner", "nobody", "x"))


def test_lint_names_dead_and_missing_owners():
    tmp = make(item("A1", "executing", owner="gone", text="plain"), item("A2", "info", owner=None, text="plain"),
               item("A3", "done", owner="gone", text="plain"))
    owners = [l for l in go(tmp, "lint").stdout.splitlines() if "owner" in l]
    assert any("A1" in l for l in owners) and any("A2" in l for l in owners) and not any("A3" in l for l in owners), owners


def test_auto_items_are_exempt():
    tmp = make()
    r = go(tmp, "new", "--state", "blocked", "--owner", "promise-hook", "auto: x promised y")
    assert r.returncode == 0, r.stderr


# Rule 8: the daily stale Needs-you list.

def test_stale_needs_lists_only_stale_needs_user():
    tmp = make(item("A1", "needs_user", text_hours=25), item("A2", "needs_user", text_hours=25, check_hours=23,
               evidence="reread: ok"), item("A3", "needs_user", text_hours=23), item("A4", "blocked", text_hours=99,
               waiting_on="alpha"))
    out = go(tmp, "stale-needs").stdout
    assert [l.split()[0] for l in out.splitlines()] == ["A1"], out


def test_stale_needs_empty_prints_nothing():
    tmp = make(item("A1", "needs_user", text_hours=1))
    r = go(tmp, "stale-needs")
    assert r.returncode == 0 and r.stdout == "", r


def test_item_without_text_at_falls_back_to_created():
    tmp = make(item("A1", "needs_user", text_at=None))
    assert go(tmp, "stale-needs").stdout.startswith("A1"), "created 500 h ago and no text_at: stale"


# Backfill for a board that predates text_at: the last time each text changed, from git snapshots, erring older.

def test_backfill_text_at_from_git():
    versions = [("2026-11-23T20:00:00+07:00", {"A1": "same", "A2": "old", "A3": "x"}),
                ("2026-11-24T20:00:00+07:00", {"A1": "same", "A2": "new", "A3": "x"}),
                ("2026-11-26T09:00:00+07:00", {"A1": "same", "A2": "new", "A3": "y"})]
    tmp = make()
    git = ["git", "-C", tmp, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"]
    subprocess.run(git[:3] + ["init", "--quiet"], check=True)
    for at, texts in versions:
        with open(os.path.join(tmp, "items.jsonl"), "w") as f:
            for i, t in texts.items():
                f.write(json.dumps({"id": i, "text": t, "state": "info", "created": "2026-11-01T10:00:00+07:00",
                                    "updated": at, "owner": "alpha"}) + "\n")
        subprocess.run(git + ["add", "items.jsonl"], check=True)
        subprocess.run(git + ["commit", "--quiet", "--message", at], check=True,
                       env={**os.environ, "GIT_COMMITTER_DATE": at, "GIT_AUTHOR_DATE": at})
    r = go(tmp, "backfill-text-at", "--apply")
    got = {i: stored(tmp, i).get("text_at") for i in ("A1", "A2", "A3")}
    assert got == {"A1": "2026-11-01T10:00:00+07:00", "A2": "2026-11-23T20:00:00+07:00",
                   "A3": "2026-11-24T20:00:00+07:00"}, (got, r.stderr)


def test_backfill_keeps_an_existing_text_at():
    tmp = make(item("A1", "info", text_hours=3))
    subprocess.run(["git", "-C", tmp, "init", "--quiet"], check=True)
    go(tmp, "backfill-text-at", "--apply")
    assert stored(tmp, "A1")["text_at"] == ago(3)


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
