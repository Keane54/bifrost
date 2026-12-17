// Tests the emitters against committed golden copies of what they write for the good fixture,
// whose four specs use every form between them, and the generator's check mode against a repo
// folder of its own. A golden copy changes only on purpose: run the file with UPDATE_GOLDEN=1 to
// rewrite them, then read the diff. Node runs this file as it is: node --test 'test/*.test.ts'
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
import { join, relative } from 'node:path'
import { after, test } from 'node:test'
import { pathToFileURL } from 'node:url'

import { loadSpecs } from '../src/check.ts'
import { envelope } from '../src/emit-swift.ts'
import { readLock } from '../src/lock.ts'
import { baselineInventory, camel, pascal } from '../src/model.ts'
import { checkOutput, OutputError, outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { loadReleases } from '../src/releases.ts'
import type { Releases } from '../src/releases.ts'
import { run } from '../src/run.ts'
import type { RunOptions } from '../src/run.ts'
import type { Json, Spec } from '../src/spec.ts'
import { laterFixture } from './later.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const golden = join(import.meta.dirname, 'golden')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-emit-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

// A test's own repo has no modules.md, so its runs write no tables.
const noDocs: RunOptions = { noDocs: true }

// The fixture's lock, which has notes at 2.
const goodLock = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
// The fixture's release table, with releases 1.8.0 and 1.9.0, the second with notes at 2.
const goodReleases = loadReleases(good)
// A table with no rows and an empty baseline, for specs the fixture's table doesn't fit.
const noReleases: Releases = { baselines: { 1: {} }, releases: [] }

// The fixture's release table freezes framework 1 with notes at 1, before notes.list came at 2,
// while its lock has notes at 2. The golden copies are made from the table's baseline, so they
// show notes.list above the baseline, which they couldn't if the client went by the lock.
const files = outputs(loadSpecs(good), goodLock, goodReleases)
// That frozen baseline, notes at 1 and everything else at the lock's revision.
const fixtureBaseline = goodReleases.baselines['1']

// The good fixture one step on, where slack.history takes cursor from slack 2 and since from slack
// 3 (later.ts), made against the same table, whose baseline still has slack at 1. Its slack client
// and its catalogue, whose inventory is a host with both options, have golden copies of their own,
// named later-<name>.golden.
const later = laterFixture()
const laterFiles = outputs(later.specs, later.lock, goodReleases)
const laterGolden = (path: string) =>
  path.endsWith('/client/generated/slack.ts') || path.endsWith('/client/generated/catalogue.json')

// The golden copy's name for an output: its file name, with the TypeScript ones saying which
// half of the framework they're for.
function goldenName(path: string): string {
  const name = path.split('/').at(-1) ?? path
  if (path.includes('/client/generated/')) return `client-${name}.golden`
  if (path.includes('/testing/generated/')) return `testing-${name}.golden`
  return `${name}.golden`
}

if (process.env.UPDATE_GOLDEN === '1') {
  rmSync(golden, { recursive: true, force: true })
  mkdirSync(golden, { recursive: true })
  for (const [path, text] of files) writeFileSync(join(golden, goldenName(path)), text)
  for (const [path, text] of laterFiles) {
    if (laterGolden(path)) writeFileSync(join(golden, `later-${goldenName(path)}`), text)
  }
}

// Compares each output the filter picks with its golden copy, and says which it compared, so a
// filter that picks nothing can't pass.
function matchGolden(pick: (path: string) => boolean): string[] {
  const picked = [...files.keys()].filter(pick).sort()
  for (const path of picked) {
    const want = readFileSync(join(golden, goldenName(path)), 'utf8')
    assert.equal(files.get(path), want, `${path} differs from its golden copy`)
  }
  return picked.map(goldenName)
}

const swiftSource = (path: string) =>
  path.startsWith('Packages/Bifrost/Sources/') && path.endsWith('.generated.swift')

test('aFixtureSpecGivesTheCommittedSwift', () => {
  assert.deepEqual(matchGolden(swiftSource), [
    'Board.generated.swift.golden',
    'Capabilities.generated.swift.golden',
    'Notes.generated.swift.golden',
    'Slack.generated.swift.golden',
    'Storage.generated.swift.golden',
  ])
})

test('aFixtureSpecGivesTheCommittedTypeScript', () => {
  const picked = matchGolden(path => path.startsWith('modules/framework/src/'))
  assert.deepEqual(picked, [
    'client-baseline.ts.golden',
    'client-board.ts.golden',
    'client-catalogue.json.golden',
    'client-catalogue.ts.golden',
    'client-index.ts.golden',
    'client-notes.ts.golden',
    'client-slack.ts.golden',
    'client-storage.ts.golden',
    'testing-board.ts.golden',
    'testing-index.ts.golden',
    'testing-notes.ts.golden',
    'testing-slack.ts.golden',
    'testing-storage.ts.golden',
  ])
})

test('aFixtureSpecGivesTheCommittedExamples', () => {
  assert.deepEqual(matchGolden(path => path.endsWith('/CapabilityExamples.generated.swift')),
    ['CapabilityExamples.generated.swift.golden'])
})

test('everyGoldenCopyIsAnOutput', () => {
  const made = new Set([...files.keys()].map(goldenName))
  for (const path of laterFiles.keys()) {
    if (laterGolden(path)) made.add(`later-${goldenName(path)}`)
  }
  for (const name of readdirSync(golden)) assert.ok(made.has(name), `${name} is left over`)
})

// The golden Swift with its comments and string literals taken out, so only code is searched.
function swiftCode(): string[] {
  return readdirSync(golden).filter(name => name.endsWith('.swift.golden')).map(name =>
    readFileSync(join(golden, name), 'utf8')
      .replace(/"(?:\\.|[^"\\])*"/g, '""')
      .replace(/\/\/.*$/gm, ''))
}

