# Pitfalls: tmux, sandboxes, quota, sessions

## tmux

- **Qualify every target**: `tmux send-keys -t <session>:<window>`. With several sessions and windows linked across
  them, a bare `-t 3` resolves against the current session, which may not be the circle's. tmux also matches a session
  or window name by prefix, so a mistyped name lands in another pane: use exact names or a pane id (`%N`).
  `guard-tmux.py` refuses keys into panes that are not a shell or on the roster.
- **Create windows detached** (`tmux new-window -d`), so a dispatch does not switch the human's view mid-typing.
- **send-keys quirks**: start the text with a space (the first character can be eaten), and send `Enter` as its own
  call after a long paste (an inline Enter after a long paste does not submit).
- **Never send C-c to a watch window**: it kills the watch. Run probes in their own window, or restart the watch on
  purpose with `tmux respawn-window -k`.
- **monitor-silence wiring** (liveness for sandboxed workers) has four traps:
  1. `silence-action none` suppresses the alert itself, so the hook never fires. Use `silence-action any` with
     `visual-silence off`, `visual-bell off` and `monitor-bell off`.
  2. Scope every option and hook to the circle's session (`set-hook -t <session>`), never `-g`: a global one leaks
     into every session the human has.
  3. `run-shell` echoes the hook command's output into the human's pane: send its stdout and stderr to a file or
     `/dev/null` (the bus prints "sent ..." on stdout).
  4. Do not pass `#{window_name}` as a hook argument: a name can hold shell characters. Pass session and index, and
     look the name up inside the script.

## Sandboxes and the host

- **No heavy builds inside a sandbox.** A memory-capped sandbox running a full build or an instrumented coverage run
  is OOM-killed, and the session drops to a bare shell (a hard kill, not a context limit). Builds go to CI or to a host
  window with its own memory-capped scope. `guard-cargo.py` refuses compiling cargo in a lane.
- **Mind the host disk.** Full clones and worktrees of a large repo on a host near its eviction line caused evictions.
  Use sparse checkouts of the paths you touch and delete them when the PR merges; say the size first for anything big.
- **Review and test agents never push** to the real remote or create remote branches: give them a local or temp repo.
  A stray branch push starts a full CI run in a shared queue.
- **Before pushing to a branch**, check for a queued or running pipeline on it: a push cancels it, and the re-run
  waits at the back of the queue. Batch commits.
- **Run tools from one install dir.** Review copies are named `*.copy` and are not executable: a stale copy once ran as
  if it were live.

## Quota and accounts

- A shared API token is shared by every lane: cap bulk pulls, run no parallel API workers, prefer local git and
  cached data. A drained token blocks every lane until its reset.
- "Temporarily limiting requests, not your usage limit" is a transient, often fleet-wide throttle. It clears by itself;
  switching accounts does not help. Nudge the agent once it thaws; an idle-after-throttle session sits at its prompt
  because its receive loop never re-fired.
- Switching a session to another account: resume that session by its id under the other account's launcher, so the
  conversation carries over and only the quota changes. Then re-register its scope from the host (see `liveness.md`).

## Sessions

- **Foreground waits block the bus.** Never block a turn for more than about two minutes (`tail --follow`, sleep
  loops, `gh ... --watch`). Run it in the background and let its exit wake you. `guard-fg-wait.py` refuses the long ones.
- **Bus messages are short.** `send`, `dispatch` and `reply` refuse a body over 1024 bytes; check the send's output
  every time and use `send-path` for anything long. Never chunk.
- **The drain archives.** A hand-made `find ... | rm` on an inbox throws away full messages; move them to an archive.
- **A connector authed in one session lives only there.** Sandboxed agents and background scripts cannot call it;
  the session that holds it polls on a timer instead.
- **Ask in a file, not a dialog.** A question dialog in the coordinator blocks every lane behind it until the human
  answers. File the question on the board with its options spelled out and keep working. `guard-ask.py` refuses the
  dialog in configured lanes.
