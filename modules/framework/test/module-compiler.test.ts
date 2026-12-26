// The module compiler against the synthetic catalogue and the fixture project (see
// module-compiler-fixture.ts): BF-CAP-001 for an unguarded call past the module's minimum and
// nothing else, each source of a minimum deciding it on its own and ties going to the most
// fundamental, BF-CAP-002 for a requirement the SDK can't meet, a manifest the build would refuse
// failing as it does there, previews that match a fresh check of the changed manifest both ways
// round, a baseline no preview can change, the compiler's processes released whatever happens,
// nothing written anywhere, and no file but the adapter talking to TypeScript.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join, relative, sep } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import type { FileSystemCallbacks } from 'typescript/fs'
import { serverFS } from 'typescript/fs'
import { API, Snapshot } from 'typescript/sync'
import type { TestContext } from 'vitest'
import { describe, test, vi } from 'vitest'

import { CompilerSession } from '../src/build/compiler/adapter.ts'
import { clientDeclarations } from '../src/build/compiler/declarations.ts'
import type { Catalogue, Diagnostics, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler, ModuleCompilerError } from '../src/build/compiler/index.ts'
import { minimumsFor } from '../src/build/compiler/requirements.ts'
import {
  checkTypeScript,
  isCompatible,
  requiredTypeScript,
} from '../src/build/compiler/toolchain.ts'
import { ManifestError, readManifest } from '../src/build/manifest.ts'
import type { ProjectChanges } from './module-compiler-fixture.ts'
import {
  catalogue,
  catalogueWith,
  edit,
  project,
  sdk,
  selfContainedTsconfig,
  tree,
} from './module-compiler-fixture.ts'

const modules = join(import.meta.dirname, '..', '..')

// The fixture's two findings: search, which came in with Slack 3, called unguarded at a Slack 2
// minimum, and an ordinary type error that has nothing to do with it. The fixture's baseline is
// Slack 1, so a minimum of 1 is the baseline's, even with requires saying 1 too, and a higher one
// comes from requires.
const search = (minimum: number): ModuleDiagnostic => ({
  code: 'BF-CAP-001',
  file: 'src/module.tsx',
  line: 6,
  column: 24,
  operation: 'slack.search',
  capability: 'slack',
  minimum,
  introduced: 3,
  source: minimum === 1 ? 'baseline' : 'requires',
  manifest: 'bifrost-module.json',
  call: 'bifrost.slack.search',
  fixes: ['guard', 'raise-minimum'],
})
const unrelated: ModuleDiagnostic = {
  code: 'TS2322',
  category: 'error',
  file: 'src/module.tsx',
  line: 9,
  column: 14,
  message: "Type 'string' is not assignable to type 'number'.",
}

// The files a session loads for a project made from the fixture.
const filesOf = (root: string) => ({
  root,
  tsconfig: join(root, 'tsconfig.json'),
  entry: join(root, 'src', 'module.tsx'),
})

function compiler(t: TestContext, against: Catalogue = catalogue): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue: against, sdk })
  t.onTestFinished(() => made.close())
  return made
}

// A disposable copy of a project with the change applied to its manifest on disk: a Slack
// revision, or a whole requires, as a preview's change would leave it.
function applied(t: TestContext, root: string, change: number | Record<string, number>): string {
  const copy = mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-applied-'))
  t.onTestFinished(() => rmSync(copy, { recursive: true, force: true }))
  cpSync(join(root, '..'), copy, { recursive: true })
  const module = join(copy, 'module')
  // The copy's links still point at the original store, which is the same SDK and React.
  if (typeof change === 'number') {
    edit(module, { slack: change })
  } else {
    const path = join(module, 'bifrost-module.json')
    const manifest = JSON.parse(readFileSync(path, 'utf8'))
    writeFileSync(path, JSON.stringify({ ...manifest, requires: change }))
  }
  return module
}

// The compiler processes this test process has running, which close has to bring to none. A
// process can take a moment to go once it's told to, and the wait leaves Node free to collect it,
// as until then pgrep on Linux still lists one that's ended. pgrep exits 1 when it finds nothing,
// and anything else that isn't a list means the processes couldn't be listed, which fails the test
// rather than passing as none.
async function compilerProcesses(expected: number): Promise<number> {
  let count = -1
  for (let attempt = 0; attempt < 40; attempt++) {
    const done = spawnSync('pgrep', ['-P', String(process.pid)], { encoding: 'utf8' })
    if (done.error !== undefined || (done.status !== 0 && done.status !== 1)) {
      const why = done.error?.message ?? `exit ${done.status}: ${done.stderr}`
      throw new Error(`pgrep couldn't list this process's children (${why}).`)
    }
    count = done.stdout.split('\n').filter(line => line.trim() !== '').length
    if (count === expected) return count
    await sleep(50)
  }
  return count
}

test('anUnguardedCallPastTheMinimumIsBfCap001', async t => {
  const root = project(t)
  const result = await compiler(t).check({ root })
  assert.deepEqual(result, {
    minimums: { slack: 2 },
    sources: { slack: 'requires' },
    diagnostics: [search(2), unrelated],
  })
})

// Acceptance test 1: the check, a preview of requiring Slack 3, and the check again, with the
// project and a build that was already there left exactly as they were.
test('aPreviewOfTheNewerMinimumClearsItAndTheOriginalComesBack', async t => {
  const root = project(t, { files: { 'dist/module.js': 'an earlier build\n' } })
  const before = tree(root)
  const service = compiler(t)
  const first = await service.check({ root })
  const preview = await service.simulate({ root }, { requires: { slack: 3 } })
  const again = await service.check({ root })
  assert.deepEqual(first.diagnostics, [search(2), unrelated])
  assert.deepEqual(preview, {
    minimums: { slack: 3 },
    sources: { slack: 'requires' },
    diagnostics: [unrelated],
  })
  assert.deepEqual(again, first)
  assert.deepEqual(tree(root), before)
})

// Acceptance test 2: a preview matches a fresh check of a copy with the change saved, and a
// failed preview leaves nothing behind for the next check or preview.
test('aPreviewMatchesAFreshCheckOfTheSavedChangeAndAFailedOneLeavesNothing', async t => {
  const root = project(t)
  const service = compiler(t)
  const original = await service.check({ root })
  const preview = await service.simulate({ root }, { requires: { slack: 3 } })
  const fresh = await compiler(t).check({ root: applied(t, root, 3) })
  assert.deepEqual(preview, fresh)

  await assert.rejects(
    service.simulate({ root }, { requires: { slack: 0 } }),
    new ManifestError('badRequiresRevision', 'requires.slack'),
  )
  await assert.rejects(
    service.simulate({ root }, { requires: { Teams: 1 } }),
    new ManifestError('badRequiresName', 'requires.Teams'),
  )
  assert.deepEqual(await service.check({ root }), original)
  assert.deepEqual(await service.simulate({ root }, { requires: { slack: 3 } }), preview)
})

// A manifest the build would refuse fails the check with the build's own error, and a proposed
// change with a bad shape fails the preview the same way, as the manifest it would leave fails the
// build: requires as written, so "3" isn't taken for 3, an empty one, and a name that isn't one.
// A file that isn't JSON at all is the build's notJSON too, and only a missing file gets the
// compiler's own reason.
test('aManifestTheBuildWouldRefuseFailsTheCheckAndThePreviewAsTheBuildDoes', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'bifrost-module.json')
  const manifest = JSON.parse(readFileSync(fixture, 'utf8'))
  const refusals: [unknown, ManifestError][] = [
    ['3', new ManifestError('badRequiresRevision', 'requires.slack')],
    [2.5, new ManifestError('badRequiresRevision', 'requires.slack')],
    [0, new ManifestError('badRequiresRevision', 'requires.slack')],
    [10000, new ManifestError('badRequiresRevision', 'requires.slack')],
  ]
  for (const [slack, refusal] of refusals) {
    const requires = { slack }
    const files = { 'bifrost-module.json': JSON.stringify({ ...manifest, requires }) }
    const root = project(t, { files })
    assert.throws(() => readManifest(root), refusal)
    await assert.rejects(compiler(t).check({ root }), refusal)
    const good = project(t)
    const asWritten = requires as unknown as Record<string, number>
    await assert.rejects(compiler(t).simulate({ root: good }, { requires: asWritten }), refusal)
  }
  const shapes: [unknown, ManifestError][] = [
    [[], new ManifestError('badRequires')],
    [{}, new ManifestError('badRequires')],
    [{ Teams: 1 }, new ManifestError('badRequiresName', 'requires.Teams')],
  ]
  for (const [requires, refusal] of shapes) {
    const files = { 'bifrost-module.json': JSON.stringify({ ...manifest, requires }) }
    const root = project(t, { files })
    assert.throws(() => readManifest(root), refusal)
    await assert.rejects(compiler(t).check({ root }), refusal)
  }
  const proposed = [] as unknown as Record<string, number>
  await assert.rejects(
    compiler(t).simulate({ root: project(t) }, { requires: proposed }),
    new ManifestError('badRequires'),
  )
  // The rest of the manifest is checked as the build checks it too.
  const older = project(t, { files: { 'bifrost-module.json': '{ "requires": { "slack": 2 } }' } })
  await assert.rejects(compiler(t).check({ root: older }), new ManifestError('olderFramework'))
  const broken = project(t, { files: { 'bifrost-module.json': '{ "requires": ' } })
  await assert.rejects(compiler(t).check({ root: broken }), new ManifestError('notJSON'))
  const root = project(t)
  rmSync(join(root, 'src', 'module.tsx'))
  await assert.rejects(
    compiler(t).check({ root }),
    new ModuleCompilerError(`There's no src/module.tsx in ${root}.`),
  )
})

