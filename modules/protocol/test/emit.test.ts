// Tests the emitters against committed golden copies of what they write for the good fixture, whose
// four specs use every form between them, and the generator's check mode against a repo folder of
// its own. A golden copy changes only on purpose: run the file with UPDATE_GOLDEN=1 to rewrite
// them, then read the diff. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/emit.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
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
import { pathToFileURL } from 'node:url'

import { afterAll, test } from 'vitest'

import { loadSpecs } from '../src/check.ts'
import { envelope } from '../src/emit-swift.ts'
import { readLock } from '../src/lock.ts'
import { baselineInventory, camel, clientLimits, models, pascal } from '../src/model.ts'
import { checkOutput, OutputError, outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { Releases } from '../src/releases.ts'
import { loadReleases } from '../src/releases.ts'
import type { RunOptions } from '../src/run.ts'
import { run } from '../src/run.ts'
import type { Json, Spec } from '../src/spec.ts'
import { laterFixture } from './later.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const golden = join(import.meta.dirname, 'golden')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-emit-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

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
const files = outputs(loadSpecs(good), goodLock, goodReleases, nothingReleased)
// That frozen baseline, notes at 1 and everything else at the lock's revision.
const fixtureBaseline = goodReleases.baselines['1']

// The good fixture one step on, where slack.history takes cursor from slack 2 and since from slack
// 3, slack's messages have reactions from slack 2, and board.cards takes limit from board 2
// (later.ts), made against the same table, whose baseline still has slack and board at 1. Its slack
// and board clients, its slack sample readers and its catalogue, whose inventory is a host with
// every option, have golden copies of their own, named later-<name>.golden, and so do its slack
// client and baseline made against framework baselines with slack at 2 and at 3, as later
// frameworks would make them, named later-at2- and later-at3-.
const later = laterFixture()
const laterAt = (slack: number) =>
  outputs(later.specs, later.lock, goodReleases, nothingReleased, undefined, {
    ...fixtureBaseline,
    slack,
  })
const laterFiles = laterAt(1)
const laterSets: [string, Map<string, string>, RegExp][] = [
  ['later-', laterFiles, /\/client\/generated\/(slack\.ts|board\.ts|notes\.ts|catalogue\.json)$/],
  ['later-at2-', laterAt(2), /\/client\/generated\/(slack|baseline)\.ts$/],
  ['later-at3-', laterAt(3), /\/client\/generated\/(slack|baseline)\.ts$/],
  ['later-', laterFiles, /\/testing\/generated\/slack\.ts$/],
  ['later-', laterFiles, /\/reference\/generated\/protocol\.json$/],
]

// The golden copy's name for an output: its file name, with the TypeScript ones saying which
// half of the framework they're for.
function goldenName(path: string): string {
  const name = path.split('/').at(-1) ?? path
  if (path.includes('/client/generated/')) return `client-${name}.golden`
  if (path.includes('/testing/generated/')) return `testing-${name}.golden`
  if (path.includes('/reference/generated/')) return `reference-${name}.golden`
  return `${name}.golden`
}

// The later step's golden copies, by name, with the text each output has.
function laterGoldens(): [string, string][] {
  return laterSets.flatMap(([prefix, made, pick]) =>
    [...made]
      .filter(([path]) => pick.test(path))
      .map(([path, text]): [string, string] => [`${prefix}${goldenName(path)}`, text]),
  )
}

if (process.env.UPDATE_GOLDEN === '1') {
  rmSync(golden, { recursive: true, force: true })
  mkdirSync(golden, { recursive: true })
  for (const [path, text] of files) writeFileSync(join(golden, goldenName(path)), text)
  for (const [name, text] of laterGoldens()) writeFileSync(join(golden, name), text)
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
    'client-signals.ts.golden',
    'client-slack.ts.golden',
    'client-storage.ts.golden',
    'reference-protocol.json.golden',
    'testing-board.ts.golden',
    'testing-index.ts.golden',
    'testing-notes.ts.golden',
    'testing-slack.ts.golden',
    'testing-storage.ts.golden',
  ])
})

