#!/usr/bin/env bash
# expect.sh: deadlines for results asked of workers, so silence after an ack reaches the coordinator.
# Why: a board's recheck timer resets on any stamp and an unread-mail watch stops at the ack, so "asked at 14:00,
# acked, nothing since" never surfaced. Each ask with a result due gets a line here.
#   expect.sh add <worker> --due <HH:MM> <what>   due today at HH:MM (local time); --due may be left out
#   expect.sh add <worker> --due "MM-DD HH:MM" <what>   (or MM-DD HH:MM as two words) due on another day
#     The id (E<n>) goes to stdout, a warning (a due far out) to stderr; exit != 0 refuses.
#     <worker> is a live roster lane, or <coordinator>-owes-<user inbox>, the user inbox, or "board" (the item is
#     already on the board).
#   expect.sh add --user <worker> ...         the user asked for it: it closes only with a claim table (below)
#   expect.sh done <id> [--claims <file>]   the result arrived; a user item needs --claims. Exit 0 closed, exit 3 the
#                                           row stays open (why on stderr), exit 2 a usage or setup error
#   expect.sh done <E> --answer "<line>" [--ref <file>] --claims <file>   a row owed to the user that the user needs to
#                                           read: the line goes on the board as a done item owned by the user
#   expect.sh done <E> --dropped "<reason>" --claims <file>   an install-smoke item for a release dropped on purpose:
#                                           closes on the verdict script's 'not yet published' line, keeps the reason
#   expect.sh done <E> --no-reply           a "User asked HH:MM:" row that needs no answer (chatter, FYI, a directive)
#   A --claims or --ref file must exist and be written after its row opened, or be named for its E-id.
#   A --ref file also names its E-id in its file name or its text.
#   expect.sh list                          open rows, one per line: "<id> <worker> due <HH:MM|MM-DD HH:MM> (<state>) <what>"
#   expect.sh check                         mail the coordinator once per overdue row (run it from a timer, every few min)
#
# Ledger: TSV, header "id worker due_epoch what state", then per row: id, worker, due epoch, what, state
# (open|mailed|done|auto-done), created epoch, board id (or -), close epoch.
#
# Config (env):
#   AGENT_CIRCLE_COORDINATOR  the coordinator's lane name: OVERDUE mail goes to it, its bus log is read for
#                             deliveries, and it owns the board items. Unset: every command but list exits 2.
#   AGENT_CIRCLE_USER_INBOX   the human's bus inbox and board owner name. Rows for it are news, not tasks, and
#                             --answer files the line on the board owned by it. Unset: --answer exits 2.
#   AGENT_CIRCLE_SECRETARY    the lane paged once when a row owed to someone outside the circle is 15 min late.
#                             Unset: no page (the coordinator's OVERDUE mail still goes).
#   AGENT_CIRCLE_DIR          the install dir, a git checkout (default: this script's dir). Holds config only: the
#                             board CLI (board), roster.tsv and off-roster-names.txt.
#   AGENT_CIRCLE_STATE        runtime data (default $CLAUDE_BUS_ROOT/agent-circle): the default ledger (expects.tsv),
#                             park marks (.parked-<lane>) and weekend marks (weekend-ok-YYYY-MM-DD).
#   AGENT_CIRCLE_ROSTER       the lanes (default $AGENT_CIRCLE_DIR/roster.tsv), the layout of roster.example.tsv: tab-
#                             separated lane, pane, kind, launcher, session, cwd. Only column 1 is read here. "# " starts
#                             a note; a row whose name starts with "#" ("#name<TAB>...") is a lane taken off the roster.
#   CLAUDE_BUS, CLAUDE_BUS_ROOT  the bus CLI (default ~/.claude/skills/claude-bus/claude-bus) and its root
#                             (default ~/.cache/claude-bus); deliveries are read from $CLAUDE_BUS_ROOT/log/<coordinator>.
#   EXPECT_FILE               the ledger (default $AGENT_CIRCLE_STATE/expects.tsv). Only the default ledger files on the
#                             default board, reads the default roster and the park marks: a test ledger touches none.
#   EXPECT_BOARD              the board CLI to file on, for any ledger. EXPECT_BOARD_TIMEOUT seconds per call (5).
#   EXPECT_ROSTER, EXPECT_PARK_DIR, EXPECT_OFF_ROSTER, EXPECT_WEEKEND_OK_DIR  overrides for the paths above.
#   EXPECT_VERDICT_CMD        the install-smoke verdict script named in messages (default smoke-verdict.sh). It prints
#                             "Install smoke vX.Y.Z: N/M passed" or "...: not tested, not yet published".
#   Test seams: EXPECT_BUS (the bus CLI), EXPECT_LOG (the coordinator's bus log dir), EXPECT_BOARD_DEFAULT.
set -euo pipefail
DIR=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "$(realpath "$0")")" && pwd)}
BUS_ROOT=${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}
STATE=${AGENT_CIRCLE_STATE:-$BUS_ROOT/agent-circle}
LIVE_FILE=$STATE/expects.tsv
FILE=${EXPECT_FILE:-$LIVE_FILE}
BUS=${EXPECT_BUS:-${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}}
COORD=${AGENT_CIRCLE_COORDINATOR:-}
USER_INBOX=${AGENT_CIRCLE_USER_INBOX:-}
SECRETARY=${AGENT_CIRCLE_SECRETARY:-}
VERDICT_CMD=${EXPECT_VERDICT_CMD:-smoke-verdict.sh}
die() { echo "expect: $*" >&2; exit 2; }
if [ "${1:-}" != list ] && [ -z "$COORD" ]; then
  die "set AGENT_CIRCLE_COORDINATOR to the coordinator's lane name (it gets the OVERDUE mail and owns the board items)"