// A requires entry the SDK can't meet is BF-CAP-002 on the manifest, in a check and in a preview
// alike: a revision above the newest the catalogue has, which still counts as written, so every
// call is direct, and a capability it doesn't know, which counts for nothing. A preview that asks
// for either matches a fresh check of the manifest with it saved.
test('aRequirementTheSdkCantMeetIsBfCap002InACheckAndAPreviewAlike', async t => {
  const newer: ModuleDiagnostic = {
    code: 'BF-CAP-002',
    category: 'error',
    file: 'bifrost-module.json',
    line: null,
    column: null,
    message: 'requires.slack exceeds SDK support (4 requested, 3 supported).',
    capability: 'slack',
    requested: 4,
    supported: 3,
  }
  const unknown: ModuleDiagnostic = {
    code: 'BF-CAP-002',
    category: 'error',
    file: 'bifrost-module.json',
    line: null,
    column: null,
    message: "requires.teams isn't a capability. Known: slack.",
    capability: 'teams',
    requested: 1,
    supported: null,
  }
  const root = project(t)
  const service = compiler(t)
  await service.check({ root })
  const raised = await service.simulate({ root }, { requires: { slack: 4 } })
  assert.deepEqual(raised, {
    minimums: { slack: 4 },
    sources: { slack: 'requires' },
    diagnostics: [newer, unrelated],
  })
  assert.deepEqual(raised, await compiler(t).check({ root: applied(t, root, 4) }))
  const teams = await service.simulate({ root }, { requires: { teams: 1 } })
  assert.deepEqual(teams, {
    minimums: { slack: 2 },
    sources: { slack: 'requires' },
    diagnostics: [unknown, search(2), unrelated],
  })
  const saved = applied(t, root, { slack: 2, teams: 1 })
  assert.deepEqual(teams, await compiler(t).check({ root: saved }))
})

// BF-CAP-002 comes in the order of the capabilities' names, by code point, whatever order the
// manifest's requires has them in, so a preview that adds entries reads exactly as a fresh check of
// the manifest saved with them, however its keys were written. The preview merges its four after
// the fixture's own slack.
const fourUnmet = { teams: 1, slack: 4, github: 2, calendar: 1 }

test('bfCap002ComesInCapabilityNameOrder', async t => {
  const preview = await compiler(t).simulate({ root: project(t) }, { requires: fourUnmet })
  const unmet = preview.diagnostics.flatMap(each =>
    each.code === 'BF-CAP-002' ? [each.capability] : [],
  )
  assert.deepEqual(unmet, ['calendar', 'github', 'slack', 'teams'])
})

const savedOrders = [
  {
    written: 'in the order the preview merges them',
    requires: { slack: 4, teams: 1, github: 2, calendar: 1 },
  },
  { written: 'in name order', requires: { calendar: 1, github: 2, slack: 4, teams: 1 } },
  { written: 'in neither order', requires: { teams: 1, calendar: 1, slack: 4, github: 2 } },
]

describe.each(savedOrders)('with requires saved $written', ({ requires }) => {
  test('aPreviewOfThemMatchesAFreshCheck', async t => {
    const root = project(t)
    const preview = await compiler(t).simulate({ root }, { requires: fourUnmet })
    const saved = await compiler(t).check({ root: applied(t, root, requires) })
    assert.deepEqual(saved, preview)
  })
})

// Each source of a minimum decides it on its own, and a tie goes to the most fundamental of them,
// the baseline, then a permission, then requires, as that's the one
// that would still guarantee the revision without the others. The catalogue's slack-read is
// brought in at Slack 2 where a case says so, which the real catalogue can't show, as its
// slack-read came no later than its Slack baseline. The module calls thread, from Slack 2, and
// search, from Slack 3, so the calls left unguarded say what the minimum is. Every case is the same
// from a check of the saved manifest, from a preview of a project without requires that proposes
// the case's, which raises requires to tie with a permission or past it in two of them, and from a
// preview of the saved manifest with nothing to change.
const minimumCases: {
  readonly name: string
  readonly catalogue: { readonly baseline?: number; readonly slackRead?: number }
  readonly permissions: readonly string[]
  readonly requires: number | null
  readonly minimum: number
  readonly source: 'baseline' | 'permission' | 'requires'
}[] = [
  {
    name: 'the baseline alone',
    catalogue: { baseline: 2 },
    permissions: [],
    requires: null,
    minimum: 2,
    source: 'baseline',
  },
  {
    name: 'a permission the manifest leaves out',
    catalogue: { slackRead: 2 },
    permissions: [],
    requires: null,
    minimum: 1,
    source: 'baseline',
  },
  {
    name: 'a permission above the baseline',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read'],
    requires: null,
    minimum: 2,
    source: 'permission',
  },
  {
    name: 'an optional permission above the baseline',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read?'],
    requires: null,
    minimum: 1,
    source: 'baseline',
  },
  {
    name: 'an optional permission above requires',
    catalogue: { slackRead: 3 },
    permissions: ['slack-read?'],
    requires: 2,
    minimum: 2,
    source: 'requires',
  },
  {
    name: 'an optional permission tied with requires',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read?'],
    requires: 2,
    minimum: 2,
    source: 'requires',
  },
  {
    name: 'requires above both',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read'],
    requires: 3,
    minimum: 3,
    source: 'requires',
  },
  {
    name: 'requires below a permission',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read'],
    requires: 1,
    minimum: 2,
    source: 'permission',
  },
  {
    name: 'requires below the baseline',
    catalogue: { baseline: 2 },
    permissions: [],
    requires: 1,
    minimum: 2,
    source: 'baseline',
  },
  {
    name: 'the baseline tied with a permission',
    catalogue: { baseline: 2, slackRead: 2 },
    permissions: ['slack-read'],
    requires: null,
    minimum: 2,
    source: 'baseline',
  },
  {
    name: 'a permission tied with requires',
    catalogue: { slackRead: 2 },
    permissions: ['slack-read'],
    requires: 2,
    minimum: 2,
    source: 'permission',
  },
  {
    name: 'the baseline tied with requires',
    catalogue: { baseline: 2 },
    permissions: [],
    requires: 2,
    minimum: 2,
    source: 'baseline',
  },
  {
    name: 'all three tied',
    catalogue: { baseline: 2, slackRead: 2 },
    permissions: ['slack-read'],
    requires: 2,
    minimum: 2,
    source: 'baseline',
  },
]

test('eachSourceDecidesTheMinimumOnItsOwnAndATieGoesToTheMostFundamental', async t => {
  const calls = [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    "export const thread = bifrost.slack.thread('C1', '1')",
    "export const search = bifrost.slack.search('query')",
    '',
  ].join('\n')
  const files = { 'src/module.tsx': calls }
  for (const each of minimumCases) {
    const against = catalogueWith(each.catalogue)
    const { permissions, minimum, source } = each
    const root = project(t, { files, permissions, slack: each.requires })
    const checked = await compiler(t, against).check({ root })
    const unguarded = [
      ['slack.thread', 2],
      ['slack.search', 3],
    ].filter(([, introduced]) => Number(introduced) > minimum)
    assert.deepEqual(
      {
        minimums: checked.minimums,
        sources: checked.sources,
        found: checked.diagnostics.map(found =>
          found.code === 'BF-CAP-001'
            ? [found.operation, found.minimum, found.source]
            : [found.code, found.line],
        ),
      },
      {
        minimums: { slack: minimum },
        sources: { slack: source },
        found: unguarded.map(([operation]) => [operation, minimum, source]),
      },
      each.name,
    )
    const without = project(t, { files, permissions, slack: null })
    const requires: Record<string, number> = each.requires === null ? {} : { slack: each.requires }
    const proposed = await compiler(t, against).simulate({ root: without }, { requires })
    assert.deepEqual(proposed, checked, `${each.name}, proposed`)
    const unchanged = await compiler(t, against).simulate({ root }, { requires: {} })
    assert.deepEqual(unchanged, checked, `${each.name}, unchanged`)
  }
})

// The compiler hands back a derived snapshot's old program unless the program is rebuilt, which
// left a preview stale both ways round. Each direction, with incremental off and on: the preview
// matches a fresh check of the saved change, the check afterwards is unchanged, and the unrelated
// error is in every result.
for (const incremental of [false, true]) {
  for (const [from, to] of [
    [2, 3],
    [3, 2],
  ] as const) {
    const direction = from === 2 ? 'OptionalToRequired' : 'RequiredToOptional'
    const name = `aPreviewIsNeverStale${direction}`
    test(incremental ? `${name}Incremental` : name, async t => {
      const root = project(t, { slack: from, compilerOptions: { incremental } })
      const expected = (minimum: number) => (minimum === 2 ? [search(2), unrelated] : [unrelated])
      const service = compiler(t)
      const original = await service.check({ root })
      assert.deepEqual(original.diagnostics, expected(from))
      const preview = await service.simulate({ root }, { requires: { slack: to } })
      assert.deepEqual(preview.diagnostics, expected(to))
      assert.deepEqual(preview, await compiler(t).check({ root: applied(t, root, to) }))
      assert.deepEqual(await service.check({ root }), original)
    })
  }
}

// What a preview can't tell from the files the baseline read: a module the check couldn't find
// that's there now, and a package whose package.json points its types at another file. Each is
// made after the check, outside the tsconfig's include, so the check's stamps don't see it.
const moved = {
  'src/extra.ts': "import { size } from '../newlib'\n\nexport const sized: number = size\n",
  'node_modules/dep/package.json': '{ "name": "dep", "types": "./number.d.ts" }\n',
  'node_modules/dep/number.d.ts': 'export declare const value: number\n',
  'node_modules/dep/text.d.ts': 'export declare const value: string\n',
  'src/dep.ts': "import { value } from 'dep'\n\nexport const used: number = value\n",
}
function moveOn(root: string): void {
  writeFileSync(join(root, 'newlib.ts'), 'export const size = 1\n')
  writeFileSync(
    join(root, 'node_modules', 'dep', 'package.json'),
    '{ "name": "dep", "types": "./text.d.ts" }\n',
  )
}
const codes = (result: Diagnostics) => result.diagnostics.map(each => each.code)

// Each preview after the change matches a fresh check of a copy with the same requirement saved,
// both ways round, and the check after them sees the project as it is now.
test('aPreviewSeesWhatChangedOnDiskSinceTheCheck', async t => {
  const root = project(t, { files: moved })
  const service = compiler(t)
  assert.deepEqual(codes(await service.check({ root })), ['TS2307', 'BF-CAP-001', 'TS2322'])
  moveOn(root)
  for (const slack of [3, 2, 3]) {
    const preview = await service.simulate({ root }, { requires: { slack } })
    assert.deepEqual(
      preview,
      await compiler(t).check({ root: applied(t, root, slack) }),
      `Slack ${slack}`,
    )
  }
  const now = await service.check({ root })
  assert.deepEqual(codes(now), ['TS2322', 'BF-CAP-001', 'TS2322'])
  assert.deepEqual(now, await compiler(t).check({ root: applied(t, root, 2) }))
})