// A `//` comment never reaches a .d.ts, so whatever a module author reads there has to be written
// as `/** */`: each call on its factory's type, each answer type and enum, a field that came
// later, a limit with a doc and the refusal codes. The testing half never ships a type an author
// names from it, so its comments stay as they are.
test('whatAModuleReadsIsDocumentedWhereItsDeclarationsKeepIt', () => {
  const documented = (text: string, line: string) => {
    const lines = text.split('\n')
    const at = lines.findIndex(each => each.trimStart().startsWith(line))
    assert.ok(at > 0, `no line starts with ${line}`)
    const above = lines[at - 1] ?? ''
    assert.match(above, /\*\/$/, `${line} has no doc above it`)
    const open = lines.slice(0, at).findLastIndex(each => each.trimStart().startsWith('/**'))
    return lines
      .slice(open, at)
      .map(each =>
        each
          .trim()
          .replace(/^\/\*\*|\*\/$/g, '')
          .replace(/^\* ?/, '')
          .trim(),
      )
      .filter(each => each !== '')
      .join(' ')
  }
  const client = (set: Map<string, string>, name: string) =>
    set.get(`modules/framework/src/client/generated/${name}.ts`) as string
  for (const set of [files, laterFiles]) {
    for (const [path, text] of set) {
      if (!/\/client\/generated\/(?!catalogue|baseline|index)[a-z-]+\.ts$/.test(path)) continue
      for (const [line] of text.matchAll(/^export (?:interface|type) \w+/gm)) documented(text, line)
    }
    for (const model of models(set === files ? loadSpecs(good) : later.specs)) {
      const text = client(set, model.spec.capability)
      // A call's is on the type the factory names, as TypeScript drops the doc of a member it works
      // out for itself when that's spread in, as one above the baseline is.
      const type = `${model.pascal}Calls`
      const members = text.split(`\nexport type ${type} = `)[1]?.split('\n}\n')[0] ?? ''
      assert.ok(text.includes(`\n): ${type} {\n`), `${type} is what the factory hands out`)
      for (const { client, doc } of model.calls) {
        const line = members.includes(`readonly ${client.name}?: `) ? '?: ' : ': '
        assert.equal(
          documented(members, `readonly ${client.name}${line}`),
          doc.join(' ').replace(/\s+/g, ' ').trim(),
        )
      }
      for (const [name, limit] of clientLimits(model.spec)) {
        if (limit.doc !== undefined) documented(text, `${name}: `)
      }
    }
  }
  assert.match(documented(client(files, 'index'), 'export const refusalCodes'), /^The codes a call/)
  assert.equal(
    documented(client(laterFiles, 'slack'), 'readonly reactions?: '),
    'Since slack 2, so an older Bifrost leaves it out.',
  )
})

// A type or an enum can go without a doc in its spec, and the client then says where it's from, as
// a declaration with nothing on it tells its reader nothing.
test('aTypeOrEnumWithNoDocSaysWhereItComesFrom', () => {
  const specs = loadSpecs(good)
  const slack = specs.specs.find(spec => spec.capability === 'slack') as Spec
  assert.equal(slack.types.SlackUser.doc, undefined)
  slack.enums.Kind = ['person', 'app']
  slack.openEnums.push('Kind')
  slack.types.SlackUser.fields.kind = 'Kind'
  const lock = structuredClone(goodLock)
  lock.capabilities.slack.introduced.fields.SlackUser.kind = 1
  const text = outputs(specs, lock, goodReleases, nothingReleased).get(
    'modules/framework/src/client/generated/slack.ts',
  )
  assert.match(
    text ?? '',
    /\/\*\* What bifrost\.slack\.user answers\. \*\/\nexport interface SlackUser/,
  )
  const kind =
    "/** What SlackUser.kind can be. It can gain values, so handle one that isn't here. */"
  assert.ok(text?.includes(`${kind}\nexport type Kind =`))
})

// The names a manifest can give go to the two sides that read one: Heimdall gets a Swift enum of
// its own to switch over, and the build gets the list. A module's client has nothing to say of
// them.
test('aManifestsEnumIsForTheBuildAndHeimdall', () => {
  const specs = loadSpecs(good)
  const slack = specs.specs.find(spec => spec.capability === 'slack') as Spec
  slack.enums.Reader = ['quick', 'slow']
  slack.manifestEnums.push('Reader')
  const made = outputs(specs, goodLock, goodReleases, nothingReleased)
  const text = (end: string) => [...made].find(([path]) => path.endsWith(end))?.[1] ?? ''
  const swift = text('/Slack.generated.swift')
  assert.ok(
    swift.includes(
      [
        '// The names a manifest can give for Reader, from slack.json.',
        'package enum Reader: String, CaseIterable, Codable, Sendable {',
        '    case quick',
        '    case slow',
        '}',
      ].join('\n'),
    ),
  )
  assert.doesNotMatch(swift, /SlackEnums/)
  assert.ok(
    text('/testing/generated/slack.ts').includes(
      "export const readers = Object.freeze(['quick', 'slow'] as const)",
    ),
  )
  for (const end of ['/client/generated/slack.ts', '/reference/generated/protocol.json']) {
    assert.doesNotMatch(text(end), /Reader/, end)
  }
})

test('aFixtureSpecGivesTheCommittedExamples', () => {
  assert.deepEqual(
    matchGolden(path => path.endsWith('/CapabilityExamples.generated.swift')),
    ['CapabilityExamples.generated.swift.golden'],
  )
})

test('everyGoldenCopyIsAnOutput', () => {
  const made = new Set([...files.keys()].map(goldenName))
  for (const [name] of laterGoldens()) made.add(name)
  for (const name of readdirSync(golden)) assert.ok(made.has(name), `${name} is left over`)
})

