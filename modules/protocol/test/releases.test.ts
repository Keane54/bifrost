// Tests the release table, releases.json: a row recorded from a tag's lock, the rules --check holds
// the table to against the lock and the base, and the Release workflow's check that every release
// with the module host has its row, with the generator's command line and the CI and Release steps
// that run it. Each case makes a git repo of its own with the good fixture as its protocol package
// and tags of its own, as base.test.ts does, so no tag is ever made in the real repo. Vitest runs
// this file as it is: pnpm exec vitest run protocol/test/releases.test.ts, from modules/.
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import { job, runStep, step } from '../../test/workflow.ts'
import { loadSpecs, SpecError } from '../src/check.ts'
import { docsTables } from '../src/emit-docs.ts'
import { readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import type { ReleaseRow, Releases } from '../src/releases.ts'
import {
  loadReleases,
  ReleaseError,
  readReleases,
  releaseCheck,
  releasesText,
} from '../src/releases.ts'
import type { RunOptions } from '../src/run.ts'
import { run } from '../src/run.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-releases-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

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
const tableOf = (baseline: Record<string, number>, releases: ReleaseRow[] = []): Releases => ({
  baselines: { 1: baseline },
  releases,
})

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
  writeFileSync(
    path,
    JSON.stringify(spec, null, 2).replace(
      /[\x80-\uffff]/g,
      char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
    ),
  )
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
    execFileSync('git', ['mktree'], {
      cwd: root,
      env: gitEnv,
      encoding: 'utf8',
      input: line,
    }).trim()
  const blob = git(root, 'hash-object', '-w', join(good, 'wire.lock.json'))
  const folder = tree(`100644 blob ${blob}\twire.lock.json\n`)
  return git(
    root,
    'commit-tree',
    tree(`040000 tree ${folder}\tstray\n`),
    '-p',
    'v1.7.0',
    '-m',
    'a stray lock',
  )
}

const refusals = (protocol: string, root: string, options: RunOptions) =>
  run(protocol, root, true, options).releaseRefusals

