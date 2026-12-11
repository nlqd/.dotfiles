import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Board, Palette } from '../types'
import { arrange, dueItems, expectations, isThreadTime, localDate, offsetMinutes, optionalSection, quota, userItems } from './parse'
import type { Section } from './parse'

const PANE = 'board-panel'
// Read-only on purpose: a panel that could stamp items would hide the silence it is meant to show.
// light follows the Claude Code theme; dark uses raw ANSI names, which follow the terminal's own palette, for a dark
// terminal over ssh while the Claude Code theme stays light.
const COLORS = {
  light: { head: 'claude', body: 'text', alarm: 'error' },
  dark: { head: 'cyanBright', body: 'white', alarm: 'redBright' },
} as const

const empty: Board = { user: [], overdue: [], upcoming: [], due: [], quota: [], quotaText: null, at: '', error: null, thread: null }
const board = atom({ plugin: 'board-panel', key: 'board' } as const, empty)
const palette = atom({ plugin: 'board-panel', key: 'palette' } as const, 'light' as Palette)
// Sections for the user start open; the reference ones start folded.
const collapsed = atom({ plugin: 'board-panel', key: 'collapsed' } as const, ['Due next', 'Quota', 'Stale, coordinator to check'])

type Config = {
  items: string
  boardCli: string
  bus: string
  user: string
  userInbox: string | undefined
  coordinator: string | undefined
  expects: string
  quota: string | undefined
  smallAccounts: Set<string>
  threadDir: string | undefined
  offsetMin: number
}

