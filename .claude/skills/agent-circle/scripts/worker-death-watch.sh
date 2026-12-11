#!/usr/bin/env bash
# worker-death-watch.sh: tell the coordinator when a Claude window stops running Claude, or vanishes.
# The window list comes from a hub session that links in every Claude window across sessions (tmux-hub in these
# dotfiles keeps one), so a newly dispatched worker is covered without editing anything. Keyed on window_id, which
# survives renames and move-window. An OOM-killed worker drops to a shell and sends nothing itself.
# A pane showing `bash` is alive when claude/bwrap runs below it (pane_runs_claude).
# The coordinator cannot act on an alert about its own death, so for the coordinator the user is paged and, if a
# restart command is set, it is restarted from here.
# Run it on the host, in its own window, and keep it running (launch-monitors.sh does both).
#
# Env:
#   AGENT_CIRCLE_COORDINATOR  gets the alerts (required); its window is <session>:<coordinator>
#   AGENT_CIRCLE_SESSION      the circle's tmux session (required); memory is watched for long lanes in it
#   AGENT_CIRCLE_SECRETARY    gets the memory alert about the coordinator (optional; unset: only the user is paged)
#   AGENT_CIRCLE_USER_INBOX   pages go to this inbox when WDW_PAGE is unset (optional)
#   AGENT_CIRCLE_ROSTER       default $AGENT_CIRCLE_DIR/roster.tsv: names a lane by its pane, and its kind long lanes
#                             are the ones whose memory is watched
#   AGENT_CIRCLE_DIR, AGENT_CIRCLE_STATE, CLAUDE_BUS_ROOT, CLAUDE_BUS   as in the other scripts
#   WDW_HUB                   the hub session (default claude-hub)
#   WDW_PAGE                  an executable that pages the user, called with the text (optional)
#   WDW_COORDINATOR_RESTART   an executable that restarts the coordinator (optional; unset: page only)
#   WDW_COORDINATOR_HOLD      while this file exists the coordinator is down on purpose: page only, no restart
#                             (default $AGENT_CIRCLE_STATE/coordinator-restart.hold)
#   WDW_COORDINATOR_BACK_WITHIN  seconds after a restart before "not back" is paged (default 180)
#   WDW_LOG_ERROR             an executable that logs a mistake: who category what fix (optional; unset: the err log)
#   WDW_SKIP_SESSIONS         sessions never watched: the user's own (space-separated)
#   WDW_HELPER_SESSIONS       sessions of one-shot helper windows: watched for DOWN, never reported GONE
#   WDW_SKIP_NAMES            window-name globs never watched, e.g. probe windows that close by design ("probe-*")
#   WDW_SUPERVISORS           overrides the roster's long lanes for the memory watch
#   WDW_MEM_HIGH              bytes; one alert per climb over it (default 10 GiB)
#   WDW_SCOPE_GLOB            name of a capped sandbox scope in the user journal (default run-p*-i*.scope, dbox's)
#   WDW_IGNORE                window ids never watched, one per line, # comments
#                             (default $AGENT_CIRCLE_STATE/worker-death-watch.ignore)
#   WDW_ERR, WDW_MEM_LOG, WDW_OOM_STATE, WDW_RESTART_STAMP, WDW_HEARTBEAT, WDW_MOVE_DIR   files, default in the state dir
#   WDW_CGROUP_ROOT, WDW_PROC_ROOT, WDW_RECHECK_S, WDW_TEST   tests only
dir=${AGENT_CIRCLE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
state=${AGENT_CIRCLE_STATE:-${CLAUDE_BUS_ROOT:-$HOME/.cache/claude-bus}/agent-circle}
ROSTER=${AGENT_CIRCLE_ROSTER:-$dir/roster.tsv}
COORD=${AGENT_CIRCLE_COORDINATOR:-}
SESSION=${AGENT_CIRCLE_SESSION:-}
SECRETARY=${AGENT_CIRCLE_SECRETARY:-}
USER_INBOX=${AGENT_CIRCLE_USER_INBOX:-}
CB=${CLAUDE_BUS:-$HOME/.claude/skills/claude-bus/claude-bus}
HUB=${WDW_HUB:-claude-hub}
IGNORE=${WDW_IGNORE:-$state/worker-death-watch.ignore}
ERR=${WDW_ERR:-$state/worker-death-watch.err}
PAGE=${WDW_PAGE:-}
COORD_RESTART=${WDW_COORDINATOR_RESTART:-}
RESTART_STAMP=${WDW_RESTART_STAMP:-$state/worker-death-watch.coordinator-restart}
COORD_HOLD=${WDW_COORDINATOR_HOLD:-$state/coordinator-restart.hold}
# A restart command may exit 0 once it has only started the restart, so success is seen only when Claude runs again.
BACK_WITHIN=${WDW_COORDINATOR_BACK_WITHIN:-180}
SUPERVISORS=${WDW_SUPERVISORS:-$(awk -F'\t' '!/^#/ && $3 == "long" {printf "%s ", $1}' "$ROSTER" 2>/dev/null)}
SKIP_SESSIONS=${WDW_SKIP_SESSIONS:-}
HELPER_SESSIONS=${WDW_HELPER_SESSIONS:-}
SKIP_NAMES=${WDW_SKIP_NAMES:-}
MOVE_DIR=${WDW_MOVE_DIR:-$state}
MEM_HIGH=${WDW_MEM_HIGH:-10737418240}
SCOPE_GLOB=${WDW_SCOPE_GLOB:-run-p*-i*.scope}
CGROUP_ROOT=${WDW_CGROUP_ROOT:-/sys/fs/cgroup}
PROC_ROOT=${WDW_PROC_ROOT:-/proc}
MEM_LOG=${WDW_MEM_LOG:-$state/memory-high.tsv}
LOG_ERROR=${WDW_LOG_ERROR:-}
# "<last logged kill ts> <last journal read>" (epoch seconds) for log_oom_kills.
OOM_STATE=${WDW_OOM_STATE:-$state/worker-death-watch.oom-state}

# One row per process: "pid ppid comm". Swapped for a fixture by the test.
proc_table() { ps -e -o pid=,ppid=,comm= 2>/dev/null; }

# Is Claude running in this pane? A lane launched as `bash -c '<launcher> -r <id>; ...'` shows `bash` as the pane
# command while claude/bwrap runs as its descendant. A bare shell, or bash with no such descendant, is dead.
pane_runs_claude() {  # pane_runs_claude <pane_current_command> <pane_pid>
  case "$1" in claude|bwrap) return 0 ;; bash) ;; *) return 1 ;; esac
  awk -v root="$2" '{ par[$1] = $2; comm[$1] = $3 }
    END { for (p in par) if (comm[p] == "claude" || comm[p] == "bwrap") {
            q = p; for (d = 0; d < 40 && (q in par); d++) { q = par[q]; if (q == root) exit 0 } }
          exit 1 }' <<<"$PROC_TABLE"
}