// The same when the SDK's import leads nowhere, which checks the project without a client file to
// replace.
test('aPreviewWithoutTheSdkSeesWhatChangedOnDiskToo', async t => {
  // With no SDK there's no module config to extend, so the project keeps its own copy.
  const root = project(t, { files: { ...moved, 'tsconfig.json': selfContainedTsconfig() } })
  rmSync(join(root, 'node_modules', sdk.specifier))
  const service = compiler(t)
  const before = codes(await service.check({ root }))
  assert.ok(before.filter(code => code === 'TS2307').length === 2, before.join(' '))
  moveOn(root)
  const preview = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(preview, await compiler(t).check({ root: applied(t, root, 3) }))
  assert.ok(codes(preview).includes('TS2322'), codes(preview).join(' '))
})

test('previewsInARowEachGiveTheirOwnAnswer', async t => {
  const root = project(t)
  const service = compiler(t)
  await service.check({ root })
  for (const slack of [3, 2, 3, 1, 3, 2]) {
    const preview = await service.simulate({ root }, { requires: { slack } })
    const expected: ModuleDiagnostic[] = slack === 3 ? [unrelated] : [search(slack), unrelated]
    const sources = { slack: slack === 1 ? 'baseline' : 'requires' }
    // Requiring Slack 1 asks for no more than the baseline gives, so it sets no minimum.
    const redundant = slack === 1 ? { redundant: ['slack'] } : {}
    assert.deepEqual(
      preview,
      { minimums: { slack }, sources, ...redundant, diagnostics: expected },
      `Slack ${slack}`,
    )
  }
  // Every preview derived from the one baseline, so there's still just one compiler.
  assert.equal(await compilerProcesses(1), 1)
})

// The baseline a check makes keeps its own program and answer however many derived checks run
// beside it, which the adapter shows directly.
test('theBaselineKeepsItsAnswerAfterDerivedChecks', t => {
  for (const incremental of [false, true]) {
    const root = project(t, { compilerOptions: { incremental } })
    const declarations = (slack: number) =>
      clientDeclarations(catalogue, sdk, minimumsFor({ slack }, catalogue)).text
    const session = CompilerSession.open(root)
    try {
      session.load(
        {
          root,
          tsconfig: join(root, 'tsconfig.json'),
          entry: join(root, 'src', 'module.tsx'),
        },
        sdk,
      )
      session.baseline(declarations(2))
      const codes = (found: { diagnostics: { code: number }[] }) =>
        found.diagnostics.map(each => each.code)
      assert.deepEqual(codes(session.diagnostics()), [2722, 2322])
      assert.deepEqual(codes(session.derive(declarations(3))), [2322])
      assert.deepEqual(codes(session.diagnostics()), [2722, 2322])
      assert.deepEqual(codes(session.derive(declarations(1))), [2722, 2322])
      assert.deepEqual(codes(session.derive(declarations(3))), [2322])
      assert.deepEqual(codes(session.diagnostics()), [2722, 2322])
    } finally {
      session.close()
    }
  }
})

// The baseline's own files are stamped from the text the program read, so an edit that lands
// while a check runs, after TypeScript has read the file, leaves the session out of date rather
// than taken for what was checked. Here the edit is made from inside the compiler's read.
test('anEditDuringTheCheckIsntTakenForWhatItChecked', t => {
  const root = project(t)
  const entry = join(root, 'src', 'module.tsx')
  const files = { root, tsconfig: join(root, 'tsconfig.json'), entry }
  let edited = false
  const fs: FileSystemCallbacks = {
    directoryExists: serverFS.useOS,
    fileExists: serverFS.useOS,
    getAccessibleEntries: serverFS.useOS,
    realpath: serverFS.useOS,
    stat: serverFS.useOS,
    writeFile: serverFS.error,
    removeFile: serverFS.error,
    readFile: name => {
      if (name !== entry || edited) return serverFS.useOS
      edited = true
      const text = readFileSync(entry, 'utf8')
      writeFileSync(entry, `${text}export const later = 1\n`)
      return text
    },
  }
  // The session's constructor is private, so this goes round it to hand the compiler these reads.
  const session: CompilerSession = Reflect.construct(CompilerSession, [new API({ cwd: root, fs })])
  try {
    session.load(files, sdk)
    session.baseline(clientDeclarations(catalogue, sdk, minimumsFor({ slack: 2 }, catalogue)).text)
    assert.equal(edited, true)
    assert.equal(session.isCurrent(files, sdk), false)
  } finally {
    session.close()
  }
})

// An author can change a module file, the tsconfig or the manifest between a check and a preview,
// and the preview after each matches a fresh check of the project as it is now.
test('aPreviewSeesAnEditToTheModuleItsSettingsOrItsManifest', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'src', 'module.tsx')
  const main = readFileSync(fixture, 'utf8')
  const late = `${main}\nexport const late = bifrost.slack.search('late')\n`
  const edits: [string, ProjectChanges][] = [
    ['a module file', { files: { 'src/module.tsx': late } }],
    ['the tsconfig', { compilerOptions: { strictNullChecks: false } }],
    ['the manifest', { slack: 3 }],
  ]
  for (const [name, change] of edits) {
    const root = project(t)
    const service = compiler(t)
    const first = await service.check({ root })
    edit(root, change)
    const preview = await service.simulate({ root }, { requires: {} })
    assert.notDeepEqual(preview, first, name)
    const saved = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
    const fresh = await compiler(t).check({ root: applied(t, root, saved.requires.slack) })
    assert.deepEqual(preview, fresh, name)
  }
})

// A preview straight after a check, with nothing changed, builds on the check's program: the
// session is still current, so no new one is opened or loaded and the preview derives from the
// check's baseline, and it answers as a fresh compiler's preview does. The fixture's SDK is linked
// in from a store outside any node_modules, as a workspace's framework is, and the client file the
// program holds in place of its own once left every such session out of date.
test('aPreviewAfterACheckBuildsOnTheChecksProgram', async t => {
  const root = project(t)
  const opened = vi.spyOn(CompilerSession, 'open')
  const current = vi.spyOn(CompilerSession.prototype, 'isCurrent')
  const baselines = vi.spyOn(CompilerSession.prototype, 'baseline')
  const derived = vi.spyOn(CompilerSession.prototype, 'derive')
  const options = { files: true, fingerprint: true }
  const service = compiler(t)
  await service.check({ root }, options)
  const preview = await service.simulate({ root }, { requires: { slack: 3 } }, options)
  assert.deepEqual(
    current.mock.results.map(each => each.value),
    [true],
  )
  const counts = [opened, baselines, derived].map(spy => spy.mock.calls.length)
  assert.deepEqual(counts, [1, 1, 1])
  const fresh = await compiler(t).simulate({ root }, { requires: { slack: 3 } }, options)
  assert.deepEqual(preview, fresh)
})

// What does and doesn't count as a call to the SDK. The module's calls, line by line.
const cases = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  "import { bifrost as wrapped } from '~/sdk'",
  '',
  'type Other = { search?: (q: string) => Promise<string> }',
  'export async function cases(query: string, other: Other) {',
  "  await bifrost.slack.thread('C1', '1')",
  '  await bifrost.slack.search(query)',
  '  const search = bifrost.slack.search',
  '  if (search) await search(query)',
  '  if (bifrost.slack.search) await bifrost.slack.search(query)',
  '  const { search: find } = bifrost.slack',
  '  await find(query)',
  '  const held = bifrost.slack.search',
  '  await held(query)',
  '  await wrapped.slack.search(query)',
  '  await other.search(query)',
  '  let later = bifrost.slack.search',
  '  await later(query)',
  "  const maybe = query === '' ? undefined : bifrost.slack.search",
  '  await maybe(query)',
  '  later = undefined',
  '}',
  '',
  "export const count: number = 'one'",
  '',
]

test('theCompilerTellsTheSdksCallsFromEverythingElse', async t => {
  const root = project(t, {
    files: {
      'src/module.tsx': cases.join('\n'),
      'src/sdk.ts': "export { bifrost } from '@bifrost-modules/module-framework'\n",
    },
  })
  const { diagnostics } = await compiler(t).check({ root })
  const at = (snippet: string) => cases.findIndex(line => line.includes(snippet)) + 1
  const found = diagnostics.map(each => [each.code, each.line, each.column])
  const undefinedCall = "Cannot invoke an object which is possibly 'undefined'."
  assert.deepEqual(found, [
    // Called directly, through a destructured alias, through a const that holds it and through
    // a module that passes the client on, the call is the SDK's.
    ['BF-CAP-001', at('await bifrost.slack.search'), 23],
    ['BF-CAP-001', at('await find'), 9],
    ['BF-CAP-001', at('await held'), 9],
    ['BF-CAP-001', at('await wrapped'), 23],
    // A method of the same name on another object is TypeScript's error and nothing more, and so
    // is a call whose source can't be pinned down: a let, which could change, and a conditional.
    ['TS2722', at('await other'), 9],
    ['TS2722', at('await later'), 9],
    ['TS2722', at('await maybe'), 9],
    ['TS2322', at('export const count'), 14],
  ])
  for (const each of diagnostics.filter(each => each.code === 'TS2722')) {
    assert.ok('message' in each && each.message === undefinedCall)
  }
  // A call the minimum guarantees and the two guarded calls find nothing. At Slack 3 search is
  // guaranteed too, so only TypeScript's own errors are left: the other object's method, the
  // conditional, which can still be undefined, and the let, which now can't take undefined.
  const raised = await compiler(t).simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(
    raised.diagnostics.map(each => [each.code, each.line]),
    [
      ['TS2722', at('await other')],
      ['TS2722', at('await maybe')],
      ['TS2322', at('later = undefined')],
      ['TS2322', at('export const count')],
    ],
  )
})

// A position counts UTF-16 code units, as TypeScript's own and an editor's do, so a call after
// accented letters and an emoji, which is two units, is still found, at the column an editor shows:
// 68 here, where counting characters would give 67 and counting UTF-8 bytes 72.
test('aColumnCountsUtf16CodeUnits', async t => {
  const line =
    "const note = '\u00e9\u{1F600}\u00fc'; export function find() { return " +
    "bifrost.slack.search('x') }"
  const text = `import { bifrost } from '@bifrost-modules/module-framework'\n\n${line}\n`
  const root = project(t, { files: { 'src/module.tsx': text } })
  const { diagnostics } = await compiler(t).check({ root })
  assert.deepEqual(
    diagnostics.map(each => [each.code, each.line, each.column]),
    [['BF-CAP-001', 3, 68]],
  )
})

