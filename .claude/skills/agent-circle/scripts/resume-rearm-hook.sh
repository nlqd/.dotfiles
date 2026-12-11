#!/usr/bin/env bash
# SessionStart hook, matcher 'resume' only: remind a session on claude-bus to re-arm its inbox watch, which died with
# the previous process.
# A reminder, not an auto-arm: the watch is a harness background task, and a hook cannot make a tool call, so it
# injects this context and the resumed model makes the call. Not on 'compact': there the process goes on, the watch is
# still live, and a re-arm would double it. The session's bus name is not in its env, so the text is self-filtering:
# a session that is not on the bus is told to ignore it.
# Env: CLAUDE_BUS (default ~/.claude/skills/claude-bus/claude-bus), CLAUDE_BUS_ROOT (default ~/.cache/claude-bus).
bus=${CLAUDE_BUS:-~/.claude/skills/claude-bus/claude-bus}
root=${CLAUDE_BUS_ROOT:-~/.cache/claude-bus}
watch=$(dirname "$bus")/bus-watch.sh
msg="BUS RESUME CHECK: If you are on claude-bus (you have an inbox at $root/inbox/<you>), your inbox watch died with the previous process on this resume. Re-arm now: (1) run $bus init <you> to refresh your cgroup scope; (2) arm the once-watch: the Bash tool with run_in_background: true on \`BUS_WATCH_ONCE=1 bash $watch <you>\` (no expiry; it exits on the first real mail, which wakes you: drain, re-arm it at once, then act). Fallback if you cannot: the Monitor tool on \`bash $watch <you>\` with timeout_ms 1800000 (both wake you on real mail, never on acks); (3) drain any mail queued during the gap. If you are not on claude-bus, ignore this entirely."
jq --null-input --arg ctx "$msg" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$ctx}}'