# Every claude/bwrap pid in the pane's tree, the pane pid first.
tree_claude_pids() {  # tree_claude_pids <pane_pid>
  echo "$1"
  awk -v root="$1" '{ par[$1] = $2; comm[$1] = $3 }
    END { for (p in par) if (comm[p] == "claude" || comm[p] == "bwrap") {
            q = p; for (d = 0; d < 40 && (q in par); d++) { q = par[q]; if (q == root) { print p; break } } } }' <<<"$PROC_TABLE"
}

# The capped scope the pane's Claude runs in. The pane's own pid sits in the uncapped tmux login scope (memory.max
# = max), so the first cgroup in the tree with a numeric memory.max is the sandbox's scope.
capped_cg() {  # capped_cg <pane_pid>: that scope's cgroup path
  local pid cg max
  for pid in $(tree_claude_pids "$1"); do
    cg=$(awk -F: '$1 == "0" {print $3}' "$PROC_ROOT/$pid/cgroup" 2>/dev/null)
    [ -n "$cg" ] || continue
    max=$(cat "$CGROUP_ROOT$cg/memory.max" 2>/dev/null)
    case "$max" in ''|max|*[!0-9]*) continue ;; esac
    echo "$cg"
    return 0
  done
  return 1
}

# "<memory.current> <memory.max>" of a scope (the values systemd reports as MemoryCurrent and MemoryMax).
scope_mem() {  # scope_mem <cgroup path>
  local d=$CGROUP_ROOT$1
  # Page cache the kernel can drop before an OOM kill does not count (inactive_file in memory.stat).
  echo "$(awk -v cur="$(cat "$d/memory.current" 2>/dev/null)" '$1 == "inactive_file" {print cur - $2; f = 1} END {if (!f) print cur}' "$d/memory.stat" 2>/dev/null || cat "$d/memory.current" 2>/dev/null) $(cat "$d/memory.max" 2>/dev/null)"
}

