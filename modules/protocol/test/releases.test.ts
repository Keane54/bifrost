// Tests the release table, releases.json: a row recorded from a tag's lock, the rules --check holds
// the table to against the lock and the base, and the Release workflow's check that every release
// with the module host has its row. Each case makes a git repo of its own with the good fixture as
// its protocol package and tags of its own, as base.test.ts does, so no tag is ever made in the
// real repo. Node runs this file as it is: node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'

import { loadSpecs, SpecError } from '../src/check.ts'
import { docsTables } from '../src/emit-docs.ts'
import { readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import {
  loadReleases, readReleases, releaseCheck, ReleaseError, releasesText,
} from '../src/releases.ts'
import type { ReleaseRow, Releases } from '../src/releases.ts'
import { run } from '../src/run.ts'
import type { RunOptions } from '../src/run.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-releases-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

const noDocs: RunOptions = { noDocs: true }
const withBase = (base: string): RunOptions => ({ ...noDocs, base })

// The test's git, with no config but the repo's own and none of the GIT_ variables it was started
// with, so nothing of the user's reaches the test's repo.
const gitEnv = {
  ...Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_'))),
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_AUTHOR_NAME: 'Test',
  GIT_AUTHOR_EMAIL: 'test@example.invalid',
  GIT_COMMITTER_NAME: 'Test',
  GIT_COMMITTER_EMAIL: 'test@example.invalid',
}

function git(root: string, ...args: string[]): string {
  return execFileSync('git', args, { cwd: root, env: gitEnv, encoding: 'utf8' }).trim()
}

function commit(root: string, message: string): string {
  git(root, 'add', '-A')
  git(root, 'commit', '-q', '--no-verify', '-m', message)
  return git(root, 'rev-parse', 'HEAD')
}

// The fixture's lock, which has the core at 1 and notes at 2, as a row would record it, and the
// rows of two later releases with notes at 3.
const shipped = { storage: 1, notes: 2, slack: 1, board: 1 }
const row180: ReleaseRow = { bifrost: '1.8.0', core: 1, capabilities: shipped }
const row190: ReleaseRow = { bifrost: '1.9.0', core: 1, capabilities: { ...shipped, notes: 3 } }
const row1100: ReleaseRow = { ...row190, bifrost: '1.10.0' }

// A table with the baseline given and no rows.
const tableOf = (baseline: Record<string, number>, releases: ReleaseRow[] = []): Releases =>
  ({ baselines: { 1: baseline }, releases })

const writeTable = (protocol: string, table: Releases) =>
  writeFileSync(join(protocol, 'releases.json'), releasesText(table))

// A repo whose first commit is from before the lock, tagged v1.7.0, and whose second adds the
// good fixture as its protocol package with the table given, generated.
function repo(table = tableOf(shipped)): { root: string; protocol: string; base: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  git(root, 'init', '-q', '-b', 'main')
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  commit(root, 'before the lock')
  git(root, 'tag', 'v1.7.0')
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeTable(protocol, table)
  const made = run(protocol, root, false, noDocs)
  assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
  return { root, protocol, base: commit(root, 'the protocol with its lock') }
}

// Gives notes.write another optional arg, which takes notes to 3 against a base with it at 2.
function pinNotes(protocol: string) {
  const path = join(protocol, 'capabilities', 'notes.json')
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  spec.calls['notes.write'].args.pinned = { type: 'bool', default: false }
  spec.calls['notes.write'].client = spec.calls['notes.write'].client.replace(' })', ', pinned })')
  writeFileSync(path, JSON.stringify(spec, null, 2).replace(/[^\x00-\x7f]/g, char =>
    `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`))
}

// The repo above with three releases that bundle the module host: v1.8.0 with the fixture's
// lock, then v1.9.0 with notes at 3 and v1.10.0 after it with the same lock. Its table has no
// rows.
function releasesRepo(): { root: string; protocol: string } {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  run(protocol, root, false, noDocs)
  commit(root, 'notes 3')
  git(root, 'tag', 'v1.9.0')
  writeFileSync(join(root, 'README.md'), 'After 1.9.0.\n')
  commit(root, 'after 1.9.0')
  git(root, 'tag', 'v1.10.0')
  return { root, protocol }
}

// A commit on top of v1.7.0 whose tree is only a wire.lock.json with no protocol folder around
// it, made without touching the checkout.
function strayLock(root: string): string {
  const tree = (line: string) =>
    execFileSync('git', ['mktree'], { cwd: root, env: gitEnv, encoding: 'utf8', input: line })
      .trim()
  const blob = git(root, 'hash-object', '-w', join(good, 'wire.lock.json'))
  const folder = tree(`100644 blob ${blob}\twire.lock.json\n`)
  return git(root, 'commit-tree', tree(`040000 tree ${folder}\tstray\n`), '-p', 'v1.7.0', '-m',
    'a stray lock')
}

const refusals = (protocol: string, root: string, options: RunOptions) =>
  run(protocol, root, true, options).releaseRefusals

const missingRow = (tag: string, folder = 'modules/protocol') => `${tag} has no row in ` +
  `${folder}/releases.json. Run node ${folder}/generate.ts --record-release ${tag}, merge what ` +
  'it writes, then release.'

// The row comes from the tag's own lock, not the checkout's, which has moved on since, and lands
// in releases.json with everything made from it in the same run.
test('aRowIsRecordedFromATagsLock', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  const base = commit(root, 'notes 3 after the release')
  run(protocol, root, false, withBase(base))
  assert.equal(readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8'))
    .capabilities.notes.revision, 3)

  const result = run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  assert.deepEqual(result.recorded, row180)
  assert.deepEqual(loadReleases(protocol).releases, [row180])
  const written = result.written.map(path => path.split('/').at(-1)).sort()
  assert.deepEqual(written, ['Capabilities.generated.swift', 'catalogue.json', 'catalogue.ts',
    'releases.json'])
  const catalogue = JSON.parse(readFileSync(join(root, 'modules', 'framework', 'src', 'client',
    'generated', 'catalogue.json'), 'utf8'))
  assert.deepEqual(catalogue.releases, [row180])
  assert.deepEqual(run(protocol, root, true, withBase(base)).stale, [])
  assert.deepEqual(refusals(protocol, root, withBase(base)), [])
})