// When a call sets a declaration whose type TypeScript works out from it, TypeScript reports the
// callee as possibly undefined a second time, as "'x' is possibly 'undefined'" for a name and
// "Object is possibly 'undefined'" for anything else. That's the same call, so it goes into the
// call's one BF-CAP-001, which also covers a callee in parentheses or one named in brackets. A read
// from the call that isn't a call of it, such as bind, fails on an older host just the same, so
// its one error is BF-CAP-001 too. The same errors about anything else stay as TypeScript gave
// them.
const twins = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  "export const direct = bifrost.slack.search('x')",
  "export const awaited = await bifrost.slack.search('x')",
  "export const wrapped = (bifrost.slack.search)('x')",
  "export const named = bifrost.slack['search']('x')",
  "export class Holder { found = bifrost.slack.search('x') }",
  "export const inside = String(bifrost.slack?.search('x'))",
  'export const bound = bifrost.slack.search.bind(null)',
  'declare const other: { search?: (q: string) => Promise<string> }',
  "export const unrelated = other.search('x')",
  '',
]

test('aCallsSecondPossiblyUndefinedErrorGoesIntoItsBfCap001', async t => {
  const root = project(t, { files: { 'src/module.tsx': twins.join('\n') } })
  const at = (snippet: string) => twins.findIndex(line => line.includes(snippet)) + 1
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.deepEqual(
    checked.diagnostics.map(each => [each.code, each.line, each.column]),
    [
      ['BF-CAP-001', at('direct'), 37],
      ['BF-CAP-001', at('awaited'), 44],
      ['BF-CAP-001', at('wrapped'), 39],
      ['BF-CAP-001', at('named'), 36],
      ['BF-CAP-001', at('Holder'), 45],
      ['BF-CAP-001', at('inside'), 45],
      // A read from the call rather than a call, at the call's name all the same.
      ['BF-CAP-001', at('bound'), 36],
      // Another object's method, with both of TypeScript's errors.
      ['TS2722', at('unrelated'), 26],
      ['TS18048', at('unrelated'), 26],
    ],
  )
  const raised = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(
    raised.diagnostics.map(each => [each.code, each.line]),
    [
      ['TS2722', at('unrelated')],
      ['TS18048', at('unrelated')],
    ],
  )
})

// A // @ts-ignore or // @ts-expect-error above an unguarded call hides TypeScript's error, but the
// call still fails on a host that lacks it, so it's still BF-CAP-001, saying which directive hid
// it. Every other error a directive hides stays hidden, and a mention of a directive that isn't
// one hides nothing, as TypeScript has it.
const directives = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export async function calls() {',
  '  // @ts-ignore',
  "  await bifrost.slack.search('ignored')",
  '  // @ts-expect-error: older hosts lack it',
  "  await bifrost.slack.search('expected')",
  '  /* @ts-ignore */',
  "  await bifrost.slack['search']('block')",
  '  /** @ts-ignore */',
  "  await bifrost.slack.search('doc')",
  '  // @ts-expect-error',
  "  const wrong: number = 'unrelated'",
  "  const note = '// @ts-ignore'",
  "  await bifrost.slack.search('after a string')",
  '  // see @ts-ignore in the handbook',
  "  await bifrost.slack.search('after a mention')",
  '  return [wrong, note]',
  '}',
  '',
  '// @ts-ignore',
  "export const top = bifrost.slack.search('top')",
  'export const view = <Text>{/* @ts-ignore */}',
  "  {bifrost.slack.search('jsx')}</Text>",
  'function Text(_: { readonly children?: unknown }): null { return null }',
  '',
]

const atDirective = (snippet: string) => directives.findIndex(line => line.includes(snippet)) + 1
const hiddenBy = (each: ModuleDiagnostic) => [
  each.code,
  each.line,
  'suppressedBy' in each ? each.suppressedBy : undefined,
]
const hiddenCalls = [
  ['BF-CAP-001', atDirective("'ignored'"), 'ts-ignore'],
  ['BF-CAP-001', atDirective("'expected'"), 'ts-expect-error'],
  ['BF-CAP-001', atDirective("'block'"), 'ts-ignore'],
  ['BF-CAP-001', atDirective("'doc'"), 'ts-ignore'],
  ['BF-CAP-001', atDirective("'after a string'"), undefined],
  ['BF-CAP-001', atDirective("'after a mention'"), undefined],
  ['BF-CAP-001', atDirective("'top'"), 'ts-ignore'],
  ['BF-CAP-001', atDirective("'jsx'"), 'ts-ignore'],
]
// With search guaranteed, the @ts-expect-error over it has nothing left to expect, which
// TypeScript reports, and the one over the unrelated error still hides it.
const unusedDirective = [['TS2578', atDirective('@ts-expect-error: older hosts')]]

test('aCallADirectiveHidesFromTypeScriptIsStillBfCap001', async t => {
  const root = project(t, { files: { 'src/module.tsx': directives.join('\n') } })
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.deepEqual(checked.diagnostics.map(hiddenBy), hiddenCalls)
  const raised = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(
    raised.diagnostics.map(each => [each.code, each.line]),
    unusedDirective,
  )
  assert.deepEqual(raised, await compiler(t).check({ root: applied(t, root, 3) }))
})

// The other way round, a preview finds the calls a directive hides with a second check of its
// own, made from the preview's declarations: a module that requires Slack 3 has nothing hidden,
// and a preview of Slack 2 gets every hidden call, as a fresh check of the saved change does.
test('aPreviewOfAnOlderMinimumFindsTheCallsADirectiveHides', async t => {
  const root = project(t, { slack: 3, files: { 'src/module.tsx': directives.join('\n') } })
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.deepEqual(
    checked.diagnostics.map(each => [each.code, each.line]),
    unusedDirective,
  )
  const lowered = await service.simulate({ root }, { requires: { slack: 2 } })
  assert.deepEqual(lowered.diagnostics.map(hiddenBy), hiddenCalls)
  assert.deepEqual(lowered, await compiler(t).check({ root: applied(t, root, 2) }))
})

// Every snapshot the session derives, for a preview and for the second check a directive brings,
// is released before the call returns, so the baseline's is the only one left open. Snapshot's
// update is wrapped to see what it hands out; TypeScript makes it an own method of each snapshot
// the first time it's read, so the wrapper puts itself there instead.
test('theSessionReleasesEverySnapshotItDerives', t => {
  const handed: Snapshot[] = []
  const update = Object.getOwnPropertyDescriptor(Snapshot.prototype, 'update')
  const real = update?.get
  assert.ok(update !== undefined && real !== undefined, 'Snapshot.update is no longer a getter')
  t.onTestFinished(() => {
    Object.defineProperty(Snapshot.prototype, 'update', update)
  })
  Object.defineProperty(Snapshot.prototype, 'update', {
    configurable: true,
    get(this: Snapshot) {
      const made = real.call(this) as (params: unknown) => Snapshot
      const recorded = (params: unknown) => {
        const snapshot = made(params)
        handed.push(snapshot)
        return snapshot
      }
      Object.defineProperty(this, 'update', { configurable: true, value: recorded })
      return recorded
    },
  })
  const root = project(t, { files: { 'src/module.tsx': directives.join('\n') } })
  const declarations = (slack: number) =>
    clientDeclarations(catalogue, sdk, minimumsFor({ slack }, catalogue)).text
  const session = CompilerSession.open(root)
  try {
    session.load(filesOf(root), sdk)
    session.baseline(declarations(2))
    assert.equal(session.diagnostics().diagnostics.length, hiddenCalls.length)
    assert.equal(session.derive(declarations(3)).diagnostics.length, unusedDirective.length)
    // The check's second program, then the preview's own snapshot and its second program.
    assert.deepEqual(
      handed.map(each => each.isDisposed()),
      [true, true, true],
    )
  } finally {
    session.close()
  }
})

// A second copy of the SDK keeps its own client, where every call is there, so a file that
// reaches one, through a nested node_modules or a path mapping under another name, would get its
// calls through unchecked. The check refuses it rather than pass them. A copy with the same name
// and version is one package to TypeScript, which reads it as the first, so its calls are checked
// as usual.
test('aSecondCopyOfTheSdkIsRefusedWhereverItsReached', async t => {
  const call = "export function old() {\n  return bifrost.slack.search('old')\n}\n"
  const refusal = new ModuleCompilerError(
    "@bifrost-modules/module-framework at ../store/sdk-copy isn't the copy src/module.tsx " +
      'resolves. Keep one copy installed, and check tsconfig paths.',
  )
  const withCopy = (files: Record<string, string>, version: string) => {
    const root = project(t, { files })
    const store = join(root, '..', 'store')
    cpSync(join(store, 'sdk'), join(store, 'sdk-copy'), { recursive: true })
    const manifest = join(store, 'sdk-copy', 'package.json')
    const saved = JSON.parse(readFileSync(manifest, 'utf8'))
    writeFileSync(manifest, JSON.stringify({ ...saved, version }))
    return { root, store }
  }
  const nested = (version: string) => {
    const made = withCopy(
      {
        'src/legacy/old.ts':
          `import { bifrost } from '@bifrost-modules/module-framework'\n\n` + call,
      },
      version,
    )
    const scope = join(made.root, 'src', 'legacy', 'node_modules', '@bifrost-modules')
    mkdirSync(scope, { recursive: true })
    symlinkSync(join(made.store, 'sdk-copy'), join(scope, 'module-framework'))
    return made.root
  }

  const same = await compiler(t).check({ root: nested('0.0.0') })
  assert.deepEqual(
    same.diagnostics.map(each => [each.code, each.file]),
    [
      ['BF-CAP-001', 'src/legacy/old.ts'],
      ['BF-CAP-001', 'src/module.tsx'],
      ['TS2322', 'src/module.tsx'],
    ],
  )

  const other = nested('0.0.1')
  await assert.rejects(compiler(t).check({ root: other }), refusal)
  await assert.rejects(compiler(t).simulate({ root: other }, { requires: { slack: 3 } }), refusal)

  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'tsconfig.json')
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const paths = { ...own.compilerOptions.paths, 'old-sdk': ['../store/sdk-copy/lib/index.d.ts'] }
  const mapped = withCopy(
    {
      'src/old.ts': `import { bifrost } from 'old-sdk'\n\n${call}`,
      'tsconfig.json': JSON.stringify({
        ...own,
        compilerOptions: { ...own.compilerOptions, paths },
      }),
    },
    '0.0.0',
  )
  await assert.rejects(compiler(t).check({ root: mapped.root }), refusal)

  // A file that only imports a type from another copy is refused too, as the program holds the
  // copy's files all the same.
  const typeOnly = withCopy(
    {
      'src/old.ts': "import type { SlackPage } from 'old-sdk'\n\nexport type Old = SlackPage\n",
      'tsconfig.json': JSON.stringify({
        ...own,
        compilerOptions: { ...own.compilerOptions, paths },
      }),
    },
    '0.0.1',
  )
  await assert.rejects(compiler(t).check({ root: typeOnly.root }), refusal)

  // An entry that resolves no SDK at all can still have a file that reaches a copy.
  const unresolved = nested('0.0.1')
  rmSync(join(unresolved, 'node_modules', sdk.specifier))
  await assert.rejects(
    compiler(t).check({ root: unresolved }),
    new ModuleCompilerError(
      "src/module.tsx doesn't resolve @bifrost-modules/module-framework, but another file " +
        'reaches a copy at ../store/sdk-copy. Install one copy, and check tsconfig paths.',
    ),
  )
})

