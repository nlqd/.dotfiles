# The board: items.jsonl is the source of truth

`$BOARD_DIR/items.jsonl` (default `~/.local/share/agent-circle/board`) holds one JSON object per line, one line per
item, current state only. History lives in git: `board-watch.sh` commits every change, so `git log -p items.jsonl` is
the undo tree and `board at "<when>"` renders the board as it was then. The markdown view (`board.md`) is derived by
`board render` and never edited by hand. The board starts empty; the first write creates the file.

## Item fields

| field | required | meaning |
|---|---|---|
| `id` | yes | Stable key, never reused. `A12` style ids are shown in the view; `N7` style ids (`--internal`) are not. |
| `aliases` | no | Extra public ids merged into this item, shown as `A94/A96`. |
| `text` | yes | The one line the user reads. No state words in it; state is a field. A status goes in `note`. |
| `note` | no | A short status shown after the text as `[now: ...]`. |
| `state` | yes | See the state machine below. Decides the section. |
| `owner` | no | Who moves it next: a lane in the roster, the user (`AGENT_CIRCLE_USER_INBOX`), or a person in `people.tsv`. |
| `waiting_on` | no | What it is blocked on (a lane, a person or an item id), required when `state` is `blocked`. |
| `asked_by` | no | `{who, at}` when a human asked for it. Human asks come first. |
| `today` | no | `true` pins it to the Today list (work people asked for). |
| `core` | no | For `needs_user`: which kind of ask it is, one of prod, knowledge, secret, outward, delete, host, people, money, gate. |
| `group` | no | A heading line items are listed under inside their section. |
| `kind` | no | `item` (default), `digest` (the overnight line), `footer` (raw trailing line in Done). |
| `rank` | no | Order inside a section, low first. Ties fall back to id order. |
| `created`, `updated` | yes | ISO 8601 with offset. `updated` changes on any field edit, except the bookkeeping writes (`due_told`, and `due` from `backfill-due`): a review metric counts items not updated in 24 h, and those writes would fake it. |
| `text_at` | no | When the text last changed. Needs you takes only text read in the last 24 h. |
| `checked` | no | `{at, by, evidence}`: the last time someone confirmed the line is still true. `evidence` is required: a link, job number or probe result. Written by `board check` or `evidence=`. |
| `recheck_min` | no | Override for how stale `checked` may get before the sweep asks again. |
| `probe` | no | A cheap check run every 5 min by `board-probe-watch.sh`; the coordinator gets mail when its result changes. Only `{"type": "gh_pr", "repo": "owner/name", "number": 123}` (PR state plus finished checks), no other keys. |
| `probe_seen` | no | Last probe result, written by `board probe`. |
| `due` | no | When someone looks again. `new` and a `set` that moves into an open state give the next working day 10:00 (blocked 2 days, info 7) unless one is passed. No weekend dues unless the day is marked worked. ISO 8601; no offset reads as local time. |
| `due_told` | no | The `due` the sweep last told the owner about. Telling happens once per due; moving the due tells again. |
| `snoozes` | no | How often a passed due was moved. The 4th move needs a decision in the same call. |
| `seq`, `seq_lint` | no | A command-sequence file an executing item runs, and the sha that passed `BOARD_SEQ_LINT`. |

Why the probe has one fixed shape: every lane can write the board and the watcher runs probes on the host, so a
free-form command probe would let any lane run host commands. `board set` refuses any other probe, and `board probe`
checks the shape again and runs gh as an argv list, skipping (with the reason on stderr) a probe written into the
file by hand.

## State machine (soft: unusual moves warn, never refuse)

```
asked -> executing <-> blocked
            |   \-> needs_user -> executing | done | dropped
            v
        verifying -> done -> cleaned
info -> done            (FYI lines: nothing to do, closed when no longer worth knowing)
needs_ack -> done       (an answer the user has not seen yet; `board ack`)
```

| state | section in the view | default recheck |
|---|---|---|
| `needs_user`, `needs_ack` | Needs you | 240 min |
| `asked`, `executing`, `blocked`, `verifying` | Being executed (Today if `today`) | 120 / 120 / 240 / 60 min |
| `info` | Know about | 1440 min |
| `done` | Done | 1440 min, the question being "cleaned up yet?" |
| `cleaned`, `dropped` | Done | never |
| kind `digest` | Overnight in one line | 1440 min |

The section is derived from the state, so an item can never sit in Done while still marked executing.

## Nudgers

- `board-sweep.sh` (every 30 min): mails the coordinator `board due` (rotating) plus `board lint` and LOAD per owner;
  tells each owner once when an open item passes its `due`, routing the user, people and owners with no bus inbox to
  the coordinator; sends one overdue count a day from 10:00 and the stale Needs-you list from 09:00; auto-closes
  promise-hook items nobody claimed in 72 h; moves done items to cleaned after 24 h (bus tasks) or 120 h.
- `board-probe-watch.sh` (every 5 min): runs probes, mails changes at once.
- Each writes a heartbeat (`.sweep.heartbeat`, `.probe.heartbeat`) in BOARD_DIR and mails the coordinator
  "NUDGER DOWN" if the other's is stale (70 min / 20 min).
- `board-watch.sh`: renders `board.md` and commits it with `items.jsonl` on every change.