test('aTagWithNoLockOrNoTagOrARowAlreadyThereRecordsNothing', () => {
  const { root, protocol, base } = repo()
  git(root, 'tag', 'v1.8.0')
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  const fails = (tag: string, message: string) => assert.throws(
    () => run(protocol, root, false, { ...withBase(base), record: tag }),
    (error: unknown) => error instanceof ReleaseError && error.message === message)
  fails('v1.7.0', '--record-release: v1.7.0 has no wire.lock.json, so there\'s no row to record')
  fails('v1.9.0', '--record-release: there\'s no tag v1.9.0 here, so fetch the tags first')
  fails('1.8.0', '--record-release: "1.8.0" isn\'t a release tag such as v1.8.0')
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
  run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  fails('v1.8.0', '--record-release: releases.json already has 1.8.0, so there\'s nothing to ' +
    'record')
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
  assert.deepEqual(record('v1.9.0').releaseRefusals, ['releases.json: 1.9.5 has no tag v1.9.5 ' +
    'here, so fetch the tags or take out its row'])
  writeTable(protocol, tableOf(shipped, [row180, { ...row1100, capabilities: shipped }]))
  assert.deepEqual(record('v1.9.0').releaseRefusals, ['releases.json: 1.10.0 has notes at 2, ' +
    'but the lock at v1.10.0 has 3, so take out its row and run --record-release v1.10.0'])

  writeTable(protocol, tableOf(row190.capabilities, [row190, row1100]))
  const frozen = commit(root, 'rows from 1.9.0')
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  const earlier = record('v1.8.0', withBase(frozen))
  assert.deepEqual([earlier.releaseRefusals, earlier.written], [[
    'releases.json: the framework 1 baseline has notes at 3, but 1.8.0, the first release with ' +
      'the module host, has 2, and the baseline froze with 1.9.0, so look into it before ' +
      'changing either',
  ], []])
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
})