test('noLineIsOver100Columns', () => {
  for (const name of readdirSync(golden)) {
    readFileSync(join(golden, name), 'utf8').split('\n').forEach((line, place) => {
      assert.ok(line.length <= 100, `${name}:${place + 1} is ${line.length} columns`)
    })
  }
})

test('noForceUnwrapOrAny', () => {
  const code = swiftCode()
  assert.equal(code.length, 6)
  for (const text of code) {
    // A ! straight after a name, ) or ], other than in !=, is a force unwrap, as are try! and as!.
    assert.doesNotMatch(text, /[\w)\]]!(?!=)/)
    assert.doesNotMatch(text, /\bAny\b/)
  }
})

test('noOutputHoldsALiteralCharacterOutsideASCII', () => {
  for (const [path, text] of files) assert.doesNotMatch(text, /[^\x00-\x7f]/, path)
  // The fixture's look-alike name and hidden key come out as escapes.
  const examples = files.get('Packages/Bifrost/Tests/HeimdallTests/Model/' +
    'CapabilityExamples.generated.swift') ?? ''
  assert.match(examples, /call: "storage\.get\\u\{200B\}"/)
  assert.match(examples, /\.string\("the\\u\{200B\}me"\)/)
})

test('aLineOver100ColumnsFailsGenerationNamingTheFileAndLine', () => {
  assert.throws(() => checkOutput('some/file.ts', `fine\n${'x'.repeat(101)}\n`), (error: unknown) =>
    error instanceof OutputError &&
    error.message === 'some/file.ts:2: the line is 101 columns, over the 100 a line can have')
})

test('onlyStorageGetSkipsTheFilter', () => {
  const swift = [...files].filter(([path]) => swiftSource(path)).map(([, text]) => text)
  const skips = swift.flatMap(text => [...text.matchAll(/case (\.[\w, .]+): false/g)])
  assert.deepEqual(skips.map(match => match[1]), ['.get'])
  assert.match(files.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Storage.generated.swift') ?? '', /case \.get: false\n\s+case \.set: true/)
})

test('aFormatIsMatchedOverBytesNotARegex', () => {
  const slack = readFileSync(join(golden, 'Slack.generated.swift.golden'), 'utf8')
  assert.match(slack, /rest\.take\(8\.\.\.12, of: \["A"\.\.\."Z", "0"\.\.\."9"\]\)/)
  assert.doesNotMatch(swiftCode().join('\n'), /Regex|wholeMatch|#\//)
})

// The value with each {"$repeat": s, "times": n} spelt out as the string it stands for.
function expanded(value: Json): Json {
  if (Array.isArray(value)) return value.map(expanded)
  if (value === null || typeof value !== 'object') return value
  if (Object.hasOwn(value, '$repeat')) return String(value.$repeat).repeat(Number(value.times))
  return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, expanded(item)]))
}

