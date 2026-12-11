import type { Quota, Row } from '../types'

const DONE_STATES = new Set(['done', 'cleaned', 'dropped'])

export function userItems(itemsJsonl: string, who: string): Row[] {
  return itemsJsonl
    .split('\n')
    .filter(line => line.trim() !== '')
    .map(line => JSON.parse(line))
    // An answer the user has not acked yet (needs_ack) stays in this list, after the picks, until the user acks it.
    .filter(item => item.state === 'needs_user' || item.state === 'needs_ack')
    .sort((a, b) => Number(a.state === 'needs_ack') - Number(b.state === 'needs_ack'))
    .map(item => ({ id: item.id, who, text: item.state === 'needs_ack' ? `ack: ${item.text}` : item.text }))
}

// The expect ledger: id, worker, due_epoch, what, state (open | mailed | done), with a header line.
export function expectations(tsv: string, nowSec: number, offsetMin: number): { overdue: Row[]; upcoming: Row[] } {
  const open = tsv
    .split('\n')
    .slice(1)
    .filter(line => line.trim() !== '')
    .map(line => line.split('\t'))
    .filter(([, , , , state = '']) => state !== 'done' && state !== 'auto-done')
    .map(([id = '', who = '', due = '0', what = '']) => ({ id, who, due: Number(due), text: what }))
  const row = (e: { id: string; who: string; due: number; text: string }) => ({
    id: e.id,
    who: e.who,
    text: `${clock(e.due, offsetMin)} ${e.text}`,
  })
  return {
    overdue: open.filter(e => e.due <= nowSec).map(row),
    upcoming: open.filter(e => e.due > nowSec).sort((a, b) => a.due - b.due).map(row),
  }
}

// `board due` prints: id, state, owner, "checked <iso>", text
export function dueItems(stdout: string): Row[] {
  return stdout
    .split('\n')
    .filter(line => line.includes('\t'))
    .map(line => line.split('\t'))
    .map(([id = '', state = '', owner = '', , text = '']) => ({ id, state, who: owner, text: `${state}: ${text}` }))
    .filter(row => !DONE_STATES.has(row.state))
    .map(({ id, who, text }) => ({ id, who, text }))
}

// The quota table (from the API's rate-limit headers):
// account, 7d used %, 7d reset epoch, 5h used %, 5h reset epoch, HTTP status.
export function quota(tsv: string, nowSec: number): Quota[] {
  const num = (v: string) => (v === '' ? null : Number(v))
  return tsv
    .split('\n')
    .filter(line => line.trim() !== '')
    .map(line => line.split('\t'))
    .map(([acct = '', used7 = '', reset7 = '', used5 = '', reset5 = '', status = '']) => {
      const used7d = num(used7)
      return {
        acct,
        left7d: used7d === null ? null : 100 - used7d,
        reset7d: reset7 === '' ? '?' : until(Number(reset7), nowSec),
        used5h: num(used5),
        reset5h: reset5 === '' ? '?' : until(Number(reset5), nowSec),
        isBlocked: status === '429',
      }
    })
}

// Time to reset in the status line's style: days above 24 h, hours above 1 h, minutes below.
function until(epochSec: number, nowSec: number): string {
  const left = Math.max(0, epochSec - nowSec)
  if (left >= 86400) return `${Math.floor(left / 86400)}d`
  if (left >= 3600) return `${Math.floor(left / 3600)}h`
  return `${Math.floor(left / 60)}m`
}

// The mod runtime has no time zone database, so local time is UTC plus a configured offset.
function local(epochSec: number, offsetMin: number): Date {
  return new Date((epochSec + offsetMin * 60) * 1000)
}

export function clock(epochSec: number, offsetMin: number): string {
  return local(epochSec, offsetMin).toISOString().slice(11, 16)
}

const THREAD_FROM_MIN = 10 * 60 + 30

// Workdays (Mon-Fri) from 10:30 local: when the user wants the daily-thread draft in front of them.
export function isThreadTime(nowSec: number, offsetMin: number): boolean {
  const t = local(nowSec, offsetMin)
  const day = t.getUTCDay()
  const minutes = t.getUTCHours() * 60 + t.getUTCMinutes()
  return day >= 1 && day <= 5 && minutes >= THREAD_FROM_MIN
}

export function localDate(nowSec: number, offsetMin: number): string {
  return local(nowSec, offsetMin).toISOString().slice(0, 10)
}

export function offsetMinutes(value: string | undefined): number {
  const n = Number(value ?? '')
  return value !== undefined && value.trim() !== '' && Number.isInteger(n) ? n : 0
}

// A section fed by a script outside this skill (quota, daily thread): unset hides it, set but no file yet shows one
// neutral line. Neither is an error: the script may simply not be installed.
export function optionalSection(path: string | undefined, text: string | null): 'hidden' | 'waiting' | 'shown' {
  if (path === undefined) return 'hidden'
  return text === null ? 'waiting' : 'shown'
}

export type Section = { title: string; rows: Row[]; isAlarm: boolean }

// Empty sections were taking the top of the pane. Only sections with rows get a block; the empty ones share one line
// at the bottom, so what needs reading comes first.
export function arrange(sections: Section[]): { shown: Section[]; quiet: string[] } {
  return {
    shown: sections.filter(s => s.rows.length > 0),
    quiet: sections.filter(s => s.rows.length === 0).map(s => s.title),
  }
}