# "<anon> <file> <shmem>" bytes from memory.stat, "? ? ?" without one. anon is Claude and its children, shmem is tmpfs
# such as /tmp, so an alert says which of the two grew.
scope_stat() {  # scope_stat <cgroup path>
  local f=$CGROUP_ROOT$1/memory.stat
  [ -r "$f" ] || { echo '? ? ?'; return 0; }
  awk '$1 == "anon" {a = $2} $1 == "file" {f = $2} $1 == "shmem" {s = $2}
    END {print (a == "" ? "?" : a), (f == "" ? "?" : f), (s == "" ? "?" : s)}' "$f"
}
# "<rss> <anon> <file> <shmem>" bytes summed over a pane's process tree (/proc status VmRSS, RssAnon, RssFile, RssShmem).
tree_rss() {  # tree_rss <pane_pid>
  local pid
  for pid in $(awk -v root="$1" '{par[$1] = $2}
      END {for (p in par) {q = p; for (d = 0; d < 40 && q != ""; d++) {if (q == root) {print p; break}; q = par[q]}}}' <<<"$PROC_TABLE"); do
    cat "$PROC_ROOT/$pid/status" 2>/dev/null
  done | awk '$1 == "VmRSS:" {r += $2} $1 == "RssAnon:" {a += $2} $1 == "RssFile:" {f += $2} $1 == "RssShmem:" {s += $2}
    END {printf "%.0f %.0f %.0f %.0f\n", r * 1024, a * 1024, f * 1024, s * 1024}'
}
claude_cg() {  # claude_cg <pane_pid>: the cgroup of the pane's first claude/bwrap process
  local pid
  for pid in $(tree_claude_pids "$1"); do awk -F: '$1 == "0" {print $3; exit}' "$PROC_ROOT/$pid/cgroup" 2>/dev/null && return 0; done
  return 1
}
gib() { case "$1" in ''|*[!0-9]*) printf '?' ;; *) awk -v b="$1" 'BEGIN {printf "%.1f", b / 1073741824}' ;; esac; }
stamp() { date --date="@${1%.*}" '+%m-%d %H:%M %z'; }

log_error() {  # log_error <who> <category> <what> <fix>
  if [ -n "$LOG_ERROR" ]; then "$LOG_ERROR" "$@" >>"$ERR" 2>&1
  else printf '%s\tLOG\t%s\t%s\t%s\t%s\n' "$(date +%FT%T)" "$@" >>"$ERR"; fi
}

# OOM kills at the sandbox memory cap once reached the error ledger days late, by hand. Each poll reads the user
# journal for a capped scope's OOM line and logs it under the lane last seen running in that scope.
journal_since() { journalctl --user --since "@$1" --output=short-unix --no-pager --quiet 2>/dev/null; }
log_oom_kills() {
  local last read_at now ts unit global_at=0
  now=$(date +%s)
  read -r last read_at 2>/dev/null < "$OOM_STATE"
  case "$last$read_at" in ''|*[!0-9.]*)
    echo "$now $now" > "$OOM_STATE"   # first run: start now, no backfill
    return 0 ;;
  esac
  # From the last read minus 120 s, so a line the journal writes late is still read; ts > last skips what was logged.
  while read -r ts unit; do
    case "$unit" in
      $SCOPE_GLOB)
        log_error "${scope_lane[$unit]:-unknown}" measure \
          "OOM kill at the sandbox memory cap: scope $unit (lane ${scope_lane[$unit]:-not seen by the watch}) at $(stamp "$ts"), from the user journal" \
          "worker-death-watch logs every journal OOM kill in the poll that sees it; memory-high.tsv holds anon/file/shmem from before it" ;;
      *)
        # One global OOM writes a line per slice it reached, a fraction of a millisecond apart: log it once.
        if [ $(( ${ts%.*} - global_at )) -gt 5 ]; then
          log_error unknown measure \
            "global OOM: the kernel OOM killer killed processes in $unit (not a sandbox scope) at $(stamp "$ts"), from the user journal" \
            "worker-death-watch logs host-wide OOM kills from the user journal too"
          global_at=${ts%.*}
        fi ;;
    esac
    last=$ts
  done < <(journal_since "$(( ${read_at%.*} - 120 ))" | awk -v last="$last" '
    $1 + 0 > last + 0 && match($0, /: [^ ]+: The kernel OOM killer killed/) {
      s = substr($0, RSTART + 2, RLENGTH - 2); sub(/: The kernel.*/, "", s); print $1, s }')
  echo "$last $now" > "$OOM_STATE"
}