// A row on the base is the release as it shipped, so changing or dropping it is refused against
// the base, with --check or without, and nothing is written. Without its tag here only the base
// can tell.
test('aChangedOrRemovedRowAgainstTheBaseIsRefused', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  const base = commit(root, 'record 1.8.0')
  git(root, 'tag', '-d', 'v1.8.0')

  const lower = { ...shipped, notes: 1 }
  writeTable(protocol, tableOf(lower, [{ ...row180, capabilities: lower }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the row for 1.8.0 changed, so put it back as the base has it',
    'releases.json: the framework 1 baseline changed after the first row froze it, so put back ' +
      'the base\'s',
  ])
  // The checkout's own table can't vouch for itself.
  assert.deepEqual(refusals(protocol, root, noDocs), [])

  writeTable(protocol, tableOf(shipped))
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: the row for 1.8.0 is gone, so put it back as the base has it'])
  const plain = run(protocol, root, false, withBase(base))
  assert.deepEqual([plain.releaseRefusals.length, plain.written], [1, []])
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
  assert.deepEqual(refusals(moved, root,
    { ...withBase(base), baseLock: 'modules/protocol/wire.lock.json' }),
  ['releases.json: the row for 1.8.0 is gone, so put it back as the base has it'])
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
  assert.deepEqual([record.releaseRefusals, record.written], [[
    'releases.json: the framework 1 baseline has notes at 1, but 1.8.0, the first release with ' +
      'the module host, has 2, so set the baseline to 1.8.0\'s',
  ], []])

  writeTable(protocol, tableOf(shipped))
  assert.deepEqual(run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
    .releaseRefusals, [])
  const recorded = commit(root, 'raise the baseline and record 1.8.0')
  writeTable(protocol, tableOf(lower, [row180]))
  assert.deepEqual(refusals(protocol, root, withBase(recorded)), [
    'releases.json: the framework 1 baseline changed after the first row froze it, so put back ' +
      'the base\'s',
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
  assert.deepEqual(refusals(protocol, root, withBase(raised)), [])
  const recorded = run(protocol, root, false, { ...withBase(raised), record: 'v1.8.0' })
  assert.deepEqual([recorded.releaseRefusals, recorded.recorded], [[], row180])
})

test('aRevisionAboveTheLockIsRefused', () => {
  const { root, protocol, base } = repo()
  writeTable(protocol, tableOf({ ...shipped, notes: 3, github: 1 }))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the framework 1 baseline has notes at 3, above the lock\'s 2, so lower it ' +
      'to 2',
    'releases.json: the framework 1 baseline has github, which the lock doesn\'t have, so take ' +
      'it out',
  ])
  const above = { ...shipped, slack: 2 }
  writeTable(protocol, tableOf(above, [{ bifrost: '1.8.0', core: 2, capabilities: above }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the framework 1 baseline has slack at 2, above the lock\'s 1, so lower it ' +
      'to 1',
    'releases.json: 1.8.0 has core at 2, above the lock\'s 1, so take out its row and run ' +
      '--record-release v1.8.0',
    'releases.json: 1.8.0 has slack at 2, above the lock\'s 1, so take out its row and run ' +
      '--record-release v1.8.0',
  ])
})

// Versions compare by number, so 1.10.0 comes after 1.9.0.
test('rowsOutOfReleaseOrderAreRefused', () => {
  const { root, protocol, base } = repo()
  const rowOf = (bifrost: string): ReleaseRow => ({ ...row180, bifrost })
  writeTable(protocol, tableOf(shipped, [rowOf('1.10.0'), rowOf('1.9.0')]))
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: 1.9.0 comes after 1.10.0, so put the rows in release order'])
  writeTable(protocol, tableOf(shipped, [rowOf('1.9.0'), rowOf('1.9.0')]))
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: 1.9.0 has two rows, so take one out'])
  writeTable(protocol, tableOf(shipped, [rowOf('1.9.0'), rowOf('1.10.0')]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [])
})

// Where a row's tag is here, the row has to be what that tag's lock says, and a tag from before
// the lock needs no row at all.
test('aRowHasToMatchItsTagsLockWhereTheTagIsHere', () => {
  const { root, protocol, base } = repo()
  git(root, 'tag', 'v1.8.0')
  const lower = { ...shipped, notes: 1 }
  writeTable(protocol, tableOf(lower, [{ ...row180, capabilities: lower }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), ['releases.json: 1.8.0 has notes at ' +
    '1, but the lock at v1.8.0 has 2, so take out its row and run --record-release v1.8.0'])
  writeTable(protocol, tableOf(shipped, [{ ...row180, bifrost: '1.7.0' }, row180]))
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: v1.7.0 has no wire.lock.json, so take out 1.7.0\'s row'])
})

// The Release workflow's check holds every release whose tag has the lock to its own row, so the
// first, a middle one or the newest missing is refused, each with the command that adds it, and
// every row needs its tag.
test('everyReleaseWithTheModuleHostNeedsItsRow', () => {
  const { root, protocol } = releasesRepo()
  writeTable(protocol, tableOf(shipped, [row180, row1100]))
  assert.deepEqual(releaseCheck(protocol, root).refused, [missingRow('v1.9.0')])
  writeTable(protocol, tableOf(row190.capabilities, [row190, row1100]))
  assert.deepEqual(releaseCheck(protocol, root).refused, [missingRow('v1.8.0')])
  writeTable(protocol, tableOf(shipped, [row180]))
  assert.deepEqual(releaseCheck(protocol, root).refused,
    [missingRow('v1.9.0'), missingRow('v1.10.0')])

  writeTable(protocol, tableOf(shipped, [row180, row190, row1100]))
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['Each release with the module host, from v1.8.0 to v1.10.0, has its row.'],
    refused: [],
  })
  const unreleased = { ...row1100, bifrost: '1.11.0' }
  writeTable(protocol, tableOf(shipped, [row180, row190, row1100, unreleased]))
  assert.deepEqual(releaseCheck(protocol, root).refused,
    ['releases.json: 1.11.0 has no tag v1.11.0 here, so fetch the tags or take out its row'])
})

