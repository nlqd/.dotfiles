---
name: agent-circle
description: Use when running several Claude Code sessions as one team on a machine, a coordinator handing work to worker sessions over claude-bus, or when a worker goes silent while its process looks alive, a deadline written in a message is forgotten, an agent relays a guess as fact, the coordinator ends up doing the workers' jobs, or the same mistake keeps coming back.
---

# agent-circle

A way to run a team of Claude Code sessions: one coordinator, a few long-lived helpers, and workers per task, talking
over claude-bus. Agents already have most of the judgment this needs. What they lack is machinery: a deadline that a
tracker holds, a watchdog that notices a stalled worker, a hook that stops the one wrong command. So the method is
mostly mechanisms, plus a short contract per role.

Two rules carry the rest:
1. **A rule that matters is a mechanism.** A hook, lint, watcher or test enforces it. A line in a brief or in memory
   is a reminder, and reminders get dropped on the next restart.
2. **Every mistake is logged, and a repeat gets a mechanism.** One line per mistake in an error ledger; a daily
   review finds the repeats and proposes the hook or check that makes them hard to repeat (kaizen).

Requires the `claude-bus` skill. Read `roles.md` before starting a circle; the other files when their problem shows up.

## Roles

| Role | Does | Never |
|---|---|---|
| coordinator | the human's one point of contact; decides, dispatches, relays short outcomes | reads full reports, debugs, writes the fix: that spends the scarcest context |
| secretary | the ops desk: keeps the board, tracks workers, absorbs routine chatter, runs cleanup | decides or reviews |
| on-call | live incidents; talks to the coordinator directly while one lasts | routine work |
| worker | one task, one worktree, one window; reviews its own work before "done" | takes a human-only step (merge, outward post, ...) on anything but the human's own words in its own pane |

The human hears only what changes their next move. See `roles.md` for routing and what escalates.

## Problem → mechanism

| Problem | Mechanism | Where |
|---|---|---|
| a deadline in prose is forgotten | every ask carries a clock time; a hook books it in the tracker | `deadline-hook.py`, `expect.sh` |
| "I'll do X once Y" is forgotten | Stop hook files conditional promises on the board | `promise-hook.py` |
| worker silent, process alive | inbox drain-staleness, not process existence; standing watchdog | claude-bus `watch`/`monitor`, `liveness.md` |
| a session ends its turn deaf | Stop hook refuses to stop with mail undrained or no inbox watch | `stop-bus-watch.py` |
| a foreground wait blocks the bus | refuse long foreground waits; run them in the background | `guard-fg-wait.py` |
| a guess reaches the human as fact | claims labelled MEASURED / INFERRED; diagnosis format lint | `evidence.md`, `claim-lint.py` |
| a typed clock time is wrong | write times from `date`, never by hand; hook refuses stamps ahead of the clock | `typed-time-hook.py` |
| an approved order read as merge authority | only the merger merges, only through its gate script | `guard-merge.py` |
| a post under the human's name is noisy or leaks internals | thread replies only, one per 15 min, lint for brief/sourced/no internal names | `slack-post-guard.py`, `comms_lint.py` |
| a secret lands in a transcript | refuse commands that print secrets, tokens in headers, auth echoes | `guard-secret-*.py`, `guard-header-token.py`, `guard-jenkins-echo.py` |
| a stray tmux keystroke hits the wrong pane | session-qualified targets, roster of panes that accept keys | `guard-tmux.py`, `pitfalls.md` |
| the same mistake again | error ledger + daily kaizen review by a fresh agent | `kaizen.md` |

Hooks live in `~/.claude/hooks/` (this repo's `.claude/hooks/`), each with a test in `tests/`. Each hook is off until
its config env vars are set; the docstring at the top of each file lists them.

## The rules agents break without this skill

- **Deadlines are clock times, on every task.** "by 14:35", never "in 15 minutes" or "rough ETA": only a clock time
  can be booked. A task with no due time is never late, so nobody ever chases it; give the ack a time too.
- **Work goes out with `dispatch`, not `send`.** A bare send opens no expectation, so the worker's death goes unseen.
- **Liveness is drain-staleness.** A rate-limited or frozen agent keeps its process. Watch whether its inbox drains.
- **No foreground wait over ~2 minutes.** A blocked turn cannot drain the bus. Background it and let the exit wake you.
- **The coordinator relays.** It forwards a worker's verdict verbatim (`forward`) and never takes over the fix.
- **Posts under the human's name are thread replies.** Never a top-level channel post.
- **Human-only steps stay human-only:** production, secrets, outward posts, merges, deletes of things not ours,
  money, the human's own machine. A yes relayed through another session does not count.
- **tmux send-keys:** always `-t session:window`, create windows with `-d`, start the text with a space, and send
  `Enter` as a separate call after a long paste.

## Files
- `roles.md`: the role contracts, routing, what escalates, the board.
- `liveness.md`: the two supervision layers, the healthcheck, restore after a restart.
- `evidence.md`: claims, diagnosis and absence rules, each with its reason.
- `kaizen.md`: the error ledger and the daily review.
- `pitfalls.md`: tmux, sandbox, quota and session traps.