# A login session scope belongs to the system manager, so its OOM line is in the system journal, which a user cannot
# read. memory.events oom_kill counts kills by any OOM killer, so it is read instead. No backfill on start.
log_uncapped_oom() {  # log_uncapped_oom <name> <cgroup path>
  local n prev
  n=$(awk '$1 == "oom_kill" {print $2}' "$CGROUP_ROOT$2/memory.events" 2>/dev/null)
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  prev=${oom_count[$2]}; oom_count[$2]=$n
  [ -n "$prev" ] && [ "$n" -gt "$prev" ] || return 0
  log_error unknown measure \
    "global OOM: $((n - prev)) process(es) OOM-killed in ${2##*/}, the uncapped scope $1 runs in, at $(stamp "$(date +%s)") (memory.events oom_kill $prev -> $n)" \
    "worker-death-watch reads memory.events of an uncapped long lane's scope each poll"
}

page_user() {
  if [ -n "$PAGE" ]; then "$PAGE" "$1" >>"$ERR" 2>&1
  elif [ -n "$USER_INBOX" ]; then "$CB" send "$USER_INBOX" worker-death-watch "$1" >>"$ERR" 2>&1
  else echo "$(date +%FT%T) PAGE (set WDW_PAGE or AGENT_CIRCLE_USER_INBOX to deliver it): $1" >>"$ERR"; fi
}

# An alert about the coordinator's death once sat in the coordinator's own dead inbox for over an hour. So the user
# is paged and the coordinator restarted from here, at most once per 10 min so a crash loop pages instead of spinning.
coordinator_lost() {  # coordinator_lost <what happened>
  local now last rc
  now=$(date +%s); last=$(cat "$RESTART_STAMP" 2>/dev/null)
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ -e "$COORD_HOLD" ]; then
    page_user "$COORD $1 at $(date +%H:%M); the hold file is set, so no automatic restart."
    return
  fi
  if [ -z "$COORD_RESTART" ]; then
    page_user "$COORD $1 at $(date +%H:%M); no WDW_COORDINATOR_RESTART is set. Restart $COORD by hand."
    return
  fi
  if [ $((now - last)) -lt 600 ]; then
    page_user "$COORD $1 again within 10 min of an automatic restart; not restarting again. Restart $COORD by hand."
    return
  fi
  echo "$now" > "$RESTART_STAMP"
  page_user "$COORD $1 at $(date +%H:%M); worker-death-watch is running the restart command."
  "$COORD_RESTART" >>"$ERR" 2>&1; rc=$?
  if [ "$rc" -eq 0 ]; then coord_back_by=$((now + BACK_WITHIN)); else page_user "The coordinator restart failed (exit $rc). Restart $COORD by hand."; fi
}

# After an automatic restart: page once if no <session>:<coordinator> window runs Claude by the deadline.
check_coordinator_back() {  # check_coordinator_back <id>... of the windows alive this poll, as home:name pairs via now[]
  [ -n "$coord_back_by" ] || return 0
  local id
  for id in "$@"; do [ "${now[$id]}" = "$SESSION:$COORD" ] && { coord_back_by=; return 0; }; done
  [ "$(date +%s)" -ge "$coord_back_by" ] || return 0
  coord_back_by=
  page_user "$COORD is not back $BACK_WITHIN s after the automatic restart. Restart $COORD by hand."
}