// The golden Swift with its comments and string literals taken out, so only code is searched.
function swiftCode(): string[] {
  return readdirSync(golden)
    .filter(name => name.endsWith('.swift.golden'))
    .map(name =>
      readFileSync(join(golden, name), 'utf8')
        .replace(/"(?:\\.|[^"\\])*"/g, '""')
        .replace(/\/\/.*$/gm, ''),
    )
}

test('noLineIsOver100Columns', () => {
  for (const name of readdirSync(golden)) {
    readFileSync(join(golden, name), 'utf8')
      .split('\n')
      .forEach((line, place) => {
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
  for (const [path, text] of files) assert.doesNotMatch(text, /[\x80-\uffff]/, path)
  // The fixture's look-alike name and hidden key come out as escapes.
  const examples =
    files.get(
      'Packages/Bifrost/Tests/HeimdallTests/Model/' + 'CapabilityExamples.generated.swift',
    ) ?? ''
  assert.match(examples, /call: "storage\.get\\u\{200B\}"/)
  assert.match(examples, /\.string\("the\\u\{200B\}me"\)/)
})

test('aLineOver100ColumnsFailsGenerationNamingTheFileAndLine', () => {
  assert.throws(
    () => checkOutput('some/file.ts', `fine\n${'x'.repeat(101)}\n`),
    (error: unknown) =>
      error instanceof OutputError &&
      error.message === 'some/file.ts:2: the line is 101 columns, over the 100 a line can have',
  )
})

test('onlyStorageGetSkipsTheFilter', () => {
  const swift = [...files].filter(([path]) => swiftSource(path)).map(([, text]) => text)
  const skips = swift.flatMap(text => [...text.matchAll(/case (\.[\w, .]+): false/g)])
  assert.deepEqual(
    skips.map(match => match[1]),
    ['.get'],
  )
  assert.match(
    files.get(
      'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' + 'Storage.generated.swift',
    ) ?? '',
    /case \.get: false\n\s+case \.set: true/,
  )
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
  cpSync(join(import.meta.dirname, '..', '..', 'framework', 'src'), join(root, 'src'), {
    recursive: true,
  })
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
        const shaped = Object.entries(spec.calls).some(
          ([name, call]) =>
            call.sample?.shape !== undefined && call.sample.at === undefined && name === key,
        )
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
    'bifrost.storage.get',
    'bifrost.storage.set',
    'bifrost.notes.list',
    'bifrost.notes.write',
    'bifrost.notes.tidy',
    'bifrost.slack.channels',
    'bifrost.slack.history',
    'bifrost.slack.thread',
    'bifrost.slack.user',
    'bifrost.cards',
    'bifrost.size',
  ])
  assert.deepEqual(json.calls['bifrost.notes.list'], {
    wire: 'notes.list',
    capability: 'notes',
    since: 2,
    permission: 'notes-read',
    args: [{ name: 'limit', since: 2, optional: true, options: true }],
  })
  assert.deepEqual(json.calls['bifrost.slack.history'].args, [
    { name: 'channel', since: 1, optional: false, options: false },
    { name: 'limit', since: 1, optional: true, options: true },
  ])
  assert.equal(json.calls['bifrost.storage.get'].permission, null)
  assert.deepEqual(json.capabilities.notes, {
    title: 'notes',
    revision: 2,
    permissions: { 'notes-read': { since: 1 }, 'notes-tidy': { since: 1 } },
    calls: ['bifrost.notes.list', 'bifrost.notes.write', 'bifrost.notes.tidy'],
    limits: {
      noteTitle: [{ since: 1, value: 80 }],
      noteBody: [{ since: 1, value: 300 }],
      notePrompt: [{ since: 1, value: 8000 }],
      noteLabel: [{ since: 1, value: 40 }],
      noteList: [{ since: 2, value: 50 }],
      noteListDefault: [{ since: 2, value: 30 }],
    },
  })
  // The TypeScript export holds the same catalogue.
  const ts = files.get('modules/framework/src/client/generated/catalogue.ts') ?? ''
  assert.match(ts, /\nexport const catalogue = \{\n/)
  assert.match(ts, /\n\} as const satisfies Catalogue\n/)
  assert.match(ts, /\n {4}'bifrost\.notes\.list': \{\n {6}wire: 'notes\.list',\n/)
})

// Each capability goes by the title its spec gives it, as Slack does in the fixture, and by its
// name when its spec gives none, as notes does, in the JSON and the TypeScript alike, and only the
// catalogue and the reference change when a title does.
test('eachCapabilityGoesByItsSpecsTitleOrItsName', () => {
  const json = JSON.parse(files.get('modules/framework/src/client/generated/catalogue.json') ?? '')
  const titles = Object.entries(json.capabilities).map(([name, each]) => [
    name,
    (each as { title: string }).title,
  ])
  assert.deepEqual(titles, [
    ['storage', 'storage'],
    ['notes', 'notes'],
    ['slack', 'Slack'],
    ['board', 'board'],
  ])
  const ts = files.get('modules/framework/src/client/generated/catalogue.ts') ?? ''
  assert.match(ts, /\n {4}slack: \{\n {6}title: 'Slack',\n {6}revision: 1,\n/)
  const untitled = loadSpecs(good)
  for (const spec of untitled.specs) delete spec.title
  const without = outputs(untitled, goodLock, goodReleases, nothingReleased)
  assert.deepEqual([...without.keys()], [...files.keys()])
  const differ = [...files.keys()].filter(path => files.get(path) !== without.get(path))
  assert.deepEqual(differ.sort(), [
    'modules/framework/src/client/generated/catalogue.json',
    'modules/framework/src/client/generated/catalogue.ts',
    'modules/framework/src/reference/generated/protocol.json',
    // A refused sample says a Slack user ID, by the title.
    'modules/framework/src/testing/generated/index.ts',
  ])
})

// The inventory is what a build made from the specs hands every module: each capability at the
// lock's revision, so notes at 2, with each call's arg keys sorted rather than in its client's
// order, as the code line sorts them, and each limit its client can read. catalogue.json holds it,
// the Swift writes the same value as HostInventory.current, and the harness takes the catalogue's
// rather than writing its own.
test('theInventoryIsEachCapabilityAtTheLocksRevisionWithItsCallsArgKeys', () => {
  const json = JSON.parse(files.get('modules/framework/src/client/generated/catalogue.json') ?? '')
  assert.deepEqual(json.inventory, {
    schema: 1,
    capabilities: {
      storage: {
        revision: 1,
        calls: { 'storage.get': ['key'], 'storage.set': ['key', 'value'] },
        limits: { storageBytes: 1048576, storageKey: 64 },
      },
      notes: {
        revision: 2,
        calls: {
          'notes.list': ['limit'],
          'notes.write': ['body', 'cards', 'parent', 'title', 'topic'],
          'notes.tidy': ['json', 'prompt', 'state', 'topic'],
        },
        limits: {
          noteTitle: 80,
          noteBody: 300,
          notePrompt: 8000,
          noteLabel: 40,
          noteList: 50,
          noteListDefault: 30,
        },
      },
      slack: {
        revision: 1,
        calls: {
          'slack.channels': [],
          'slack.history': ['channel', 'limit'],
          'slack.thread': ['channel', 'ts'],
          'slack.user': ['id'],
        },
        limits: { slackHistory: 50, slackHistoryDefault: 30 },
      },
      board: { revision: 1, calls: { 'board.cards': ['filter'], 'board.size': [] }, limits: {} },
    },
  })
  // The Swift holds each capability at the same revision with the same calls, keys and limits.
  const swift =
    files.get(
      'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' + 'Capabilities.generated.swift',
    ) ?? ''
  const start = swift.indexOf('\nextension HostInventory {\n')
  assert.ok(start > 0)
  const current = swift.slice(start)
  const quoted = (text: string) => `"${text}"`
  for (const [name, { revision, calls, limits }] of Object.entries(json.inventory.capabilities) as [
    string,
    { revision: number; calls: Record<string, string[]>; limits: Record<string, number> },
  ][]) {
    assert.match(current, new RegExp(`${quoted(name)}: Capability\\(\\s*revision: ${revision}\\b`))
    for (const [wire, keys] of Object.entries(calls)) {
      assert.ok(current.includes(`${quoted(wire)}: [${keys.map(quoted).join(', ')}]`), wire)
    }
    for (const [limit, value] of Object.entries(limits)) {
      assert.ok(current.replaceAll('_', '').includes(`${quoted(limit)}: ${value}`), limit)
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

// The control for the scratch folder: Node runs its TypeScript, not Vite's loader, so an import
// of a name only a type has is refused as Node refuses it, where Vite's loader would drop the
// import and pass. It fails if the protocol project stops handing the scratch folder to Node.
test('nodeRunsTheTypeScriptInTheScratchFolder', async () => {
  const folder = mkdtempSync(join(scratch, 'control-'))
  writeFileSync(join(folder, 'package.json'), '{ "type": "module" }\n')
  writeFileSync(join(folder, 'shape.ts'), 'export type Shape = { size: number }\n')
  const uses =
    "import { Shape } from './shape.ts'\n\nexport const size = (shape: Shape) => shape.size\n"
  writeFileSync(join(folder, 'uses.ts'), uses)
  await assert.rejects(
    import(pathToFileURL(join(folder, 'uses.ts')).href),
    /does not provide an export named 'Shape'/,
  )
})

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
  assert.ok(
    notes.includes(
      [
        "    ...(support.has('notes.list')",
        '      ? {',
        '          list: (options?: { readonly limit?: number }): Promise<Note[]> =>',
        "            call('notes.list', { limit: options?.limit }),",
        '        }',
        '      : {}),',
      ].join('\n'),
    ),
    notes,
  )
})

// The calls of an inventory without its limits, as the SDK's baseline holds them.
function callsOnly(capabilities: Record<string, { limits: unknown }>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(capabilities).map(([name, { limits: _limits, ...rest }]) => [name, rest]),
  )
}

// The baseline the SDK assumes for a host that sends no inventory is the inventory as the
// baseline had it: each capability at its baseline revision with only the calls it had by then,
// each with the arg keys it took then, sorted. So the fixture's has notes at 1 without notes.list.
// Its limits are a table of their own, without the two notes.list brought.
test('theBaselineIsTheInventoryAsTheBaselineHadIt', async () => {
  const made = await imported(clientFile(files, 'baseline.ts'))
  const inventory = JSON.parse(clientFile(files, 'catalogue.json')).inventory
  assert.equal(made.inventorySchema, inventory.schema)
  const { notes, ...rest } = inventory.capabilities
  const { 'notes.list': _list, ...older } = notes.calls
  assert.deepEqual(made.baseline, {
    ...callsOnly(rest),
    notes: { revision: 1, calls: older },
  })
  assert.deepEqual(Object.keys(made).sort(), [
    'baseline',
    'baselineLimits',
    'inventorySchema',
    'limitCapabilities',
  ])
  const { noteList: _most, noteListDefault: _usual, ...noteLimits } = notes.limits
  assert.deepEqual(made.baselineLimits, {
    ...rest.storage.limits,
    ...noteLimits,
    ...rest.slack.limits,
  })
  assert.ok(Object.isFrozen(made.baselineLimits))
  // Each limit says whose entry in the inventory gives it, the later two included.
  const owners = made.limitCapabilities as Record<string, string>
  assert.equal(owners.noteList, 'notes')
  assert.equal(owners.slackHistory, 'slack')
  assert.match(clientFile(files, 'baseline.ts'), /\n {2}readonly noteList\?: number\n/)
  assert.match(clientFile(files, 'baseline.ts'), /\n {2}readonly noteTitle: number\n/)
  // Every capability the specs have can be named, whether or not the baseline has it.
  assert.ok(
    clientFile(files, 'baseline.ts').includes(
      "\nexport type CapabilityName = 'storage' | 'notes' | 'slack' | 'board'\n",
    ),
  )
})

// The generator takes the lock as the baseline while the release table has none, so with it
// nothing waits for the host and the baseline is the inventory itself.
test('withTheLockAsTheBaselineNothingWaits', async () => {
  const noBaseline: Releases = { baselines: {}, releases: [] }
  const made = outputs(loadSpecs(good), goodLock, noBaseline, nothingReleased)
  for (const [path, text] of made) assert.deepEqual(guarded(text), [], path)
  const { baseline } = await imported(clientFile(made, 'baseline.ts'))
  assert.deepEqual(
    baseline,
    callsOnly(JSON.parse(clientFile(made, 'catalogue.json')).inventory.capabilities),
  )
  // A capability the baseline doesn't have yet, as one added since would be, has every call
  // waiting for the host, and isn't in the baseline at all.
  const { board: _board, ...older } = fixtureBaseline
  const newer = outputs(loadSpecs(good), goodLock, noBaseline, nothingReleased, undefined, older)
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
  assert.deepEqual(
    after,
    before.filter(arg => arg !== 'topic'),
  )
  assert.deepEqual(
    baselineInventory(specs, later, { ...fixtureBaseline, notes: 2 }).notes.calls['notes.write'],
    before,
  )
})

// The later step plans as the generator would: slack.history's cursor at slack 2 and since at 3,
// and board.cards' limit at board 2, with the rest of the fixture as it was.
test('theLaterStepIsTheGeneratorsOwn', () => {
  assert.equal(later.lock.capabilities.slack.revision, 3)
  assert.deepEqual(later.lock.capabilities.slack.introduced.args['slack.history'], {
    channel: 1,
    limit: 1,
    cursor: 2,
    since: 3,
  })
  assert.equal(later.lock.capabilities.board.revision, 2)
  assert.deepEqual(later.lock.capabilities.board.introduced.args['board.cards'], {
    filter: 1,
    limit: 2,
  })
  // notes.list came with notes 2, and its after with notes 3.
  assert.equal(later.lock.capabilities.notes.revision, 3)
  assert.deepEqual(later.lock.capabilities.notes.introduced.calls['notes.list'], 2)
  assert.deepEqual(later.lock.capabilities.notes.introduced.args['notes.list'], {
    limit: 2,
    after: 3,
  })
  assert.deepEqual(later.lock.capabilities.storage, goodLock.capabilities.storage)
})

// A call with options that came after it gets withOptions, which closes over its own wire name and
// the host's support, and is typed as the intersection of the call, with the later options the
// baseline doesn't have never, and its withOptions. Later and Options are type aliases. Nothing
// else in the step changes: the other clients and the baseline are the good fixture's own.
test('aCallWithLaterOptionsGetsWithOptions', () => {
  const goldens = laterGoldens()
  for (const [name, text] of goldens) {
    assert.equal(text, readFileSync(join(golden, name), 'utf8'), `${name} differs from its copy`)
  }
  assert.equal(goldens.length, 10)
  const slack = clientFile(laterFiles, 'slack.ts')
  assert.equal(slack.match(/^ +\w+: withOptions</gm)?.length, 1)
  assert.ok(
    slack.includes(
      [
        '    history: withOptions<SlackHistory>(',
        '      (channel: string, options?: SlackHistoryOptions): Promise<SlackPage> =>',
      ].join('\n'),
    ),
    slack,
  )
  assert.ok(slack.includes("      option => support.hasArg('slack.history', option),\n    ),\n"))
  assert.ok(
    slack.includes(
      [
        'export type SlackHistoryLater = {',
        '  readonly cursor: 2',
        '  readonly since: 3',
        '}',
      ].join('\n'),
    ),
  )
  assert.ok(slack.includes('export type SlackHistoryOptions = {\n'))
  assert.ok(
    slack.includes("  options?: Gated<SlackHistoryOptions, 'cursor' | 'since', P>,\n"),
    slack,
  )
  assert.ok(
    slack.includes(
      [
        'export type SlackHistory<P extends keyof SlackHistoryLater = never> = ' +
          'SlackHistoryCall<P> & {',
        '  withOptions<const A extends readonly (keyof SlackHistoryLater)[]>(',
        '    ...options: A',
        '  ): SlackHistory<P | Requested<keyof SlackHistoryLater, A>> | undefined',
        '}',
      ].join('\n'),
    ),
  )
  assert.ok(!slack.includes('export interface SlackHistory'))
  // The step's own Slack sample has a later field, so the examples a refusal shows do change.
  const examples = /^export const sampleShapes[\s\S]*?^\}$/m
  const board = clientFile(laterFiles, 'board.ts')
  assert.ok(board.includes('    cards: withOptions<BoardCards>(\n'), board)
  assert.ok(board.includes("  options?: Gated<BoardCardsOptions, 'limit', P>,\n"), board)
  // notes.list is a call the baseline hasn't got, so it's only there when the host lists it, and
  // its later option gets withOptions all the same.
  const notes = clientFile(laterFiles, 'notes.ts')
  assert.ok(notes.includes("    ...(support.has('notes.list')\n"), notes)
  assert.ok(notes.includes('          list: withOptions<NotesList>(\n'), notes)
  assert.ok(notes.includes("  options?: Gated<NotesListOptions, 'after', P>,\n"), notes)
  for (const [path, text] of laterFiles) {
    if (
      !path.startsWith('modules/framework/') ||
      /\/(slack|board|notes)\.ts$/.test(path) ||
      path.includes('/catalogue.') ||
      path.includes('/reference/')
    )
      continue
    assert.equal(text.replace(examples, ''), files.get(path)?.replace(examples, ''), path)
  }
})

// No call in the good fixture has an option that came after it, notes.list's limit included, as
// it came with its call, so none of its clients has withOptions, takes hasArg or imports
// options.ts.
test('aCallWithNoLaterOptionsHasNoWithOptions', () => {
  for (const [path, text] of files) {
    if (!path.includes('/client/generated/')) continue
    assert.ok(!text.includes('withOptions') && !text.includes('hasArg'), path)
    assert.ok(!text.includes('options.ts'), path)
  }
  assert.ok(clientFile(files, 'notes.ts').includes("...(support.has('notes.list')"))
})

// Once the baseline has an option, every host takes it, so the call takes it directly, but
// withOptions still names it, so a guard a module wrote against an older baseline keeps
// compiling: at slack 2 cursor is direct and only since is gated, and at slack 3 nothing is gated
// and the call keeps withOptions with every option it had.
test('anOptionTheBaselineHasIsDirectAndStillNamed', () => {
  const later = 'export type SlackHistoryLater = {\n  readonly cursor: 2\n  readonly since: 3\n}'
  const at2 = clientFile(laterSets[1][1], 'slack.ts')
  assert.ok(at2.includes(later), at2)
  assert.ok(at2.includes("  options?: Gated<SlackHistoryOptions, 'since', P>,\n"), at2)
  assert.ok(at2.includes('    history: withOptions<SlackHistory>(\n'), at2)
  const at3 = clientFile(laterSets[2][1], 'slack.ts')
  assert.ok(at3.includes(later), at3)
  assert.ok(at3.includes('  options?: Gated<SlackHistoryOptions, never, P>,\n'), at3)
  assert.ok(at3.includes('    history: withOptions<SlackHistory>(\n'), at3)
  assert.ok(at3.includes("      option => support.hasArg('slack.history', option),\n"), at3)
  // The baseline each one assumes for a host with no inventory has the options it guarantees.
  const baselineOf = (made: Map<string, string>) => clientFile(made, 'baseline.ts')
  assert.ok(
    baselineOf(laterSets[1][1]).includes("'slack.history': ['channel', 'cursor', 'limit'],"),
  )
  assert.ok(
    baselineOf(laterSets[2][1]).includes(
      "'slack.history': ['channel', 'cursor', 'limit', 'since'],",
    ),
  )
})

// A call that came after the baseline and has later options of its own is spread on only when the
// host has it, with withOptions inside, so a module asks bifrost.slack.history?.withOptions(...).
// Here the baseline has no slack at all, so history came after it, and cursor and since after
// history.
test('aCallAboveTheBaselineKeepsItsWithOptions', () => {
  const { slack: _slack, ...noSlack } = fixtureBaseline
  const made = clientFile(
    outputs(later.specs, later.lock, goodReleases, nothingReleased, undefined, noSlack),
    'slack.ts',
  )
  assert.deepEqual(guarded(made), ['slack.channels', 'slack.history', 'slack.thread', 'slack.user'])
  assert.ok(made.includes(["    ...(support.has('slack.history')", '      ? {'].join('\n')), made)
  assert.ok(
    made.includes(
      [
        '          history: withOptions<SlackHistory>(',
        '            (channel: string, options?: SlackHistoryOptions): Promise<SlackPage> =>',
      ].join('\n'),
    ),
    made,
  )
  assert.ok(
    made.includes(
      'export type SlackHistoryLater = {\n  readonly cursor: 2\n' + '  readonly since: 3\n}',
    ),
    made,
  )
})

// withOptions only names and gates a call's { } group, so the generator refuses a later arg by
// position rather than type it as if every host took it, in the two lines the user approved, and
// does so whatever the baseline, as withOptions names an option the baseline has too.
test('aLaterArgByPositionIsRefused', () => {
  const specs = structuredClone(later.specs)
  const slack = specs.specs.find(spec => spec.capability === 'slack')
  assert.ok(slack !== undefined)
  slack.calls['slack.history'].client = 'history(channel, since, { limit, cursor })'
  const refusal = {
    name: 'Error',
    message:
      'capabilities/slack.json: slack.history\n' +
      'Move "since" into the options object. Later arguments must support withOptions().',
  }
  assert.throws(() => outputs(specs, later.lock, goodReleases, nothingReleased), refusal)
  assert.throws(() => outputs(specs, later.lock, goodReleases, nothingReleased), OutputError)
  assert.throws(
    () =>
      outputs(specs, later.lock, goodReleases, nothingReleased, undefined, {
        ...fixtureBaseline,
        slack: 3,
      }),
    refusal,
  )
})

// What tsc says about a folder holding a generated client file as generated/<name>, beside the
// calls.ts and options.ts it imports, each line of its output as file(line,column): error TSnnnn.
function typeErrors(name: string, text: string): string[] {
  const folder = mkdtempSync(join(scratch, 'types-'))
  mkdirSync(join(folder, 'generated'))
  writeFileSync(join(folder, 'package.json'), '{ "type": "module" }\n')
  writeFileSync(
    join(folder, 'calls.ts'),
    'export type Json = null | boolean | number | string | ' + 'Json[] | { [key: string]: Json }\n',
  )
  cpSync(
    join(import.meta.dirname, '..', '..', 'framework', 'src', 'client', 'options.ts'),
    join(folder, 'options.ts'),
  )
  writeFileSync(join(folder, 'generated', name), text)
  const tsc = join(import.meta.dirname, '..', '..', 'node_modules', '.bin', 'tsc')
  const done = spawnSync(
    tsc,
    [
      '--ignoreConfig',
      '--strict',
      '--noEmit',
      '--pretty',
      'false',
      '--module',
      'nodenext',
      '--target',
      'es2022',
      '--lib',
      'es2022',
      '--types',
      '',
      '--allowImportingTsExtensions',
      '--verbatimModuleSyntax',
      join('generated', name),
    ],
    { cwd: folder, encoding: 'utf8' },
  )
  return done.stdout
    .split('\n')
    .filter(line => line.includes(': error TS'))
    .map(line => line.replace(/: error (TS\d+):.*$/, ' $1'))
}

// Later and Options are type aliases, so a spec type that takes either name fails to compile
// rather than merging into it and quietly changing the call's options.
test('aSpecTypeWithALaterTypesNameClashes', () => {
  assert.deepEqual(typeErrors('slack.ts', clientFile(laterFiles, 'slack.ts')), [])
  const specs = structuredClone(later.specs)
  const slack = specs.specs.find(spec => spec.capability === 'slack')
  assert.ok(slack !== undefined)
  slack.types.SlackHistoryOptions = { fields: { reason: 'string' } }
  slack.types.SlackHistoryLater = { fields: { reason: 'string' } }
  const { lock } = planLock(later.lock, specs, nothingReleased)
  const clashing = clientFile(outputs(specs, lock, goodReleases, nothingReleased), 'slack.ts')
  const errors = typeErrors('slack.ts', clashing)
  for (const type of ['SlackHistoryOptions', 'SlackHistoryLater']) {
    const declared = [
      ...clashing.matchAll(new RegExp(`^export (?:interface|type) ${type}\\b`, 'gm')),
    ].length
    assert.equal(declared, 2, type)
  }
  // Each name's two declarations are a duplicate identifier, TS2300, whatever follows from it.
  assert.equal(errors.filter(line => line.endsWith(' TS2300')).length, 4, errors.join('\n'))
})

test('noSpecsListedWritesNothing', () => {
  const specs = loadSpecs(good)
  const core = { ...specs.core, capabilities: [] }
  const lock = planLock(
    { ...goodLock, capabilities: {} },
    { core, specs: [] },
    nothingReleased,
  ).lock
  assert.deepEqual([...outputs({ core, specs: [] }, lock, noReleases, nothingReleased)], [])
})

// A spec with no calls, as links.json is, gets no call enum, as Swift won't give an enum with no
// cases a raw type, and a protocol with no requirements and a samples class that answers nothing,
// so its service still sits among the others. Its testing file has no parse, permissions or
// texts, as nothing could read them, only a permission's target, by the permission's name, for
// the build to read.
test('aSpecWithNoCallsGetsItsProtocolAndSamplesOnly', () => {
  const core = loadSpecs(good).core
  const pins: Spec = {
    capability: 'pins',
    doc: ['Pins a module shows, which only the user opens.'],
    permissions: {
      'open-pins': {
        tier: 'permissive',
        approved: '2026-12-16',
        title: 'Open pins',
        target: { kind: 'hosts', most: 3, chosenBy: 'manifest' },
      },
    },
    formats: {},
    enums: {},
    openEnums: [],
    manifestEnums: [],
    limits: {},
    buckets: {},
    refusals: {},
    types: {},
    calls: {},
    samples: {},
    examples: [],
    blocks: {},
    icons: [],
    signals: {},
    signalDocs: {},
    signalsWithout: {},
  }
  const specs = { core: { ...core, capabilities: ['pins'] }, specs: [pins] }
  const made = outputs(
    specs,
    planLock({ ...goodLock, capabilities: {} }, specs, nothingReleased).lock,
    noReleases,
    nothingReleased,
  )
  const swift =
    made.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' + 'Pins.generated.swift') ?? ''
  assert.doesNotMatch(swift, /enum /)
  assert.match(swift, /\n@MainActor package protocol PinsCalls: CapabilityService \{\}\n/)
  assert.match(swift, /\n@MainActor package final class PinsSamples: PinsCalls \{\n/)
  assert.match(swift, /\n {4}package nonisolated init\(\) \{\}\n\}\n$/)
  const testing = made.get('modules/framework/src/testing/generated/pins.ts') ?? ''
  assert.doesNotMatch(testing, /PinsParsedCall|parsePinsCall|pinsCallPermissions|RefusalTexts/)
  const target = [
    '// What open-pins is limited to: the hosts the manifest names, 3 at most.',
    'export const openPinsTarget = Object.freeze({',
    "  permission: 'open-pins',",
    "  kind: 'hosts',",
    "  chosenBy: 'manifest',",
    '  most: 3,',
    '} as const)',
  ]
  assert.ok(testing.includes(`\n${target.join('\n')}\n`), testing)
  // The catalogue still lists what it lets a module ask for.
  const catalogue = JSON.parse(
    made.get('modules/framework/src/client/generated/catalogue.json') ?? '',
  )
  assert.deepEqual(catalogue.capabilities.pins, {
    title: 'pins',
    revision: 1,
    permissions: { 'open-pins': { since: 1 } },
    calls: [],
    limits: {},
  })
  assert.deepEqual(catalogue.calls, {})
  // And the inventory says this build has it, with no calls.
  assert.deepEqual(catalogue.inventory, {
    schema: 1,
    capabilities: { pins: { revision: 1, calls: {}, limits: {} } },
  })
  const shared =
    made.get(
      'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/' + 'Capabilities.generated.swift',
    ) ?? ''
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
  assert.deepEqual(
    result.stale,
    [
      `${model}/Gone.generated.swift`,
      `${model}/Slack.generated.swift`,
      `${client}/gone.ts`,
      `${client}/notes.ts`,
    ].sort(),
  )
  assert.deepEqual(result.written, [])
  assert.deepEqual(result.removed, [])
  assert.deepEqual(snapshot(root), before)

  // The plain run puts it all right, and leaves the hand-written file alone.
  const fixed = run(protocol, root, false, noDocs)
  assert.deepEqual(fixed.removed, [`${model}/Gone.generated.swift`, `${client}/gone.ts`].sort())
  assert.deepEqual(run(protocol, root, true, noDocs).stale, [])
  assert.equal(readFileSync(join(root, model, 'CapabilitySeam.swift'), 'utf8'), 'by hand\n')
})
