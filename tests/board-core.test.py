#!/usr/bin/env python3
"""board: a needs_user item names which of the 9 core-set kinds it is, and the kind must fit the text (a read-only
step or a secret value a lane can look up is not an ask). Why: untagged asks reached the user that an agent could
have decided or found itself.
Runs the board on a temp dir, never the real board. Run: python3 tests/board-core.test.py  (BOARD_SCRIPT=<path>)"""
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
ASK = "Rotate the sudo pw. pick: go / no"


def item(item_id, state, text=ASK, **extra):
    return {"id": item_id, "text": text, "state": state, "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


stored = stored_items


def test_new_needs_user_without_core_is_refused():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", ASK)
    assert r.returncode != 0 and "core" in r.stderr and stored(tmp) == [], r


def test_new_needs_user_with_core_is_filed():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", "--core", "secret", ASK)
    assert r.returncode == 0 and stored(tmp)[0].get("core") == "secret", r


def test_unknown_core_is_refused():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", "--core", "readonly", ASK)
    assert r.returncode != 0 and stored(tmp) == [], r


def test_set_to_needs_user_without_core_is_refused():
    tmp = board(item("A1", "executing"))
    r = run(tmp, "set", "A1", "state=needs_user")
    assert r.returncode != 0 and stored(tmp)[0]["state"] == "executing", r


def test_set_to_needs_user_with_core_in_the_same_call():
    tmp = board(item("A1", "executing"))
    # New words in the same call: Needs you takes only text read in the last day.
    r = run(tmp, "set", "A1", "state=needs_user", "core=host", "text=Rotate the sudo pw today. pick: go / no")
    assert r.returncode == 0 and stored(tmp)[0]["state"] == "needs_user", r


def test_set_unknown_core_is_refused():
    tmp = board(item("A1", "executing"))
    r = run(tmp, "set", "A1", "core=readonly")
    assert r.returncode != 0 and "core" not in stored(tmp)[0], r


def test_other_edits_of_an_untagged_needs_user_item_still_work():
    tmp = board(item("A1", "needs_user"))
    run(tmp, "check", "A1", "--evidence", "user: done")  # leaving Needs you needs a fresh check
    r = run(tmp, "set", "A1", "state=done")
    assert r.returncode == 0 and stored(tmp)[0]["state"] == "done", r


def test_a_wording_move_without_core_is_refused():
    tmp = board()
    r = run(tmp, "new", "--state", "asked", "--owner", "lead", "needs sudo on host. pick: go")
    assert r.returncode != 0 and stored(tmp) == [], r


def test_a_wording_move_with_core_is_filed():
    tmp = board()
    r = run(tmp, "new", "--state", "asked", "--owner", "lead", "--core", "host", "needs sudo on host. pick: go")
    assert r.returncode == 0 and stored(tmp)[0]["state"] == "needs_user", r


def test_a_promise_hook_auto_item_is_exempt():
    tmp = board()
    r = run(tmp, "new", "--state", "needs_user", "--owner", "lead", "auto: lead owes user the sudo step. pick: go")
    assert r.returncode == 0, r


def test_a_text_edit_that_moves_an_item_to_needs_user_needs_core():
    tmp = board(item("A1", "asked", "Short"))
    r = run(tmp, "set", "A1", "text=needs sudo on host. pick: go")
    assert r.returncode != 0 and stored(tmp)[0]["state"] == "asked", r


def test_a_text_edit_of_an_untagged_needs_user_item_still_works():
    tmp = board(item("A1", "needs_user"))
    r = run(tmp, "set", "A1", "--retitle", "text=Reworded ask. pick: go")
    assert r.returncode == 0 and stored(tmp)[0]["text"] == "Reworded ask. pick: go", r


def test_emptying_core_on_a_needs_user_item_is_refused():
    tmp = board(item("A1", "needs_user", core="prod"))
    r = run(tmp, "set", "A1", "core=")
    assert r.returncode != 0 and stored(tmp)[0].get("core") == "prod", r


def test_lint_lists_untagged_needs_user_in_one_line():
    tmp = board(item("A1", "needs_user"), item("A2", "needs_user"), item("A3", "needs_user", core="prod"))
    out = run(tmp, "lint").stdout
    assert [line for line in out.splitlines() if "core kind" in line] == ["2 Needs-you items name no core kind: A1 A2"], out


# The kind is self-declared, so an own-work ask could pass with a plausible tag. Read-only is always allowed, and a
# secret value is found by a lane, not asked of the user.
def new_needs(core, text):
    tmp = board()
    return tmp, run(tmp, "new", "--state", "needs_user", "--owner", "lead", "--core", core, text)


def test_a_read_only_ask_tagged_knowledge_is_refused():
    tmp, r = new_needs("knowledge", "Read-only list of the printers on the test shelf. pick: go / wait")
    assert r.returncode != 0 and "read-only" in r.stderr and stored(tmp) == [], r


def test_a_dry_run_tagged_prod_is_refused():
    tmp, r = new_needs("prod", "Dry run of the drift check on staging. pick: go / wait")
    assert r.returncode != 0 and stored(tmp) == [], r


def test_a_read_only_ask_tagged_outward_is_filed():
    tmp, r = new_needs("outward", "Post the read-only cluster summary to the channel. pick: post / edit")
    assert r.returncode == 0, r


def test_fetching_a_secret_value_tagged_secret_is_refused():
    tmp, r = new_needs("secret", "Get the demo API values and add them to the 3 sample creds. pick: you send / Alex sends")
    assert r.returncode != 0 and "found by a lane" in r.stderr and stored(tmp) == [], r


def test_rotating_a_secret_tagged_secret_is_filed():
    tmp, r = new_needs("secret", "Rotate the demo API key (it was pasted in a chat). pick: rotate / accept")
    assert r.returncode == 0, r


def test_a_host_step_because_the_sandbox_mount_is_read_only_is_filed():
    tmp, r = new_needs("host", "The box mount is read-only, so the chown runs on host. pick: you run / alpha runs")
    assert r.returncode == 0, r


def test_a_read_only_list_then_a_delete_is_filed():
    tmp, r = new_needs("knowledge", "Read-only list of storage volumes, then delete the 3 orphans. pick: go / wait")
    assert r.returncode == 0, r


def test_a_dry_run_then_the_real_run_is_filed():
    tmp, r = new_needs("prod", "Dry run of the reseed, then the real one. pick: go / wait")
    assert r.returncode == 0, r


def test_asking_the_user_for_a_value_with_need_is_refused():
    tmp, r = new_needs("secret", "Need the demo wifi password value. pick: you tell / Alex tells")
    assert r.returncode != 0, r


def test_sending_a_rotated_pw_is_filed():
    tmp, r = new_needs("secret", "Send the rotated demo API key to alpha after the rotation. pick: go / wait")
    assert r.returncode == 0, r


def test_a_rotation_that_also_sends_the_new_value_is_filed():
    tmp, r = new_needs("secret", "Rotate the sample app key and send the new value to alpha. pick: rotate / accept")
    assert r.returncode == 0, r


def test_known_miss_asking_for_a_password_under_another_kind_is_filed():
    tmp, r = new_needs("host", "Test box: 2 sudo lines install the printer driver. pick: you run / give the demo admin pw")
    assert r.returncode == 0, r


def test_a_move_into_needs_user_of_a_read_only_item_is_refused():
    tmp = board(item("A1", "executing", "Cluster read-only reads R1, R2. pick: go"))
    r = run(tmp, "set", "A1", "state=needs_user", "core=knowledge")
    assert r.returncode != 0 and stored(tmp)[0]["state"] == "executing", r


def test_a_text_edit_that_makes_a_needs_user_item_read_only_is_refused():
    tmp = board(item("A1", "needs_user", core="knowledge"))
    r = run(tmp, "set", "A1", "text=Dry run of the drift check. pick: go")
    assert r.returncode != 0 and stored(tmp)[0]["text"] == ASK, r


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