# A window can drop out of the hub for a moment (the hub relinks during an account switch); the coordinator is gone
# only when its window id is gone from the whole tmux server.
window_on_server() { tmux list-windows -a -F '#{window_id}' 2>/dev/null | grep --quiet --line-regexp --fixed-strings "$1"; }

in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
is_supervisor() { in_list "$1" "$SUPERVISORS"; }
name_skipped() {
  local g pats
  read -ra pats <<<"$SKIP_NAMES"
  for g in "${pats[@]}"; do case "$1" in $g) return 0 ;; esac; done
  return 1
}

# One alert per climb over MEM_HIGH; it re-arms once the scope drops 1 GiB below it (a restart).
check_memory() {  # check_memory <window_id> <name> <cgroup path>: a long lane in a capped sandbox scope
  local mem max anon file shmem
  read -r mem max < <(scope_mem "$3") || return 0
  read -r anon file shmem < <(scope_stat "$3")
  mem_high "$1" "$2" "$3" "$mem" "$max" "$anon" "$file" "$shmem"
}
# A long lane that runs in its login session scope (memory.max = max) is never seen by check_memory.
check_uncapped() {  # check_uncapped <window_id> <name> <pane_pid>
  local cg rss anon file shmem
  cg=$(claude_cg "$3") || return 0
  log_uncapped_oom "$2" "$cg"
  read -r rss anon file shmem < <(tree_rss "$3")
  mem_high "$1" "$2" "$cg" "$rss" max "$anon" "$file" "$shmem"
}
mem_high() {  # mem_high <window_id> <name> <cgroup path> <bytes> <max bytes|max> <anon> <file> <shmem>
  local mem=$4 max=$5 anon=$6 file=$7 shmem=$8 text
  case "$mem" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$mem" -ge "$MEM_HIGH" ]; then
    [ -n "${mem_told[$1]}" ] && return 0
    mem_told[$1]=1
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%FT%T%z)" "$2" "$1" "${3##*/}" "$mem" "$max" "$anon" "$file" "$shmem" >>"$MEM_LOG"
    if [ "$max" = max ]; then
      text="MEMORY HIGH: $2 ($1) holds $(gib "$mem") GiB RSS with no memory cap (it runs in ${3##*/}, not a sandbox scope; /proc anon $(gib "$anon"), file $(gib "$file"), shmem $(gib "$shmem") GiB); when the host runs out, a global OOM kill can end it or another lane. Restart it at a quiet point."
    else
      text="MEMORY HIGH: $2 ($1) holds $(gib "$mem") of its $(gib "$max") GiB cap (cgroup memory.current; memory.stat anon $(gib "$anon"), file $(gib "$file"), shmem $(gib "$shmem") GiB); the OOM killer ends it at the cap. Restart it at a quiet point."
    fi
    # An alert to the coordinator about the coordinator goes to the one process about to die: it goes elsewhere.
    if [ "$2" = "$COORD" ]; then
      [ -n "$SECRETARY" ] && "$CB" send "$SECRETARY" worker-death-watch "$text" >>"$ERR" 2>&1
      page_user "$text"
    else
      "$CB" send "$COORD" worker-death-watch "$text" >>"$ERR" 2>&1
    fi
  elif [ "$mem" -lt $((MEM_HIGH - 1073741824)) ]; then
    unset "mem_told[$1]"
  fi
  return 0
}
# Every window on the server as "window_id<TAB>session:index", one row per session it is linked into.
window_slots() { tmux list-windows -a -F $'#{window_id}\t#{session_name}:#{window_index}' 2>/dev/null; }

