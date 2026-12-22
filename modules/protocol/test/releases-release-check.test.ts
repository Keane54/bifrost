// Tests the Release workflow's check that every release with the module host has its row in the
// release table, releases.json, and the table as the catalogue, the docs and its reader take it.
// The cases make their repos with releases-repo.ts. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/releases-release-check.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { loadSpecs, SpecError } from '../src/check.ts'
import { docsTables } from '../src/emit-docs.ts'
import { readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import { nothingReleased } from '../src/released.ts'
import type { Releases } from '../src/releases.ts'
import { loadReleases, ReleaseError, readReleases, releaseCheck } from '../src/releases.ts'
import { run } from '../src/run.ts'
import {
  commit,
  git,
  good,
  missingRow,
  noDocs,
  releasesRepo,
  repo,
  row180,
  row190,
  row1100,
  scratch,
  shipped,
  strayLock,
  tableOf,
  writeTable,
} from './releases-repo.ts'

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
  const files = outputs(specs, lock, table, nothingReleased)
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
  assert.equal(outputs(specs, lock, tableOf(shipped), nothingReleased).get(swiftFile), swift)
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