// A package is the folder of the nearest package.json with a name, by its real path. So a second
// copy that keeps a nameless lib/package.json is still refused, and the SDK's own folder reached
// through another link isn't taken for a second copy, unless preserveSymlinks makes the program
// read its client again under that path, where the check can't replace it.
test('aCopyIsKnownByTheRealFolderOfItsNamedPackage', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'tsconfig.json')
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const settings = (options: Record<string, unknown>) =>
    JSON.stringify({ ...own, compilerOptions: { ...own.compilerOptions, ...options } })
  const old =
    "import { bifrost } from '@bifrost-modules/module-framework'\n\n" +
    "export function old() {\n  return bifrost.slack.search('old')\n}\n"
  // The project with src/legacy/old.ts reaching the SDK, or a copy of it, through its own link.
  const linked = (options: Record<string, unknown>, copy?: (folder: string) => void) => {
    const files = { 'src/legacy/old.ts': old, 'tsconfig.json': settings(options) }
    const root = project(t, { files })
    let target = join(root, '..', 'store', 'sdk')
    if (copy !== undefined) {
      const made = `${target}-copy`
      cpSync(target, made, { recursive: true })
      copy(made)
      target = made
    }
    const scope = join(root, 'src', 'legacy', 'node_modules', '@bifrost-modules')
    mkdirSync(scope, { recursive: true })
    symlinkSync(target, join(scope, 'module-framework'))
    return root
  }
  const withPackage = (folder: string, change: (json: Record<string, unknown>) => void) => {
    const manifest = join(folder, 'package.json')
    const json = JSON.parse(readFileSync(manifest, 'utf8'))
    change(json)
    writeFileSync(manifest, JSON.stringify(json))
  }

  const nameless = linked({}, made => {
    withPackage(made, json => (json.version = '0.0.1'))
    writeFileSync(join(made, 'lib', 'package.json'), '{ "type": "module" }\n')
  })
  await assert.rejects(
    compiler(t).check({ root: nameless }),
    new ModuleCompilerError(
      "@bifrost-modules/module-framework at ../store/sdk-copy isn't the copy src/module.tsx " +
        'resolves. Keep one copy installed, and check tsconfig paths.',
    ),
  )

  const both = [
    ['BF-CAP-001', 'src/legacy/old.ts'],
    ['BF-CAP-001', 'src/module.tsx'],
    ['TS2322', 'src/module.tsx'],
  ]
  const found = (result: Diagnostics) => result.diagnostics.map(each => [each.code, each.file])
  for (const options of [{}, { preserveSymlinks: true }]) {
    const sameFolder = linked(options)
    assert.deepEqual(
      found(await compiler(t).check({ root: sameFolder })),
      both,
      JSON.stringify(options),
    )
  }

  const paths = { ...own.compilerOptions.paths, 'sdk-types': ['../store/sdk/lib/types.d.ts'] }
  const typesOnly = project(t, {
    files: {
      'tsconfig.json': settings({ paths, preserveSymlinks: true }),
      'src/page.ts':
        "import type { SlackPage } from 'sdk-types'\n\n" +
        'export const empty: SlackPage = { messages: [] }\n',
    },
  })
  assert.deepEqual(found(await compiler(t).check({ root: typesOnly })), [
    ['BF-CAP-001', 'src/module.tsx'],
    ['TS2322', 'src/module.tsx'],
  ])

  // With preserveSymlinks off the program can still hold the client under a linked spelling, as a
  // root file in the tsconfig's files isn't made real, so the remedy isn't about preserveSymlinks.
  const rooted = linked({})
  withPackage(join(rooted, '..', 'store', 'sdk'), json => delete json.version)
  const spelling = 'src/legacy/node_modules/@bifrost-modules/module-framework'
  const rootedOwn = JSON.parse(readFileSync(join(rooted, 'tsconfig.json'), 'utf8'))
  writeFileSync(
    join(rooted, 'tsconfig.json'),
    JSON.stringify({
      ...rootedOwn,
      files: [`${spelling}/lib/module-client.d.ts`],
    }),
  )
  await assert.rejects(
    compiler(t).check({ root: rooted }),
    new ModuleCompilerError(
      `@bifrost-modules/module-framework is reached at ${spelling} too, where the check can't ` +
        'replace its client. Use one SDK path. Check your imports and tsconfig paths.',
    ),
  )

  // Without a version TypeScript doesn't take the two paths for one package, so with
  // preserveSymlinks on, src/legacy/old.ts gets the client from disk.
  const versionless = linked({ preserveSymlinks: true })
  withPackage(join(versionless, '..', 'store', 'sdk'), json => delete json.version)
  await assert.rejects(
    compiler(t).check({ root: versionless }),
    new ModuleCompilerError(
      '@bifrost-modules/module-framework is reached at ' +
        "src/legacy/node_modules/@bifrost-modules/module-framework too, where the check can't " +
        'replace its client. Turn off preserveSymlinks in tsconfig.json.',
    ),
  )
})

test('aCustomManifestAndEntryAreTheOnesChecked', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project')
  const main = readFileSync(join(fixture, 'src', 'module.tsx'))
  const root = project(t, { files: { 'app/main.tsx': main.toString() } })
  const manifest = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
  writeFileSync(join(root, 'module.json'), JSON.stringify({ ...manifest, requires: { slack: 1 } }))
  // The entry sits outside the tsconfig's include, and is checked all the same.
  const result = await compiler(t).check({ root, manifest: 'module.json', entry: 'app/main.tsx' })
  const capability = result.diagnostics.filter(each => each.code === 'BF-CAP-001')
  assert.deepEqual(
    capability.map(each => [each.file, each.manifest, each.minimum]),
    [
      ['app/main.tsx', 'module.json', 1],
      ['src/module.tsx', 'module.json', 1],
    ],
  )
})

// A solution-style tsconfig only lists other projects, and a module can live in one a tsconfig
// references, so the check uses the project that includes the entry, with its own settings, as an
// editor does, rather than check nothing. Module code that a project the module's own one
// references holds is read but left to that project by TypeScript, so it comes back as BF-CAP-004.
test('theProjectThatIncludesTheEntryIsTheOneChecked', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project')
  const own = JSON.parse(readFileSync(join(fixture, 'tsconfig.json'), 'utf8'))
  const settings = (options: Record<string, unknown> = {}, more: Record<string, unknown> = {}) =>
    JSON.stringify({ ...own, compilerOptions: { ...own.compilerOptions, ...options }, ...more })
  // Projects a tsconfig references have to be composite and emit, as tsc -b needs.
  const built = { composite: true, noEmit: false, emitDeclarationOnly: true, outDir: 'out' }
  const solution = (app: string) => ({
    'tsconfig.json': JSON.stringify({
      files: [],
      references: [
        { path: './missing' },
        { path: './tsconfig.node.json' },
        { path: './tsconfig.app.json' },
      ],
    }),
    'tsconfig.node.json': JSON.stringify({
      compilerOptions: { ...built, strict: false },
      files: [],
    }),
    'tsconfig.app.json': app,
  })
  const app = (options: Record<string, unknown> = {}) => settings({ ...built, ...options })
  const layouts: [string, Record<string, string>][] = [
    ['a solution-style tsconfig', solution(app())],
    [
      'a module in a project the tsconfig references',
      {
        'tsconfig.json': JSON.stringify({
          compilerOptions: { strict: false, types: [], noEmit: true },
          include: ['scripts'],
          references: [{ path: './src' }],
        }),
        'scripts/tool.ts': 'export const tool = 1\n',
        'src/tsconfig.json': settings({ ...built, paths: { '~/*': ['./*'] } }, { include: ['.'] }),
      },
    ],
  ]
  for (const [name, files] of layouts) {
    const root = project(t, { files })
    const service = compiler(t)
    assert.deepEqual((await service.check({ root })).diagnostics, [search(2), unrelated], name)
    const preview = await service.simulate({ root }, { requires: { slack: 3 } })
    assert.deepEqual(preview.diagnostics, [unrelated], name)
    assert.deepEqual(preview, await compiler(t).check({ root: applied(t, root, 3) }), name)
  }

  // The settings that matter are the project's that checks the entry.
  const loose = project(t, { files: solution(app({ strict: false })) })
  const setting = { code: 'BF-CAP-003', file: 'tsconfig.app.json', line: null, column: null }
  assert.deepEqual((await compiler(t).check({ root: loose })).diagnostics, [
    { ...setting, setting: 'strictNullChecks' },
    unrelated,
  ])

  // A solution none of whose projects include the entry has no settings to check it with.
  const orphan = project(t, { files: solution(settings(built, { include: ['elsewhere'] })) })
  await assert.rejects(
    compiler(t).check({ root: orphan }),
    new ModuleCompilerError(
      'No project in tsconfig.json includes src/module.tsx. ' +
        'Add it to the include of the project that builds it.',
    ),
  )

  // Module code a referenced project lists is left to that project, whether the checked project
  // leaves it out or includes it too, as tsc -p does with both, so it's BF-CAP-004 either way. The
  // same goes for the entry when a referenced project lists it.
  const main = readFileSync(join(fixture, 'src', 'module.tsx'), 'utf8')
  const lib = (include: string[]) => ({
    'tsconfig.lib.json': settings({ ...built, outDir: 'out/lib' }, { include }),
    'src/lib/helper.ts':
      "import { bifrost } from '@bifrost-modules/module-framework'\n\n" +
      "export function helper() {\n  return bifrost.slack.search('lib')\n}\n",
    'src/module.tsx': `${main}\nimport { helper } from './lib/helper'\nexport const h = helper\n`,
  })
  const references = [{ path: './tsconfig.lib.json' }]
  const held = (file: string): ModuleDiagnostic => ({
    code: 'BF-CAP-004',
    file,
    line: null,
    column: null,
    reason: 'references',
    project: 'tsconfig.lib.json',
    tsconfig: 'tsconfig.json',
  })
  const helper = held('src/lib/helper.ts')
  const splits: [string, Record<string, string>, ModuleDiagnostic[], ModuleDiagnostic[]][] = [
    [
      'a lib project the checked one excludes',
      {
        ...lib(['src/lib']),
        'tsconfig.json': settings({}, { exclude: ['src/lib'], references }),
      },
      [helper, search(2), unrelated],
      [helper, unrelated],
    ],
    [
      'a lib project the checked one includes too',
      {
        ...lib(['src/lib']),
        'tsconfig.json': settings({}, { references }),
      },
      [helper, search(2), unrelated],
      [helper, unrelated],
    ],
    [
      'a lib project that includes the entry too',
      {
        ...lib(['src']),
        'tsconfig.json': settings({}, { references }),
      },
      [held('src/label.ts'), helper, held('src/module.tsx')],
      [held('src/label.ts'), helper, held('src/module.tsx')],
    ],
  ]
  for (const [name, files, checked, previewed] of splits) {
    const root = project(t, { files })
    const service = compiler(t)
    assert.deepEqual((await service.check({ root })).diagnostics, checked, name)
    const raised = await service.simulate({ root }, { requires: { slack: 3 } })
    assert.deepEqual(raised.diagnostics, previewed, name)
    assert.deepEqual(raised, await compiler(t).check({ root: applied(t, root, 3) }), name)
  }
})