# A move respawns the pane, the hub unlinks the window while Claude restarts, and GONE once fired for a live worker,
# which was then moved twice more. The roster names a lane by pane index, which a respawn or a new window id keeps,
# so GONE first reads the roster pane at the gone window's index.
roster_at() {  # roster_at <session:index>: "lane<TAB>pane" of the roster row on that window, or nothing
  [ -n "$1" ] || return 0
  awk -F'\t' -v s="$1." '!/^#/ && index($2, s) == 1 {print $1 "\t" $2; exit}' "$ROSTER" 2>/dev/null
}
roster_pane_runs_claude() {  # roster_pane_runs_claude <pane target>
  local cmd pid
  IFS=$'\t' read -r cmd pid < <(tmux list-panes -t "$1" -F $'#{pane_current_command}\t#{pane_pid}' 2>/dev/null | head -n 1) || return 1
  pane_runs_claude "$cmd" "$pid"
}
last_move_note() {  # last_move_note <lane>: " a move-worker run moved it at HH:MM; ..." when the last move is under 30 min old
  local last
  last=$(cat "$MOVE_DIR/.move-worker-$1.last" 2>/dev/null)
  case "$last" in ''|*[!0-9]*) return 0 ;; esac
  [ $(( $(date +%s) - last )) -lt 1800 ] || return 0
  echo " move-worker moved $1 at $(date --date="@$last" +%H:%M); ask $1 on the bus before another move."
}

