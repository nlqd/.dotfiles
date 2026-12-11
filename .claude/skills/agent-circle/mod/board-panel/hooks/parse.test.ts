import { expect, test } from 'claude-code/testing'

import { arrange, dueItems, expectations, isThreadTime, localDate, offsetMinutes, optionalSection, quota, userItems } from './parse'

const PLUS7 = 7 * 60

test('only needs_user items are the user asks', () => {
  const jsonl = [
    '{"id":"A1","state":"needs_user","text":"pick one"}',
    '{"id":"A2","state":"executing","text":"working"}',
    '',
  ].join('\n')
  expect(userItems(jsonl, 'you').map(r => r.id)).toEqual(['A1'])
})

test('the user rows carry the configured name', () => {
  const jsonl = '{"id":"A1","state":"needs_user","text":"pick one"}'
  expect(userItems(jsonl, 'pat').map(r => r.who)).toEqual(['pat'])
})

test('an answer waiting for the user ack shows after the picks, marked ack:', () => {
  const jsonl = [
    '{"id":"A3","state":"needs_ack","text":"Re 21:32 \'what is X\': Y"}',
    '{"id":"A1","state":"needs_user","text":"pick one"}',
    '{"id":"A4","state":"done","text":"acked"}',
  ].join('\n')
  expect(userItems(jsonl, 'you').map(r => `${r.id} ${r.text}`)).toEqual(['A1 pick one', "A3 ack: Re 21:32 'what is X': Y"])
})

test('a past-due open expectation is overdue, a done one is not shown', () => {
  const tsv = [
    'id\tworker\tdue_epoch\twhat\tstate',
    'E1\tw1\t100\treport\topen',
    'E2\tw2\t100\tread\tdone',
    'E3\tw3\t900\tproof\topen',
  ].join('\n')
  const { overdue, upcoming } = expectations(tsv, 500, 0)
  expect([overdue.map(r => r.id), upcoming.map(r => r.id)]).toEqual([['E1'], ['E3']])
})

test('a mailed expectation stays overdue until closed', () => {
  const tsv = 'id\tworker\tdue_epoch\twhat\tstate\nE1\tw1\t100\treport\tmailed'
  expect(expectations(tsv, 500, 0).overdue.map(r => r.id)).toEqual(['E1'])
})

test('an expectation due time reads in the configured offset', () => {
  const tsv = `id\tworker\tdue_epoch\twhat\tstate\nE1\tw1\t${Date.UTC(2026, 9, 16, 3, 0) / 1000}\treport\topen`
  expect(expectations(tsv, 0, PLUS7).upcoming.map(r => r.text)).toEqual(['10:00 report'])
})

test('board due rows keep id and owner', () => {
  const out = 'A9\tverifying\tw1\tchecked 2026-10-16T15:20\twater the plants\n'
  expect(dueItems(out)).toEqual([{ id: 'A9', who: 'w1', text: 'verifying: water the plants' }])
})

test('quota shows 7d left and 5h used, and a 429 marks the account blocked', () => {
  const tsv = 'acct-a\t53\t1792486800\t100\t1792158600\t429\nacct-b\t89\t1792292400\t5\t1792158000\t200\n'
  expect(quota(tsv, 1792147000).map(q => [q.acct, q.left7d, q.used5h, q.isBlocked])).toEqual([
    ['acct-a', 47, 100, true],
    ['acct-b', 11, 5, false],
  ])
})

test('quota reset times read like the status line: d, h or m to go', () => {
  const tsv = 'acct-b\t89\t1792292400\t5\t1792158000\t200'
  expect(quota(tsv, 1792147000).map(q => [q.reset7d, q.reset5h])).toEqual([['1d', '3h']])
})

test('done items are left out of the due list', () => {
  const out = 'A1\tdone\tw1\tchecked x\tshipped\nA2\tblocked\tw1\tchecked x\twaiting\n'
  expect(dueItems(out).map(r => r.id)).toEqual(['A2'])
})

test('thread draft shows on a workday from 10:30 local only', () => {
  // 2026-10-16 is a Friday. 10:29 and 10:30 at UTC+7, then Saturday 2026-10-17 11:00.
  const fri1029 = Date.UTC(2026, 9, 16, 3, 29) / 1000
  const fri1030 = Date.UTC(2026, 9, 16, 3, 30) / 1000
  const sat1100 = Date.UTC(2026, 9, 17, 4, 0) / 1000
  expect([isThreadTime(fri1029, PLUS7), isThreadTime(fri1030, PLUS7), isThreadTime(sat1100, PLUS7)]).toEqual([false, true, false])
})

test('the draft file is named by the local date, not UTC', () => {
  expect(localDate(Date.UTC(2026, 9, 16, 18, 0) / 1000, PLUS7)).toBe('2026-10-17')
})

test('an unset or malformed offset means UTC', () => {
  expect([offsetMinutes(undefined), offsetMinutes(''), offsetMinutes('x'), offsetMinutes('-300')]).toEqual([0, 0, 0, -300])
})

test('sections with rows keep their order, empty ones fold into the quiet list', () => {
  const row = { id: 'A1', who: 'lead', text: 'x' }
  const { shown, quiet } = arrange([
    { title: 'Needs you', rows: [row], isAlarm: true },
    { title: 'Overdue results', rows: [], isAlarm: true },
    { title: 'Due next', rows: [], isAlarm: false },
    { title: 'Stale, coordinator to check', rows: [row], isAlarm: false },
  ])
  expect({ shown: shown.map(s => s.title), quiet }).toEqual({
    shown: ['Needs you', 'Stale, coordinator to check'],
    quiet: ['Overdue results', 'Due next'],
  })
})

test('an optional section with no path configured is hidden', () => {
  expect(optionalSection(undefined, null)).toBe('hidden')
})

test('an optional section whose script has not written its file yet shows the waiting line', () => {
  expect(optionalSection('/state/quota.tsv', null)).toBe('waiting')
})

test('an optional section with its file shows', () => {
  expect(optionalSection('/state/quota.tsv', '')).toBe('shown')
})