const missingRow = (tag: string, folder = 'modules/protocol') =>
  `${tag} has no row in ` +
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
  assert.equal(
    readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8')).capabilities.notes.revision,
    3,
  )

  const result = run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  assert.deepEqual(result.recorded, row180)
  assert.deepEqual(loadReleases(protocol).releases, [row180])
  // The Swift carries no rows, so a row only changes the catalogue and the table.
  const written = result.written.map(path => path.split('/').at(-1)).sort()
  assert.deepEqual(written, ['catalogue.json', 'catalogue.ts', 'releases.json'])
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
      "the base's",
  ])
  // The checkout's own table can't vouch for itself.
  assert.deepEqual(refusals(protocol, root, noDocs), [])

  writeTable(protocol, tableOf(shipped))
  const before = readFileSync(join(protocol, 'releases.json'), 'utf8')
  assert.deepEqual(refusals(protocol, root, withBase(base)), [
    'releases.json: the row for 1.8.0 is gone, so put it back as the base has it',
  ])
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
  assert.deepEqual(
    refusals(moved, root, { ...withBase(base), baseLock: 'modules/protocol/wire.lock.json' }),
    ['releases.json: the row for 1.8.0 is gone, so put it back as the base has it'],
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
  assert.deepEqual(refusals(protocol, root, withBase(raised)), [])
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
    made ??= repo()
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

// The Release workflow's check holds every release whose tag has the lock to its own row, so a
// table without the first, a middle one, the newest or the two newest is refused, each missing row
// with the command that adds it, and every row needs its tag. The cases share one repo with v1.8.0,
// v1.9.0 and v1.10.0 tagged, and each writes its own table. The lines are written out here, as the
// check reads the same tags the cases are made from.
describe('everyReleaseWithTheModuleHostNeedsItsRow', () => {
  let made: ReturnType<typeof releasesRepo> | undefined
  const check = (table: Releases) => {
    made ??= releasesRepo()
    writeTable(made.protocol, table)
    return releaseCheck(made.protocol, made.root)
  }

  test.each([
    {
      missing: 'the first row (v1.8.0)',
      table: tableOf(row190.capabilities, [row190, row1100]),
      refused: [
        'v1.8.0 has no row in modules/protocol/releases.json. Run node ' +
          'modules/protocol/generate.ts --record-release v1.8.0, merge what it writes, then ' +
          'release.',
      ],
    },
    {
      missing: 'a middle row (v1.9.0)',
      table: tableOf(shipped, [row180, row1100]),
      refused: [
        'v1.9.0 has no row in modules/protocol/releases.json. Run node ' +
          'modules/protocol/generate.ts --record-release v1.9.0, merge what it writes, then ' +
          'release.',
      ],
    },
    {
      missing: 'the newest row (v1.10.0)',
      table: tableOf(shipped, [row180, row190]),
      refused: [
        'v1.10.0 has no row in modules/protocol/releases.json. Run node ' +
          'modules/protocol/generate.ts --record-release v1.10.0, merge what it writes, then ' +
          'release.',
      ],
    },
    {
      missing: 'the two newest rows (v1.9.0 and v1.10.0)',
      table: tableOf(shipped, [row180]),
      refused: [
        'v1.9.0 has no row in modules/protocol/releases.json. Run node ' +
          'modules/protocol/generate.ts --record-release v1.9.0, merge what it writes, then ' +
          'release.',
        'v1.10.0 has no row in modules/protocol/releases.json. Run node ' +
          'modules/protocol/generate.ts --record-release v1.10.0, merge what it writes, then ' +
          'release.',
      ],
    },
  ])('a table missing $missing is refused', ({ table, refused }) => {
    assert.deepEqual(check(table).refused, refused)
  })

  test('aTableWithEveryRowPasses', () => {
    assert.deepEqual(check(tableOf(shipped, [row180, row190, row1100])), {
      lines: ['Each release with the module host, from v1.8.0 to v1.10.0, has its row.'],
      refused: [],
    })
  })

  test('aRowWithNoTagIsRefused', () => {
    const unreleased = { ...row1100, bifrost: '1.11.0' }
    assert.deepEqual(check(tableOf(shipped, [row180, row190, row1100, unreleased])).refused, [
      'releases.json: 1.11.0 has no tag v1.11.0 here, so fetch the tags or take out its row',
    ])
  })
})

// Before any release has the lock, the one about to start is the first with the module host, so
// it can start before it has a tag, as long as the baseline is what it ships. A later fix to the
// line before the host, such as v1.7.1, still came before it and needs no row.
test('aReleaseFromBeforeTheModuleHostNeedsNoRow', () => {
  const { root, protocol } = repo()
  const firstRelease =
    'With no row yet, this is the first release with the module host, and ' +
    'the framework 1 baseline is what it ships.'
  assert.deepEqual(releaseCheck(protocol, root), {
    lines: ['No release tag up to v1.7.0 has a wire.lock.json, so none needs a row.', firstRelease],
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
    lines: ['The one release with the module host, v1.8.0, has its row.'],
    refused: [],
  })
  writeTable(protocol, tableOf(shipped, [{ ...row180, bifrost: '1.7.1' }, row180]))
  assert.deepEqual(releaseCheck(protocol, root).refused, [
    "releases.json: v1.7.1 has no wire.lock.json, so take out 1.7.1's row",
  ])
})

// Once a release has the lock, a later tag with none, or with a lock outside any protocol
// folder, isn't taken for one from before the host: it's refused for someone to look into, and
// --record-release won't take a row from it.
test('aLaterTagWithNoLockIsLookedInto', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  writeTable(protocol, tableOf(shipped, [row180]))
  git(root, 'tag', 'v1.9.0', 'v1.7.0')
  assert.deepEqual(releaseCheck(protocol, root).refused, [
    'v1.9.0 has no wire.lock.json, though it came after v1.8.0, the first release with the ' +
      'module host, so look into what it shipped before releasing.',
  ])

  git(root, 'tag', '-d', 'v1.9.0')
  git(root, 'tag', 'v1.9.0', strayLock(root))
  assert.deepEqual(releaseCheck(protocol, root).refused, [
    'v1.9.0 has stray/wire.lock.json but ' +
      'no protocol folder around it, so look into it before releasing.',
  ])
  assert.throws(
    () => run(protocol, root, false, { ...noDocs, record: 'v1.9.0' }),
    (error: unknown) =>
      error instanceof ReleaseError &&
      error.message ===
        '--record-release: ' +
          "v1.9.0 has stray/wire.lock.json but no protocol folder around it, so it can't tell " +
          'which lock to record',
  )
})