// Before any release has the lock, the one about to start is the first with the module host, so
// it can start before it has a tag, as long as the baseline is what it ships. A later fix to the
// line before the host, such as v1.7.1, still came before it and needs no row.
test('aReleaseFromBeforeTheModuleHostNeedsNoRow', () => {
  const { root, protocol } = repo()
  const firstRelease = 'With no row yet, this is the first release with the module host, and ' +
    'the framework 1 baseline is what it ships.'
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['No release tag up to v1.7.0 has a wire.lock.json, so none needs a row.',
      firstRelease],
    refused: [],
  })
  writeTable(protocol, tableOf({ ...shipped, notes: 1 }))
  assert.deepEqual(releaseCheck(protocol, root).refused, [
    'releases.json: the framework 1 baseline has notes at 1, but this release has 2',
    'This is the first release with the module host, so set the framework 1 baseline to what ' +
      'it ships.',
  ])
  writeTable(protocol, tableOf(shipped))

  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  commit(root, 'record 1.8.0')
  git(root, 'tag', 'v1.7.1', 'v1.7.0')
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['The one release with the module host, v1.8.0, has its row.'], refused: [],
  })
  writeTable(protocol, tableOf(shipped, [{ ...row180, bifrost: '1.7.1' }, row180]))
  assert.deepEqual(releaseCheck(protocol, root).refused,
    ['releases.json: v1.7.1 has no wire.lock.json, so take out 1.7.1\'s row'])
})

// Once a release has the lock, a later tag with none, or with a lock outside any protocol
// folder, isn't taken for one from before the host: it's refused for someone to look into, and
// --record-release won't take a row from it.
test('aLaterTagWithNoLockIsLookedInto', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  writeTable(protocol, tableOf(shipped, [row180]))
  git(root, 'tag', 'v1.9.0', 'v1.7.0')
  assert.deepEqual(releaseCheck(protocol, root).refused, ['v1.9.0 has no wire.lock.json, though ' +
    'it came after v1.8.0, the first release with the module host, so look into what it shipped ' +
    'before releasing.'])

  git(root, 'tag', '-d', 'v1.9.0')
  git(root, 'tag', 'v1.9.0', strayLock(root))
  assert.deepEqual(releaseCheck(protocol, root).refused, ['v1.9.0 has stray/wire.lock.json but ' +
    'no protocol folder around it, so look into it before releasing.'])
  assert.throws(() => run(protocol, root, false, { ...noDocs, record: 'v1.9.0' }),
    (error: unknown) => error instanceof ReleaseError && error.message === '--record-release: ' +
      'v1.9.0 has stray/wire.lock.json but no protocol folder around it, so it can\'t tell ' +
      'which lock to record')
})

