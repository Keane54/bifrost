// Tests a row of the release table, releases.json, recorded from a tag's lock, which the
// generator's --record-release does. The cases make their repos with releases-repo.ts. Vitest runs
// this file as it is: pnpm exec vitest run protocol/test/releases-record.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { readLock } from '../src/lock.ts'
import { loadReleases, ReleaseError } from '../src/releases.ts'
import { run } from '../src/run.ts'
import {
  commit,
  git,
  noDocs,
  pinNotes,
  refusals,
  releasesRepo,
  repo,
  row180,
  row190,
  row1100,
  shipped,
  tableOf,
  withBase,
  writeTable,
} from './releases-repo.ts'

// The row comes from the tag's own lock, not the checkout's, which has moved on since, and lands
// in releases.json with everything made from it in the same run.
test('aRowIsRecordedFromATagsLock', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  const base = commit(root, 'notes 3 after the release')
  run(protocol, root, false, withBase(base))
  assert.equal(
    readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8')).capabilities.notes.revision,
    3,
  )

  const result = run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  assert.deepEqual(result.recorded, row180)
  assert.deepEqual(loadReleases(protocol).releases, [row180])
  // The Swift carries no rows, so a row only changes the catalogue and the table, with a snapshot
  // of the core and each capability the release is the first to ship.
  const written = result.written.map(path => path.split('/').at(-1)).sort()
  assert.deepEqual(written, [
    ...['1.json', '1.json', '1.json', '1.json', '2.json'],
    ...['catalogue.json', 'catalogue.ts', 'releases.json'],
  ])
  const catalogue = JSON.parse(
    readFileSync(
      join(root, 'modules', 'framework', 'src', 'client', 'generated', 'catalogue.json'),
      'utf8',
    ),
  )
  assert.deepEqual(catalogue.releases, [row180])
  assert.deepEqual(run(protocol, root, true, withBase(base)).stale, [])
  assert.deepEqual(refusals(protocol, root, withBase(base)), [])
})

test('aTagWithNoLockOrNoTagOrARowAlreadyThereRecordsNothing', () => {
  const { root, protocol, base } = repo()
  git(root, 'tag', 'v1.8.0')
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  const fails = (tag: string, message: string) =>
    assert.throws(
      () => run(protocol, root, false, { ...withBase(base), record: tag }),
      (error: unknown) => error instanceof ReleaseError && error.message === message,
    )
  fails('v1.7.0', "--record-release: v1.7.0 has no wire.lock.json, so there's no row to record")
  fails('v1.9.0', "--record-release: there's no tag v1.9.0 here, so fetch the tags first")
  fails('1.8.0', '--record-release: "1.8.0" isn\'t a release tag such as v1.8.0')
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
  run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  fails(
    'v1.8.0',
    "--record-release: releases.json already has 1.8.0, so there's nothing to " + 'record',
  )
})

// A release that was missed gets its row where it belongs, before, between or after the others,
// and nothing else in the table changes, the baseline included.
test('aMissedReleaseIsRecordedInItsPlace', () => {
  const { root, protocol } = releasesRepo()
  writeTable(protocol, tableOf(shipped, [row180, row1100]))
  const base = commit(root, 'rows for 1.8.0 and 1.10.0')
  const middle = run(protocol, root, false, { ...withBase(base), record: 'v1.9.0' })
  assert.deepEqual([middle.releaseRefusals, middle.recorded], [[], row190])
  assert.deepEqual(loadReleases(protocol), tableOf(shipped, [row180, row190, row1100]))

  // v1.9.0 ships what the baseline froze with at 1.10.0, so it can go in first.
  writeTable(protocol, tableOf(row1100.capabilities, [row1100]))
  const frozen = commit(root, 'only 1.10.0')
  const first = run(protocol, root, false, { ...withBase(frozen), record: 'v1.9.0' })
  assert.deepEqual(first.releaseRefusals, [])
  assert.deepEqual(loadReleases(protocol), tableOf(row1100.capabilities, [row190, row1100]))
})

// A record only adds the row its tag's lock gives, so a table with a row no tag backs, or one its
// tag disagrees with, stops it too. A release that was missed and comes before the row the
// baseline froze with, but doesn't match it, can't move the baseline either, so that needs a
// person.
test('aRecordNeverTakesAFabricatedOrMismatchedRow', () => {
  const { root, protocol } = releasesRepo()
  const record = (tag: string, options = noDocs) =>
    run(protocol, root, false, { ...options, record: tag })
  writeTable(protocol, tableOf(shipped, [row180, { ...row190, bifrost: '1.9.5' }]))
  assert.deepEqual(record('v1.9.0').releaseRefusals, [
    'releases.json: 1.9.5 has no tag v1.9.5 ' + 'here, so fetch the tags or take out its row',
  ])
  writeTable(protocol, tableOf(shipped, [row180, { ...row1100, capabilities: shipped }]))
  assert.deepEqual(record('v1.9.0').releaseRefusals, [
    'releases.json: 1.10.0 has notes at 2, ' +
      'but the lock at v1.10.0 has 3, so take out its row and run --record-release v1.10.0',
  ])

  writeTable(protocol, tableOf(row190.capabilities, [row190, row1100]))
  const frozen = commit(root, 'rows from 1.9.0')
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  const earlier = record('v1.8.0', withBase(frozen))
  assert.deepEqual(
    [earlier.releaseRefusals, earlier.written],
    [
      [
        'releases.json: the framework 1 baseline has notes at 3, but 1.8.0, the first release ' +
          'with the module host, has 2, and the baseline froze ' +
          'with 1.9.0, so look into it before changing either',
      ],
      [],
    ],
  )
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
})