fi
[ -f "$FILE" ] || mkdir --parents "$(dirname "$FILE")"
[ -f "$FILE" ] || printf 'id\tworker\tdue_epoch\twhat\tstate\n' > "$FILE"
# One writer at a time: add numbers its row by line count and check rewrites the file, so two at once could share an
# E-id or drop a row.
if [ "${1:-}" != list ]; then exec 9>>"$FILE.lock"; flock --timeout 30 9 || die "ledger $FILE is busy"; fi

# Every row is also an item on the board (7th column = its id), so a task handed out over the bus is still visible when
# nobody runs `list`; closing the row closes the item. The board never fails or delays expect.sh beyond the timeout;
# its failures go to $FILE.board-errors.
if [ -n "${EXPECT_BOARD:-}" ]; then BOARD=$EXPECT_BOARD
elif [ "$FILE" = "$LIVE_FILE" ]; then BOARD=${EXPECT_BOARD_DEFAULT:-$DIR/board}
else BOARD=""; fi
BOARD_GROUP="Bus tasks (auto-filed from expect.sh)"
# A parked lane has no bus watch; only the default ledger reads the park marks, so a test ledger never trips on one.
if [ -n "${EXPECT_PARK_DIR:-}" ]; then PARK_DIR=$EXPECT_PARK_DIR
elif [ "$FILE" = "$LIVE_FILE" ]; then PARK_DIR=$STATE
else PARK_DIR=""; fi
# Asks were once booked on a lane whose roster row had been commented out as dead, so no lane read them. A row's worker
# must be a live roster row. Only the default ledger reads the roster (like PARK_DIR).
if [ -n "${EXPECT_ROSTER:-}" ]; then ROSTER=$EXPECT_ROSTER
elif [ "$FILE" = "$LIVE_FILE" ]; then ROSTER=${AGENT_CIRCLE_ROSTER:-$DIR/roster.tsv}
else ROSTER=""; fi
OWES="$COORD-owes-${USER_INBOX:-user}"
# Owners that are no lane: rows owed to the user, news to the user, items the board already holds.
CORE_OWNERS=" ${OWES,,} ${USER_INBOX,,} board "
# Script inboxes with no roster row, one name per line ("#" starts a note). No readable list: those names are refused.
OFF_ROSTER_FILE=${EXPECT_OFF_ROSTER:-$DIR/off-roster-names.txt}
WEEKEND_OK_DIR=${EXPECT_WEEKEND_OK_DIR:-$STATE}
off_roster() {
  [ -r "$OFF_ROSTER_FILE" ] &&
    awk -v w="$1" '{ sub(/#.*/, ""); gsub(/[ \t\r]/, "") } $0 == w { f = 1 } END { exit !f }' "$OFF_ROSTER_FILE"
}
# Prints why <worker> cannot own a row, or nothing. "#name" at the start of a tab row is a commented-out lane, refused
# even when listed; "# worker" (a header) and "# ..." notes have a space after the #.
roster_problem() {
  [[ "$CORE_OWNERS" != *" ${1,,} "* ]] && [ -n "$ROSTER" ] || return 0
  [ -r "$ROSTER" ] || { echo "the roster $ROSTER cannot be read"; return 0; }
  local listed=0
  off_roster "$1" && listed=1
  awk -F'\t' -v w="$1" -v roster="$ROSTER" -v listed="$listed" -v list="$OFF_ROSTER_FILE" '
    $1 == w { live = 1 }
    NF > 1 && match($1, /^#[A-Za-z][A-Za-z0-9_-]*/) && substr($1, 2, RLENGTH - 1) == w &&
      (length($1) == RLENGTH || substr($1, RLENGTH + 1, 1) ~ /[ (]/) { dead = $1 }
    END {
      if (live) exit
      if (dead != "") printf "the roster row for %s is commented out (%s); relaunch it and restore the row in %s first, or ask a live lane\n", w, dead, roster
      else if (!listed) printf "%s has no row in %s and is not in %s (or that list cannot be read), so no lane reads its mail; use a roster lane name\n", w, roster, list
    }' "$ROSTER"
}
board() {
  local out
  if out=$(timeout "${EXPECT_BOARD_TIMEOUT:-5}" "$BOARD" "$@" 2>&1 </dev/null); then printf '%s\n' "$out"; return 0; fi
  printf '%s\tboard %s failed: %s\n' "$(date +%FT%T)" "$*" "$(tr '\n' ' ' <<<"$out")" >> "$FILE.board-errors"
  return 1
}
# Prints the new item's id, or - when nothing was filed. The line stays within 160 chars.
file_on_board() {
  local id=$1 worker=$2 dl=$3 due=$4 what=$5 suffix bid
  # board: the item already exists. The user inbox: a message to the user that names a time is not a task they owe.
  [ -n "$BOARD" ] && [ "$worker" != board ] && { [ -z "$USER_INBOX" ] || [ "$worker" != "$USER_INBOX" ]; } || { echo -; return 0; }
  local owner=$worker
  suffix=" ($id, due $dl)"
  # A script inbox is no board owner (the board refuses it), so the coordinator owns the item and the line names the inbox.
  off_roster "$worker" && { owner=$COORD; suffix=" ($id, due $dl, for $worker)"; }
  # A deadline over 48 h out gives the item that due, not the board's next-day default (a read booked a week out once
  # showed as due the next day and counted as work in progress). Shorter ones keep the default.
  local due_arg=()
  [ $(( due - $(date +%s) )) -gt 172800 ] && due_arg=(--due "$(date --date="@$due" --iso-8601=seconds)")
  bid=$(board new --state asked --owner "$owner" --by "$COORD" "${due_arg[@]}" "${what:0:$((160 - ${#suffix}))}$suffix" \
        | grep --extended-regexp --line-regexp '[AN][0-9]+' | tail --lines=1) || true
  # The board owns its limits; say why the row stays off the board.
  [ -n "$bid" ] || { echo "expect: $id is not on the board: $(tail --lines 1 "$FILE.board-errors" 2>/dev/null | cut --fields 2-)" >&2; echo -; return 0; }
  # `new` stamps it checked; a window that ends at the deadline means the sweep asks about it only once it is due.
  board set "$bid" "group=$BOARD_GROUP" "recheck_min=$(( (due - $(date +%s)) / 60 + 1 ))" >/dev/null || true
  echo "$bid"
}
# Back to the default recheck once closed, or the board's due list shows every closed task until the sweep cleans it.
close_on_board() {
  [ -n "$BOARD" ] && [ -n "${1:-}" ] && [ "$1" != - ] || return 0
  board set "$1" state=done recheck_min= "evidence=$2" >/dev/null || true
}

# A user-asked item was once closed on "verified" and the user had to re-ask what was checked. A user item (owed to the
# user, or asked by the user) closes only by hand, with a | claim | source | result | table that leaves no row unknown.
USER_WHAT="(^|[^A-Za-z])User( [0-2]?[0-9]:[0-5][0-9]| asked| wants|'s ask)|for User:"
is_user() { [ "${1,,}" = "${OWES,,}" ] || [[ "$2" =~ $USER_WHAT ]]; }
# "Smokes green" once reached the user from a job status, not the report. An item naming an install smoke and a
# version closes only by hand, on the verdict script's line for that version (red or green: the result arrived).
smoke_version() { [[ "${1,,}" =~ install[-\ ]smoke ]] && [[ "${1,,}" =~ v([0-9]+\.[0-9]+\.[0-9]+) ]] && echo "${BASH_REMATCH[1]}" || true; }
verdict_problem() {
  [ -r "$1" ] || { echo "claims file '$1' is not readable"; return 0; }
  grep --quiet --extended-regexp "Install smoke v${2//./\\.}: [0-9]+/[0-9]+ passed" "$1" ||
    echo "no 'Install smoke v$2: N/M passed' line; paste the output of $VERDICT_CMD $2"
}
unpublished_problem() {
  [ -r "$1" ] || { echo "claims file '$1' is not readable"; return 0; }
  [ -n "$(verdict_problem "$1" "$2")" ] || { echo "the file has a real result for v$2; close it without --dropped"; return 0; }
  grep --quiet --extended-regexp "Install smoke v${2//./\\.}: not tested, not yet published" "$1" ||
    echo "no 'Install smoke v$2: not tested, not yet published' line; paste the output of $VERDICT_CMD $2"
}
# Prints what is wrong with the claim table in file $1, or nothing when every row has a source and a result.
# Columns are found by header name, so their order, extra columns, outer pipes and **bold** do not matter.
claims_problem() {
  [ -r "$1" ] || { echo "claims file '$1' is not readable"; return 0; }
  awk '
    function clean(x) { gsub(/[`*_]/, "", x); gsub(/^[ \t]+|[ \t]+$/, "", x); return tolower(x) }
    {
      sub(/\r$/, "")
      if ($0 !~ /\|/) next
      line = $0; gsub(/\\\|/, "\001", line)
      sub(/^[ \t]*\|/, "", line); sub(/\|[ \t]*$/, "", line)
      n = split(line, f, "|")
      if (!header) {
        for (i = 1; i <= n; i++) col[clean(f[i])] = i
        header = ("claim" in col) && ("source" in col) && ("result" in col)
        if (!header) delete col
        next
      }
      if ($0 ~ /^[ \t|:-]+$/) next
      c = clean(f[col["claim"]]); src = clean(f[col["source"]]); r = clean(f[col["result"]])
      if (c == "claim" && src == "source") next
      rows++
      if (src == "" || r == "" || r ~ /^(unknown|tbd|todo)([^a-z0-9]|$)|^(\?|-)$/) {
        printf "row %d \"%s\" has source \"%s\" and result \"%s\"\n", rows, c, src, r; bad = 1; exit
      }
    }
    END {
      if (bad) exit
      if (!header) print "no \"| claim | source | result |\" table"
      else if (!rows) print "the claim table has no rows"
    }' "$1"
}

# A teammate's relayed ask once waited hours. A relay script files a "teammate ask" row per relay; it closes only on a
# PR URL or a file (the user's no, or the cheapest reversible action and why not), and any message from the
# coordinator is not its delivery, so it never auto-closes.
is_teammate() { [[ "$1" =~ ^teammate\ ask\  ]]; }
# Owed to a person outside the circle (both shapes are filed by the relay script).
is_outward() { [[ "$1" =~ ^(teammate\ ask|holding\ reply\ to)\  ]]; }
# ref_problem <ref> <E-id>: a PR URL, or a non-empty file named for this row (so another row's file cannot close it).
ref_problem() {
  [ -n "$1" ] || { echo "no --ref"; return 0; }
  [[ "$1" =~ ^https://github\.com/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+$ ]] && return 0
  [ -f "$1" ] && [ -r "$1" ] && [ -s "$1" ] && [[ "$(basename -- "$1")" =~ (^|[^[:alnum:]])[eE]${2#E}([^0-9]|$) ]] && return 0
  echo "--ref '$1' is not a GitHub PR URL or a readable, non-empty file whose name holds $2"
}

# file_problem <file> <E-id> <row created epoch>: a row with no creation time (an old 5-column row) only needs the file.
file_problem() {
  local where="" m
  [[ "$1" = /* ]] || where=" (relative to $PWD)"
  [ -f "$1" ] || { echo "'$1' does not exist or is not a file$where"; return 0; }
  if [[ "$(basename -- "$1")" =~ (^|[^[:alnum:]])[eE]([0-9]+)([^[:alnum:]]|$) ]]; then
    [ "E${BASH_REMATCH[2]}" = "$2" ] && return 0
    echo "'$1' is named for E${BASH_REMATCH[2]}, not $2"; return 0
  fi
  [[ "$3" =~ ^[0-9]+$ ]] || return 0
  m=$(stat --dereference --format=%Y -- "$1")
  [ "$m" -ge "$3" ] || echo "'$1' was last changed $(date --date="@$m" '+%m-%d %H:%M'), before $2 opened $(date --date="@$3" '+%m-%d %H:%M')"
}

# mentions <file> <E-id>: the id, not a longer one ("E36" is not in "E361"), in the file's name or text.
mentions() {
  [[ "$(basename -- "$1")" =~ (^|[^[:alnum:]])[eE]${2#E}([^0-9]|$) ]] && return 0
  grep --quiet --ignore-case --perl-regexp -- "(?<![A-Za-z0-9])E${2#E}(?![0-9])" "$1"
}

case "${1:-}" in
  add)
    user_ask=0
    if [ "${2:-}" = --user ]; then user_ask=1; set -- "$1" "${@:3}"; fi
    for a in "${@:2}"; do [ "$a" != --user ] || die "--user goes right after add: $0 add --user <worker> --due <deadline> <what>"; done
    # The due is an argument, never read from the text; --due names it (the bare form still works).
    if [ "${3:-}" = --due ]; then set -- "$1" "$2" "${@:4}"; fi
    [ $# -ge 4 ] || die "usage: $0 add <worker> --due <HH:MM | \"MM-DD HH:MM\" | MM-DD HH:MM> <what>"
    problem=$(roster_problem "$2")
    [ -z "$problem" ] || die "no row for $2: $problem"
    # A deadline may be on another day: one quoted word "MM-DD HH:MM", or two words MM-DD HH:MM.
    dl=$3; skip=3
    if [[ "$3" =~ ^[0-1][0-9]-[0-3][0-9]$ ]] && [[ "${4:-}" =~ ^[0-2][0-9]:[0-5][0-9]$ ]]; then dl="$3 $4"; skip=4; fi
    [ $# -gt "$skip" ] || die "usage: $0 add <worker> --due <deadline> <what>"
    # Many rows once began with a literal $(date +%H:%M) (a single-quoted send keeps it literal), and the row read as a
    # time nobody set. Only $(date: other $( text is often honest. The user's own words may quote shell text on purpose.
    if [ "${2,,}" != "${OWES,,}" ] && [[ "${*:skip+1}" == *'$(date'* ]]; then
      die "the text holds an unexpanded \$(date ...); if it came from a bus message, that went out literal too. Expand it (use the time; {now} in claude-bus text) or write 'date' without \$("
    fi
    if [[ "$dl" =~ ^[0-2][0-9]:[0-5][0-9]$ ]]; then
      due=$(date --date="today $dl" +%s)
    elif [[ "$dl" =~ ^[0-1][0-9]-[0-3][0-9]\ [0-2][0-9]:[0-5][0-9]$ ]]; then
      due=$(date --date="$(date +%Y)-${dl% *} ${dl#* }" +%s 2>/dev/null) || die "deadline '$dl' is not a date"
      # a date that is more than half a year back means next year (a 01-03 deadline set in December)
      [ "$due" -gt "$(( $(date +%s) - 15552000 ))" ] || due=$(date --date="$(( $(date +%Y) + 1 ))-${dl% *} ${dl#* }" +%s)
    else
      die "deadline '$dl' is not HH:MM or MM-DD HH:MM"
    fi
    [ "$due" -gt "$(date +%s)" ] || die "deadline $dl is already past"
    # Dues land on working days only. A weekend the circle works is opened by touching weekend-ok-<YYYY-MM-DD>.
    [ "$(date --date="@$due" +%u)" -le 5 ] || [ -e "$WEEKEND_OK_DIR/weekend-ok-$(date --date="@$due" +%F)" ] \
      || die "deadline $dl falls on a weekend; pick a working day (or touch $WEEKEND_OK_DIR/weekend-ok-$(date --date="@$due" +%F))"
    # A hook and a manual add often register one ask twice, seconds apart and in different words: an open row for the
    # same worker and deadline made in the last 2 min is that ask, so its id is returned (a wider window would merge
    # two real asks that share a deadline). A teammate ask is one post filed once; merging it into another row due the
    # same minute would let that row's bare done close it.
    dup=""
    is_teammate "${*:skip+1}" || dup=$(awk -F'\t' -v w="$2" -v d="$due" -v since="$(( $(date +%s) - 120 ))" \
          'NR>1 && $2==w && $3==d && $5=="open" && $6>=since && $4 !~ /^teammate ask / {print $1; exit}' "$FILE")
    if [ -n "$dup" ]; then
      # The hook may have filed the same ask a moment earlier without --user: the flag still marks it.
      if [ "$user_ask" = 1 ]; then
        awk -F'\t' -v OFS='\t' -v id="$dup" -v re="$USER_WHAT" \
          '$1==id && $4 !~ re {$4="User asked: " $4} {print}' "$FILE" > "$FILE.new" && mv "$FILE.new" "$FILE"
      fi
      echo "$dup"; exit 0
    fi
    # A due once went to a parked lane and sat unread: a parked lane has no bus watch, so mail cannot wake it. A mark
    # with no readable wake time counts as parked. Below the duplicate return, so a re-add of an ask made before the
    # park still gets its id. The park watcher runs every 300 s, so a lane may wake up to 5 min after its mark says.
    park_mark="$PARK_DIR/.parked-$2"
    if [ -n "$PARK_DIR" ] && [ -e "$park_mark" ]; then
      wake=$(head --lines=1 "$park_mark" 2>/dev/null || true)
      if ! [[ "$wake" =~ ^[1-9][0-9]{0,11}$ ]] || [ $(( wake + 300 )) -ge "$due" ]; then
        when="an unreadable time"; [[ "$wake" =~ ^[1-9][0-9]{0,11}$ ]] && when=$(date --date="@$wake" '+%m-%d %H:%M')
        die "$2 is parked until $when, not 5 min before the due $dl, and a parked lane reads no mail. Wake it first: park-workers.sh unpark $2, or set the due after it wakes"
      fi
    fi
    # Agents move fast, so a due hours out is slack, unless the worker is over capacity. A warning, so the row lands;
    # only new rows, and not the user's own dues (--user).
    if [ "$user_ask" = 0 ] && [ $(( due - $(date +%s) )) -gt 3600 ] && [[ ! "${*:skip+1}" =~ [Oo]ver\ ?cap ]]; then
      echo "expect: due $dl is more than 60 min out; worker dues are 15-50 min. If the worker is over capacity, say overcap in the ask." >&2
    fi
    id=E$(( $(wc --lines < "$FILE") ))
    what=$(printf '%s' "${*:skip+1}" | tr '\t\n' '  ')
    [ "$user_ask" = 0 ] || [[ "$what" =~ $USER_WHAT ]] || what="User asked: $what"
    bid=$(file_on_board "$id" "$2" "$dl" "$due" "$what")
    printf '%s\t%s\t%s\t%s\topen\t%s\t%s\n' "$id" "$2" "$due" "$what" "$(date +%s)" "$bid" >> "$FILE"
    echo "$id" ;;
  done)
    usage="usage: $0 done <id> [--claims <file>] [--answer \"<line>\" [--ref <file>] | --no-reply | --dropped \"<reason>\"]"
    [ $# -ge 2 ] || die "$usage"
    eid=$2 claims="" answer="" ref="" ref_raw="" answered=0 noreply=0 dropped=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --claims) [ $# -ge 2 ] || die "$usage"; claims=$2; shift 2 ;;
        --answer) [ $# -ge 2 ] && [ -n "${2//[[:space:]]/}" ] || die "$usage"; answer=$(tr '\t\n\r' '   ' <<<"$2"); answer=${answer% }; answered=1; shift 2 ;;
        --ref) [ $# -ge 2 ] || die "$usage"; ref_raw=$2; ref=$(tr '\t\n\r' '   ' <<<"${2/#$HOME/\~}"); ref=${ref% }; shift 2 ;;
        --no-reply) noreply=1; shift ;;
        --dropped) [ $# -ge 2 ] && [ -n "${2//[[:space:]]/}" ] || die "$usage"; dropped=$(tr '\t\n\r' '   ' <<<"$2"); dropped=${dropped% }; shift 2 ;;
        *) die "$usage" ;;
      esac
    done
    set -- done "$eid"
    awk -F'\t' -v id="$2" '$1==id && $5!="done"{f=1} END{exit !f}' "$FILE" || die "no open expectation $2"
    # Rows were closed on another row's claims file. A letter after the digits ("e2e") is not an E-id.
    if [[ -n "$claims" && "$(basename -- "$claims")" =~ (^|[^[:alnum:]])[eE]([0-9]+)([^[:alnum:]]|$) ]] && [ "E${BASH_REMATCH[2]}" != "$2" ]; then
      echo "expect: $2 stays open: the claims file $(basename -- "$claims") is named for E${BASH_REMATCH[2]}, not $2." >&2
      exit 3
    fi
    IFS=$'\t' read -r worker what created < <(awk -F'\t' -v OFS='\t' -v id="$2" '$1==id{print $2, $4, $6; exit}' "$FILE") || true
    # An answer printed in the coordinator's chat scrolls away unseen. A message from the user (the ask hook's row)
    # closes on purpose: --answer files the line on the board, done (readable, never an ack item); --no-reply says
    # nothing is owed. The coordinator's own promises to the user (also an owed row) keep the claim table and may add
    # --answer, never --no-reply.
    [ "$answered" = 0 ] || [ -n "$USER_INBOX" ] || die "--answer files the line on the board for the user: set AGENT_CIRCLE_USER_INBOX to the user's inbox name"
    owes_user=0; [ "${worker,,}" = "${OWES,,}" ] && owes_user=1
    from_user=0; [[ "$owes_user" = 1 && "$what" =~ ^User\ asked\ [0-2][0-9]:[0-5][0-9]:\  ]] && from_user=1
    if [ "$owes_user" = 0 ] && [ $(( answered + noreply )) -gt 0 ]; then die "--answer and --no-reply are only for $OWES rows"; fi
    # A too-long answer once failed only when filed, after the claim table was written, so it is measured here first.
    # The limit is read from the board itself (a copy here drifted), with the 14 chars of "- ack: A1000. " kept, so an
    # answer stays one short line the user reads.
    if [ "$answered" = 1 ]; then
      # The ask hook writes "User asked HH:MM: <prompt>"; any other wording falls back to the row's creation time.
      if [[ "$what" =~ ^User\ asked\ ([0-2][0-9]:[0-5][0-9]):\ (.*)$ ]]; then at=${BASH_REMATCH[1]} ask=${BASH_REMATCH[2]}
      else at=$(date --date="@${created:-$(date +%s)}" +%H:%M) ask=${what#User asked: }; fi
      line="Re $at '${ask:0:20}': $answer${ref:+ [$ref]}"
      max=$(sed --quiet --regexp-extended 's/^NEEDS_MAX_CHARS = ([0-9]+)$/\1/p' "$BOARD" 2>/dev/null | head --lines 1) || true
      if [ -n "$max" ]; then
        read -r line_len answer_len < <(python3 -I -c 'import sys; print(len(sys.argv[1]), len(sys.argv[2]))' "$line" "$answer") || die "$2 stays open: could not measure the --answer (python3 failed)"
        room=$(( max - 14 - line_len + answer_len ))
        [ $(( line_len + 14 )) -le "$max" ] || die "$2 stays open: the --answer is $answer_len chars and this row allows $room (the board's Needs-you line is at most $max; 'Re $at '<ask>': '${ref:+, the --ref path} and the ack tag take the rest). Shorten it; put detail in the --ref file."
      fi
    fi
    if [ "$from_user" = 0 ] && [ "$noreply" = 1 ]; then die "--no-reply is only for a message from the user (a 'User asked HH:MM:' row); close a promise with --claims"; fi
    if [ "$from_user" = 1 ] && [ $(( answered + noreply )) != 1 ]; then
      echo "expect: $2 is a message from the user and stays open: close it with --answer \"<one line the user reads>\" [--ref <file>] --claims <file>, or --no-reply when nothing is owed (chatter, FYI, a plain directive)." >&2
      exit 3
    fi
    if is_user "$worker" "$what" && [ "$noreply" = 0 ]; then
      problem=$([ -n "$claims" ] && claims_problem "$claims" || echo "no --claims file")
      if [ -n "$problem" ]; then
        echo "expect: $2 is a user item and stays open: $problem." >&2
        echo "Close it with: expect.sh done $2 --claims <file>, a | claim | source | result | table with every row filled." >&2
        exit 3
      fi
    fi
    if is_teammate "$what"; then
      problem=$(ref_problem "$ref_raw" "$2")
      if [ -n "$problem" ]; then
        echo "expect: $2 is a teammate ask and stays open: $problem." >&2
        echo "Close it with --ref <PR URL> (the action taken), or --ref <file> holding the user's no, or the cheapest reversible action and why it was not taken." >&2
        exit 3
      fi
    fi
    ver=$(smoke_version "$what")
    [ -z "$dropped" ] || [ -n "$ver" ] || die "--dropped is only for install-smoke items"
    if [ -n "$ver" ]; then
      check=verdict_problem; [ -n "$dropped" ] && check=unpublished_problem
      problem=$([ -n "$claims" ] && "$check" "$claims" "$ver" || echo "no --claims file")
      if [ -n "$problem" ]; then
        echo "expect: $2 is an install-smoke item and stays open: $problem." >&2
        echo "Close it with: $VERDICT_CMD $ver >> <file>; expect.sh done $2 --claims <file> (one file: a user item also needs its claim table)." >&2
        exit 3
      fi
    fi
    # Rows were closed on a file left over from earlier work. A file made for this row is new since the row opened, or
    # named for it. A URL in --ref is not a file.
    for f in "$claims" "$ref_raw"; do
      [ -n "$f" ] || continue
      [ "$f" = "$ref_raw" ] && [[ "$f" =~ ^https?:// ]] && continue
      problem=$(file_problem "$f" "$2" "${created:-}")
      # A fresh file written for other work passes the age check, so a --ref file names its row in its name or text.
      hint="Write the file for this row (e.g. $2-claims.md); it can cite the earlier file as a source."
      if [ -z "$problem" ] && [ "$f" = "$ref_raw" ]; then
        if [ ! -r "$f" ]; then
          problem="--ref '$f' cannot be read" hint=""
        elif ! mentions "$f" "$2"; then
          problem="--ref '$f' does not mention $2 in its name or its text; name $2 in the file (a line like '$2: <what it shows>'), or pass the file made for $2" hint=""
        fi
      fi
      if [ -n "$problem" ]; then
        echo "expect: $2 stays open: $problem." >&2
        [ -z "$hint" ] || echo "$hint" >&2
        exit 3
      fi
    done
    if [ "$answered" = 1 ]; then
      ack=$(board new --state done --owner "$USER_INBOX" --by "$COORD" "$line" | grep --extended-regexp --line-regexp '[AN][0-9]+' | tail --lines=1) || true
      [ -n "$ack" ] || die "$2 stays open: filing the answer on the board failed: $(tail --lines 1 "$FILE.board-errors" 2>/dev/null | cut --fields 2-)"
      echo "on the user's board as $ack, done (no ack needed)"
      # Over 10 min since the ask, the user has likely left the chat: send it to their inbox too.
      if [ $(( $(date +%s) - ${created:-$(date +%s)} )) -gt 600 ]; then
        "$BUS" send "$USER_INBOX" "$COORD" "$ack $line" >/dev/null || echo "expect: the send to $USER_INBOX failed; the answer is on the board as $ack" >&2
      fi
    fi
    IFS=$'\t' read -r prev bid < <(awk -F'\t' -v OFS='\t' -v id="$2" '$1==id{print $5, $7; exit}' "$FILE") || true
    # Column 8 = close epoch, so open-to-close minutes can be read without the board's history.
    why=$dropped awk -F'\t' -v OFS='\t' -v id="$2" -v closed="$(date +%s)" '$1==id{$5="done"; $8=closed; if (ENVIRON["why"] != "") $4 = $4 " [dropped: " ENVIRON["why"] "]"} {print}' "$FILE" > "$FILE.new" && mv "$FILE.new" "$FILE"
    echo "closed $2"
    # auto-done already closed its item, which the sweep may have cleaned since: do not bring it back.
    [ "$prev" = auto-done ] || close_on_board "${bid:-}" "expect.sh done $2" ;;
  list)
    awk -F'\t' 'NR>1 && $5!="done" && $5!="auto-done" {cmd="date --date=@" $3 " +%H:%M"; if (strftime("%Y-%m-%d", $3) != strftime("%Y-%m-%d", systime())) cmd="date --date=@" $3 " +\"%m-%d %H:%M\""; cmd | getline t; close(cmd); print $1, $2, "due " t, "(" $5 ")", $4}' "$FILE" ;;
  check)
    now=$(date +%s)
    log_dir=${EXPECT_LOG:-$BUS_ROOT/log/$COORD}
    while IFS=$'\t' read -r id worker due what state created bid; do
      # A row owed to a person outside the circle also pages the secretary, once, 15 min past due: with the
      # coordinator alone two such rows once ran hours late. Paged ids sit beside the ledger, so no state value
      # changes. The key is id plus created: ids are line numbers, so a trimmed ledger reuses them.
      if [ -n "$SECRETARY" ] && [[ $due =~ ^[0-9]+$ ]] && { [ "$state" = open ] || [ "$state" = mailed ]; } && is_outward "$what" &&
         [ $((due + 900)) -le "$now" ] &&
         ! grep --quiet --fixed-strings --line-regexp -- "$id $created" "$FILE.paged" 2>/dev/null; then
        if "$BUS" send "$SECRETARY" expect "OUTWARD-LATE $id: '$what' was due $(date --date=@"$due" +%H:%M) and is still open. It owes a person outside the circle: get $COORD on it now."; then
          # set -e would end the check here and skip every row after it.
          echo "$id $created" >> "$FILE.paged" || echo "expect: could not mark $id paged; it may page again" >&2
        else
          echo "expect: the OUTWARD-LATE page to $SECRETARY failed for $id; the next check tries again" >&2
        fi
      fi
      [ "$state" = open ] && [ "$due" -le "$now" ] || continue
      # Auto-close (the coordinator forgets to close): any real message from the worker to the coordinator after the
      # deadline was set counts as the delivery. Acks are not messages here.
      # No pipe: `find | grep -q .` under pipefail fails (exit 141) whenever find is still writing after grep's first
      # match, so it never closed anything on a busy log. find stops itself with -quit.
      ver=$(smoke_version "$what")
      if ! is_user "$worker" "$what" && ! is_teammate "$what" && [ -z "$ver" ] && [ -n "${created:-}" ] && [ -n "$(find "$log_dir" -name "*.from-$worker.msg" -newermt "@$created" -exec sh -c '! grep --quiet "\"kind\": \"ack\"" "$1"' _ {} \; -print -quit 2>/dev/null)" ]; then
        awk -F'\t' -v OFS='\t' -v id="$id" -v closed="$now" '$1==id{$5="auto-done"; $8=closed} {print}' "$FILE" > "$FILE.new" && mv "$FILE.new" "$FILE"
        close_on_board "${bid:-}" "expect.sh check: $id auto-done, $worker wrote to $COORD after the deadline"
        continue
      fi
      # Most overdue mails were once for results the coordinator had received but not closed: say what arrived.
      # A log dir that does not exist yet (no mail so far) counts 0, never ends the check under set -e.
      sent=$(find "$log_dir" -name "*.from-$worker.msg" -mmin -180 2>/dev/null | wc --lines) || true
      close="'expect.sh done $id'"
      is_user "$worker" "$what" && close="'expect.sh done $id --claims <file>' (a user item: a claim table, no row unknown)"
      [ "${worker,,}" = "${OWES,,}" ] && close="'expect.sh done $id --answer \"<line>\" --claims <file>', or --no-reply if nothing is owed"
      [ -n "$ver" ] && close="'expect.sh done $id --claims <file>' with the output of $VERDICT_CMD $ver in it"
      is_teammate "$what" && close="'expect.sh done $id --ref <PR URL | file>' (a teammate ask: the action, the user's no, or why not)"
      "$BUS" send "$COORD" expect "OVERDUE $id: $worker owed '$what' by $(date --date=@"$due" +%H:%M); nothing closed it. $worker sent you $sent message(s) in the last 3 h: if one delivered it, $close; else chase."
      awk -F'\t' -v OFS='\t' -v id="$id" '$1==id{$5="mailed"} {print}' "$FILE" > "$FILE.new" && mv "$FILE.new" "$FILE"
    done < <(tail --lines=+2 "$FILE") ;;
  *) die "usage: $0 add|done|list|check" ;;
esac