// After the protocol folder moves, a tag from before the move has its lock where the folder was
// then, so the check and --record-release read it there rather than take the release for one
// from before the host. The folder carries its own test fixture, as the real one does, which is a
// protocol folder with a lock of its own inside it, so it isn't taken for a second protocol.
test('aMovedProtocolFolderStillReadsEachTagsLock', () => {
  const { root, protocol } = repo()
  cpSync(good, join(protocol, 'test', 'fixtures', 'good'), { recursive: true })
  commit(root, "the protocol's own test fixture")
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  commit(root, 'record 1.8.0')
  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  commit(root, 'move the protocol')
  const moved = join(root, 'tools', 'protocol')
  assert.deepEqual(releaseCheck(moved, root), {
    lines: ['The one release with the module host, v1.8.0, has its row.'],
    refused: [],
  })
  writeTable(moved, tableOf(shipped))
  assert.deepEqual(releaseCheck(moved, root).refused, [missingRow('v1.8.0', 'tools/protocol')])
  assert.deepEqual(run(moved, root, false, { ...noDocs, record: 'v1.8.0' }).recorded, row180)
})

// A tag whose tree has two protocol folders side by side, neither inside the other, can't say
// which one it shipped, so the check and --record-release refuse it for someone to look into
// rather than pick one.
test('aTagWithTwoProtocolFoldersIsLookedInto', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  run(protocol, root, false, { ...noDocs, record: 'v1.8.0' })
  commit(root, 'record 1.8.0')
  // v1.9.0 comes from a branch with the protocol in two places and none where main keeps it.
  git(root, 'checkout', '-q', '-b', 'two-folders')
  mkdirSync(join(root, 'one'))
  git(root, 'mv', 'modules/protocol', 'one')
  cpSync(join(root, 'one', 'protocol'), join(root, 'two', 'protocol'), { recursive: true })
  commit(root, 'two protocol folders')
  git(root, 'tag', 'v1.9.0')
  git(root, 'checkout', '-q', 'main')
  const two = 'v1.9.0 has a protocol folder at one/protocol and at two/protocol'
  assert.deepEqual(releaseCheck(protocol, root).refused, [
    `${two}, so look into it before releasing.`,
  ])
  assert.throws(
    () => run(protocol, root, false, { ...noDocs, record: 'v1.9.0' }),
    (error: unknown) =>
      error instanceof ReleaseError &&
      error.message === `--record-release: ${two}, so it can't tell which lock to record`,
  )
})

// A shallow clone can't see every tag, so the check refuses to pass on what it can't see.
test('theReleaseCheckNeedsTheFullHistory', () => {
  const { root } = repo()
  git(root, 'tag', 'v1.8.0')
  const clone = join(mkdtempSync(join(scratch, 'clone-')), 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', `file://${root}`, clone)
  assert.deepEqual(releaseCheck(join(clone, 'modules', 'protocol'), clone), {
    lines: [],
    refused: [
      "--check-release: this clone is shallow, so it can't see every tag. Fetch the " +
        'full history first, as fetch-depth: 0 does.',
    ],
  })
})

// The catalogue and the docs carry the baseline and every row, for the CLI and for people. The
// Swift carries none, as a build only knows the releases before it, which never have more than it
// does, so the app has no release to name (user decision, 2026-12-17): it's the same with rows or
// without.
test('theTableGoesIntoTheCatalogueAndTheDocsButNotTheSwift', () => {
  const specs = loadSpecs(good)
  const lock = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
  const table = loadReleases(good)
  assert.equal(table.releases.length, 2)
  const files = outputs(specs, lock, table)
  const catalogue = JSON.parse(
    files.get('modules/framework/src/client/generated/catalogue.json') ?? '',
  )
  assert.deepEqual([catalogue.baselines, catalogue.releases], [table.baselines, table.releases])
  assert.deepEqual(docsTables(specs, lock, table).releases, [
    '| Bifrost | core | storage | notes | slack | board |',
    '| --- | --- | --- | --- | --- | --- |',
    '| Framework 1 baseline | - | 1 | 1 | 1 | 1 |',
    '| 1.8.0 | 1 | 1 | 1 | 1 | 1 |',
    '| 1.9.0 | 1 | 1 | 2 | 1 | 1 |',
  ])
  const swiftFile =
    'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' + 'Capabilities.generated.swift'
  const swift = files.get(swiftFile) ?? ''
  assert.match(swift, /\n {4}\]\)\n\}\n$/)
  assert.doesNotMatch(swift, /release/i)
  assert.equal(outputs(specs, lock, tableOf(shipped)).get(swiftFile), swift)
})