// A module that has been built with tsc -b may have the settings read a referenced project's
// declarations in place of its source. The compiler's program has to read the source whatever the
// settings say, or the project's calls would be left out of the check without a word.
test('aReferencedProjectsSourceIsReadWhateverTheSettingsSay', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project')
  const own = JSON.parse(readFileSync(join(fixture, 'tsconfig.json'), 'utf8'))
  const main = readFileSync(join(fixture, 'src', 'module.tsx'), 'utf8')
  const built = {
    composite: true,
    noEmit: false,
    emitDeclarationOnly: true,
    outDir: 'out/lib',
    rootDir: '.',
  }
  const root = project(t, {
    files: {
      'tsconfig.json': JSON.stringify({
        ...own,
        compilerOptions: { ...own.compilerOptions, disableSourceOfProjectReferenceRedirect: true },
        exclude: ['src/lib'],
        references: [{ path: './tsconfig.lib.json' }],
      }),
      'tsconfig.lib.json': JSON.stringify({
        ...own,
        compilerOptions: { ...own.compilerOptions, ...built },
        include: ['src/lib'],
      }),
      'src/lib/helper.ts':
        "import { bifrost } from '@bifrost-modules/module-framework'\n\n" +
        "export function helper() {\n  return bifrost.slack.search('lib')\n}\n",
      'out/lib/src/lib/helper.d.ts': 'export declare function helper(): Promise<unknown>\n',
      'src/module.tsx': `${main}\nimport { helper } from './lib/helper'\nexport const h = helper\n`,
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    result.diagnostics.map(each => [each.code, each.file]),
    [
      ['BF-CAP-004', 'src/lib/helper.ts'],
      ['BF-CAP-001', 'src/module.tsx'],
      ['TS2322', 'src/module.tsx'],
    ],
  )
})

// At Slack 3 the replaced client says what the SDK's own file does, so every diagnostic is the one
// a plain tsc gives for the project's own settings.
test('theOrdinaryDiagnosticsAreTheOnesTscGives', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      'src/extra.ts': "import { label } from '~/label'\nexport const twice: boolean = label\n",
    },
  })
  const result = await compiler(t).check({ root })
  const tsc = join(import.meta.dirname, '..', 'node_modules', '.bin', 'tsc')
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--noEmit', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  const fromTsc = done.stdout
    .split('\n')
    .filter(line => line !== '')
    .map(line => line.replace(/^(.+)\((\d+),(\d+)\): error (TS\d+): /, '$4 $1:$2:$3 '))
    .sort()
  const fromCheck = result.diagnostics
    .map(each => {
      const message = 'message' in each ? each.message : ''
      return `${each.code} ${each.file}:${each.line}:${each.column} ${message}`
    })
    .sort()
  assert.equal(fromTsc.length, 2)
  assert.deepEqual(fromCheck, fromTsc)
})

// check and simulate run in a process of their own, whose working, home, temporary and cache
// folders are empty ones, with incremental on, which is when tsc would write a .tsbuildinfo, and
// with the compiler's timing report asked for: afterwards the project, all five folders and the
// compiler's own package folders are exactly as they were.
test('aCheckAndItsPreviewsWriteNothingAnywhere', async t => {
  const root = project(t, { compilerOptions: { incremental: true } })
  const scratch = mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-scratch-'))
  t.onTestFinished(() => rmSync(scratch, { recursive: true, force: true }))
  const folders = ['work', 'home', 'tmp', 'cache', 'timing'].map(name => join(scratch, name))
  for (const folder of folders) mkdirSync(folder)
  const [work, home, temp, cache, timing] = folders as [string, string, string, string, string]
  const before = tree(join(root, '..'))
  const compilerFolders = typescriptFolders()
  const compilerBefore = compilerFolders.map(tree)
  const runner = join(import.meta.dirname, 'module-compiler-run.ts')
  const done = spawnSync(process.execPath, [runner, root], {
    cwd: work,
    encoding: 'utf8',
    env: {
      ...process.env,
      HOME: home,
      TMPDIR: temp,
      XDG_CACHE_HOME: cache,
      TS_API_TIMING_DIR: timing,
      NODE_TEST_CONTEXT: '',
    },
  })
  assert.equal(done.status, 0, done.stderr)
  const results = JSON.parse(done.stdout) as Record<string, Diagnostics>
  assert.deepEqual(results.checked?.diagnostics, [search(2), unrelated])
  assert.deepEqual(results.raised?.diagnostics, [unrelated])
  assert.deepEqual(results.lowered?.diagnostics, [search(1), unrelated])
  assert.deepEqual(tree(join(root, '..')), before)
  for (const folder of folders) assert.deepEqual(readdirSync(folder), [], folder)
  assert.deepEqual(compilerFolders.map(tree), compilerBefore)
})

// The folders of the TypeScript the compiler runs: its package and the native compiler beside it.
function typescriptFolders(): string[] {
  const adapter = join(import.meta.dirname, '..', 'src', 'build', 'compiler', 'adapter.ts')
  const manifest = createRequire(adapter).resolve('typescript/package.json')
  const typescript = dirname(realpathSync(manifest))
  const scope = join(typescript, '..', '@typescript')
  const native = existsSync(scope)
    ? readdirSync(scope).map(name => realpathSync(join(scope, name)))
    : []
  assert.ok(native.length > 0, `no native compiler beside ${typescript}`)
  return [typescript, ...native]
}

// A module that runs tsc with incremental on keeps a .tsbuildinfo, which records the project as the
// SDK's own client types it, with every call there. The check neither reads nor writes it: the
// compiler's reads, which all go through its readFile callback, take in the module's files but
// never the build info, the unguarded call is still BF-CAP-001, the preview matches a fresh check,
// and nothing changes.
test('aBuildInfoOnDiskIsNeitherReadNorWritten', async t => {
  const root = project(t, { compilerOptions: { incremental: true } })
  const tsc = join(import.meta.dirname, '..', 'node_modules', '.bin', 'tsc')
  const built = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  assert.equal(built.status, 2, built.stdout)
  assert.match(built.stdout, /TS2322/)
  assert.doesNotMatch(built.stdout, /TS2722/)
  assert.ok(existsSync(join(root, 'tsconfig.tsbuildinfo')))
  const before = tree(join(root, '..'))

  const read: string[] = []
  const fs: FileSystemCallbacks = {
    directoryExists: serverFS.useOS,
    fileExists: serverFS.useOS,
    getAccessibleEntries: serverFS.useOS,
    realpath: serverFS.useOS,
    stat: serverFS.useOS,
    writeFile: serverFS.error,
    removeFile: serverFS.error,
    readFile: name => {
      read.push(name)
      return serverFS.useOS
    },
  }
  const declarations = (slack: number) =>
    clientDeclarations(catalogue, sdk, minimumsFor({ slack }, catalogue)).text
  // The session's constructor is private, so this goes round it to hand the compiler these reads.
  const session: CompilerSession = Reflect.construct(CompilerSession, [new API({ cwd: root, fs })])
  try {
    session.load(filesOf(root), sdk)
    session.baseline(declarations(2))
    session.derive(declarations(3))
  } finally {
    session.close()
  }
  assert.ok(read.includes(join(root, 'src', 'module.tsx')), read.join('\n'))
  assert.deepEqual(
    read.filter(name => name.endsWith('.tsbuildinfo')),
    [],
  )

  const service = compiler(t)
  assert.deepEqual((await service.check({ root })).diagnostics, [search(2), unrelated])
  const preview = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(preview, await compiler(t).check({ root: applied(t, root, 3) }))
  assert.deepEqual(tree(join(root, '..')), before)
})