// The generated TypeScript run rather than only compared: each fixture spec's testing file, in a
// copy of the framework's source, reads each example's args as the example says Bifrost does,
// takes each sample value its call has a shape for, and gives each example's answer where it
// answers from the file. An example refused before its args are read says nothing about them.
test('theGeneratedTypeScriptTakesEachExample', async () => {
  const root = mkdtempSync(join(scratch, 'framework-'))
  cpSync(join(import.meta.dirname, '..', '..', 'framework', 'src'), join(root, 'src'),
    { recursive: true })
  writeFileSync(join(root, 'package.json'), '{ "type": "module" }\n')
  for (const [path, text] of files) {
    if (path.startsWith('modules/framework/src/')) {
      const to = join(root, path.slice('modules/framework/'.length))
      mkdirSync(join(to, '..'), { recursive: true })
      writeFileSync(to, text)
    }
  }
  let ran = 0
  for (const spec of loadSpecs(good).specs) {
    const file = join(root, 'src', 'testing', 'generated', `${spec.capability}.ts`)
    const testing = await import(pathToFileURL(file).href)
    const parse = testing[`parse${pascal(spec.capability)}Call`]
    const check = testing[`check${pascal(spec.capability)}Sample`]
    const answers = testing[`${camel(spec.capability)}SampleAnswers`]
    for (const example of spec.examples) {
      const what = `${spec.capability}: ${example.name ?? example.call}`
      const parsed = parse(example.call, expanded(example.args))
      const refused = 'refused' in example ? example.refused : undefined
      if (refused === 'unknown-call' || refused === 'bad-input') {
        assert.equal(parsed, refused, what)
      } else if (refused !== 'module-off' && refused !== 'not-allowed') {
        assert.equal(typeof parsed, 'object', `${what}: ${String(parsed)}`)
      }
      ran += 1
      if (answers === undefined || typeof parsed !== 'object') continue
      const sample = example.sample === undefined ? {} : envelope(spec, example.sample)
      const answer = answers((sample as { calls?: object }).calls ?? {})
      if ('answer' in example) {
        assert.deepEqual(answer(parsed), expanded(example.answer), what)
      } else if (refused === 'no-sample-data') {
        assert.throws(() => answer(parsed), { code: 'no-sample-data' }, what)
      }
    }
    for (const values of Object.values(spec.samples)) {
      for (const [key, value] of Object.entries(values)) {
        // A sample at the top of the file, such as storage's, is read by hand, so only the
        // answers under calls have a generated check.
        const shaped = Object.entries(spec.calls).some(([name, call]) =>
          call.sample?.shape !== undefined && call.sample.at === undefined && name === key)
        if (shaped) assert.notEqual(check(key, value), null, `${spec.capability}: ${key}`)
      }
    }
  }
  assert.equal(ran, loadSpecs(good).specs.flatMap(spec => spec.examples).length)
})