test('aTableThatIsMissingOrMisshapenIsAnError', () => {
  const { root, protocol } = repo()
  const fails = (message: string) =>
    assert.throws(
      () => run(protocol, root, true, noDocs),
      (error: unknown) => error instanceof SpecError && error.message === message,
    )
  rmSync(join(protocol, 'releases.json'))
  fails("releases.json: isn't there, so put back the committed one")
  writeFileSync(
    join(protocol, 'releases.json'),
    JSON.stringify({
      baselines: { 1: { notes: 0 }, 2: {} },
      releases: [{ bifrost: 'v1.8.0', core: 1, capabilities: {}, tag: 'v1.8.0' }],
      rows: [],
    }),
  )
  fails(
    [
      "releases.json: rows: isn't a key releases.json takes",
      'releases.json: baselines["1"].notes: needs to be a whole number from 1',
      'releases.json: baselines["2"]: isn\'t a framework, as 1 is the only one',
      "releases.json: releases[0].tag: isn't a key releases[0] takes",
      'releases.json: releases[0].bifrost: needs to be a version such as 1.8.0',
    ].join('\n'),
  )
  assert.throws(
    () => readReleases('{"baselines": {}, "releases": []}'),
    (error: unknown) =>
      error instanceof SpecError &&
      error.message === "releases.json: baselines: needs framework 1's baseline",
  )
})

// The generator as the Release step and a person run it, from a copy of it in root's protocol
// folder, as it finds its repo from where it is. The real one is only run with options it refuses
// before reading anything.
const generator = join(import.meta.dirname, '..', 'generate.ts')
const usage =
  'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>] [--record-release <tag>] | --check-release [--dry-run]'
const cliEnv = {
  ...gitEnv,
  PATH: `${dirname(process.execPath)}:${process.env.PATH ?? ''}`,
  GITHUB_ACTIONS: 'false',
  GITHUB_STEP_SUMMARY: '',
}

function withGenerator(root: string) {
  const protocol = join(root, 'modules', 'protocol')
  cpSync(generator, join(protocol, 'generate.ts'))
  cpSync(join(import.meta.dirname, '..', 'src'), join(protocol, 'src'), { recursive: true })
}

const ran = (result: ReturnType<typeof spawnSync>) => [
  result.status,
  String(result.stdout),
  String(result.stderr),
]

// The script of a step in one of the repo's workflows, read and run with the workspace's own
// workflow helpers, as GitHub runs it, so a test holds the step as written rather than a copy.
const workflows = join(import.meta.dirname, '..', '..', '..', '.github', 'workflows')
function stepScript(workflow: string, jobName: string, name: string): string {
  const { run } = step(job(readFileSync(join(workflows, workflow), 'utf8'), jobName), name)
  assert.ok(run !== undefined, `${name} has no run`)
  return run
}

const runScript = (script: string, cwd: string, env: Record<string, string>) =>
  runStep(script, { cwd, env: { ...cliEnv, ...env } })

// The Release step fails a release while a row is missing, with each refusal as an error
// annotation on GitHub and the command that adds the row, while a dry run of the same workflow
// shows them as warnings and carries on, as it rehearses the build rather than releasing.
test('theReleaseStepStopsAReleaseButADryRunOnlyWarns', () => {
  const { root } = repo()
  withGenerator(root)
  git(root, 'tag', 'v1.8.0')
  const script = stepScript('release.yml', 'check', 'Check the module release table')
  const onGitHub = (mode: string) =>
    ran(runScript(script, root, { MODE: mode, GITHUB_ACTIONS: 'true' }))
  assert.deepEqual(onGitHub('release'), [1, '', `::error::${missingRow('v1.8.0')}\n`])
  assert.deepEqual(onGitHub('dry-run'), [
    0,
    '',
    `::warning::${missingRow('v1.8.0')}\nThis is a ` +
      'dry run, so it carries on, but a release would stop here.\n',
  ])
  // Off GitHub the lines go out as they are.
  const plain = spawnSync(
    process.execPath,
    [join(root, 'modules', 'protocol', 'generate.ts'), '--check-release'],
    { cwd: root, env: cliEnv, encoding: 'utf8' },
  )
  assert.deepEqual(ran(plain), [1, '', `${missingRow('v1.8.0')}\n`])
})

