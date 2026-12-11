# Liveness: is the circle actually supervised?

"The panes are up" is not supervision. Supervision is the background loops that deliver mail and detect death, and
they die silently on a restart, a reboot or a compaction.

## The invariant

A sandboxed session sees only its own processes (`--unshare-pid`). Every host process, the watchdog and the other
sessions' loops included, reads as "not running" from inside. So a check run from inside a sandbox false-negatives,
and the session goes and arms a duplicate. The truth about supervision lives on the host: run the healthcheck there
(a throwaway tmux window) and read its output file.

## Process alive is not liveness

A rate-limited agent, or one frozen by memory pressure, keeps its process. A heartbeat that checks the process says
"fine" while the agent can do nothing. The signal that works is **inbox drain-staleness**: mail that sits undrained
across checks means the receive loop is dead, whatever the process looks like.

## Two layers

**Layer A, per session: the receive loop.** Each session watches its own inbox and drains it on every wake. In Claude
Code that is a Monitor on `bus-watch.sh` (edge-triggered, re-armed when its 30-minute limit expires) or a background
once-watch that exits on the first real mail and is re-armed after each drain. It must be started as a harness
background task (`run_in_background`, or the Monitor tool). A raw `setsid ... &` inside a Bash call is not watched by
the harness, so when it exits nobody wakes: the session is deaf, its inbox fills, and only a tmux poke reaches it.
`stop-bus-watch.py` refuses to end a turn with undrained mail or no live watch.

**Layer B, shared: the host watchdog.** One host process (`claude-bus monitor <coordinator>`) watches the long-lived
sessions and pages the coordinator's inbox with `dead <name>` or `stale <name>`. Arm it only after a read-only gate
has seen every watched session alive on the host; one `dead` alert per restart is expected and clears on the
session's `init`.

**Expectations.** The bus monitor watches only agents with an open expectation. Work handed out with a bare `send`
opens none, so that worker's death goes unseen. Hand out work with `dispatch`.

**Sandboxed workers.** A worker in a bwrap sandbox has no dedicated cgroup scope, so a cgroup probe reads it as dead
on every tick. For those, use tmux `monitor-silence` on the worker's window plus an `alert-silence` hook that sends a
bus alert. Silence catches the frozen-but-alive agent that cgroup and window-death checks miss. See `pitfalls.md` for
the four wiring traps.

## Healthcheck

Run it, don't reason about it. Per long-lived session it reports: pane up, scope alive on the host, inbox draining
(age of the oldest undrained message; stuck past ~2 minutes means a dead receive loop). For the watchdog: monitor
process alive and each watch registered. It ends with one verdict line, OK or DEGRADED naming the part that is down.

From a sandbox, run it in a throwaway host window and read the report:
```
tmux new-window -t <session> -d -n healthcheck "bash <scripts>/healthcheck.sh"
# then read $CLAUDE_BUS_ROOT/agent-circle/healthcheck.out
```

## The scripts

All in `scripts/`, all run on the host, configured by environment (each file's header lists its variables). The
shared ones: `AGENT_CIRCLE_COORDINATOR` (the lane that gets alerts), `AGENT_CIRCLE_SESSION` (the circle's tmux
session), `AGENT_CIRCLE_ROSTER` (copy `roster.example.tsv`; one row per lane). Runtime files go to
`$CLAUDE_BUS_ROOT/agent-circle`, never next to the scripts.

| Script | Job |
|---|---|
| `healthcheck.sh` | the one-verdict check above |
| `host-gate.sh`, then `host-arm-monitor.sh` | the read-only gate, then arm the layer B watchdog |
| `supervisor-loop.sh` + `agent-circle-supervisor.service` | keep the host monitors running across deaths and reboots |
| `launch-monitors.sh` | start each monitor not already running; a `<name>.pause` file keeps one down |
| `worker-death-watch.sh` | a window stops running Claude or vanishes; memory near the cap; a permission prompt left waiting |
| `monitor-check.sh` | a lane with no inbox watch on two checks: poke its pane, tell the coordinator |
| `heartbeat-watch.py` | a loop's heartbeat file goes stale (copy `heartbeat-watch.example.tsv`) |
| `silence-alert.sh` | the `alert-silence` hook target for sandboxed workers; its header has the wiring |
| `resume-rearm-hook.sh` | SessionStart hook on `resume`: reminds the session to re-arm its watch |
| `alive.sh` | count a process from inside a sandbox without the false "dead" |

## Restore after a restart

1. Each session, itself: `claude-bus init <name>` (refreshes its scope), drain, then re-arm its watch as a harness
   background task.
2. The coordinator, on the host: if the healthcheck shows the watchdog down, run the gate, then arm the watchdog.
3. A session must register under the name the watchdog watches. A session that drains on one name but registers
   another goes stale on the watched name and pages `dead` for nothing.
4. After an account switch that respawns a pane, register the pane's real scope from the host: inside the sandbox
   the session reads a sandbox-relative cgroup path the host cannot resolve.

Going dark to restart and re-arming your loops are routine; do them and report only a real failure.
