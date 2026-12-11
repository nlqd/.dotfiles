# Evidence: claims, diagnoses and reports

Each rule is here because its absence cost something real. The reason is one line; keep it when you cite a rule, and
check that it still fits today's facts before leaning on it.

## Claims

- **Label every claim** in a report MEASURED (from runtime data: an API result, a log line, a timestamp; give the
  query) or INFERRED (from reading code, config or docs). The coordinator does not pass an INFERRED claim to the
  human as fact; anything about how a live system behaves needs a MEASURED check first.
  Why: several INFERRED claims reached the human in one day and were overturned.
- **Name the source of a result.** A job's status is not its report line; an alert's wording is not the job's kind; a
  partial watch window is reported as the window watched. Never mark a claim MEASURED from a source that does not
  show it.
- **A count claim carries its source on the same line** ("all 9 shards passed, from the CI test report").
  Why: counts built from one sample or a proxy kept reaching the human. Enforced by `claim-lint.py`.
- **A timing claim gives the spread**: min, median and max over at least 10 runs per side, with dates.
  Why: a "regression" queued as work was day-to-day noise.
- **Read only a finished build.** Name a failing step or cause from a finished run, quoting the failing line. A log
  fetched while the build runs is cut off, and a step's name is not its cause.
- **Who wrote it:** before saying a check or file is someone's, show `git log -S'<line>' --format='%h %an %s'` or
  the PR that added it. Why: the circle once nearly asked a colleague about code the circle itself had written.
- **Review what exists first.** Before answering or planning around existing infrastructure, read its live config,
  the scripts it calls and its git log, and start the answer with "checked: ...".

## Diagnosis

Enforced by a lint that answers any report naming a cause without these:
1. Name at least two candidate causes and the observation that separates them.
2. A probe's "nothing found" counts only after you showed it finds a known positive. A missing metric, an empty
   search and a ping that cannot leave the sandbox are blind probes until shown otherwise.
3. The cause must explain all the observations, not the first one.
4. Write what would disprove it, and check that before acting. Compare like with like.

Report format for any cause or absence claim:
```
Ruled out: <cause> because <observation>
Would disprove: <what>
```
An absence claim ("no alert", "no metric", "nothing uses it") says where you searched: repo, path, query. Search
loosely before saying something does not exist (dash, underscore, .sh and .py all differ).

## Gates

- A gate that stops at its first red hides every later step. Before fixing reds one at a time, stack the known fixes
  on a throwaway draft PR to see all later steps in one run, then close it. Opening a PR is a human-only step, so ask
  once per repo whether probe PRs are fine, and record the answer on the board.
- An image or environment change is proven only by a step that runs inside the real environment and prints the new
  tools; "the registry has it" is not "the node runs it".
- After fixing a gate, re-run it on the build it refused before pressing a new one.
- Local green is not CI green: some gates run only in CI. Nothing is "done" until its real checks are green, and a red
  is escalated at once; the human must never be the first to see it.

## Time

- "Now" is never typed. In bus text write `{now}`: `claude-bus send`, `send-path` and `forward` replace it with the
  send time. In files stamp from `date` in the same command that writes. The time of something you read is copied
  from that command's output. Deadlines are the opposite case: they are future times you choose, written after a
  plan word ("due 14:45", "by 14:45"), and no hook judges those.
  Why: agents type the time instead of reading it, and a dozen wrong stamps landed in one day. Enforced by
  `typed-time-hook.py` and `claude-bus lint-clock`, which refuse a now-stamp a few minutes ahead of the clock.
- Every time that crosses zones carries its zone. A local stamp read as UTC once made live builds look hung for hours.

## Outward text

- No internal names in anything outside the circle: board ids, agent and lane names, MEASURED/INFERRED labels, "the
  coordinator". Describe the work itself. Enforced by `comms_lint.py` on posts.
- Posts under the human's name: thread replies only, at most one per thread per 15 minutes, line 1 is the point, one
  question at most and it is the last line. Enforced by `slack-post-guard.py`.
