# Kaizen: the error ledger and the daily review

A circle that only fixes today's mistake makes it again next week. Two habits stop that: log every mistake, and once
a day have a fresh agent find the repeats and propose the mechanism that makes each one hard to repeat.

## The error ledger

One line per mistake, written when it is noticed: time, who, category, what happened, the fix. A refusal by a guard
hook writes a row too (`*_LOG_ERROR` in each hook's config). The ledger makes repeats countable: the same shape on
different days or by different agents.

A fix is a **mechanism**: a script assertion, a hook, a lint, a watcher, a test. A line in memory or in a brief is a
reminder; mark a repeat whose only fix was a reminder, because that fix did not hold.

The human's corrections are the most valuable signal. `ask-user-hook.py` logs a row with fix PENDING whenever the
human's prompt reads as a correction ("I told you", "why is it still..."), so a correction cannot pass unlogged.

## The daily review

A fresh agent, started for the review, with no part in the day's decisions. Read-only: it never edits memory,
scripts, the board or the ledger, never sends bus messages, never prints secret values. It writes one report.

1. **Extract first.** A script gathers the last 24 hours per agent: turns, wakeups, the human's messages, corrections,
   retractions, tool errors, ledger rows (tagged REPEAT and no-mechanism), overdue expectations, cost. Read its index,
   then only the per-agent files that have a signal; open a transcript excerpt only when a signal needs context.
2. **Find what needs improving.** A finding needs evidence. Strongest first:
   1. a correction by the human (a redirect, a doubt, a question asked twice);
   2. a retraction (an agent takes a claim back, a reviewer overturns it, a lint forced a missing proof);
   3. rework (a revert, a red after merge, a fix that needed a fix, work redone after a misread brief);
   4. waste (a missed deadline, mail unread over 10 minutes, a worker over capacity while another idles, quota burned
      with no output);
   5. cost to people outside (post rate and length, stale facts);
   6. a repeat of an earlier ledger row.
   Not findings: style preferences with no cost, and a mistake a mechanism already caught (list that under what went
   well). The extractor's tags are leads; check each line before counting it.
3. **Cost.** Day totals are MEASURED from the usage tool; per-agent figures are ESTIMATED from transcript tokens.
   Set cost against output and flag spend with no output, idle loops (many wakeups, little output) and the most
   expensive sessions with what each produced.

## The report

Ranked findings, most costly first. Each has:
- the signal and its evidence: agent, time, at most a one-line quote (the human's words are quoted, not summarised);
- the root cause, with at least two candidates and what separates them, labelled MEASURED or INFERRED;
- the poka-yoke: a script, hook, check or test that makes the mistake hard or impossible;
- the standard: when the day's work was a procedure someone worked out by hand, name the skill or runbook section
  that makes the next run routine. Poka-yoke stops the wrong move; the standard writes down the right one;
- an owner and a due time; whether it repeats an earlier finding;
- a findings table (id, owner, status) so the next review can count findings still open after a week.

Then a short "what went well" list, so working mechanisms are kept, and the cost section. Readable in five minutes.

## The loop

A timer launches the reviewer at a fixed time each workday. The secretary reads the report, builds the small fixes or
assigns them, and reports to the coordinator within the hour. The coordinator records the day's entry and enforces
the fixes. Each mechanism built from a finding gets a test that is shown red against the old code before it is green
(a mutation test for guards: point the suite at a no-op hook and every refuse case must fail).
