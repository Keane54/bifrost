// Tests the rules --check holds the release table, releases.json, to against the lock and the
// base. The cases make their repos with releases-repo.ts. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/releases-check.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import type { ReleaseRow } from '../src/releases.ts'
import { run } from '../src/run.ts'
import {
  commit,
  git,
  noDocs,
  pinNotes,
  refusals,
  repo,
  row180,
  shipped,
  tableOf,
  withBase,
  writeTable,
} from './releases-repo.ts'

// What the base's snapshots of the one release say when they've gone with its row.
const goneSnapshots = ['board/1', 'core/1', 'notes/2', 'slack/1', 'storage/1'].map(
  name => `released/${name}.json: is gone, so put it back as the base has it`,
)

// A row on the base is the release as it shipped, so changing or dropping it is refused against
// the base, with --check or without, and nothing is written. Without its tag here only the base
// can tell.
test('aChangedOrRemovedRowAgainstTheBaseIsRefused', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  const base = commit(root, 'record 1.8.0')
  git(root, 'tag', '-d', 'v1.8.0')

  // The row leaves storage out, and its snapshot goes with it.
  const { storage: _storage, ...fewer } = shipped
  writeTable(protocol, tableOf(fewer, [{ ...row180, capabilities: fewer }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the row for 1.8.0 changed, so put it back as the base has it',
    'releases.json: the framework 1 baseline changed after the first row froze it, so put back ' +
      "the base's",
    'released/storage/1.json: is gone, so put it back as the base has it',
  ])
  // The checkout's own table and snapshots can't vouch for themselves.
  assert.deepEqual(refusals(protocol, root, noDocs), [])

  writeTable(protocol, tableOf(shipped))
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the row for 1.8.0 is gone, so put it back as the base has it',
    ...goneSnapshots,
  ])
  const plain = run(protocol, root, false, withBase(base))
  assert.deepEqual([plain.releaseRefusals.length, plain.written], [6, []])
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
})

// A change that moves the protocol folder is still held to the rows the base has beside its lock.
test('aMovedProtocolFolderIsHeldToTheBasesRows', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  const base = commit(root, 'record 1.8.0')
  git(root, 'tag', '-d', 'v1.8.0')
  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  const moved = join(root, 'tools', 'protocol')
  writeTable(moved, tableOf(shipped))
  assert.deepEqual(
    refusals(moved, root, { ...withBase(base), baseLock: 'modules/protocol/wire.lock.json' }),
    [
      'releases.json: the row for 1.8.0 is gone, so put it back as the base has it',
      ...goneSnapshots,
    ],
  )
})

// The baseline is what the first release with the module host ships, so it can change while
// there's no row, has to match the first row, and is frozen once the base has one.
test('theBaselineRisesBeforeTheFirstRowAndIsFrozenAfterIt', () => {
  const lower = { ...shipped, notes: 1 }
  const { root, protocol, base } = repo(tableOf(lower))
  writeTable(protocol, tableOf(shipped))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [])
  // A first row that ships more than the baseline is refused, even in the change that records it.
  writeTable(protocol, tableOf(lower))
  git(root, 'tag', 'v1.8.0')
  const record = run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  assert.deepEqual(
    [record.releaseRefusals, record.written],
    [
      [
        'releases.json: the framework 1 baseline has notes at 1, but 1.8.0, the first release ' +
          "with the module host, has 2, so set the baseline to 1.8.0's",
      ],
      [],
    ],
  )

  writeTable(protocol, tableOf(shipped))
  assert.deepEqual(
    run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' }).releaseRefusals,
    [],
  )
  const recorded = commit(root, 'raise the baseline and record 1.8.0')
  writeTable(protocol, tableOf(lower, [row180]))
  assert.deepEqual(refusals(protocol, root, withBase(recorded)), [
    'releases.json: the framework 1 baseline changed after the first row froze it, so put back ' +
      "the base's",
  ])
})

// Before the first row the baseline can go down as well as up, so a baseline raised with the lock
// after the first release was cut can still come back down to it when its row is recorded.
test('theBaselineCanGoDownBeforeTheFirstRow', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  writeTable(protocol, tableOf({ ...shipped, notes: 3 }))
  run(protocol, root, false, noDocs)
  const raised = commit(root, 'notes 3, with the baseline raised to it')
  writeTable(protocol, tableOf(shipped))
  // Moving the baseline is moving what every host is said to have, so it goes in with the record
  // of any release that's out rather than before it.
  assert.deepEqual(refusals(protocol, root, withBase(raised)), [
    'v1.8.0 has the module host and no row in modules/protocol/releases.json, so the record ' +
      'would leave it out. Run node modules/protocol/generate.ts --record-release v1.8.0 and ' +
      'merge that first.',
  ])
  const recorded = run(protocol, root, false, { ...withBase(raised), record: 'v1.8.0' })
  assert.deepEqual([recorded.releaseRefusals, recorded.recorded], [[], row180])
})