// The SDK's import has to reach the declarations the check made, or the check can't say which
// calls a module can count on, so an SDK whose client never uses them is refused rather than
// passed. A module that doesn't import the SDK at all is just type-checked.
test('theSdkImportHasToReachTheDeclarationsTheCheckMade', async t => {
  const root = project(t)
  const store = join(root, '..', 'store', 'sdk', 'lib')
  writeFileSync(
    join(store, 'client.d.ts'),
    'export declare const bifrost: { readonly slack: { readonly search: () => void } }\n',
  )
  await assert.rejects(
    compiler(t).check({ root }),
    new ModuleCompilerError(
      "@bifrost-modules/module-framework doesn't use module-client.d.ts for its client. " +
        'Update @bifrost-modules/module-framework.',
    ),
  )
  const plain = project(t, { files: { 'src/module.tsx': "export const count: number = 'one'\n" } })
  const { diagnostics } = await compiler(t).check({ root: plain })
  assert.deepEqual(
    diagnostics.map(each => [each.code, each.line]),
    [['TS2322', 1]],
  )

  // A module whose tsconfig references the project that builds the SDK gets the SDK's source in
  // place of the declarations, client and all, where every call is there.
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'tsconfig.json')
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const source = project(t, {
    files: { 'tsconfig.json': JSON.stringify({ ...own, references: [{ path: '../store/sdk' }] }) },
  })
  const sdkFolder = join(source, '..', 'store', 'sdk')
  mkdirSync(join(sdkFolder, 'src'))
  for (const name of readdirSync(join(sdkFolder, 'lib'))) {
    const text = readFileSync(join(sdkFolder, 'lib', name), 'utf8')
    writeFileSync(join(sdkFolder, 'src', name.replace(/\.d\.ts$/, '.ts')), text)
  }
  writeFileSync(
    join(sdkFolder, 'tsconfig.json'),
    JSON.stringify({
      compilerOptions: {
        ...own.compilerOptions,
        paths: {},
        composite: true,
        noEmit: false,
        emitDeclarationOnly: true,
        rootDir: 'src',
        outDir: 'lib',
      },
      include: ['src'],
    }),
  )
  await assert.rejects(
    compiler(t).check({ root: source }),
    new ModuleCompilerError(
      'tsconfig.json references ../store/sdk/tsconfig.json, which builds ' +
        "@bifrost-modules/module-framework, so capability calls can't be checked. " +
        'Remove the reference.',
    ),
  )

  // The reference to name is the one that holds it, so a project reached through another is
  // named by the tsconfig that references it, not the one that's checked.
  const through = project(t, {
    files: {
      'tsconfig.json': JSON.stringify({ ...own, references: [{ path: './tsconfig.mid.json' }] }),
      'tsconfig.mid.json': JSON.stringify({
        ...own,
        compilerOptions: {
          ...own.compilerOptions,
          composite: true,
          noEmit: false,
          emitDeclarationOnly: true,
          outDir: 'out/mid',
        },
        include: [],
        references: [{ path: '../store/sdk' }],
      }),
    },
  })
  const throughSdk = join(through, '..', 'store', 'sdk')
  mkdirSync(join(throughSdk, 'src'))
  for (const name of readdirSync(join(throughSdk, 'lib'))) {
    const text = readFileSync(join(throughSdk, 'lib', name), 'utf8')
    writeFileSync(join(throughSdk, 'src', name.replace(/\.d\.ts$/, '.ts')), text)
  }
  writeFileSync(
    join(throughSdk, 'tsconfig.json'),
    JSON.stringify({
      compilerOptions: {
        ...own.compilerOptions,
        paths: {},
        composite: true,
        noEmit: false,
        emitDeclarationOnly: true,
        rootDir: 'src',
        outDir: 'lib',
      },
      include: ['src'],
    }),
  )
  await assert.rejects(
    compiler(t).check({ root: through }),
    new ModuleCompilerError(
      'tsconfig.mid.json references ../store/sdk/tsconfig.json, which builds ' +
        "@bifrost-modules/module-framework, so capability calls can't be checked. " +
        'Remove the reference.',
    ),
  )

  // The refusal is for source a reference puts in place of the declarations, which is
  // non-declaration code outside the module's folder. A referenced project that lists only the
  // SDK's declarations changes nothing, and a module that sits in the SDK's own package, with no
  // named package.json of its own, has its own split lib inside that package. Neither is refused.
  const both = [
    ['BF-CAP-001', 'src/module.tsx'],
    ['TS2322', 'src/module.tsx'],
  ]
  const found = (result: Diagnostics) => result.diagnostics.map(each => [each.code, each.file])
  const declared = project(t, {
    files: { 'tsconfig.json': JSON.stringify({ ...own, references: [{ path: '../store/sdk' }] }) },
  })
  writeFileSync(
    join(declared, '..', 'store', 'sdk', 'tsconfig.json'),
    JSON.stringify({
      compilerOptions: {
        ...own.compilerOptions,
        paths: {},
        composite: true,
        noEmit: false,
        emitDeclarationOnly: true,
        rootDir: 'lib',
        outDir: 'out',
      },
      include: ['lib'],
    }),
  )
  assert.deepEqual(found(await compiler(t).check({ root: declared })), both)

  const main = readFileSync(
    join(import.meta.dirname, 'module-compiler', 'project', 'src', 'module.tsx'),
    'utf8',
  )
  const split = project(t, {
    files: {
      'tsconfig.json': JSON.stringify({
        ...own,
        exclude: ['src/lib'],
        references: [{ path: './tsconfig.lib.json' }],
      }),
      'tsconfig.lib.json': JSON.stringify({
        ...own,
        compilerOptions: {
          ...own.compilerOptions,
          composite: true,
          noEmit: false,
          emitDeclarationOnly: true,
          outDir: 'out/lib',
          rootDir: '.',
        },
        include: ['src/lib'],
      }),
      'src/lib/helper.ts': 'export const helper = 1\n',
      'src/module.tsx': `${main}\nimport { helper } from './lib/helper'\nexport const h = helper\n`,
    },
  })
  const inside = join(split, '..', 'store', 'sdk', 'example')
  cpSync(split, inside, { recursive: true })
  rmSync(join(inside, 'package.json'))
  assert.deepEqual(found(await compiler(t).check({ root: inside })), [
    ['BF-CAP-004', 'src/lib/helper.ts'],
    ...both,
  ])
})

// The program has to resolve the SDK's import to the file the session found for it, or the calls
// could go past the replaced client. Here the SDK's package.json points its types at another file
// between the two, as an install that lands during a check would, and the check is refused.
test('anSdkImportThatResolvesElsewhereIsRefused', t => {
  const root = project(t)
  const sdkFolder = join(root, '..', 'store', 'sdk')
  writeFileSync(join(sdkFolder, 'lib', 'other.d.ts'), "export * from './index.js'\n")
  const session = CompilerSession.open(root)
  try {
    session.load(filesOf(root), sdk)
    const manifest = join(sdkFolder, 'package.json')
    const saved = JSON.parse(readFileSync(manifest, 'utf8'))
    writeFileSync(manifest, JSON.stringify({ ...saved, exports: { '.': './lib/other.d.ts' } }))
    assert.throws(
      () => session.baseline(clientDeclarations(catalogue, sdk, minimumsFor({}, catalogue)).text),
      new ModuleCompilerError('The SDK path changed during the check. Run the check again.'),
    )
  } finally {
    session.close()
  }
})

test('theCompilerIsReleasedOnCloseAndOnFailure', async t => {
  const root = project(t)
  const service = compiler(t)
  await service.check({ root })
  assert.equal(await compilerProcesses(1), 1)
  service.close()
  assert.equal(await compilerProcesses(0), 0)

  // A refused preview releases the baseline it would have derived from.
  await service.check({ root })
  await assert.rejects(service.simulate({ root }, { requires: { slack: 0 } }), ManifestError)
  assert.equal(await compilerProcesses(0), 0)

  // So does a module whose SDK has no client declarations to check against.
  const bare = project(t)
  rmSync(join(bare, '..', 'store', 'sdk', 'lib', 'module-client.d.ts'))
  await assert.rejects(
    service.check({ root: bare }),
    new ModuleCompilerError(
      '@bifrost-modules/module-framework has no module-client.d.ts. ' +
        'Update @bifrost-modules/module-framework.',
    ),
  )
  assert.equal(await compilerProcesses(0), 0)
  // And the next check starts clean.
  assert.deepEqual((await service.check({ root })).diagnostics, [search(2), unrelated])
})

// A capability check rests on TypeScript's error for an unguarded optional call, which only comes
// with strictNullChecks. Settings that turn it off, directly or through extends, get BF-CAP-003
// from check and simulate alike, never a result that looks clean, and noCheck is always overridden
// in memory. Either way the tsconfig files on disk stay as they were.
test('theSettingsACapabilityCheckNeedsAreEnforcedOrReported', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'tsconfig.json')
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const withOptions = (options: Record<string, unknown>) =>
    JSON.stringify({ ...own, compilerOptions: { ...own.compilerOptions, ...options } })
  const throughExtends = (options: Record<string, unknown>) => ({
    'tsconfig.base.json': JSON.stringify({ compilerOptions: options }),
    'tsconfig.json': JSON.stringify({ ...own, extends: [own.extends, './tsconfig.base.json'] }),
  })
  const reported: ModuleDiagnostic = {
    code: 'BF-CAP-003',
    file: 'tsconfig.json',
    line: null,
    column: null,
    setting: 'strictNullChecks',
  }
  const cases = [
    [
      'strictNullChecks turned off',
      { 'tsconfig.json': withOptions({ strictNullChecks: false }) },
      false,
    ],
    ['strict turned off', { 'tsconfig.json': withOptions({ strict: false }) }, false],
    [
      'strict off with strictNullChecks on',
      { 'tsconfig.json': withOptions({ strict: false, strictNullChecks: true }) },
      true,
    ],
    ['strictNullChecks off through extends', throughExtends({ strictNullChecks: false }), false],
    ['noCheck on', { 'tsconfig.json': withOptions({ noCheck: true }) }, true],
    ['noCheck on through extends', throughExtends({ noCheck: true }), true],
  ] as const
  for (const [name, files, works] of cases) {
    const root = project(t, { files })
    const before = tree(root)
    const service = compiler(t)
    const checked = await service.check({ root })
    const raised = await service.simulate({ root }, { requires: { slack: 3 } })
    if (works) {
      assert.deepEqual(checked.diagnostics, [search(2), unrelated], name)
      assert.deepEqual(raised.diagnostics, [unrelated], name)
    } else {
      assert.deepEqual(checked.diagnostics, [reported, unrelated], name)
      assert.deepEqual(raised.diagnostics, [reported, unrelated], name)
    }
    assert.deepEqual(tree(root), before, name)
  }
})