# Every pane in the hub: window_id, name, linked sessions, command, pane id, pane pid. Swapped for fixtures by the test.
list_panes() { tmux list-panes -s -t "$HUB" -F $'#{window_id}\t#{window_name}\t#{window_linked_sessions_list}\t#{pane_current_command}\t#{pane_id}\t#{pane_pid}' 2>/dev/null; }
is_listed() { list_panes | cut -f1 | grep --quiet --line-regexp --fixed-strings "$1"; }
# GONE needs two reads apart: a single read once named three live windows.
gone_confirmed() { is_listed "$1" && return 1; sleep "${WDW_RECHECK_S:-5}"; ! is_listed "$1"; }
# scope_lane (scope name -> window name) outlives polls: the OOM line lands after the scope's pane is gone.
declare -A seen reported was_claude prompt_since prompt_told down_polls mem_told slot_of scope_lane oom_count
coord_back_by=
# One pass over the hub; returns 1 when tmux gave no listing. The test calls it with fixture listings.
poll_once() {
  declare -A now=() alive=() cmds=() panes=()
  PROC_TABLE=$(proc_table)
  LISTING=$(list_panes)
  [ -n "$LISTING" ] || return 1   # tmux busy or down: keep seen, do not call every worker gone
  # Every pane, not just the active one: the user may work in a split below a worker.
  while IFS=$'\t' read -r id name sessions cmd pane pid; do
    [ "$sessions" = "$HUB" ] && continue   # the hub's own shell, not a mirrored Claude
    grep --quiet --line-regexp --fixed-strings "$id" "$IGNORE" 2>/dev/null && continue
    home=${sessions%%,*}
    in_list "$home" "$SKIP_SESSIONS" && continue
    name_skipped "$name" && continue
    now[$id]="$home:$name"
    cmds[$id]="${cmds[$id]:+${cmds[$id]},}$cmd"
    panes[$id]="${panes[$id]} $pane"
    pane_runs_claude "$cmd" "$pid" || continue
    alive[$id]=1
    if cg=$(capped_cg "$pid"); then
      scope_lane[${cg##*/}]=$name
      [ "$home" = "$SESSION" ] && is_supervisor "$name" && check_memory "$id" "$name" "$cg"
    else
      [ "$home" = "$SESSION" ] && is_supervisor "$name" && check_uncapped "$id" "$name" "$pid"
    fi
  done <<<"$LISTING"
  log_oom_kills
  for id in "${!now[@]}"; do
    if [ -n "${alive[$id]}" ]; then
      unset "reported[$id]" "down_polls[$id]"; was_claude[$id]=1
      # A worker waiting on a permission prompt looks alive but does nothing. Every pane, not the window's active one;
      # and only a LIVE prompt (question + '❯ 1. Yes' in the last 15 lines): a pane merely mentioning the phrase once
      # gave a false hit.
      waiting=; for p in ${panes[$id]}; do tail_=$(tmux capture-pane -p -t "$p" 2>/dev/null | grep -v "^[[:space:]]*$" | tail -n 15); grep --quiet 'Do you want to proceed?' <<<"$tail_" && grep --quiet -E '❯ 1\. Yes' <<<"$tail_" && waiting=1; done
      if [ -n "$waiting" ]; then
        : "${prompt_since[$id]:=$(date +%s)}"
        if [ $(( $(date +%s) - prompt_since[$id] )) -ge 180 ] && [ -z "${prompt_told[$id]}" ]; then
          "$CB" send "$COORD" worker-death-watch "PROMPT WAITING: ${now[$id]} ($id) has sat on a permission prompt for 3+ min. Read it and approve or deny." >>"$ERR" 2>&1
          prompt_told[$id]=1
        fi
      else
        unset "prompt_since[$id]" "prompt_told[$id]"
      fi
    # Only a window seen running Claude can die: the user's plain shells in worker sessions raised false alarms.
    elif [ -n "${was_claude[$id]}" ] && [ -z "${reported[$id]}" ]; then
      down_polls[$id]=$(( ${down_polls[$id]:-0} + 1 ))
      # The coordinator: two polls in a row, so an account switch that respawns the pane is not taken for a death.
      if [ "${now[$id]}" = "$SESSION:$COORD" ]; then
        [ "${down_polls[$id]}" -ge 2 ] || continue
        coordinator_lost "is down (no pane runs Claude)"
      fi
      "$CB" send "$COORD" worker-death-watch "WORKER DOWN: ${now[$id]} ($id) no pane runs Claude (panes: ${cmds[$id]}). Likely died (OOM?). Check git state, write RESUME note, relaunch." >/dev/null
      reported[$id]=1
    fi
  done
  for id in "${!seen[@]}"; do
    [ -n "${now[$id]}" ] && continue
    grep --quiet --line-regexp --fixed-strings "$id" "$IGNORE" 2>/dev/null && continue   # ignored, not gone
    in_list "${seen[$id]%%:*}" "$SKIP_SESSIONS $HELPER_SESSIONS" && continue
    # Still in the hub under another home (relinked into another session) is not gone.
    gone_confirmed "$id" || continue
    IFS=$'\t' read -r worker rpane <<<"$(roster_at "${slot_of[$id]}")"
    if [ -n "$worker" ] && roster_pane_runs_claude "$rpane"; then
      echo "$(date +%FT%T) GONE held: ${seen[$id]} ($id) left $HUB, but roster pane $rpane ($worker) runs Claude" >>"$ERR"
      continue
    fi
    [ "${seen[$id]}" = "$SESSION:$COORD" ] && ! window_on_server "$id" && coordinator_lost "is gone (its window $id closed)"
    if [ -n "$worker" ]; then
      "$CB" send "$COORD" worker-death-watch "WORKER GONE: $worker (roster pane $rpane, window ${seen[$id]} $id) left $HUB and its pane runs no Claude. Closed on purpose, or died.$(last_move_note "$worker")" >/dev/null
    else
      "$CB" send "$COORD" worker-death-watch "WORKER GONE: ${seen[$id]} ($id) left $HUB. Closed on purpose, or died and was unlinked." >/dev/null
    fi
  done
  check_coordinator_back $(for id in "${!alive[@]}"; do echo "$id"; done)
  seen=()
  for id in "${!now[@]}"; do seen[$id]=${now[$id]}; done
  # The gone window's index is read from the poll that still saw it: a closed window has none to ask for.
  slot_of=()
  while IFS=$'\t' read -r id slot; do
    [ -n "$id" ] && [ -n "${now[$id]}" ] && [ "${slot%%:*}" = "${now[$id]%%:*}" ] && slot_of[$id]=$slot
  done <<<"$(window_slots)"
  unset now
  date -u +%FT%TZ > "${WDW_HEARTBEAT:-$state/worker-death-watch.heartbeat}"
}
[ -n "${WDW_TEST:-}" ] && return 0   # sourced by the test: define the functions, run no loop

[ -n "$COORD" ] || { echo "worker-death-watch: set AGENT_CIRCLE_COORDINATOR to the lane that gets the alerts" >&2; exit 2; }
[ -n "$SESSION" ] || { echo "worker-death-watch: set AGENT_CIRCLE_SESSION to the circle's tmux session" >&2; exit 2; }
mkdir --parents "$state"
while true; do
  poll_once || { sleep 60; continue; }
  sleep 60
done