// Options that don't go together stop the generator before it reads anything, each with its own
// reason and the usage.
describe('theGeneratorRefusesOptionsThatDontGoTogether', () => {
  test.each(
    [
      {
        args: ['--check', '--record-release', 'v1.8.0'],
        message: "--record-release writes a row, so it can't go with --check",
      },
      { args: ['--check-release', '--check'], message: '--check-release only takes --dry-run' },
      {
        args: ['--check-release', '--base', 'main'],
        message: '--check-release only takes --dry-run',
      },
      { args: ['--dry-run'], message: '--dry-run only goes with --check-release' },
      { args: ['--check', '--dry-run'], message: '--dry-run only goes with --check-release' },
    ].map(each => ({ ...each, given: each.args.join(' ') })),
  )('$given', ({ args, message }) => {
    const result = spawnSync(process.execPath, [generator, ...args], {
      cwd: scratch,
      env: cliEnv,
      encoding: 'utf8',
    })
    assert.deepEqual(ran(result), [2, '', `${message}\n${usage}\n`])
  })
})

// A shallow clone of root with no tags, as CI's checkout is, and an empty GITHUB_ENV file for it.
function ciClone(root: string): { at: string; env: string } {
  const folder = mkdtempSync(join(scratch, 'ci-'))
  const at = join(folder, 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', '--no-tags', `file://${root}`, at)
  const env = join(folder, 'github-env')
  writeFileSync(env, '')
  return { at, env }
}

// CI's base step also fetches, shallowly, the tag of each row releases.json names, so --check
// holds a row typed by hand, or recorded from a stale local tag, to its tag before it can reach
// main, and a row whose tag isn't there stops the step.
test('ciHoldsEachRowToItsTagBeforeItReachesMain', () => {
  const { root } = repo()
  const protocol = join(root, 'modules', 'protocol')
  git(root, 'tag', 'v1.8.0')
  const lower = { ...shipped, notes: 1 }
  writeTable(protocol, tableOf(lower, [{ ...row180, capabilities: lower }]))
  commit(root, 'a row typed by hand')
  const script = stepScript('ci.yml', 'checks', 'Fetch the base of the wire lock check')
  const clone = () => ciClone(root)
  const ci = clone()
  const fetched = runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  assert.equal(fetched.status, 0, String(fetched.stderr))
  const base = /^BIFROST_PROTOCOL_BASE=(\w+)$/m.exec(readFileSync(ci.env, 'utf8'))?.[1]
  assert.ok(base !== undefined)
  assert.equal(git(ci.at, 'tag', '--list'), 'v1.8.0')
  assert.deepEqual(refusals(join(ci.at, 'modules', 'protocol'), ci.at, withBase(base)), [
    'releases.json: 1.8.0 has notes at 1, but the lock at v1.8.0 has 2, so take out its row and ' +
      'run --record-release v1.8.0',
  ])

  writeTable(protocol, tableOf(shipped, [row180, { ...row180, bifrost: '1.9.0' }]))
  commit(root, 'a row with no tag')
  const untagged = clone()
  const stopped = runScript(script, untagged.at, {
    PR_BASE: '',
    BEFORE: '',
    GITHUB_ENV: untagged.env,
  })
  assert.equal(stopped.status, 1)
  assert.ok(
    String(stopped.stdout)
      .split('\n')
      .includes(
        '::error::releases.json has a row for ' +
          "1.9.0, but there's no tag v1.9.0 to check it against.",
      ),
    String(stopped.stdout),
  )
})

// The step reads releases.json where the protocol folder keeps it, so a change that takes the
// table from there, such as moving the folder, stops the step rather than letting it fetch no tag
// and leave --check easy on every row. A table that's there but doesn't read still goes on to
// check.sh, which says what's wrong with it.
test('ciStopsWhenTheReleaseTableIsntWhereItLooks', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  writeTable(protocol, tableOf(shipped, [row180]))
  commit(root, 'record 1.8.0')
  const script = stepScript('ci.yml', 'checks', 'Fetch the base of the wire lock check')
  const ciRun = () => {
    const ci = ciClone(root)
    return runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  }
  const fetched = ciRun()
  assert.equal(fetched.status, 0, String(fetched.stderr))

  writeFileSync(join(protocol, 'releases.json'), '{')
  commit(root, 'a table that does not read')
  const unread = ciRun()
  assert.equal(unread.status, 0, String(unread.stderr))

  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  commit(root, 'move the protocol')
  const moved = ciRun()
  assert.equal(moved.status, 1)
  assert.ok(
    String(moved.stdout)
      .split('\n')
      .includes(
        "::error::There's no " +
          "modules/protocol/releases.json, so this step can't fetch the tags of its rows. If the " +
          'protocol folder moved, move this path with it.',
      ),
    String(moved.stdout),
  )
})