// The catalogue lists each call by its path on bifrost, its spec's sdk and its client name, with
// the revisions the lock gives it and its args, and each capability's permissions.
test('theCatalogueListsEachCallByItsPathWithItsHistory', () => {
  const json = JSON.parse(files.get('modules/framework/src/client/generated/catalogue.json') ?? '')
  assert.equal(json.catalogueVersion, 1)
  assert.deepEqual(Object.keys(json.calls), [
    'bifrost.storage.get', 'bifrost.storage.set', 'bifrost.notes.list', 'bifrost.notes.write',
    'bifrost.notes.tidy', 'bifrost.slack.channels', 'bifrost.slack.history',
    'bifrost.slack.thread', 'bifrost.slack.user', 'bifrost.cards', 'bifrost.size',
  ])
  assert.deepEqual(json.calls['bifrost.notes.list'], {
    wire: 'notes.list', capability: 'notes', since: 2, permission: 'notes-read',
    args: [{ name: 'limit', since: 2, optional: true, options: true }],
  })
  assert.deepEqual(json.calls['bifrost.slack.history'].args, [
    { name: 'channel', since: 1, optional: false, options: false },
    { name: 'limit', since: 1, optional: true, options: true },
  ])
  assert.equal(json.calls['bifrost.storage.get'].permission, null)
  assert.deepEqual(json.capabilities.notes, {
    revision: 2,
    permissions: { 'notes-read': { since: 1 }, 'notes-tidy': { since: 1 } },
    calls: ['bifrost.notes.list', 'bifrost.notes.write', 'bifrost.notes.tidy'],
  })
  // The TypeScript export holds the same catalogue.
  const ts = files.get('modules/framework/src/client/generated/catalogue.ts') ?? ''
  assert.match(ts, /\nexport const catalogue = \{\n/)
  assert.match(ts, /\n\} as const satisfies Catalogue\n/)
  assert.match(ts, /\n {4}'bifrost\.notes\.list': \{\n {6}wire: 'notes\.list',\n/)
})

// The inventory is what a build made from the specs hands every module: each capability at the
// lock's revision, so notes at 2, with each call's arg keys sorted rather than in its client's
// order, as the code line sorts them. catalogue.json holds it, the Swift writes the same value as
// HostInventory.current, and the harness takes the catalogue's rather than writing its own.
test('theInventoryIsEachCapabilityAtTheLocksRevisionWithItsCallsArgKeys', () => {
  const json = JSON.parse(files.get('modules/framework/src/client/generated/catalogue.json') ?? '')
  assert.deepEqual(json.inventory, {
    schema: 1,
    capabilities: {
      storage: { revision: 1, calls: { 'storage.get': ['key'], 'storage.set': ['key', 'value'] } },
      notes: {
        revision: 2,
        calls: {
          'notes.list': ['limit'],
          'notes.write': ['body', 'cards', 'parent', 'title', 'topic'],
          'notes.tidy': ['json', 'prompt', 'state', 'topic'],
        },
      },
      slack: {
        revision: 1,
        calls: {
          'slack.channels': [], 'slack.history': ['channel', 'limit'],
          'slack.thread': ['channel', 'ts'], 'slack.user': ['id'],
        },
      },
      board: { revision: 1, calls: { 'board.cards': ['filter'], 'board.size': [] } },
    },
  })
  // The Swift holds each capability at the same revision with the same calls and keys.
  const swift = files.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Capabilities.generated.swift') ?? ''
  const start = swift.indexOf('\nextension HostInventory {\n')
  assert.ok(start > 0)
  const current = swift.slice(start)
  const quoted = (text: string) => `"${text}"`
  for (const [name, { revision, calls }] of Object.entries(json.inventory.capabilities) as
    [string, { revision: number; calls: Record<string, string[]> }][]) {
    assert.match(current, new RegExp(`${quoted(name)}: Capability\\(\\s*revision: ${revision}\\b`))
    for (const [wire, keys] of Object.entries(calls)) {
      assert.ok(current.includes(`${quoted(wire)}: [${keys.map(quoted).join(', ')}]`), wire)
    }
  }
  assert.match(current, /\n {4}package static let current = HostInventory\(capabilities: \[\n/)
  const testing = files.get('modules/framework/src/testing/generated/index.ts') ?? ''
  assert.ok(testing.includes("\nimport { catalogue } from '../../client/generated/catalogue.ts'\n"))
  assert.match(testing, /\nexport const hostInventory = catalogue\.inventory\n$/)
})

// A generated client file run as it is, from a folder of its own in the scratch folder.
async function imported(text: string): Promise<Record<string, unknown>> {
  const folder = mkdtempSync(join(scratch, 'client-'))
  writeFileSync(join(folder, 'package.json'), '{ "type": "module" }\n')
  writeFileSync(join(folder, 'file.ts'), text)
  return import(pathToFileURL(join(folder, 'file.ts')).href)
}

const clientFile = (made: Map<string, string>, name: string) =>
  made.get(`modules/framework/src/client/generated/${name}`) ?? ''

// Every call a client factory only hands out when the host has it, by its wire name.
const guarded = (text: string) =>
  [...text.matchAll(/\bsupport\.has\('([^']+)'\)/g)].map(match => match[1])

// Each factory takes the host's support, and only a call that came after the framework baseline
// waits for it: the fixture's notes.list, which came at notes 2 when the baseline has notes at 1.
// It's left out of the object, rather than set to undefined, when the host doesn't list it, so a
// module can test for it, and the calls notes 1 already had are always there.
test('onlyACallAboveTheBaselineWaitsForTheHost', () => {
  for (const name of ['storage', 'notes', 'slack', 'board']) {
    const text = clientFile(files, `${name}.ts`)
    assert.ok(text.includes('  support: { readonly has: (wire: string) => boolean },\n'), name)
    assert.deepEqual(guarded(text), name === 'notes' ? ['notes.list'] : [], name)
  }
  const notes = clientFile(files, 'notes.ts')
  assert.ok(notes.includes([
    "    ...(support.has('notes.list')",
    '      ? {',
    '          // The notes, newest first, up to limit of them.',
    '          list: (options?: { readonly limit?: number }): Promise<Note[]> =>',
    "            call('notes.list', { limit: options?.limit }),",
    '        }',
    '      : {}),',
  ].join('\n')), notes)
})

// The baseline the SDK assumes for a host that sends no inventory is the inventory as the
// baseline had it: each capability at its baseline revision with only the calls it had by then,
// each with the arg keys it took then, sorted. So the fixture's has notes at 1 without notes.list.
test('theBaselineIsTheInventoryAsTheBaselineHadIt', async () => {
  const made = await imported(clientFile(files, 'baseline.ts'))
  const inventory = JSON.parse(clientFile(files, 'catalogue.json')).inventory
  assert.equal(made.inventorySchema, inventory.schema)
  const { notes, ...rest } = inventory.capabilities
  const { 'notes.list': _list, ...older } = notes.calls
  assert.deepEqual(made.baseline, { ...rest, notes: { revision: 1, calls: older } })
  assert.deepEqual(Object.keys(made).sort(), ['baseline', 'inventorySchema'])
  // Every capability the specs have can be named, whether or not the baseline has it.
  assert.ok(clientFile(files, 'baseline.ts').includes(
    "\nexport type CapabilityName = 'storage' | 'notes' | 'slack' | 'board'\n"))
})

// The generator takes the lock as the baseline while the release table has none, so with it
// nothing waits for the host and the baseline is the inventory itself.
test('withTheLockAsTheBaselineNothingWaits', async () => {
  const noBaseline: Releases = { baselines: {}, releases: [] }
  const made = outputs(loadSpecs(good), goodLock, noBaseline)
  for (const [path, text] of made) assert.deepEqual(guarded(text), [], path)
  const { baseline } = await imported(clientFile(made, 'baseline.ts'))
  assert.deepEqual(baseline, JSON.parse(clientFile(made, 'catalogue.json')).inventory.capabilities)
  // A capability the baseline doesn't have yet, as one added since would be, has every call
  // waiting for the host, and isn't in the baseline at all.
  const { board: _board, ...older } = fixtureBaseline
  const newer = outputs(loadSpecs(good), goodLock, noBaseline, undefined, older)
  assert.deepEqual(guarded(clientFile(newer, 'board.ts')), ['board.cards', 'board.size'])
  const assumed = (await imported(clientFile(newer, 'baseline.ts'))).baseline as object
  assert.deepEqual(Object.keys(assumed), ['storage', 'notes', 'slack'])
})

// An arg that came after the baseline isn't in the baseline's inventory, whatever its call did, so
// a host that sends no inventory isn't assumed to take it. The fixture has no such arg, so this
// moves notes.write's topic to notes 2 in a copy of its lock.
test('anArgThatCameAfterTheBaselineIsLeftOutOfIt', () => {
  const later = structuredClone(goodLock)
  later.capabilities.notes.introduced.args['notes.write'].topic = 2
  const specs = loadSpecs(good)
  const before = baselineInventory(specs, goodLock, fixtureBaseline).notes.calls['notes.write']
  const after = baselineInventory(specs, later, fixtureBaseline).notes.calls['notes.write']
  assert.ok(before.includes('topic'))
  assert.deepEqual(after, before.filter(arg => arg !== 'topic'))
  assert.deepEqual(baselineInventory(specs, later, { ...fixtureBaseline, notes: 2 })
    .notes.calls['notes.write'], before)
})

// The later step plans as the generator would: slack.history's cursor at slack 2 and since at 3,
// with the rest of the fixture as it was.
test('theLaterStepIsTheGeneratorsOwn', () => {
  assert.equal(later.lock.capabilities.slack.revision, 3)
  assert.deepEqual(later.lock.capabilities.slack.introduced.args['slack.history'],
    { channel: 1, limit: 1, cursor: 2, since: 3 })
  for (const name of ['storage', 'notes', 'board']) {
    assert.deepEqual(later.lock.capabilities[name], goodLock.capabilities[name], name)
  }
})

// A call with options that came after it and the baseline gets withOptions, which closes over its
// own wire name and the host's support, and is typed as the intersection of the call, with those
// options never, and its withOptions. Nothing else in the step changes: the other clients and the
// baseline are the good fixture's own.
test('aCallWithLaterOptionsGetsWithOptions', () => {
  const picked = [...laterFiles.keys()].filter(laterGolden).sort()
  for (const path of picked) {
    const want = readFileSync(join(golden, `later-${goldenName(path)}`), 'utf8')
    assert.equal(laterFiles.get(path), want, `${path} differs from its golden copy`)
  }
  assert.equal(picked.length, 2)
  const slack = clientFile(laterFiles, 'slack.ts')
  assert.equal(slack.match(/^ +\w+: withOptions</gm)?.length, 1)
  assert.ok(slack.includes([
    '    history: withOptions<SlackHistory>(',
    '      (channel: string, options?: SlackHistoryOptions): Promise<SlackPage> =>',
  ].join('\n')), slack)
  assert.ok(slack.includes("      option => support.hasArg('slack.history', option),\n    ),\n"))
  assert.ok(slack.includes([
    'export interface SlackHistoryLater {',
    '  readonly cursor: 2',
    '  readonly since: 3',
    '}',
  ].join('\n')))
  assert.ok(slack.includes([
    'export type SlackHistory<P extends keyof SlackHistoryLater = never> = ' +
      'SlackHistoryCall<P> & {',
    '  withOptions<const A extends readonly (keyof SlackHistoryLater)[]>(',
    '    ...options: A',
    '  ): SlackHistory<P | Requested<keyof SlackHistoryLater, A>> | undefined',
    '}',
  ].join('\n')))
  for (const [path, text] of laterFiles) {
    if (!path.startsWith('modules/framework/') || path.includes('/slack.ts') ||
      path.includes('/catalogue.')) continue
    assert.equal(text, files.get(path), path)
  }
})

// No call in the good fixture has an option that came after it and the baseline, notes.list's
// limit included, as it came with its call, so none of its clients has withOptions, takes
// hasArg or imports options.ts.
test('aCallWithNoLaterOptionsHasNoWithOptions', () => {
  for (const [path, text] of files) {
    if (!path.includes('/client/generated/')) continue
    assert.ok(!text.includes('withOptions') && !text.includes('hasArg'), path)
    assert.ok(!text.includes('options.ts'), path)
  }
  assert.ok(clientFile(files, 'notes.ts').includes("...(support.has('notes.list')"))
})

// An option the baseline has is on every host, so it's typed as direct and isn't one withOptions
// can name, and once the baseline has every option the call has no withOptions at all.
test('anOptionTheBaselineHasIsDirect', () => {
  const at2 = clientFile(outputs(later.specs, later.lock, goodReleases, undefined,
    { ...fixtureBaseline, slack: 2 }), 'slack.ts')
  assert.ok(at2.includes('export interface SlackHistoryLater {\n  readonly since: 3\n}'), at2)
  assert.ok(at2.includes('  readonly cursor?: string\n'), at2)
  const at3 = clientFile(outputs(later.specs, later.lock, goodReleases, undefined,
    { ...fixtureBaseline, slack: 3 }), 'slack.ts')
  assert.ok(!at3.includes('withOptions') && !at3.includes('hasArg'), at3)
  assert.ok(at3.includes('      options?: { readonly limit?: number; readonly cursor?: string; ' +
    'readonly since?: number },\n'), at3)
})

// A call that came after the baseline and has later options of its own is spread on only when the
// host has it, with withOptions inside, so a module asks bifrost.slack.history?.withOptions(...).
// Here the baseline has no slack at all, so history came after it, and cursor and since after
// history.
test('aCallAboveTheBaselineKeepsItsWithOptions', () => {
  const { slack: _slack, ...noSlack } = fixtureBaseline
  const made = clientFile(outputs(later.specs, later.lock, goodReleases, undefined, noSlack),
    'slack.ts')
  assert.deepEqual(guarded(made), ['slack.channels', 'slack.history', 'slack.thread', 'slack.user'])
  assert.ok(made.includes([
    "    ...(support.has('slack.history')",
    '      ? {',
  ].join('\n')), made)
  assert.ok(made.includes([
    '          history: withOptions<SlackHistory>(',
    '            (channel: string, options?: SlackHistoryOptions): Promise<SlackPage> =>',
  ].join('\n')), made)
  assert.ok(made.includes('export interface SlackHistoryLater {\n  readonly cursor: 2\n' +
    '  readonly since: 3\n}'), made)
})

// withOptions only gates a call's { } group, so the generator refuses a later arg by position
// rather than type it as if every host took it.
test('aLaterArgByPositionIsRefused', () => {
  const specs = structuredClone(later.specs)
  const slack = specs.specs.find(spec => spec.capability === 'slack')
  assert.ok(slack !== undefined)
  slack.calls['slack.history'].client = 'history(channel, since, { limit, cursor })'
  assert.throws(() => outputs(specs, later.lock, goodReleases), {
    name: 'Error',
    message: 'capabilities/slack.json: slack.history\'s arg since came after the call, so it ' +
      'has to go in the call\'s { } group, where withOptions can leave it out until the host ' +
      'takes it',
  })
  assert.throws(() => outputs(specs, later.lock, goodReleases), OutputError)
})

test('noSpecsListedWritesNothing', () => {
  const specs = loadSpecs(good)
  const core = { ...specs.core, capabilities: [] }
  const lock = planLock({ ...goodLock, capabilities: {} }, { core, specs: [] }).lock
  assert.deepEqual([...outputs({ core, specs: [] }, lock, noReleases)], [])
})

// A spec with no calls, as links.json is, gets no call enum, as Swift won't give an enum with no
// cases a raw type, and a protocol with no requirements and a samples class that answers nothing,
// so its service still sits among the others. Its testing file has no parse, permissions or
// texts, as nothing could read them, only a permission's target, by the permission's name, for
// the build to read.
test('aSpecWithNoCallsGetsItsProtocolAndSamplesOnly', () => {
  const core = loadSpecs(good).core
  const pins: Spec = {
    capability: 'pins', doc: ['Pins a module shows, which only the user opens.'],
    permissions: {
      'open-pins': {
        tier: 'permissive', approved: '2026-12-16', title: 'Open pins',
        target: { kind: 'hosts', most: 3, chosenBy: 'manifest' },
      },
    },
    formats: {}, enums: {}, limits: {}, buckets: {}, refusals: {}, types: {}, calls: {},
    samples: {}, examples: [],
  }
  const specs = { core: { ...core, capabilities: ['pins'] }, specs: [pins] }
  const made = outputs(specs, planLock({ ...goodLock, capabilities: {} }, specs).lock, noReleases)
  const swift = made.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Pins.generated.swift') ?? ''
  assert.doesNotMatch(swift, /enum /)
  assert.match(swift, /\n@MainActor package protocol PinsCalls: CapabilityService \{\}\n/)
  assert.match(swift, /\n@MainActor package final class PinsSamples: PinsCalls \{\n/)
  assert.match(swift, /\n {4}package nonisolated init\(\) \{\}\n\}\n$/)
  const testing = made.get('modules/framework/src/testing/generated/pins.ts') ?? ''
  assert.doesNotMatch(testing, /PinsParsedCall|parsePinsCall|pinsCallPermissions|RefusalTexts/)
  const target = [
    '// What open-pins is limited to: the hosts the manifest names, 3 at most.',
    'export const openPinsTarget = Object.freeze({',
    '  permission: \'open-pins\',',
    '  kind: \'hosts\',',
    '  chosenBy: \'manifest\',',
    '  most: 3,',
    '} as const)',
  ]
  assert.ok(testing.includes(`\n${target.join('\n')}\n`), testing)
  // The catalogue still lists what it lets a module ask for.
  const catalogue = JSON.parse(made.get('modules/framework/src/client/generated/catalogue.json') ??
    '')
  assert.deepEqual(catalogue.capabilities.pins,
    { revision: 1, permissions: { 'open-pins': { since: 1 } }, calls: [] })
  assert.deepEqual(catalogue.calls, {})
  // And the inventory says this build has it, with no calls.
  assert.deepEqual(catalogue.inventory,
    { schema: 1, capabilities: { pins: { revision: 1, calls: {} } } })
  const shared = made.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' +
    'Capabilities.generated.swift') ?? ''
  assert.match(shared, /\n {8}"pins": Capability\(revision: 1\),\n/)
})

// A repo folder of its own with the good fixture, and its lock, as its protocol package.
function repo(): { root: string; protocol: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  return { root, protocol }
}

// Every file under the folder, by path from it, with its text.
function snapshot(root: string): Map<string, string> {
  const found = new Map<string, string>()
  const walk = (folder: string) => {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      const full = join(folder, entry.name)
      if (entry.isDirectory()) walk(full)
      else found.set(relative(root, full), readFileSync(full, 'utf8'))
    }
  }
  walk(root)
  return found
}

test('checkWritesNothingAndListsEachStaleFile', () => {
  const { root, protocol } = repo()
  const first = run(protocol, root, false, noDocs)
  assert.deepEqual(first.breaches, [])
  assert.equal(first.written.length, files.size)
  assert.deepEqual(run(protocol, root, true, noDocs).stale, [])

  const model = 'Packages/Bifrost/Sources/Heimdall/Model/Capabilities'
  const client = 'modules/framework/src/client/generated'
  writeFileSync(join(root, model, 'Slack.generated.swift'), 'edited by hand\n')
  rmSync(join(root, client, 'notes.ts'))
  writeFileSync(join(root, model, 'Gone.generated.swift'), 'an old spec\n')
  writeFileSync(join(root, client, 'gone.ts'), 'an old spec\n')
  // A hand-written file beside the generated ones isn't the generator's to list.
  writeFileSync(join(root, model, 'CapabilitySeam.swift'), 'by hand\n')
  const before = snapshot(root)

  const result = run(protocol, root, true, noDocs)
  assert.deepEqual(result.stale, [
    `${model}/Gone.generated.swift`,
    `${model}/Slack.generated.swift`,
    `${client}/gone.ts`,
    `${client}/notes.ts`,
  ].sort())
  assert.deepEqual(result.written, [])
  assert.deepEqual(result.removed, [])
  assert.deepEqual(snapshot(root), before)

  // The plain run puts it all right, and leaves the hand-written file alone.
  const fixed = run(protocol, root, false, noDocs)
  assert.deepEqual(fixed.removed, [`${model}/Gone.generated.swift`, `${client}/gone.ts`].sort())
  assert.deepEqual(run(protocol, root, true, noDocs).stale, [])
  assert.equal(readFileSync(join(root, model, 'CapabilitySeam.swift'), 'utf8'), 'by hand\n')
})