// $.env.get takes a string literal only, so each name is spelled out here.
async function config($: EngineInterface): Promise<Config> {
  const home = (await $.env.get('HOME')) ?? ''
  const set = (v: string | undefined) => (v === undefined || v.trim() === '' ? undefined : v)
  const boardDir = set(await $.env.get('BOARD_DIR')) ?? `${home}/.local/share/agent-circle/board`
  const circleDir = set(await $.env.get('AGENT_CIRCLE_DIR')) ?? `${home}/.claude/skills/agent-circle/scripts`
  const userInbox = set(await $.env.get('AGENT_CIRCLE_USER_INBOX'))
  const busRoot = set(await $.env.get('CLAUDE_BUS_ROOT')) ?? `${home}/.cache/claude-bus`
  const state = set(await $.env.get('AGENT_CIRCLE_STATE')) ?? `${busRoot}/agent-circle`
  return {
    items: `${boardDir}/items.jsonl`,
    boardCli: `${circleDir}/board`,
    bus: set(await $.env.get('CLAUDE_BUS')) ?? `${home}/.claude/skills/claude-bus/claude-bus`,
    user: userInbox ?? 'you',
    userInbox,
    coordinator: set(await $.env.get('AGENT_CIRCLE_COORDINATOR')),
    expects: set(await $.env.get('EXPECT_FILE')) ?? `${state}/expects.tsv`,
    quota: set(await $.env.get('BOARD_PANEL_QUOTA')),
    smallAccounts: new Set((set(await $.env.get('BOARD_PANEL_SMALL_ACCOUNTS')) ?? '').split(/\s+/).filter(Boolean)),
    threadDir: set(await $.env.get('BOARD_PANEL_THREAD_DIR')),
    offsetMin: offsetMinutes(await $.env.get('BOARD_TZ_OFFSET_MIN')),
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'board',
      description: 'Open the board pane; "dark" or "light" picks the colors',
      argumentHint: '[dark|light]',
    })
    const refresh = async () => {
      const fresh = await load($)
      await update($, board, () => fresh)
      await $.ui.invalidate('ui.render')
    }
    await refresh()
    $.clock.every(60_000, refresh)
    void $.ui.open({ id: PANE, title: 'board' })
    return next(e)
  })

  on('command.run', { command: 'board' }, async ($, e) => {
    const wanted = e.args.trim()
    if (wanted === 'dark' || wanted === 'light') {
      await update($, palette, () => wanted)
      await $.ui.invalidate('ui.render')
    }
    await $.ui.open({ id: PANE, title: 'board' })
    return { text: `board pane opened (${await read($, palette)} colors).` }
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const ui = $.ui.resolve(e)
    const { Box, Text, Button } = ui
    // The mobile app draws no text field yet, so the fix box shows only where the surface has one.
    const Input = 'Input' in ui ? ui.Input : null
    const cfg = await config($)
    const b = await read($, board)
    const { head: HEAD, body: BODY, alarm: ALARM } = COLORS[await read($, palette)]
    const folded = new Set(await read($, collapsed))
    const toggle = (title: string) =>
      update($, collapsed, list => (list.includes(title) ? list.filter(t => t !== title) : [...list, title]))
    const header = (title: string, count: number, isAlarm: boolean) => (
      <Button plain key={`fold:${title}`} onPress={() => toggle(title)}>
        <Text bold color={isAlarm ? ALARM : HEAD}>
          {folded.has(title) ? '▸' : '▾'} {isAlarm ? '!! ' : ''}
          {title} ({count})
        </Text>
      </Button>
    )
    // Alarm sections (Needs you, Overdue) show every row: a cap there once hid the user's picks behind a count.
    const section = ({ title, rows, isAlarm }: Section) => {
      const visible = isAlarm ? rows : rows.slice(0, 8)
      const hidden = rows.length - visible.length
      return (
        <Box flexDirection="column" marginBottom={1}>
          {header(title, rows.length, isAlarm)}
          {!folded.has(title) &&
            visible.map(r => (
              <Text wrap="wrap" color={BODY}>
                <Text bold>{r.id}</Text> {r.who}: {r.text}
              </Text>
            ))}
          {!folded.has(title) && hidden > 0 && <Text color={BODY}>+{hidden} more</Text>}
        </Box>
      )
    }
    const { shown, quiet } = arrange([
      { title: 'Needs you', rows: b.user, isAlarm: true },
      { title: 'Overdue results', rows: b.overdue, isAlarm: true },
      { title: 'Due next', rows: b.upcoming, isAlarm: false },
      { title: 'Stale, coordinator to check', rows: b.due, isAlarm: false },
    ])
    const lowQuota = b.quota.filter(q => q.left7d !== null && q.left7d < 15).length
    const coordinator = cfg.coordinator
    const userInbox = cfg.userInbox
    return (
      <Box flexDirection="column">
        {b.error && <Text bold color={ALARM}>!! {b.error}</Text>}
        {b.thread !== null && (
          <Box flexDirection="column" marginBottom={1}>
            {header('Daily thread draft', b.thread.split('\n').filter(l => l.trim() !== '').length, false)}
            {!folded.has('Daily thread draft') && (
              <Box flexDirection="column">
                <Text wrap="wrap" color={BODY}>{b.thread}</Text>
                <Button
                  key="thread:copy"
                  onPress={async press => {
                    const copied = await $.ui.copy({ text: b.thread ?? '', surface: press.surface })
                    $.ui.toast(copied.isCopied ? 'Daily thread copied' : `Copy failed: ${copied.reason}`)
                  }}
                >
                  Copy
                </Button>
                <Button
                  key="thread:sent"
                  onPress={async () => {
                    // Renamed, not deleted: the posted text stays on disk next to tomorrow's draft.
                    const file = `${cfg.threadDir}/${localDate(Math.floor(Date.now() / 1000), cfg.offsetMin)}.txt`
                    const moved = await $.process.run(['mv', file, `${file}.sent`])
                    $.ui.toast(moved.exitCode === 0 ? 'Draft marked sent' : `Could not mark sent: ${moved.stderr}`)
                    await update($, board, prev => ({ ...prev, thread: null }))
                    await $.ui.invalidate('ui.render')
                  }}
                >
                  Mark sent
                </Button>
                {Input && coordinator && userInbox && <Input
                  key="thread:fix"
                  placeholder="What should change? Enter sends it to the coordinator"
                  submitLabel="Ask for fix"
                  onSubmit={async (note: string) => {
                    if (note.trim() === '') return
                    const sent = await $.process.run([cfg.bus, 'send', coordinator, userInbox, `DAILY THREAD FIX from ${userInbox}: ${note.trim()}`])
                    // A fix once never reached the coordinator while the toast still said "Sent"; say so when the send fails.
                    $.ui.toast(sent.exitCode === 0 ? 'Sent to the coordinator; the draft updates here' : `NOT sent to the coordinator (rc ${sent.exitCode}): ${sent.stderr}`)
                  }}
                />}
              </Box>
            )}
          </Box>
        )}
        {shown.map(section)}
        {optionalSection(cfg.quota, b.quotaText) === 'waiting' && <Text color={BODY}>Quota: no data yet</Text>}
        {optionalSection(cfg.quota, b.quotaText) === 'shown' && (
          <Box flexDirection="column" marginBottom={1}>
            {header('Quota', b.quota.length, false)}
            {!folded.has('Quota') &&
              b.quota.map(q => {
                const isLow = q.left7d !== null && q.left7d < 15
                return (
                  <Text color={isLow ? ALARM : BODY}>
                    {q.acct}:{q.reset7d}:{q.left7d ?? '?'}%{cfg.smallAccounts.has(q.acct) ? ' small' : ''}
                  </Text>
                )
              })}
            {folded.has('Quota') && lowQuota > 0 && <Text color={ALARM}>{lowQuota} under 15%</Text>}
          </Box>
        )}
        {quiet.length > 0 && <Text wrap="wrap" color={BODY}>nothing in: {quiet.join(', ')}</Text>}
        <Text color={BODY}>updated {b.at} (every minute)</Text>
      </Box>
    )
  })
}