// A revision above the lock is refused, in the baseline or in a row, each with what to do. The
// cases share one repo and each writes its own table.
describe('aRevisionAboveTheLockIsRefused', () => {
  let made: ReturnType<typeof repo> | undefined
  const above = { ...shipped, slack: 2 }
  test.each([
    {
      name: 'a baseline with notes above the lock and a capability it lacks',
      table: tableOf({ ...shipped, notes: 3, github: 1 }),
      refused: [
        "releases.json: the framework 1 baseline has notes at 3, above the lock's 2, so lower " +
          'it to 2',
        "releases.json: the framework 1 baseline has github, which the lock doesn't have, so " +
          'take it out',
      ],
    },
    {
      name: 'a baseline and a row with slack above the lock, and the row with the core too',
      table: tableOf(above, [{ bifrost: '1.8.0', core: 2, capabilities: above }]),
      refused: [
        "releases.json: the framework 1 baseline has slack at 2, above the lock's 1, so lower " +
          'it to 1',
        "releases.json: 1.8.0 has core at 2, above the lock's 1, so take out its row and run " +
          '--record-release v1.8.0',
        "releases.json: 1.8.0 has slack at 2, above the lock's 1, so take out its row and run " +
          '--record-release v1.8.0',
        'releases.json: 1.8.0 has no tag v1.8.0 here, so fetch the tags or take out its row',
        "released/core/2.json: isn't there, though 1.8.0 shipped core 2, so put it back, or take " +
          "out 1.8.0's row and run --record-release v1.8.0",
        "released/slack/2.json: isn't there, though 1.8.0 shipped slack 2, so put it back, or " +
          "take out 1.8.0's row and run --record-release v1.8.0",
      ],
    },
  ])('$name', ({ table, refused }) => {
    made ??= repo()
    const { root, protocol, base } = made
    writeTable(protocol, table)
    assert.deepEqual(refusals(protocol, root, withBase(base)), refused)
  })
})

// Versions compare by number, so 1.10.0 comes after 1.9.0, and a release has one row. The cases
// share one repo and each writes its own table.
describe('rowsOutOfReleaseOrderAreRefused', () => {
  let made: ReturnType<typeof repo> | undefined
  const rowOf = (bifrost: string): ReleaseRow => ({ ...row180, bifrost })
  test.each([
    {
      name: '1.10.0 before 1.9.0',
      rows: [rowOf('1.10.0'), rowOf('1.9.0')],
      refused: ['releases.json: 1.9.0 comes after 1.10.0, so put the rows in release order'],
    },
    {
      name: 'two rows for 1.9.0',
      rows: [rowOf('1.9.0'), rowOf('1.9.0')],
      refused: ['releases.json: 1.9.0 has two rows, so take one out'],
    },
    { name: '1.9.0 before 1.10.0', rows: [rowOf('1.9.0'), rowOf('1.10.0')], refused: [] },
  ])('$name', ({ rows, refused }) => {
    if (made === undefined) {
      made = repo()
      git(made.root, 'tag', 'v1.9.0')
      git(made.root, 'tag', 'v1.10.0')
    }
    const { root, protocol, base } = made
    writeTable(protocol, tableOf(shipped, rows))
    assert.deepEqual(refusals(protocol, root, withBase(base)), refused)
  })
})

// Where a row's tag is here, the row has to be what that tag's lock says, and a tag from before
// the lock needs no row at all. The cases share one repo with v1.8.0 tagged.
describe('aRowHasToMatchItsTagsLockWhereTheTagIsHere', () => {
  let made: ReturnType<typeof repo> | undefined
  const lower = { ...shipped, notes: 1 }
  test.each([
    {
      name: "a row for 1.8.0 with notes at 1, where v1.8.0's lock has 2",
      table: tableOf(lower, [{ ...row180, capabilities: lower }]),
      refused: [
        'releases.json: 1.8.0 has notes at 1, but the lock at v1.8.0 has 2, so take out its row ' +
          'and run --record-release v1.8.0',
        "released/notes/1.json: isn't there, though 1.8.0 shipped notes 1, so put it back, or " +
          "take out 1.8.0's row and run --record-release v1.8.0",
      ],
    },
    {
      name: 'a row for 1.7.0, whose tag has no lock',
      table: tableOf(shipped, [{ ...row180, bifrost: '1.7.0' }, row180]),
      refused: ["releases.json: v1.7.0 has no wire.lock.json, so take out 1.7.0's row"],
    },
  ])('$name', ({ table, refused }) => {
    if (made === undefined) {
      made = repo()
      git(made.root, 'tag', 'v1.8.0')
    }
    const { root, protocol, base } = made
    writeTable(protocol, table)
    assert.deepEqual(refusals(protocol, root, withBase(base)), refused)
  })
})