// A file TypeScript doesn't check hides an unguarded call from it, so the check names the file
// as BF-CAP-004 rather than come back as if the call weren't there, in a check and in a preview
// alike. A file that's checked after all, by checkJs or // @ts-check, or whose @ts-nocheck isn't
// in the comments it starts with, gets its BF-CAP-001 as usual.
test('aFileTypeScriptDoesntCheckIsReportedAsUnchecked', async t => {
  const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'tsconfig.json')
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const withOptions = (options: Record<string, unknown>) =>
    JSON.stringify({ ...own, compilerOptions: { ...own.compilerOptions, ...options } })
  const call =
    "import { bifrost } from '@bifrost-modules/module-framework'\n\n" +
    "export function found() {\n  return bifrost.slack.search('x')\n}\n"
  const unchecked = (file: string, reason: 'ts-nocheck' | 'checkJs'): ModuleDiagnostic => ({
    code: 'BF-CAP-004',
    file,
    line: null,
    column: null,
    reason,
    tsconfig: 'tsconfig.json',
  })
  const searchIn = (file: string, line = 4): ModuleDiagnostic => ({
    code: 'BF-CAP-001',
    file,
    line,
    column: 24,
    operation: 'slack.search',
    capability: 'slack',
    minimum: 2,
    introduced: 3,
    source: 'requires',
    manifest: 'bifrost-module.json',
    call: 'bifrost.slack.search',
    fixes: ['guard', 'raise-minimum'],
  })
  const cases: [string, Record<string, string>, ModuleDiagnostic[]][] = [
    [
      '@ts-nocheck in TypeScript',
      { 'src/quiet.ts': `// @ts-nocheck\n${call}` },
      [unchecked('src/quiet.ts', 'ts-nocheck')],
    ],
    [
      '@ts-nocheck in a /// comment after a block comment',
      { 'src/quiet.ts': `/* quiet */\n/// @TS-NOCHECK\n${call}` },
      [unchecked('src/quiet.ts', 'ts-nocheck')],
    ],
    [
      'JavaScript with checkJs off',
      { 'src/quiet.js': call, 'tsconfig.json': withOptions({ allowJs: true }) },
      [unchecked('src/quiet.js', 'checkJs')],
    ],
    [
      '@ts-nocheck that comes after the code',
      { 'src/loud.ts': `${call}// @ts-nocheck\n` },
      [searchIn('src/loud.ts')],
    ],
    [
      'JavaScript with checkJs on',
      { 'src/loud.js': call, 'tsconfig.json': withOptions({ allowJs: true, checkJs: true }) },
      [searchIn('src/loud.js')],
    ],
    [
      'JavaScript with @ts-check',
      { 'src/loud.js': `// @ts-check\n${call}`, 'tsconfig.json': withOptions({ allowJs: true }) },
      [searchIn('src/loud.js', 5)],
    ],
  ]
  for (const [name, files, wanted] of cases) {
    const root = project(t, { files })
    const service = compiler(t)
    const checked = await service.check({ root })
    const previewed = await service.simulate({ root }, { requires: { slack: 2 } })
    // Each new file's name sorts ahead of src/module.tsx's, as TypeScript orders them.
    assert.deepEqual(checked.diagnostics, [...wanted, search(2), unrelated], name)
    assert.deepEqual(previewed, checked, name)
  }
})

// The framework takes TypeScript as a peer, so a module with none, or with one the compiler's API
// doesn't match, is told which version it needs and how to get it.
test('aMissingOrIncompatibleTypeScriptSaysWhatToInstall', t => {
  const manifest = join(import.meta.dirname, '..', 'package.json')
  const framework = JSON.parse(readFileSync(manifest, 'utf8'))
  assert.equal(requiredTypeScript, framework.peerDependencies.typescript)
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-typescript-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  const again = "then start dev again if it's running."
  const fix = `Run pnpm add -D typescript@${requiredTypeScript}, ${again}`
  assert.throws(
    () => checkTypeScript(folder),
    new ModuleCompilerError(
      `The module compiler needs TypeScript ${requiredTypeScript}, which isn't installed. ${fix}`,
      { toolchain: true },
    ),
  )
  const installed = join(folder, 'node_modules', 'typescript')
  mkdirSync(installed, { recursive: true })
  const refused = ['7.0.2', '7.1.0-beta', '7.1.1-rc', '7.1.1-rc.2', '7.1.2-rc', '7.2.0', '6.0.3']
  for (const version of refused) {
    const exports = { './package.json': './package.json' }
    writeFileSync(join(installed, 'package.json'), JSON.stringify({ version, exports }))
    assert.throws(
      () => checkTypeScript(folder),
      new ModuleCompilerError(
        `The module compiler needs TypeScript ${requiredTypeScript}, not ${version}. ${fix}`,
      ),
      version,
    )
  }
  for (const version of [requiredTypeScript, '7.1.3', '7.1.4']) {
    assert.equal(isCompatible(version), true, version)
  }
  // The workspace's own TypeScript is the one the compiler uses here, and passes.
  checkTypeScript(join(import.meta.dirname, '..', 'src', 'build', 'compiler'))
})

// The production files that could reach for the compiler: every package's own code and scripts,
// leaving out tests and the private lab package, which only proves the API. Only the module
// compiler's adapter may import TypeScript, with later.ts, which reads the programs the adapter
// makes and is only the adapter's to use, and only the build tools and Eir may use the module
// compiler, so neither ever reaches the runtime SDK or a module's bundle. The one exception is
// tools/reference.ts, which the package's own build runs to read its declarations for the reference
// and npm never gets, and it's allowed by its name so nothing else in tools/ can. The diagnostics'
// formatter renders what the compiler finds, so it takes the compiler's types, and only its types,
// on one line of import type.
//
// Eir, the remedies in src/eir, sits on top of the compiler, which never knows it's there. Eir
// reaches the compiler only through its public face, compiler/index.ts, reads manifests through
// the build's own reader in manifest.ts and the names of the module's files from files.ts, which
// that reader loads anyway, and takes nothing else outside its folder but Node's own modules, so
// it never loads TypeScript, a bundler, module-build.ts or the build entry. Only the
// bifrost-module command calls it: not the build, not the compiler and nothing a module bundles.
//
// inspect, in src/reference, works out a module's minimums as the compiler does, so it takes the
// catalogue and the minimums from the three files of the compiler's that load no TypeScript, and
// never its public face, which does. inspect-cli.test.ts runs it to see that nothing loads.
//
// The same goes for the bundler: only the Vite layer, build/vite.ts, imports Vite, Rolldown or
// Vitest, or their scoped packages and Oxc's, so changing bundler means changing that one file.
test('onlyTheModuleCompilersAdapterImportsTypeScript', () => {
  const production = [
    'framework/src',
    'framework/tools',
    'create-module/src',
    'protocol',
    'host-check',
    'scripts',
  ]
  const files = production.flatMap(folder =>
    readdirSync(join(modules, folder), { recursive: true })
      .map(String)
      .filter(path => /\.(ts|tsx|mts|cts|js|mjs)$/.test(path))
      .filter(path => !path.split(sep).some(part => ['test', 'node_modules'].includes(part)))
      .filter(path => !/^dist/.test(path))
      .map(path => join(modules, folder, path)),
  )
  assert.ok(files.length > 50, `only ${files.length} files`)
  const by = String.raw`(?:from\s*|import\s*\(\s*|require\s*\(\s*|import\s+)`
  const typescript = new RegExp(`${by}['"]typescript(?:/[^'"]*)?['"]`)
  const compiler = /['"][./]+(?:build\/)?compiler(?:\/[^'"]*)?['"]/
  const importers = (pattern: RegExp) =>
    files
      .filter(file => pattern.test(readFileSync(file, 'utf8')))
      .map(file => relative(modules, file).split(sep).join('/'))
      .sort()
  assert.deepEqual(importers(typescript), [
    'framework/src/build/compiler/adapter.ts',
    'framework/src/build/compiler/later.ts',
    'framework/tools/reference.ts',
  ])
  const bundler = new RegExp(
    `${by}['"](?:vite|vitest|rolldown|@rolldown/[^'"/]+|@vitest/[^'"/]+|@oxc-project/[^'"/]+)` +
      `(?:/[^'"]*)?['"]`,
  )
  assert.deepEqual(importers(bundler), ['framework/src/build/vite.ts'])
  const formatter = 'framework/src/format.ts'
  const eir = 'framework/src/eir/'
  const inspect = 'framework/src/reference/'
  for (const file of importers(compiler)) {
    if (file.startsWith(inspect)) {
      const lines = readFileSync(join(modules, file), 'utf8').split('\n')
      for (const line of lines.filter(line => compiler.test(line))) {
        assert.match(line, /'\.\.\/build\/compiler\/(?:catalogue|requirements|sdk)\.ts'$/, file)
      }
    } else if (file !== formatter && !file.startsWith(eir)) {
      assert.match(file, /^framework\/src\/build\//)
    }
  }
  const reaching = readFileSync(join(modules, formatter), 'utf8')
    .split('\n')
    .filter(line => compiler.test(line))
  assert.ok(reaching.length > 0, `${formatter} no longer takes the compiler's types`)
  for (const line of reaching) assert.match(line, /^import type \{[^}]*\} from '/, line)

  // Every import, however it's written, as the file it reaches from the workspace, or as written
  // for a package or one of Node's modules.
  const imports = /(?:\bfrom\s*|\bimport\s*\(\s*|\brequire\s*\(\s*|\bimport\s+)['"]([^'"]+)['"]/g
  const reached = (file: string) =>
    [...readFileSync(file, 'utf8').matchAll(imports)].map(([, specifier = '']) =>
      specifier.startsWith('.')
        ? relative(modules, join(dirname(file), specifier))
            .split(sep)
            .join('/')
        : specifier,
    )
  const eirMayReach = [
    'framework/src/build/compiler/index.ts',
    'framework/src/build/manifest.ts',
    'framework/src/build/files.ts',
  ]
  let eirFiles = 0
  for (const file of files) {
    const name = relative(modules, file).split(sep).join('/')
    const targets = reached(file)
    if (name.startsWith(eir)) {
      eirFiles += 1
      for (const target of targets) {
        const allowed =
          target.startsWith('node:') || target.startsWith(eir) || eirMayReach.includes(target)
        assert.ok(allowed, `${name} imports ${target}`)
      }
    } else if (name !== 'framework/src/cli.ts') {
      for (const target of targets) assert.ok(!target.startsWith(eir), `${name} imports ${target}`)
    }
  }
  assert.ok(eirFiles > 0, `no files in ${eir}`)
})
