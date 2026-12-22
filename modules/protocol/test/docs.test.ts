// Tests the docs tables the generator writes into docs/behaviour/modules.md: that the real specs
// give the tables the doc had by hand, that something that came after its capability's first
// revision says so, as the lock's history has it, that the doc's own text outside the markers comes
// back as it was, and that the docs keys never move the wire lock. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/docs.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, test } from 'vitest'

import { loadSpecs } from '../src/check.ts'
import type { TableName } from '../src/emit-docs.ts'
import { closeMarker, docsPath, docsTables, limitText, openMarker } from '../src/emit-docs.ts'
import type { Lock } from '../src/lock.ts'
import { lockText, readLock } from '../src/lock.ts'
import { OutputError, outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import { loadReleases } from '../src/releases.ts'
import { run } from '../src/run.ts'
import type { Spec } from '../src/spec.ts'

const protocol = join(import.meta.dirname, '..')
const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-docs-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const names: TableName[] = ['calls', 'refusals', 'call-caps', 'releases']
// The tables the specs make, which the release table doesn't touch.
const specTables: TableName[] = ['calls', 'refusals', 'call-caps']

const lockIn = (folder: string): Lock =>
  readLock(readFileSync(join(folder, 'wire.lock.json'), 'utf8'))
// The fixture's lock, which has notes at 2, and its release table.
const goodLock = lockIn(good)
const goodReleases = loadReleases(good)

// The tables as modules.md had them by hand before the generator wrote them, apart from
// not-available-yet's row, which now says a hook reports it too.
const todaysCalls = [
  '| Call | Needs | Args (only these keys) | Answer |',
  '| --- | --- | --- | --- |',
  '| `storage.get` | nothing | `key` | The value, or `null` |',
  '| `storage.set` | nothing | `key`, `value` (`null` removes) | `null` |',
  '| `notify` | `notify` | `title`, optional `body` | `null`, also when Notifications are off ' +
    'in Settings |',
  '| `sessions.list` | `read-sessions` | none | Rows of `branch`, `folder`, `name`, `state` |',
  '| `usage.get` | `read-usage` | none | `fiveHour`, `sevenDay`, `source`, `updatedAt`, or ' +
    '`null` |',
  '| `serviceStatus.get` | `read-service-status` | none | A row for each service, with its ' +
    'incidents |',
  '| `llm.job` | `llm-jobs` | `prompt`, optional `input`, optional `json` | `{text}`, or ' +
    '`{json}` for a JSON job |',
  '| `discuss.request` | `discuss` | `title`, optional `cards` | `null` at once |',
  '| `slack.channels` | `slack-read` | none | `[{id, name}]`, the chosen channels Slack still ' +
    'has, in the order you chose them |',
  '| `slack.history` | `slack-read`, the channel chosen | `channel`, optional `limit` | ' +
    '`{messages, fetchedAt, pending}`, newest first |',
  '| `slack.thread` | `slack-read`, the channel chosen | `channel`, `ts` | `{messages, ' +
    'fetchedAt, pending}`, the parent then its replies |',
  '| `slack.user` | `slack-read` | `id` | `{id, name}`, or `null` |',
]

const todaysRefusals = [
  '| Code | Message |',
  '| --- | --- |',
  '| `module-off` | This module has been turned off or removed. |',
  "| `not-allowed` | This module doesn't have the permission this call needs. |",
  "| `unknown-call` | Bifrost doesn't know this call. |",
  "| `bad-input` | This call's args aren't in the shape it needs. |",
  '| `too-fast` | This module is making calls too quickly, so wait a moment and try again. |',
  "| `storage-full` | This module's storage can't go over 1 MB. |",
  "| `call-failed` | Bifrost couldn't finish this call, so try again later. |",
  '| `job-cap-reached` | This module has used all its module jobs for today. |',
  '| `job-cancelled` | This module job was cancelled before it finished. |',
  '| `job-timed-out` | This module job took longer than 2 minutes, so Bifrost stopped it. |',
  "| `job-failed` | This module job didn't give an answer. |",
  "| `job-not-json` | This module job's answer wasn't one JSON value. |",
  "| `discuss-open` | Bifrost is already showing a request, so wait until it's closed. |",
  '| `discuss-too-soon` | Wait a moment before you ask again. |',
  '| `no-sample-data` | sample-data.json has no answer for this call. |',
  "| `slack-not-connected` | Slack isn't connected, so ask the user to connect it in Settings " +
    '> Modules. |',
  "| `channel-not-chosen` | The user hasn't chosen this channel for this module. |",
  "| `channel-not-readable` | Bifrost can't read this channel, as it's gone or Slack doesn't say " +
    "it's public. (since slack 4) |",
  '| `not-available-yet` | If Bifrost lacks the call, the hook reports this error without ' +
    'sending a request. |',
]

// The call rows of the Caps table, which had the host's rows around them.
const todaysCallCaps = [
  '| Calls per module | A bucket of 100 that refills at 100 a second, refused with `too-fast` ' +
    'past it |',
  '| Storage sets per module | A bucket of 10 that refills at 10 a second |',
  '| Notifications per module | A bucket of 10, with one back every 6 s |',
  '| Storage | 1 MiB of encoded values, keys of 1 to 64 characters, a write waits 1 s for each ' +
    '64 KiB, up to 16 s |',
  '| A notification | A title of 1 to 80 units on one line, a body of up to 300 with LF allowed ' +
    '|',
  "| A module job | A prompt of 1 to 8,000 units that isn't blank, an input of up to 24,000 |",
  '| Module jobs | 50 a day unless set (1 to 500), 1 at a time for each module and 2 in all, 10 ' +
    'min to wait and 2 min to run, 1 MiB of output |',
  '| A Discuss request | A title of 1 to 80 units, up to 8 cards of a label up to 40 and a text ' +
    'of 1 to 4,000, one open at a time, 5 s after a cancel, doubled for each cancel in a row up ' +
    'to 5 min |',
  '| Discuss session ids remembered | The newest 1,000, two for each start |',
]

// The row of a table whose first cell is first, which has to be there.
function row(rows: string[], first: string): string {
  const found = rows.find(line => line.startsWith(`| ${first} |`))
  assert.ok(found !== undefined, `there's no row for ${first}`)
  return found
}

// The rows of a table that today's has too, by their first cell, without the args that came later,
// so a new call, code, cap or arg isn't a difference and anything else is.
function known(rows: string[], today: string[]): string[] {
  const first = (line: string) => line.split(' | ')[0]
  const names = new Set(today.map(first))
  const laterArg = /,? optional `\w+` \(since [\w-]+ \d+\)/g
  return rows.filter(line => names.has(first(line))).map(line => line.replace(laterArg, ''))
}

test('theTablesMatchTodaysText', () => {
  const specs = loadSpecs(protocol)
  const tables = docsTables(specs, lockIn(protocol), loadReleases(protocol))
  assert.deepEqual(known(tables.calls, todaysCalls), todaysCalls)

  // The rows follow refusalOrder, as CallRefusal does, so not-available-yet comes before
  // no-sample-data rather than last, and bifrost-job-cap-reached came with jobs 2.
  const code = (name: string) => row(todaysRefusals, `\`${name}\``)
  const refusals = todaysRefusals.filter(line => line !== code('not-available-yet'))
  refusals.splice(refusals.indexOf(code('no-sample-data')), 0, code('not-available-yet'))
  refusals.splice(
    refusals.indexOf(code('job-cap-reached')) + 1,
    0,
    '| `bifrost-job-cap-reached` | Daily module job cap reached. (since jobs 2) |',
  )
  assert.deepEqual(known(tables.refusals, refusals), refusals)

  // The call rows left the Caps table for one of their own, with core.json's first and then each
  // spec's together, and the cap for all modules came with jobs 2.
  const cap = (name: string) => row(todaysCallCaps, name)
  const caps = [
    '| Cap | Value |',
    '| --- | --- |',
    cap('Calls per module'),
    cap('Storage sets per module'),
    cap('Storage'),
    cap('Notifications per module'),
    cap('A notification'),
    cap('A module job'),
    cap('Module jobs'),
    '| Module jobs for all modules | 200 a day unless set (1 to 1,000, since jobs 2) |',
    cap('A Discuss request'),
    cap('Discuss session ids remembered'),
  ]
  assert.deepEqual(known(tables['call-caps'], caps), caps)

  // The release table has a column for the core and each capability, and the framework 1
  // baseline first, at what the first release with the module host ships, where a capability that
  // came later has a dash.
  const shipped = {
    storage: 1,
    notify: 1,
    'bifrost-data': 2,
    jobs: 3,
    discuss: 1,
    slack: 4,
    links: 1,
    ui: 1,
  }
  const baseline = new Map<string, number>(Object.entries(shipped))
  const columns = specs.specs.map(spec => spec.capability)
  assert.deepEqual(new Set([...columns, ...baseline.keys()]), new Set(columns))
  const line = (cells: unknown[]) => `| ${cells.join(' | ')} |`
  assert.deepEqual(tables.releases.slice(0, 3), [
    line(['Bifrost', 'core', ...columns]),
    line(['---', '---', ...columns.map(() => '---')]),
    line(['Framework 1 baseline', '-', ...columns.map(name => baseline.get(name) ?? '-')]),
  ])
})

test('aRowAddedAfterRevision1SaysSince', () => {
  // notes is at revision 2 in the fixture's lock, and its note-locked code, its list call and a
  // cap whose limits all came with revision 2 say so, while nothing from revision 1 does. The
  // list call's limit came with the call, so its Args cell doesn't say it again.
  const tables = docsTables(loadSpecs(good), goodLock, goodReleases)
  assert.equal(
    row(tables.refusals, '`note-locked`'),
    "| `note-locked` | This note is locked, so it can't change. (since notes 2) |",
  )
  assert.equal(
    row(tables.calls, '`notes.list`'),
    '| `notes.list` | `notes-read` | optional `limit` | The notes, newest first (since notes 2) |',
  )
  assert.equal(
    row(tables['call-caps'], 'A notes list'),
    '| A notes list | 1 to 50 notes, and 30 when limit is left out (since notes 2) |',
  )
  const added = ['| `note-locked` |', '| `notes.list` |', '| A notes list |']
  for (const line of names.flatMap(name => tables[name])) {
    if (!added.some(start => line.startsWith(start))) assert.doesNotMatch(line, /\(since /)
  }

  // An arg added to an old call comes with the next revision, which the Args cell says, and a cap
  // that also names a limit from revision 1 doesn't say when, as it was there before.
  const specs = loadSpecs(good)
  const notes = specs.specs.find(spec => spec.capability === 'notes') as Spec
  notes.calls['notes.write'].args.pinned = { type: 'bool', default: false }
  notes.caps = [['A notes list', '{noteList} notes, and {noteRows} rows in all']]
  const changed = docsTables(specs, planLock(goodLock, specs, nothingReleased).lock, goodReleases)
  assert.equal(
    row(changed.calls, '`notes.write`'),
    '| `notes.write` | `notes-read` | `title`, optional `body`, optional `cards`, optional ' +
      '`parent`, optional `topic`, optional `pinned` (since notes 3) | `null` |',
  )
  assert.equal(
    row(changed['call-caps'], 'A notes list'),
    '| A notes list | 1 to 50 notes, and 200 rows in all |',
  )

  // A value that ends in brackets takes the since inside them rather than a second pair.
  notes.caps = [['A notes list', '{noteListDefault} notes unless asked ({noteList})']]
  assert.equal(
    row(docsTables(specs, goodLock, goodReleases)['call-caps'], 'A notes list'),
    '| A notes list | 30 notes unless asked (1 to 50, since notes 2) |',
  )
})

// A repo folder of its own with the good fixture, and its lock, as its protocol package.
function repo(): { root: string; protocol: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  return { root, protocol }
}

test('textOutsideTheMarkersIsLeftAlone', () => {
  const { root, protocol } = repo()
  // Text by hand around and between the tables, with what the generator would refuse in its own
  // output: a character outside ASCII, a long line and a table it doesn't own.
  const parts = [
    `# Modules\n\nBy hand, with an ellipsis (\u2026) and a line that's ${'long '.repeat(30)}\n\n`,
    '\n\nText between two tables.\n\n',
    '\n\n| Cap | Value |\n| --- | --- |\n| A row by hand | 1 |\n\n',
    '\n\nText after the caps.\n\n',
    '\n\nThe end, with no line feed after it',
  ]
  const stale = ['| stale | row |', '', 'more\n\n\nlines', '| an old release |']
  const doc = (inside: (name: TableName, place: number) => string) =>
    parts[0] +
    names
      .map(
        (name, place) =>
          `${openMarker(name)}\n${inside(name, place)}\n${closeMarker(name)}${parts[place + 1]}`,
      )
      .join('')
  const path = join(root, docsPath)
  mkdirSync(join(path, '..'), { recursive: true })
  writeFileSync(
    path,
    doc((_, place) => stale[place]),
  )
  const before = readFileSync(path, 'utf8')

  assert.ok(run(protocol, root, true).stale.includes(docsPath))
  assert.equal(readFileSync(path, 'utf8'), before)

  assert.ok(run(protocol, root, false).written.includes(docsPath))
  const tables = docsTables(loadSpecs(good), goodLock, goodReleases)
  assert.equal(
    readFileSync(path, 'utf8'),
    doc(name => `\n${tables[name].join('\n')}\n`),
  )
  assert.deepEqual(run(protocol, root, true).stale, [])
})

test('docsKeysDontTouchTheLock', () => {
  const specs = loadSpecs(good)
  const changed = structuredClone(specs)
  for (const refusal of Object.values(changed.core.refusals)) refusal.table = 'Another text.'
  changed.core.caps = [['Another cap', 'Another value']]
  for (const spec of changed.specs) {
    for (const call of Object.values(spec.calls)) {
      call.table = { answer: 'Another answer', args: ['Other', 'args'] }
    }
    for (const refusal of Object.values(spec.refusals)) refusal.table = ['Another', 'text.']
    spec.caps = [[`A ${spec.capability} cap`, '{callBurst} of them']]
  }
  for (const name of specTables) {
    assert.notDeepEqual(
      docsTables(changed, goodLock, goodReleases)[name],
      docsTables(specs, goodLock, goodReleases)[name],
    )
  }
  const plan = planLock(goodLock, changed, nothingReleased)
  assert.deepEqual(plan.breaches, [])
  assert.equal(lockText(plan.lock), lockText(goodLock))
})

// Each marker on a line of its own, with nothing between them yet.
const markers = names.map(name => `${openMarker(name)}\n${closeMarker(name)}`).join('\n\n')

test('aMarkerThatsMissingTwiceBackwardsOrOverlappingIsAnError', () => {
  const specs = loadSpecs(good)
  assert.ok(outputs(specs, goodLock, goodReleases, nothingReleased, markers).has(docsPath))
  const broken: [TableName, string][] = [
    ['refusals', markers.replace(`${openMarker('refusals')}\n`, '')],
    ['calls', `${markers}\n${openMarker('calls')}\n`],
    [
      'call-caps',
      markers.replace(
        `${openMarker('call-caps')}\n${closeMarker('call-caps')}`,
        `${closeMarker('call-caps')}\n${openMarker('call-caps')}`,
      ),
    ],
    ['calls', markers.replace(openMarker('calls'), ` ${openMarker('calls')}`)],
  ]
  for (const [name, doc] of broken) {
    const message =
      `${docsPath}: needs one line "${openMarker(name)}" and one ` +
      `"${closeMarker(name)}" after it, for the table the generator writes there`
    assert.throws(
      () => outputs(specs, goodLock, goodReleases, nothingReleased, doc),
      (error: unknown) => error instanceof OutputError && error.message === message,
    )
  }

  // A pair inside another table's pair, or crossing it, has each marker there once and in order,
  // but filling the outer table would take the inner markers out and leave nowhere to put the
  // next table, so it's refused at the first stray marker line, before anything is filled,
  // whether that line opens another table or closes one.
  const pair = (name: TableName) => `${openMarker(name)}\n${closeMarker(name)}`
  const overlapping: [TableName, number, string, string][] = [
    [
      'calls',
      2,
      openMarker('refusals'),
      `${openMarker('calls')}\n${pair('refusals')}\n${closeMarker('calls')}\n\n` +
        pair('call-caps'),
    ],
    [
      'refusals',
      5,
      openMarker('call-caps'),
      `${pair('calls')}\n\n${openMarker('refusals')}\n${openMarker('call-caps')}\n` +
        `${closeMarker('refusals')}\n${closeMarker('call-caps')}`,
    ],
    [
      'calls',
      3,
      closeMarker('refusals'),
      `${openMarker('refusals')}\n${openMarker('calls')}\n${closeMarker('refusals')}\n` +
        `${closeMarker('calls')}\n\n${pair('call-caps')}`,
    ],
  ]
  for (const [name, line, stray, doc] of overlapping) {
    const message =
      `${docsPath}:${line}: "${stray}" is between the ${name} table's markers, ` +
      'so filling that table would take it out: give each table its own pair, outside the others'
    assert.throws(
      () => outputs(specs, goodLock, goodReleases, nothingReleased, doc),
      (error: unknown) => error instanceof OutputError && error.message === message,
    )
  }
})

test('aCharacterOutsideASCIIInATableIsAnError', () => {
  // A refusal's message the checker would refuse, which a spec loaded without it can still give.
  // The line is the refusals table's opening marker in the doc on disk, which the calls table
  // filled above it doesn't move.
  const specs = loadSpecs(good)
  const line = markers.split('\n').indexOf(openMarker('refusals')) + 1
  assert.equal(line, 4)
  specs.core.refusals['module-off'].message = 'This module has been turned off\u2026'
  assert.throws(
    () => outputs(specs, goodLock, goodReleases, nothingReleased, markers),
    (error: unknown) =>
      error instanceof OutputError &&
      error.message ===
        `${docsPath}:${line}: the refusals table ` +
          "after this marker would get a row holding a character outside ASCII, which the spec's " +
          'text needs to say in plain ASCII: | `module-off` ' +
          '| This module has been turned off\\u2026 |',
  )
})

test('aRealRunNeedsModulesMd', () => {
  // A repo with no modules.md fails, with --check or without, and writes nothing, so deleting or
  // moving the doc can't leave its tables unchecked. Only a run that says the repo has none, as a
  // test's own repo does, goes on without it.
  const { root, protocol } = repo()
  const message =
    `${docsPath}: isn't there, so put it back, as the generator writes its ` + 'tables into it'
  for (const check of [true, false]) {
    assert.throws(
      () => run(protocol, root, check),
      (error: unknown) => error instanceof OutputError && error.message === message,
    )
  }
  assert.deepEqual(readdirSync(root), ['modules'])
  const result = run(protocol, root, false, { noDocs: true })
  assert.deepEqual(result.breaches, [])
  assert.ok(result.written.length > 0)
  assert.ok(!result.written.includes(docsPath))
  assert.deepEqual(run(protocol, root, true, { noDocs: true }).stale, [])
})

test('aLimitIsWrittenAsTheDocsWriteIt', () => {
  const cases: [Parameters<typeof limitText>[0], string][] = [
    [{ seconds: 6, time: 'wait' }, '6 s'],
    [{ seconds: 59, time: 'wait' }, '59 s'],
    [{ seconds: 60, time: 'wait' }, '1 min'],
    [{ seconds: 90, time: 'wait' }, '90 s'],
    [{ seconds: 600, time: 'allowed' }, '10 min'],
    [{ value: 65536, unit: 'bytes' }, '64 KiB'],
    [{ value: 1048576, unit: 'bytes' }, '1 MiB'],
    [{ value: 1536, unit: 'bytes' }, '1,536 bytes'],
    [{ value: 8000 }, '8,000'],
    [{ value: 30 }, '30'],
    [{ range: [1, 1000] }, '1 to 1,000'],
    [{ range: [1024, 2048], unit: 'bytes' }, '1 KiB to 2 KiB'],
  ]
  for (const [limit, text] of cases) assert.equal(limitText(limit), text, JSON.stringify(limit))
})
