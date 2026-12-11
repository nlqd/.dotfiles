#!/usr/bin/env python3
"""board probe: the only probe is {"type": "gh_pr", "repo": "owner/name", "number": N}. `set` refuses anything else,
and `probe` checks the shape again before it runs gh (argv, never a shell), skipping a bad probe with a reason on
stderr even when it was written straight into items.jsonl.
Why (security): the board's data is written by every lane, and the probe watcher runs probes on the host. A free-form
shell probe would let any lane that can write the board run host commands through the watcher.
A fake gh records its argv; never the network or the real board. Run: python3 tests/board-probe.test.py  (BOARD_SCRIPT=<path>)"""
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
GOOD = {"type": "gh_pr", "repo": "owner/name", "number": 7}
PR = '{"state": "OPEN", "statusCheckRollup": [{"name": "build", "conclusion": "SUCCESS"}]}'
MERGED = '{"state": "MERGED", "statusCheckRollup": [{"name": "build", "conclusion": "SUCCESS"}]}'


def item(item_id, **extra):
    return {"id": item_id, "text": f"{item_id} text", "state": "executing", "created": STAMP, "updated": STAMP,
            "checked": {"at": STAMP, "by": "lead", "evidence": "x"}, "owner": "lead", **extra}


def with_fake_gh(tmp):
    gh = os.path.join(tmp, "gh")
    with open(gh, "w") as f:
        f.write('#!/usr/bin/env bash\nprintf \'%s\\n\' "$@" >> "$FAKE_GH_LOG"\nprintf \'%s\\n\' "$FAKE_GH_JSON"\n')
    os.chmod(gh, 0o755)
    return gh


def probe(tmp, pr=PR):
    gh = with_fake_gh(tmp)
    return run(tmp, "probe", BOARD_GH=gh, FAKE_GH_LOG=os.path.join(tmp, "gh.log"), FAKE_GH_JSON=pr)


def gh_calls(tmp):
    try:
        with open(os.path.join(tmp, "gh.log")) as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []


def set_probe(tmp, value):
    return run(tmp, "set", "A1", f"probe={value}")


def refused_at_set(value):
    tmp = board(item("A1"))
    r = set_probe(tmp, value)
    return r.returncode != 0 and "refused" in r.stderr and "probe" not in stored_items(tmp)[0]


# set: only a strict gh_pr probe is stored

def test_set_stores_a_good_probe_as_an_object():
    tmp = board(item("A1"))
    r = set_probe(tmp, json.dumps(GOOD))
    assert r.returncode == 0 and stored_items(tmp)[0]["probe"] == GOOD, r


def test_set_refuses_a_cmd_probe():
    assert refused_at_set(json.dumps({"type": "cmd", "cmd": "touch /tmp/x"}))


def test_set_refuses_a_gh_pr_probe_with_an_extra_key():
    assert refused_at_set(json.dumps({**GOOD, "cmd": "id"}))


def test_set_refuses_a_gh_pr_probe_without_a_number():
    assert refused_at_set(json.dumps({"type": "gh_pr", "repo": "owner/name"}))


def test_set_refuses_a_repo_with_shell_text():
    assert refused_at_set(json.dumps({**GOOD, "repo": "owner/name; touch x"}))


def test_set_refuses_a_repo_with_no_owner():
    assert refused_at_set(json.dumps({**GOOD, "repo": "name"}))


def test_set_refuses_a_repo_with_a_trailing_newline():
    assert refused_at_set(json.dumps({**GOOD, "repo": "owner/name\n"}))


def test_set_refuses_a_repo_with_two_slashes():
    assert refused_at_set(json.dumps({**GOOD, "repo": "../owner/name"}))


def test_set_refuses_a_zero_number():
    assert refused_at_set(json.dumps({**GOOD, "number": 0}))


def test_set_refuses_a_negative_number():
    assert refused_at_set(json.dumps({**GOOD, "number": -3}))


def test_set_refuses_a_string_number():
    assert refused_at_set(json.dumps({**GOOD, "number": "7"}))


def test_set_refuses_a_boolean_number():
    assert refused_at_set(json.dumps({**GOOD, "number": True}))


def test_set_refuses_a_float_number():
    assert refused_at_set(json.dumps({**GOOD, "number": 7.0}))


def test_set_refuses_a_probe_that_is_not_an_object():
    assert refused_at_set(json.dumps(["gh_pr", "owner/name", 7]))


def test_set_refuses_a_probe_that_is_not_json():
    assert refused_at_set("gh pr view 7")


# probe: a bad probe in the data file is skipped with a reason, and nothing runs

def test_a_cmd_probe_in_the_data_file_never_runs():
    tmp = board()
    marker = os.path.join(tmp, "ran")
    with open(os.path.join(tmp, "items.jsonl"), "w") as f:
        f.write(json.dumps(item("A1", probe={"type": "cmd", "cmd": f"touch {marker}"})) + "\n")
    probe(tmp)
    assert not os.path.exists(marker) and gh_calls(tmp) == []


def test_a_cmd_probe_in_the_data_file_is_skipped_with_a_reason():
    tmp = board(item("A1", probe={"type": "cmd", "cmd": "id"}))
    r = probe(tmp)
    assert r.returncode == 0 and "skipped the probe on A1" in r.stderr and "gh_pr" in r.stderr, r


def test_a_malformed_gh_pr_probe_in_the_data_file_is_skipped_with_a_reason():
    tmp = board(item("A1", probe={"type": "gh_pr", "repo": "owner/name --web", "number": 7}))
    r = probe(tmp)
    assert "skipped the probe on A1" in r.stderr and "owner/name" in r.stderr and gh_calls(tmp) == [], r


def test_a_gh_pr_probe_with_a_string_number_in_the_data_file_is_skipped():
    tmp = board(item("A1", probe={"type": "gh_pr", "repo": "owner/name", "number": "7; id"}))
    r = probe(tmp)
    assert "skipped the probe on A1" in r.stderr and gh_calls(tmp) == [], r


def test_a_bad_probe_does_not_stop_the_good_ones():
    tmp = board(item("A1", probe={"type": "cmd", "cmd": "id"}), item("A2", probe=GOOD))
    probe(tmp)
    assert gh_calls(tmp) != [] and stored_items(tmp)[1].get("probe_seen"), gh_calls(tmp)


# probe: a good probe runs gh with a fixed argv

def test_a_good_probe_runs_gh_with_a_fixed_argv():
    tmp = board(item("A1", probe=GOOD))
    probe(tmp)
    assert gh_calls(tmp) == ["pr", "view", "7", "--repo=owner/name", "--json", "state,statusCheckRollup"], gh_calls(tmp)


def test_a_repo_starting_with_a_dash_stays_one_argument():
    tmp = board(item("A1", probe={**GOOD, "repo": "-x/y"}))
    probe(tmp)
    assert "--repo=-x/y" in gh_calls(tmp), gh_calls(tmp)


def test_the_first_probe_records_the_fact_quietly():
    tmp = board(item("A1", probe=GOOD))
    r = probe(tmp)
    assert r.stdout == "" and stored_items(tmp)[0]["probe_seen"] == "OPEN all_done=True red=-", r


def test_a_changed_fact_is_printed():
    tmp = board(item("A1", probe=GOOD))
    probe(tmp)
    r = probe(tmp, MERGED)
    assert r.stdout.startswith("A1\towner/name#7: MERGED"), r


def test_a_closed_item_is_not_probed():
    tmp = board(dict(item("A1", probe=GOOD), state="done"))
    probe(tmp)
    assert gh_calls(tmp) == []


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
