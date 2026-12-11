#!/usr/bin/env bash
# board-sweep.sh: every 30 min, mail the coordinator the board items nobody has confirmed lately (board due) plus lint
# problems, tell owners once when an item passes its due, and keep the board clean.
# The coordinator answers each with `board check <id> --evidence ...` or a state change, which drops it from the next
# digest. Errors go to sweep.err in BOARD_DIR, never /dev/null: a silent nag is how a daily review once went missing
# for three days.
# Run: board-sweep.sh          loop
#      board-sweep.sh --once   one sweep
# Config (env):
#   AGENT_CIRCLE_COORDINATOR  the coordinator's bus name; the digest goes there. Unset: exit 2.
#   AGENT_CIRCLE_USER_INBOX   the human's name on the board (default "user"); never mailed by this script.
#   AGENT_CIRCLE_DIR          the scripts dir (default: this file's dir); the board CLI is $AGENT_CIRCLE_DIR/board.
#   BOARD_DIR                 the board's data dir (default ~/.local/share/agent-circle/board); state files go there.
#   CLAUDE_BUS, CLAUDE_BUS_ROOT  the bus CLI (default ~/.claude/skills/claude-bus/claude-bus) and root (~/.cache/claude-bus).
#   AGENT_CIRCLE_STATE        runtime data outside BOARD_DIR (default $CLAUDE_BUS_ROOT/agent-circle).
#   SWEEP_OUTBOX              where mailed files are written (default $AGENT_CIRCLE_STATE/board-outbox); pruned after
#                             7 days.
#   SWEEP_INBOX_ROOT          the bus inbox dirs; an owner with no dir here is mailed via the coordinator
#                             (default $CLAUDE_BUS_ROOT/inbox).
#   SWEEP_PROMISE_METRICS     a script printing one daily metrics line for the digest. Unset: none.
#   SWEEP_STALE_BINDS         stale_binds.py (`report` prints a line, `ack <line>` records it as told). Unset: skipped.
#   SWEEP_DEJAVU              a python script run as `<script> digest` each daytime sweep. Unset: skipped.
#   SWEEP_INTERVAL_S          the loop interval (1800).
# Seams for tests: SWEEP_BUS, SWEEP_BOARD, SWEEP_ITEMS, SWEEP_NOW_HHMM, SWEEP_NOW_EPOCH (and BOARD_NOW for the CLI).
set -uo pipefail

COORD="${AGENT_CIRCLE_COORDINATOR:-}"
[ -n "$COORD" ] || { echo "board-sweep.sh: set AGENT_CIRCLE_COORDINATOR to the coordinator's bus name" >&2; exit 2; }
HUMAN="${AGENT_CIRCLE_USER_INBOX:-user}"
CIRCLE_DIR="${AGENT_CIRCLE_DIR:-$(dirname "$(realpath "$0")")}"
BOARD_DIR="${BOARD_DIR:-$HOME/.local/share/agent-circle/board}"
BUS_ROOT="${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}"
BUS="${SWEEP_BUS:-${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}}"
OUTBOX="${SWEEP_OUTBOX:-${AGENT_CIRCLE_STATE:-$BUS_ROOT/agent-circle}/board-outbox}"
INTERVAL_S="${SWEEP_INTERVAL_S:-1800}"
ITEMS="${SWEEP_ITEMS:-$BOARD_DIR/items.jsonl}"   # read-only here: board changes go through the board CLI
BOARD="${SWEEP_BOARD:-$CIRCLE_DIR/board}"
METRICS="${SWEEP_PROMISE_METRICS:-}"
STALE_BINDS="${SWEEP_STALE_BINDS:-}"
DEJAVU="${SWEEP_DEJAVU:-}"
INBOX_ROOT="${SWEEP_INBOX_ROOT:-$BUS_ROOT/inbox}"
FROM=board-sweep
AUTO_LIST_AFTER_H=24
AUTO_CLOSE_AFTER_H=72
DIGEST_RESEND_S=86400
mkdir --parents "$OUTBOX" "$BOARD_DIR"
cd "$BOARD_DIR" || exit 1

