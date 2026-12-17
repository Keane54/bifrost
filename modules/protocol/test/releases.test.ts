// Tests the release table, releases.json: a row recorded from a tag's lock, the rules --check holds
// the table to against the lock and the base, and the Release workflow's check that the newest
// tag with the module host has its row. Each case makes a git repo of its own with the good
// fixture as its protocol package and tags of its own, as base.test.ts does, so no tag is ever
// made in the real repo. Node runs this file as it is: node --test 'test/*.test.ts'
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

// The fixture's lock, which has the core at 1 and notes at 2, as a row would record it.
const shipped = { storage: 1, notes: 2, slack: 1, board: 1 }
const row180: ReleaseRow = { bifrost: '1.8.0', core: 1, capabilities: shipped }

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

const refusals = (protocol: string, root: string, options: RunOptions) =>
  run(protocol, root, true, options).releaseRefusals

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
  fails('v1.7.0', '--record-release: v1.7.0 has no modules/protocol/wire.lock.json, so it needs ' +
    'no row')
  fails('v1.9.0', '--record-release: there\'s no tag v1.9.0 here, so fetch the tags first')
  fails('1.8.0', '--record-release: "1.8.0" isn\'t a release tag such as v1.8.0')
  assert.equal(readFileSync(join(protocol, 'releases.json'), 'utf8'), before)
  run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  fails('v1.8.0', '--record-release: releases.json already has 1.8.0')
})

// A row on the base is the release as it shipped, so changing or dropping it is refused against
// the base, with --check or without, and nothing is written. Without its tag here, as in CI's
// shallow clone, only the base can tell.
test('aChangedOrRemovedRowAgainstTheBaseIsRefused', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  const base = commit(root, 'record 1.8.0')
  git(root, 'tag', '-d', 'v1.8.0')

  const lower = { ...shipped, notes: 1 }
  writeTable(protocol, tableOf(lower, [{ ...row180, capabilities: lower }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the row for 1.8.0 changed',
    'releases.json: the framework 1 baseline changed after the first row froze it',
  ])
  // The checkout's own table can't vouch for itself.
  assert.deepEqual(refusals(protocol, root, noDocs), [])

  writeTable(protocol, tableOf(shipped))
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: the row for 1.8.0 is gone'])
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
  ['releases.json: the row for 1.8.0 is gone'])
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
      'the module host, has 2',
  ], []])

  writeTable(protocol, tableOf(shipped))
  assert.deepEqual(run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
    .releaseRefusals, [])
  const recorded = commit(root, 'raise the baseline and record 1.8.0')
  writeTable(protocol, tableOf(lower, [row180]))
  assert.deepEqual(refusals(protocol, root, withBase(recorded)), [
    'releases.json: the framework 1 baseline has notes at 1, but 1.8.0, the first release with ' +
      'the module host, has 2',
    'releases.json: the framework 1 baseline changed after the first row froze it',
  ])
})

test('aRevisionAboveTheLockIsRefused', () => {
  const { root, protocol, base } = repo()
  writeTable(protocol, tableOf({ ...shipped, notes: 3, github: 1 }))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the framework 1 baseline has notes at 3, above the lock\'s 2',
    'releases.json: the framework 1 baseline has github, which the lock doesn\'t have',
  ])
  const above = { ...shipped, slack: 2 }
  writeTable(protocol, tableOf(above, [{ bifrost: '1.8.0', core: 2, capabilities: above }]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the framework 1 baseline has slack at 2, above the lock\'s 1',
    'releases.json: 1.8.0 has core at 2, above the lock\'s 1',
    'releases.json: 1.8.0 has slack at 2, above the lock\'s 1',
  ])
})

// Versions compare by number, so 1.10.0 comes after 1.9.0.
test('rowsOutOfReleaseOrderAreRefused', () => {
  const { root, protocol, base } = repo()
  const rowOf = (bifrost: string): ReleaseRow => ({ ...row180, bifrost })
  writeTable(protocol, tableOf(shipped, [rowOf('1.10.0'), rowOf('1.9.0')]))
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: 1.9.0 comes after 1.10.0, out of order'])
  writeTable(protocol, tableOf(shipped, [rowOf('1.9.0'), rowOf('1.9.0')]))
  assert.deepEqual(refusals(protocol, root, withBase(base)), ['releases.json: 1.9.0 has two rows'])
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
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: 1.8.0 has notes at 1, but the lock at v1.8.0 has 2'])
  writeTable(protocol, tableOf(shipped, [{ ...row180, bifrost: '1.7.0' }, row180]))
  assert.deepEqual(refusals(protocol, root, withBase(base)),
    ['releases.json: v1.7.0 has no modules/protocol/wire.lock.json, so 1.7.0 needs no row'])
})

// The Release workflow's check: a tag from before the lock needs no row, the newest tag that has
// the lock needs one, and with no row yet the baseline has to be what this release ships.
test('theReleaseCheckNeedsARowForTheNewestTagWithTheLock', () => {
  const { root, protocol } = repo()
  const firstRelease = 'With no row yet, this is the first release with the module host, and ' +
    'the framework 1 baseline is what it ships.'
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['The newest tag, v1.7.0, has no modules/protocol/wire.lock.json, so it needs no row.',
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
  assert.deepEqual(releaseCheck(protocol, root).refused, ['v1.8.0 has no row in ' +
    'modules/protocol/releases.json. Run node modules/protocol/generate.ts --record-release ' +
    'v1.8.0, merge what it writes, then release.'])
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  commit(root, 'record 1.8.0')
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['The newest tag, v1.8.0, has its row.'], refused: [],
  })

  // With the full history every row's tag has to be here.
  writeTable(protocol, tableOf(shipped, [row180, { ...row180, bifrost: '1.9.0' }]))
  assert.deepEqual(releaseCheck(protocol, root).refused,
    ['releases.json: 1.9.0 has no tag v1.9.0 here'])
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
      error.message === 'releases.json: baselines: needs framework 1\'s')
})