async function load($: EngineInterface): Promise<Board> {
  const nowSec = Math.floor(Date.now() / 1000)
  const cfg = await config($)
  const at = new Date((nowSec + cfg.offsetMin * 60) * 1000).toISOString().slice(11, 16)
  try {
    const threadFile =
      cfg.threadDir && isThreadTime(nowSec, cfg.offsetMin) ? `${cfg.threadDir}/${localDate(nowSec, cfg.offsetMin)}.txt` : undefined
    const [items, expects, pace, due, thread] = await Promise.all([
      openUserLines($, cfg.items),
      readOptional($, cfg.expects),
      readOptional($, cfg.quota),
      $.process.run([cfg.boardCli, 'due'], { timeoutMs: 20_000 }),
      readOptional($, threadFile),
    ])
    const { overdue, upcoming } = expectations(expects ?? '', nowSec, cfg.offsetMin)
    return {
      user: userItems(items, cfg.user),
      overdue,
      upcoming,
      due: dueItems(due.stdout),
      quota: quota(pace ?? '', nowSec),
      quotaText: pace,
      at,
      error: null,
      thread,
    }
  } catch (err) {
    return { ...empty, at, error: `could not read the board: ${String(err)}` }
  }
}

// The ledger, the quota file and the thread draft come from scripts that may not be installed or may not have run
// yet: a missing or unreadable file reads as absent, never as an error that blanks the board.
async function readOptional($: EngineInterface, path: string | undefined): Promise<string | null> {
  if (path === undefined) return null
  try {
    return (await $.fs.exists(path)) ? await $.fs.read(path) : null
  } catch {
    return null
  }
}

// grep, not $.fs.read: a long-lived board once passed that call's 4 MiB limit, and it only grows.
// A fresh install has no items.jsonl until the first write: an empty board, not an error.
async function openUserLines($: EngineInterface, items: string): Promise<string> {
  if (!(await $.fs.exists(items))) return ''
  const found = await $.process.run(['grep', '--extended-regexp', '"state": ?"(needs_user|needs_ack)"', items])
  if (found.exitCode > 1) throw new Error(`grep ${items}: ${found.stderr}`)
  return found.stdout
}