// After the protocol folder moves, a tag from before the move has its lock where the folder was
// then, so the check and --record-release read it there rather than take the release for one
// from before the host.
test('aMovedProtocolFolderStillReadsEachTagsLock', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  commit(root, 'record 1.8.0')
  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  commit(root, 'move the protocol')
  const moved = join(root, 'tools', 'protocol')
  assert.deepEqual(releaseCheck(moved, root), {
    lines: ['The one release with the module host, v1.8.0, has its row.'], refused: [],
  })
  writeTable(moved, tableOf(shipped))
  assert.deepEqual(releaseCheck(moved, root).refused, [missingRow('v1.8.0', 'tools/protocol')])
  assert.deepEqual(run(moved, root, false, { ...noDocs, record: 'v1.8.0' }).recorded, row180)
})

// A shallow clone can't see every tag, so the check refuses to pass on what it can't see.
test('theReleaseCheckNeedsTheFullHistory', () => {
  const { root } = repo()
  git(root, 'tag', 'v1.8.0')
  const clone = join(mkdtempSync(join(scratch, 'clone-')), 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', `file://${root}`, clone)
  assert.deepEqual(releaseCheck(join(clone, 'modules', 'protocol'), clone), {
    lines: [],
    refused: ['--check-release: this clone is shallow, so it can\'t see every tag. Fetch the ' +
      'full history first, as fetch-depth: 0 does.'],
  })
})

// The catalogue, the Swift and the docs carry the baseline and every row, and with no row the
// Swift says so rather than leaving releases out.
test('theTableGoesIntoTheCatalogueTheSwiftAndTheDocs', () => {
  const specs = loadSpecs(good)
  const lock = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
  const table = loadReleases(good)
  assert.equal(table.releases.length, 2)
  const files = outputs(specs, lock, table)
  const catalogue = JSON.parse(files.get('modules/framework/src/client/generated/catalogue.json') ??
    '')
  assert.deepEqual([catalogue.baselines, catalogue.releases], [table.baselines, table.releases])
  const swift = files.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Capabilities.generated.swift') ?? ''
  assert.ok(swift.includes('    ], releases: [\n        ReleaseRow(\n' +
    '            bifrost: "1.8.0", ' +
    'capabilities: ["storage": 1, "notes": 1, "slack": 1, "board": 1]),\n'), swift)
  assert.ok(swift.includes('bifrost: "1.9.0", capabilities: ["storage": 1, "notes": 2, ' +
    '"slack": 1, "board": 1]),\n    ])\n}\n'))
  assert.deepEqual(docsTables(specs, lock, table).releases, [
    '| Bifrost | core | storage | notes | slack | board |',
    '| --- | --- | --- | --- | --- | --- |',
    '| Framework 1 baseline | - | 1 | 1 | 1 | 1 |',
    '| 1.8.0 | 1 | 1 | 1 | 1 | 1 |',
    '| 1.9.0 | 1 | 1 | 2 | 1 | 1 |',
  ])
  const none = outputs(specs, lock, tableOf(shipped))
  assert.match(none.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Capabilities.generated.swift') ?? '', /\n {4}\], releases: \[\]\)\n\}\n$/)
})

test('aTableThatIsMissingOrMisshapenIsAnError', () => {
  const { root, protocol } = repo()
  const fails = (message: string) => assert.throws(() => run(protocol, root, true, noDocs),
    (error: unknown) => error instanceof SpecError && error.message === message)
  rmSync(join(protocol, 'releases.json'))
  fails('releases.json: isn\'t there, so put back the committed one')
  writeFileSync(join(protocol, 'releases.json'), JSON.stringify({
    baselines: { 1: { notes: 0 }, 2: {} },
    releases: [{ bifrost: 'v1.8.0', core: 1, capabilities: {}, tag: 'v1.8.0' }],
    rows: [],
  }))
  fails([
    'releases.json: rows: isn\'t a key releases.json takes',
    'releases.json: baselines["1"].notes: needs to be a whole number from 1',
    'releases.json: baselines["2"]: isn\'t a framework, as 1 is the only one',
    'releases.json: releases[0].tag: isn\'t a key releases[0] takes',
    'releases.json: releases[0].bifrost: needs to be a version such as 1.8.0',
  ].join('\n'))
  assert.throws(() => readReleases('{"baselines": {}, "releases": []}'), (error: unknown) =>
    error instanceof SpecError &&
      error.message === 'releases.json: baselines: needs framework 1\'s baseline')
})