stale_after() { local f=$1 max_s=$2; [ ! -f "$f" ] || [ $(( $(date +%s) - $(stat --format=%Y "$f") )) -gt "$max_s" ]; }

# No digest from 23:00 to 07:30 local time: nobody reads it, and it spends the coordinator's quota. The mutual-watch
# alert below still goes.
now_hhmm() { echo "${SWEEP_NOW_HHMM:-$(date +%H%M)}"; }
quiet_hours() { local hm; hm="$(now_hhmm)"; [ "$((10#$hm))" -ge 2300 ] || [ "$((10#$hm))" -lt 730 ]; }
day_of() { date --date="@$1" +%F; }

# Auto-filed items (promise hook) nobody touched: still blocked, owner the coordinator, no waiting_on, and updated within
# 120 s of created (the hook sets group=auto-filed right after `board new`, so updated is never exactly created).
# Prints one row per item: L|C <tab> id <tab> text <tab> age_h. L = list in the digest (>= 24 h), C = close (>= 72 h).
auto_unclaimed_rows() {
  python3 -I - "$ITEMS" "$1" "$AUTO_LIST_AFTER_H" "$AUTO_CLOSE_AFTER_H" "$COORD" <<'PY'
import json, sys
from datetime import datetime
path, now, list_h, close_h, coord = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
try:
    lines = open(path).read().splitlines()
except OSError:
    sys.exit(0)
for line in lines:
    try:
        it = json.loads(line)
        text = it["text"]
        auto = text.startswith("auto: ") and "[ph:" in text
        unclaimed = (it.get("state") == "blocked" and it.get("owner") == coord
                     and not it.get("waiting_on")
                     and abs(datetime.fromisoformat(it["updated"]).timestamp() - datetime.fromisoformat(it["created"]).timestamp()) <= 120)
        age_s = now - datetime.fromisoformat(it["created"]).timestamp()
    except (ValueError, KeyError, TypeError):
        continue
    if not (auto and unclaimed):
        continue
    text = " ".join(text.split())
    if age_s >= close_h * 3600:
        print("C", it["id"], text, int(age_s // 3600), sep="\t")
    elif age_s >= list_h * 3600:
        print("L", it["id"], text[:100], int(age_s // 3600), sep="\t")
PY
}

# Closes through the board CLI only. A failed close is reported and the item stays on the digest list.
close_stale_auto() {
  local kind id text age
  while IFS=$'\t' read -r kind id text age; do
    [ "$kind" = C ] || continue
    if "$BOARD" set "$id" state=dropped "text=$text (auto-closed after 72 h, never claimed)" "evidence=board-sweep.sh: auto-filed, unclaimed for $age h (close after 72 h)" >>sweep.err 2>&1; then
      echo "$id" >>.autoclosed-pending
    else
      echo "$(date +%FT%T) board set $id failed: auto-close skipped" | tee --append sweep.err >&2
      printf 'L\t%s\t%s\t%s\n' "$id" "${text:0:100}" "$age"
    fi
  done <<<"$1"
}

# expect.sh files one item per task handed out over the bus (about 100 a day in a busy circle). Once closed, each
# leaves the Done section after 24 h (state cleaned; git keeps the history), or the view drowns in them.
BUS_TASK_GROUP="Bus tasks (auto-filed from expect.sh)"
# Every other done item leaves Done 120 h after its last write (not 72: a daily report lists done rows, and a skipped
# Friday report must survive the weekend). `updated` is the close time for a done item, since only set and ack write it.
BUS_TASK_CLEAN_AFTER_H=24
DONE_CLEAN_AFTER_H=120
clean_done_items() {
  local id
  for id in $(python3 -I - "$ITEMS" "$1" "$BUS_TASK_GROUP" "$BUS_TASK_CLEAN_AFTER_H" "$DONE_CLEAN_AFTER_H" <<'PY'
import json, sys
from datetime import datetime
path, now, group, bus_hours, other_hours = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
try:
    lines = open(path).read().splitlines()
except OSError:
    sys.exit(0)
for line in lines:
    try:
        it = json.loads(line)
        hours = bus_hours if it.get("group") == group else other_hours
        old = now - datetime.fromisoformat(it["updated"]).timestamp() >= hours * 3600
    except (ValueError, KeyError, TypeError):
        continue
    if it.get("kind", "item") == "item" and it.get("state") == "done" and old:
        print(it["id"])
PY
  ); do
    "$BOARD" set "$id" state=cleaned >>sweep.err 2>&1 || echo "$(date +%FT%T) board set $id state=cleaned failed" >>sweep.err
  done
}

# Tell each owner once when an item passes its due, and the coordinator once a day how many are overdue.
# The human never gets this mail; owners with no bus inbox (people, "<coordinator>-owes-<human>", none) go to the
# coordinator.
overdue_to() {
  case "$1" in
    ""|"$HUMAN"|"$COORD-owes-$HUMAN") echo "$COORD" ;;
    *) if [ -d "$INBOX_ROOT/$1" ]; then echo "$1"; else echo "$COORD"; fi ;;
  esac
}

mail_overdue() {
  local rows owner to file ids
  rows="$("$BOARD" overdue)" || { echo "$(date +%FT%T) board overdue failed" >>sweep.err; return 0; }
  [ -z "$rows" ] && return 0
  # One owner per line, read whole: an empty owner or a name with a space must not split.
  while IFS= read -r owner; do
    ids="$(printf '%s\n' "$rows" | awk -F'\t' -v o="$owner" '$2 == o { print $1 }' | tr '\n' ' ')"
    # Never a bare --mark: with no ids it would mark every untold item, sent or not.
    [ -n "${ids// /}" ] || continue
    to="$(overdue_to "$owner")"
    file="$OUTBOX/overdue-$(date +%Y%m%d-%H%M)-$(printf '%s' "${owner:-none}" | tr --complement 'A-Za-z0-9_-' '_').txt"
    {
      echo "board: your items passed their due (told once per due). Finish, or move the due:"
      echo "  board set <id> due=<iso>   or   state=<done|blocked|...>"
      echo
      printf '%s\n' "$rows" | awk -F'\t' -v o="$owner" '$2 == o { print $1 " due " $3 ": " $4 }'
    } >"$file"
    if "$BUS" send-path "$to" "$FROM" "$file" "overdue (${owner:-no owner}): $ids" >>sweep.err 2>&1; then
      # shellcheck disable=SC2086  # ids are A123 words
      "$BOARD" overdue --mark $ids >/dev/null 2>>sweep.err
    else
      echo "$(date +%FT%T) overdue send failed for ${owner:-none}" >>sweep.err
    fi
  done < <(printf '%s\n' "$rows" | cut --fields=2 | sort --unique)
}

mail_overdue_count() {
  local today=$1 line count owners oldest
  [ "$((10#$(now_hhmm)))" -ge 1000 ] || return 0
  [ "$(cat .overdue-day 2>/dev/null)" = "$today" ] && return 0
  line="$("$BOARD" overdue --count)" || { echo "$(date +%FT%T) board overdue --count failed" >>sweep.err; return 0; }
  read -r count owners oldest <<<"$line"
  [ -n "${count:-}" ] || { echo "$(date +%FT%T) board overdue --count printed nothing" >>sweep.err; return 0; }
  if "$BUS" send "$COORD" "$FROM" "board overdue today: $count items, ${owners:-0} owners${oldest:+, $oldest}" >>sweep.err 2>&1; then
    echo "$today" >.overdue-day
  fi
}

# Text on Needs you is trusted for one day: once a day from 09:00, the coordinator gets the needs_user items nobody
# re-read in 24 h, for one batch re-read. An empty list sends nothing.
mail_stale_needs() {
  local today=$1 rows file
  [ "$((10#$(now_hhmm)))" -ge 900 ] || return 0
  [ "$(cat .stale-needs-day 2>/dev/null)" = "$today" ] && return 0
  rows="$("$BOARD" stale-needs)" || { echo "$(date +%FT%T) board stale-needs failed" >>sweep.err; return 0; }
  if [ -z "$rows" ]; then echo "$today" >.stale-needs-day; return 0; fi
  file="$OUTBOX/stale-needs-$(date +%Y%m%d-%H%M).txt"
  {
    echo "Needs-you items whose text nobody re-read in 24 h (id, owner, text age, text). Re-read them in one batch:"
    echo "  STILL-TRUE: board check <id> --evidence 'reread: <what holds>'   REWRITE: board set <id> [--retitle] text='...'"
    echo "  DONE/DROP or NOT THE USER'S: board check <id> --evidence '<why>', then set state= (blocked needs waiting_on=)"
    echo
    printf '%s\n' "$rows"
  } >"$file"
  if "$BUS" send-path "$COORD" "$FROM" "$file" "stale Needs you: $(printf '%s\n' "$rows" | wc --lines) to re-read" >>sweep.err 2>&1; then
    echo "$today" >.stale-needs-day
  else
    echo "$(date +%FT%T) stale-needs send failed" >>sweep.err
  fi
}

# A past due moved twice is a snooze, not a plan; the coordinator hears once per new count.
mail_snoozes() {
  local rows
  rows="$(python3 -I - "$ITEMS" .snoozes-told <<'PY'
import json, sys
told = {}
try:
    told = dict(line.split() for line in open(sys.argv[2]) if line.strip())
except (OSError, ValueError):
    pass
try:
    lines = open(sys.argv[1]).read().splitlines()
except OSError:
    sys.exit(0)
for line in lines:
    try:
        it = json.loads(line)
    except ValueError:
        continue
    n = it.get("snoozes", 0)
    if n >= 2 and it.get("state") not in ("done", "cleaned", "dropped") and told.get(it["id"]) != str(n):
        print(f"{it['id']} {n}")
PY
)" || { echo "$(date +%FT%T) snooze scan failed" >>sweep.err; return 0; }
  [ -z "$rows" ] && return 0
  if "$BUS" send "$COORD" "$FROM" "snoozed twice or more (past due moved again, id count): $(printf '%s\n' "$rows" | tr '\n' ' ')" >>sweep.err 2>&1; then
    printf '%s\n' "$rows" >>.snoozes-told
  else
    echo "$(date +%FT%T) snooze send failed" >>sweep.err
  fi
}

# An info item expires at its due unless someone checked it after the due. Closed at any hour; the ids ride in the
# next digest.
expire_info() {
  local id
  for id in $(python3 -I - "$ITEMS" "${BOARD_NOW:-}" <<'PY'
import json, sys
from datetime import datetime
now = datetime.fromisoformat(sys.argv[2]) if sys.argv[2] else datetime.now().astimezone()
try:
    lines = open(sys.argv[1]).read().splitlines()
except OSError:
    sys.exit(0)
for line in lines:
    try:
        it = json.loads(line)
        due = datetime.fromisoformat(it["due"]) if it.get("state") == "info" and it.get("due") else None
        if due and not due.tzinfo:
            due = due.astimezone()
    except (ValueError, KeyError):
        continue
    if due and due <= now and datetime.fromisoformat((it.get("checked") or {}).get("at", "1970-01-01T00:00:00+00:00")) < due:
        print(it["id"])
PY
  ); do
    if "$BOARD" set "$id" state=done "evidence=board-sweep.sh: info item past its due, no check since" >>sweep.err 2>&1; then echo "$id" >>.info-expired-pending
    else echo "$(date +%FT%T) board set $id state=done (info expiry) failed" >>sweep.err; fi
  done
}

# The outbox once reached about 2000 files. A week covers every send-path a lane still has to read.
OUTBOX_KEEP_DAYS=7
prune_outbox() { find "$OUTBOX" -maxdepth 1 -type f -name '*.txt' -mtime +"$OUTBOX_KEEP_DAYS" -delete 2>>sweep.err; }

sweep_once() {
  date +%s >.sweep.heartbeat
  prune_outbox
  local now_epoch auto_rows failed_rows
  now_epoch="${SWEEP_NOW_EPOCH:-$(date +%s)}"
  # Mutual watch: the 5-min probe watcher must be alive too.
  if stale_after .probe.heartbeat 1200 && [ ! -f .probe.stale-told ]; then
    "$BUS" send "$COORD" "$FROM" "NUDGER DOWN: the 5-min board probe watcher has not run for 20+ min. Restart board-probe-watch.sh." >>sweep.err 2>&1 && touch .probe.stale-told
  elif ! stale_after .probe.heartbeat 1200; then rm -f .probe.stale-told; fi
  # The 72 h close runs at any hour; only the digest is quiet.
  auto_rows="$(auto_unclaimed_rows "$now_epoch")"
  failed_rows="$(close_stale_auto "$auto_rows")"
  clean_done_items "$now_epoch"
  expire_info
  quiet_hours && return 0
  mail_overdue
  mail_overdue_count "$(day_of "$now_epoch")"
  mail_stale_needs "$(day_of "$now_epoch")"
  mail_snoozes
  if [ -n "$DEJAVU" ]; then
    python3 -I "$DEJAVU" digest >>sweep.err 2>&1 || echo "$(date +%FT%T) dejavu digest failed" >>sweep.err
  fi
  # Lanes still reading an old settings.json/CLAUDE.md: single-file binds pin the inode (stale_binds.py).
  local stale_line=""
  if [ -n "$STALE_BINDS" ]; then
    stale_line="$(python3 -I "$STALE_BINDS" report 2>>sweep.err)" || stale_line=""
  fi
  if [ -n "$stale_line" ]; then
    if "$BUS" send "$COORD" "$FROM" "$stale_line" >>sweep.err 2>&1; then
      python3 -I "$STALE_BINDS" ack "$stale_line" 2>>sweep.err
    else
      echo "$(date +%FT%T) stale-binds send failed" >>sweep.err
    fi
  fi
  local stamp digest due_rows lint_rows listed_rows closed_ids metrics_line="" today
  listed_rows="$(printf '%s\n%s\n' "$auto_rows" "$failed_rows" | awk -F'\t' '$1 == "L" && !seen[$2]++')"
  [ -f .autoclosed-pending ] && closed_ids="$(tr '\n' ' ' <.autoclosed-pending | sed 's/ $//')"
  local expired_ids=""
  [ -f .info-expired-pending ] && expired_ids="$(tr '\n' ' ' <.info-expired-pending | sed 's/ $//')"
  today="$(day_of "$now_epoch")"
  if [ -n "$METRICS" ] && [ "$((10#$(now_hhmm)))" -ge 800 ] && [ "$(cat .promise-metrics-day 2>/dev/null)" != "$today" ] && [ -f "$METRICS" ]; then
    metrics_line="$("$METRICS" 2>>sweep.err)" || metrics_line=""
  fi
  stamp="$(date +%Y%m%d-%H%M)"
  digest="$OUTBOX/digest-$stamp.txt"
  # Rotation: ids from the previous digest go last, so five slots cannot starve an item.
  local last_ids=""
  [ -f .last-digest-ids ] && last_ids="$(cat .last-digest-ids)"
  due_rows="$("$BOARD" due --open-only --limit 5 --demote "$last_ids")" || { echo "$(date +%FT%T) board due failed" >>sweep.err; return 1; }
  printf '%s\n' "$due_rows" | cut --fields=1 | tr '\n' ' ' >.last-digest-ids
  lint_rows="$("$BOARD" lint)"
  [ -z "$due_rows" ] && [ -z "$lint_rows" ] && [ -z "$listed_rows" ] && [ -z "${closed_ids:-}" ] && [ -z "$expired_ids" ] && return 0
  {
    echo "board sweep $(date '+%F %H:%M'). For each: is it still true? Check and stamp it:"
    echo "  board check <id> --evidence '<link, job or probe result>'"
    echo "  or move it: board set <id> state=<done|blocked|...>"
    echo
    echo "DUE (id, state, owner, last check, text):"
    echo "${due_rows:-  none}"
    echo
    echo "LOAD (active items per owner; spread new work to the light ones):"
    "$BOARD" load | tr '\t' ' ' | head -12
    if [ -n "$lint_rows" ]; then
      echo
      echo "LINT:"
      echo "$lint_rows"
    fi
    if [ -n "$listed_rows" ]; then
      echo
      echo "AUTO-FILED, nobody claimed these ($(printf '%s\n' "$listed_rows" | wc --lines)):"
      printf '%s\n' "$listed_rows" | awk -F'\t' '{ print $2 " " $3 " (" $4 " h)" }'
    fi
    if [ -n "${closed_ids:-}" ]; then
      echo
      echo "AUTO-CLOSED ($(wc --words <<<"$closed_ids")): $closed_ids"
    fi
    if [ -n "$expired_ids" ]; then
      echo
      echo "INFO EXPIRED, closed as done at their due with no later check ($(wc --words <<<"$expired_ids")): $expired_ids"
    fi
    if [ -n "$metrics_line" ]; then
      echo
      echo "$metrics_line"
    fi
  } >"$digest"
  # The --demote rotation once made the digest alternate two unchanged lists (25 sends in a day). A digest whose due
  # ids (as a set) went in the last 24 h is skipped; one-off news always goes. The key is the due ids only: lint and
  # auto-filed rows in it gave new keys for the same lists, so a lint or auto-filed change alone waits for the next
  # sent digest.
  local key now_s
  key="$(printf '%s\n' "$due_rows" | cut --fields=1 | sort | sha256sum | cut --characters=1-16)"
  now_s="$(date +%s)"
  if [ -z "${closed_ids:-}" ] && [ -z "$expired_ids" ] && [ -z "$metrics_line" ] \
     && awk -v k="$key" -v since=$((now_s - DIGEST_RESEND_S)) '$1 >= since && $2 == k { found = 1 } END { exit !found }' .sent-digest-keys 2>/dev/null; then
    echo "$(date +%FT%T) skipped digest key=$key due=$(printf '%s\n' "$due_rows" | cut --fields=1 | tr '\n' ' ')" >>sweep-skipped.log
    rm -f "$digest"
    return 0
  fi
  local first_ids user_waits
  first_ids="$(printf '%s\n' "$due_rows" | cut --fields=1 | tr '\n' ' ')"
  # The user-wait count leads the subject: in the LINT block of the digest it once went unread for a day.
  user_waits="$(printf '%s\n' "$lint_rows" | grep --only-matching --max-count=1 '^[0-9]\+ items wait on the user outside Needs you' | cut --delimiter=' ' --fields=1)"
  if ! "$BUS" send-path "$COORD" "$FROM" "$digest" "board sweep: ${user_waits:+$user_waits wait on the user; }due ${first_ids:-none}${lint_rows:+, plus lint}" >>sweep.err 2>&1; then
    echo "$(date +%FT%T) send failed for $digest" >>sweep.err
  else
    rm -f .autoclosed-pending .info-expired-pending
    [ -n "$metrics_line" ] && echo "$today" >.promise-metrics-day
    { awk -v since=$((now_s - DIGEST_RESEND_S)) '$1 >= since' .sent-digest-keys 2>/dev/null; echo "$now_s $key"; } >.sent-digest-keys.new \
      && mv .sent-digest-keys.new .sent-digest-keys
  fi
}

if [ "${1:-}" = "--once" ]; then
  sweep_once
  exit
fi
while true; do
  sweep_once
  sleep "$INTERVAL_S"
done
