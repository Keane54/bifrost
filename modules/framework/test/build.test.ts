// Tests buildModule, the sample data check and the bifrost-module command on small modules in
// temporary folders, whose code needs nothing installed. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/build.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { spawnSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { existsSync, lstatSync, readdirSync, readFileSync, symlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { test } from 'vitest'

import type { Built } from '../src/build/index.ts'
import { type BuildError, buildModule, bundle, checkManifest, sha256 } from '../src/build/index.ts'
import { manifestRefusals } from '../src/build/manifest.ts'
import { buildModuleWithInputs, bundleChecked, bundleTarget } from '../src/build/module-build.ts'
import type { SampleRefusal } from '../src/build/sample-data.ts'
import { checkSampleData, sampleRefusals, sampleRules } from '../src/build/sample-data.ts'
import { checkSyntax } from '../src/build/syntax.ts'
import { parser } from '../src/build/vite.ts'
import { runModule } from '../src/testing/index.ts'
import { findLet, readCaseTexts, readFields, readSwift, SwiftFields } from './swift-source.ts'
import { manifest, code as moduleCode, tempModule, usageLine } from './temp-module.ts'

const listing = (folder: string) => readdirSync(folder).sort()

const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

test('theBuildWritesTheHashOfItsOwnCode', async t => {
  const sample = json({ version: 1, storage: { note: 'Kept' } })
  const root = tempModule(t, { 'sample-data.json': sample })
  const built = await buildModule({ root })
  const dist = join(root, 'dist')
  assert.equal(built.out, dist)
  assert.deepEqual(listing(dist), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
    'sample-data.json',
  ])

  const code = readFileSync(join(dist, 'module.js'))
  assert.equal(built.codeSha256, sha256(code))
  assert.equal(built.bytes, code.length)
  const written = JSON.parse(readFileSync(join(dist, 'bifrost-module.json'), 'utf8'))
  assert.deepEqual(written, { ...manifest(), codeSha256: built.codeSha256 })
  assert.equal(checkManifest(written), written)
  assert.equal(readFileSync(join(dist, 'sample-data.json'), 'utf8'), sample)
  // The record goes in last, with the hash of each file Bifrost holds the folder to.
  const record = JSON.parse(readFileSync(join(dist, 'bifrost-publication.json'), 'utf8'))
  assert.deepEqual(record, {
    format: 1,
    files: {
      'module.js': built.codeSha256,
      'bifrost-module.json': sha256(readFileSync(join(dist, 'bifrost-module.json'))),
      'sample-data.json': sha256(Buffer.from(sample)),
    },
  })

  // One classic script the host runs as it is, which JavaScriptCore 26.0 parses and which draws
  // the module's panel.
  assert.deepEqual(checkSyntax(code.toString(), await parser()), [])
  assert.doesNotMatch(code.toString(), /\bimport\b|\bexport\b/)
  const run = runModule(code.toString(), { manifest: written })
  await run.settle()
  assert.deepEqual(run.refusals, [])
  assert.equal(run.find('Panel').props.id, 'main')

  // The same code builds to the same file, so its hash names it.
  assert.equal((await buildModule({ root })).codeSha256, built.codeSha256)
})

// The real build lists every file the bundle read, with the package that owns it, null for the
// module's own, so a test can tell whose code a module carries, a file that only brings types
// included. It's internal, through buildModuleWithInputs, which buildModule wraps.
test('theBuildSaysWhoOwnsEachFileItRead', async t => {
  const root = tempModule(t, {
    'src/module.tsx': `import './logs.ts'\nimport './types.ts'\n${moduleCode}`,
    'src/logs.ts': "console.log('started')\n",
    'src/types.ts': 'export type Panel = { id: string }\n',
  })
  const built = await buildModuleWithInputs({ root })
  assert.deepEqual(built.inputs, {
    'src/logs.ts': null,
    'src/module.tsx': null,
    'src/types.ts': null,
  })
})

// The public build gives the folder, the hash, the size and what the type check let through, and
// nothing of what the build recorded along the way, which stays internal. The record pins Built's
// keys for the typecheck, as a key Built gained would be missing from it.
const publicKeys: Record<keyof Built, true> = {
  out: true,
  codeSha256: true,
  bytes: true,
  validation: true,
  diagnostics: true,
  findings: true,
}

test('thePublicBuildGivesTheFolderTheHashTheSizeAndWhatTheCheckLetThrough', async t => {
  const built = await buildModule({ root: tempModule(t) })
  assert.deepEqual(Object.keys(built).sort(), Object.keys(publicKeys).sort())
  assert.equal(built.validation, 'full')
  assert.deepEqual(built.diagnostics, [])
  assert.deepEqual(built.findings, [])
})

// Anything else in dist goes once the build's record is in (publish.ts), so dist ends up holding
// only what the build published, as it always has.
test('theBuildLeavesOnlyWhatItPublishedInDist', async t => {
  const root = tempModule(t, {
    'dist/old.js': 'stale',
    'dist/nested/deep.txt': 'stale',
    'dist/sample-data.json': '{"version": 1}',
  })
  await buildModule({ root })
  assert.deepEqual(listing(join(root, 'dist')), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
})

test('theBuildRefusesAnOutFolderOutsideTheModule', async t => {
  const root = tempModule(t, {
    'config/bifrost-module.json': json(manifest()),
    'samples/sample-data.json': json({ version: 1 }),
  })
  const outside = (out: string, shown = out) =>
    `The out folder has to be a folder inside the module, and ${shown} isn't.`
  const notOwn = (out: string) =>
    `The out folder can't be ${out}, as the build empties it first, so use a folder of its own ` +
    'at the top of the module, such as dist.'
  const elsewhere = join(tmpdir(), 'elsewhere')
  for (const out of ['..', '../dist', elsewhere, join(root, '..', 'other')]) {
    await assert.rejects(buildModule({ root, out }), { name: 'BuildError', message: outside(out) })
  }
  // The module's own folder is named in words, as an empty path or a dot reads badly in a text.
  for (const out of ['.', '', root]) {
    const message = outside(out, 'the module folder itself')
    await assert.rejects(buildModule({ root, out }), { name: 'BuildError', message })
  }
  for (const out of ['src', 'SRC', 'test', 'node_modules', '.cache', '.git', 'dist/inner']) {
    await assert.rejects(buildModule({ root, out }), { name: 'BuildError', message: notOwn(out) })
  }
  // Nor the folder the manifest or the sample data is in.
  const named = { manifest: 'config/bifrost-module.json', sampleData: 'samples/sample-data.json' }
  for (const out of ['config', 'samples']) {
    const message = notOwn(out)
    await assert.rejects(buildModule({ root, ...named, out }), { name: 'BuildError', message })
  }
  assert.ok(existsSync(join(root, 'src', 'module.tsx')))
  assert.ok(existsSync(join(root, 'config', 'bifrost-module.json')))

  // A folder of its own at the top of the module is fine, however it's written.
  for (const out of ['build', './out/', join(root, 'release')]) await buildModule({ root, out })
  assert.deepEqual(listing(join(root, 'build')), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
  assert.ok(existsSync(join(root, 'out', 'module.js')))
  assert.ok(existsSync(join(root, 'release', 'module.js')))
})

test('theBuildChecksTheDiskForAnOutFolder', async t => {
  const root = tempModule(t, {
    'package.json': '{"name": "keep-me"}\n',
    'notes/readme.txt': 'keep me',
    'config/bifrost-module.json': json(manifest()),
  })
  const notOwn = (out: string) =>
    `The out folder can't be ${out}, as the build empties it first, so use a folder of its own ` +
    'at the top of the module, such as dist.'
  // A file is never swapped for a folder, a link to a folder only loses nothing because it's
  // refused, and the manifest and package files stay as they were.
  symlinkSync(join(root, 'notes'), join(root, 'linked'))
  symlinkSync(join(root, 'src'), join(root, 'to-src'))
  for (const out of ['bifrost-module.json', 'package.json', 'linked', 'to-src']) {
    const message = notOwn(out)
    await assert.rejects(buildModule({ root, out }), { name: 'BuildError', message })
  }
  assert.equal(readFileSync(join(root, 'package.json'), 'utf8'), '{"name": "keep-me"}\n')
  assert.ok(existsSync(join(root, 'bifrost-module.json')))
  assert.ok(lstatSync(join(root, 'linked')).isSymbolicLink())
  assert.deepEqual(listing(join(root, 'src')), ['host.d.ts', 'module.tsx'])
  assert.deepEqual(listing(join(root, 'notes')), ['readme.txt'])

  // A name the disk reads as src is src, whatever its letters are: U+017F folds to s on a
  // disk that ignores case the way APFS does, and is just another name on one that doesn't.
  const folded = '\u017Frc'
  if (existsSync(join(root, folded))) {
    await assert.rejects(buildModule({ root, out: folded }), { message: notOwn(folded) })
    assert.deepEqual(listing(join(root, 'src')), ['host.d.ts', 'module.tsx'])
  }
  // The folder of the manifest, found through the disk as well as the name.
  const named = { manifest: 'config/bifrost-module.json' }
  const config = notOwn('config')
  await assert.rejects(buildModule({ root, ...named, out: 'config' }), { message: config })
  assert.deepEqual(listing(join(root, 'config')), ['bifrost-module.json'])

  // A plain folder that's there already, with something in it, is emptied as it always was.
  await buildModule({ root, out: 'notes' })
  assert.deepEqual(listing(join(root, 'notes')), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
})

// The build bundles before it empties the out folder, so a folder the code imports from is
// refused with the file it uses, by the input rule, and nothing in it is lost.
test('theBuildRefusesAnOutFolderTheCodeImportsFrom', async t => {
  const root = tempModule(t, {
    'src/module.tsx': "import { panel } from '../lib/panel.ts'\n__bifrostSend([panel])\n",
    'lib/panel.ts': "export const panel = ['create', 1, 'Panel', { id: 'main' }]\n",
    'notes/readme.txt': 'keep me',
  })
  // LIB is lib on a disk that ignores case, as a Mac's does by default.
  const outs = ['lib', './lib/', ...(existsSync(join(root, 'LIB')) ? ['LIB'] : [])]
  for (const out of outs) {
    const folder = out === 'LIB' ? 'LIB' : 'lib'
    await assert.rejects(buildModule({ root, out }), {
      name: 'BuildError',
      message: `Build failed. ${folder} unchanged.`,
      findings: [
        {
          code: 'BF-INP-006',
          file: 'src/module.tsx',
          message: "Can't bundle lib/panel.ts. It's in the output folder.",
          input: 'lib/panel.ts',
        },
      ],
    })
  }
  assert.deepEqual(listing(join(root, 'lib')), ['panel.ts'])
  // A folder the code doesn't use is still fine, and so is dist.
  await buildModule({ root, out: 'notes' })
  assert.deepEqual(listing(join(root, 'notes')), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
  await buildModule({ root })
  assert.deepEqual(listing(join(root, 'dist')), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
})

test('aBundleOverFourMiBIsRefused', async t => {
  // Random text doesn't shrink, so the bundle is as big as the string.
  const text = randomBytes(3_200_000).toString('base64')
  const root = tempModule(t, {
    'src/module.tsx': `console.log(${JSON.stringify(text)})`,
    'dist/old.js': 'the last build',
  })
  const error = await buildModule({ root }).then(
    () => assert.fail('the build went ahead'),
    (thrown: unknown) => thrown as Error,
  )
  assert.equal(error.name, 'BuildError')
  assert.equal(error.message, 'Build failed. dist unchanged.')
  // The limit is on module.js's real bytes, which the finding gives with the limit.
  const [limit, ...others] = (error as BuildError).findings
  assert.deepEqual(others, [])
  assert.equal(limit?.code, 'BF-LIM-001')
  const found = /^module\.js is (\d+) bytes\. Bifrost allows up to 4 MiB\.$/.exec(
    limit?.message ?? '',
  )
  assert.ok(found !== null, limit?.message)
  assert.ok(Number(found[1]) > 4 * 1_048_576)
  assert.equal(limit?.bytes, Number(found[1]))
  assert.equal(limit?.limit, 4 * 1_048_576)
  // A refused build leaves the last one as it was.
  assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
})

test('aManifestBifrostWouldRefuseStopsTheBuild', async t => {
  const root = tempModule(t, { 'dist/old.js': 'the last build' })
  const refusals: [string, string][] = [
    [json(manifest({ panels: [{ id: 'main', title: 'Main', width: 3 }] })), 'unknownKey'],
    ['{"id": ', 'notJSON'],
    [json([manifest()]), 'notJSON'],
  ]
  for (const [text, refusal] of refusals) {
    const named = tempModule(t, { 'bifrost-module.json': text, 'dist/old.js': 'the last build' })
    await assert.rejects(buildModule({ root: named }), { name: 'ManifestError', refusal })
    assert.deepEqual(listing(join(named, 'dist')), ['old.js'])
  }
  const message = `There's no missing.json in ${root}.`
  await assert.rejects(buildModule({ root, manifest: 'missing.json' }), { message })
  const sampleData = 'demo-sample-data.json'
  const missing = `There's no ${sampleData} in ${root}.`
  await assert.rejects(buildModule({ root, sampleData }), { message: missing })
  assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
})

const sampleSwift = readSwift('Heimdall/Model/SampleData.swift')

// InstallLimits.standard from the Swift, with the two limits it takes from other files read too.
function installLimits() {
  const folderSwift = readSwift('Heimdall/Services/ModuleFolder.swift')
  const ModuleFolder = new SwiftFields(
    new Map([['manifestBytes', findLet(folderSwift, 'manifestBytes')]]),
  )
  const moduleLimits = readFields(readSwift('Heimdall/Model/ModuleLimits.swift'), 'standard')
  const ModuleLimits = new SwiftFields(new Map([['standard', moduleLimits]]))
  return readFields(readSwift('Heimdall/Model/InstallLimits.swift'), 'standard', {
    ModuleFolder,
    ModuleLimits,
  })
}

// The rules of the sample check that the specs don't give: the file's cap and nesting, the length
// a key's path is cut to, Bifrost's refusal texts, and the caps slack.json shares with what
// Heimdall keeps by hand. The keys the file takes come from the specs on both sides.
test('theSampleDataRulesMatchHeimdall', () => {
  assert.equal(sampleRules.pathLength, findLet(sampleSwift, 'pathLength'))
  // The Slack sample check takes these from slack.json: the most channels slack.channels can
  // list, and the caps on a channel's name and a message's text.
  const slack = JSON.parse(
    readFileSync(join(import.meta.dirname, '../../protocol/capabilities/slack.json'), 'utf8'),
  ) as {
    calls: { 'slack.channels': { sample: { shape: { most: number } } } }
    types: {
      SlackChannel: { fields: { name: { kept: number } } }
      SlackMessage: { fields: { text: { kept: number } } }
    }
  }
  const record = readSwift('Heimdall/Model/ModuleRecord.swift')
  assert.equal(slack.calls['slack.channels'].sample.shape.most, findLet(record, 'mostChannels'))
  const message = readSwift('Heimdall/Model/Slack/SlackMessage.swift')
  assert.equal(slack.types.SlackChannel.fields.name.kept, findLet(message, 'nameUnits'))
  assert.equal(slack.types.SlackMessage.fields.text.kept, findLet(message, 'textUnits'))

  const install = installLimits()
  assert.equal(sampleRules.maxBytes, install.fields.get('sampleDataBytes'))
  assert.equal(sampleRules.nesting, install.fields.get('nesting'))

  // Each text the check uses is Bifrost's own.
  const texts = readCaseTexts(sampleSwift, 'package enum SampleRefusal', '\n}\n')
  for (const [refusal, text] of Object.entries(sampleRefusals)) {
    assert.equal(text, texts.get(refusal), refusal)
  }
})

test('aFileBifrostReadsAsNotJSONIsRefused', async t => {
  // A lone surrogate escape parses in JavaScript, but Swift's decoder refuses it, so Bifrost
  // would too. A pair is two escapes that make one character, which is fine.
  const lone = '{"version": 1, "storage": {"note": "Kept \\ud800"}}'
  const key = '{"version": 1, "storage": {"\\udc00": 1}}'
  const pair = '{"version": 1, "storage": {"note": "Kept \\ud83d\\ude00"}}'
  for (const sample of [lone, key]) {
    const root = tempModule(t, { 'sample-data.json': sample })
    const message = sampleRefusals.notJSON
    await assert.rejects(buildModule({ root }), { name: 'SampleDataError', message })
    assert.ok(!existsSync(join(root, 'dist')))
  }
  await buildModule({ root: tempModule(t, { 'sample-data.json': pair }) })

  const text = JSON.stringify(manifest()).replace('"Demo module"', '"Notes \\ud800"')
  const bad = tempModule(t, { 'bifrost-module.json': text })
  await assert.rejects(buildModule({ root: bad }), {
    name: 'ManifestError',
    message: manifestRefusals.notJSON,
  })
  assert.ok(!existsSync(join(bad, 'dist')))

  // Bifrost reads a sample no deeper than InstallLimits.nesting, counting the top object.
  const nesting = installLimits().fields.get('nesting')
  assert.equal(typeof nesting, 'number')
  assert.equal(sampleRules.nesting, nesting)
  const deep = (levels: number) => {
    const inner = '['.repeat(levels - 2) + ']'.repeat(levels - 2)
    return `{"version": 1, "storage": {"note": ${inner}}}`
  }
  const limit = Number(nesting)
  await buildModule({ root: tempModule(t, { 'sample-data.json': deep(limit) }) })
  const over = tempModule(t, { 'sample-data.json': deep(limit + 1) })
  const message = sampleRefusals.notJSON
  await assert.rejects(buildModule({ root: over }), { name: 'SampleDataError', message })
  assert.ok(!existsSync(join(over, 'dist')))
})

test('sampleDataWithAnUnknownKeyIsRefused', async t => {
  const refused: [string | Uint8Array, SampleRefusal, string][] = [
    [json({ version: 1, extra: 1 }), 'unknownKey', 'extra'],
    [json({ version: 1, Calls: {}, extra: 1 }), 'unknownKey', 'Calls'],
    [json({ version: 1, calls: { 'storage.get': 1 } }), 'unknownKey', 'calls.storage.get'],
    // notify and discuss.request are answered in sample mode, but never from the file.
    [json({ version: 1, calls: { notify: {} } }), 'unknownKey', 'calls.notify'],
    [json({ version: 1, calls: { 'discuss.request': {} } }), 'unknownKey', 'calls.discuss.request'],
    [json({ version: 1, calls: { 'caf\u{E9}': 1 } }), 'unknownKey', 'calls.caf?'],
    [json({ version: 2, extra: 1 }), 'badAnswer', 'version'],
    [json({ calls: {} }), 'badAnswer', 'version'],
    [json({ version: 1, calls: [] }), 'badAnswer', 'calls'],
    // Only usage.get answers null, as it does before Bifrost has read any usage.
    [json({ version: 1, calls: { 'sessions.list': null } }), 'badAnswer', 'sessions.list'],
    [json({ version: 1, calls: { 'serviceStatus.get': {} } }), 'badAnswer', 'serviceStatus.get'],
    [json({ version: 1, calls: { 'llm.job': {} } }), 'badAnswer', 'llm.job'],
    [json({ version: 1, calls: { 'llm.job': { text: 1 } } }), 'badAnswer', 'llm.job'],
    [json({ version: 1, calls: { 'llm.job': { text: 'a', extra: 1 } } }), 'badAnswer', 'llm.job'],
    [json({ version: 1, storage: [] }), 'badAnswer', 'storage'],
    [json({ version: 1, storage: { Note: 1, b: 2 } }), 'badAnswer', 'storage.Note'],
    ['{"version": 1', 'notJSON', ''],
    [json([]), 'notJSON', ''],
    [new Uint8Array([0x7b, 0xff, 0x7d]), 'notJSON', ''],
    // Bifrost reads a file over its cap as not JSON, as no real sample file is that big.
    [`{"version": 1}${' '.repeat(sampleRules.maxBytes)}`, 'notJSON', ''],
  ]
  for (const [contents, refusal, key] of refused) {
    const root = tempModule(t, { 'sample-data.json': contents })
    const message = sampleRefusals[refusal].replace('{key}', key)
    await assert.rejects(buildModule({ root }), { name: 'SampleDataError', refusal, message })
    assert.ok(!existsSync(join(root, 'dist')), message)
  }

  const taken = {
    version: 1,
    storage: { note: 'Kept', gone: null },
    calls: { 'usage.get': null, 'sessions.list': [], 'llm.job': { json: null } },
  }
  const root = tempModule(t, { 'sample-data.json': json(taken) })
  await buildModule({ root })
  assert.deepEqual(JSON.parse(readFileSync(join(root, 'dist', 'sample-data.json'), 'utf8')), taken)
})

// The data calls' answers are read as Bifrost reads them, with the check bifrost-data.json
// generates, so a row Bifrost would refuse fails the build too, naming its call. A key that's
// missing, or that the answer hasn't got, is named as well, so a typo is easy to find. Bifrost
// itself leaves one it doesn't know out, as a later one might, but the build only knows its own.
test('aSampleRowBifrostWouldRefuseFailsTheBuild', async t => {
  const session = { name: 'Notes', state: 'idle', folder: '/Users/example/notes', branch: null }
  const usage = { source: 'account', updatedAt: 1, fiveHour: null, sevenDay: null }
  const incident = { name: 'Slow', impact: 'minor', status: 'investigating', startedAt: null }
  const service = {
    id: 'api',
    name: 'API',
    level: 'none',
    since: null,
    checkedAt: null,
    incidents: [incident],
  }
  const without = (row: Record<string, unknown>, key: string) =>
    Object.fromEntries(Object.entries(row).filter(([name]) => name !== key))
  // A state and a source can be ones this build doesn't know, but still a short text.
  const refused: [string, unknown, string?][] = [
    ['sessions.list', [{ ...session, state: '' }]],
    ['sessions.list', [without(session, 'branch')], 'branch'],
    ['sessions.list', [session, { ...session, pinned: true }], 'pinned'],
    ['sessions.list', [{ ...without(session, 'branch'), brnach: null }], 'brnach'],
    ['sessions.list', [{ ...session, 'caf\u{E9}': 1 }], 'caf?'],
    ['sessions.list', [{ ...session, ['x'.repeat(80)]: 1 }], 'x'.repeat(43)],
    ['usage.get', { ...usage, source: 'x'.repeat(41) }],
    ['usage.get', { ...usage, fiveHour: { usedPercent: 101, resetsAt: null } }],
    ['serviceStatus.get', [{ ...service, level: 'down' }]],
    [
      'serviceStatus.get',
      [{ ...service, incidents: [without(incident, 'startedAt')] }],
      'startedAt',
    ],
    ['slack.history', { C0123ABCD: [{ ts: '1700000000.000001' }] }, 'user'],
  ]
  for (const [key, value, field] of refused) {
    const sample = json({ version: 1, calls: { [key]: value } })
    const root = tempModule(t, { 'sample-data.json': sample })
    const at = field === undefined ? key : `${field} in ${key}`
    const message = sampleRefusals.badAnswer.replace('{key}', at)
    const what = `${key} ${JSON.stringify(value)}`
    const refusal = { name: 'SampleDataError', refusal: 'badAnswer', message }
    await assert.rejects(buildModule({ root }), refusal, what)
    assert.ok(!existsSync(join(root, 'dist')), what)
    // It goes on to the place that's wrong, then what the call does take, with an example, and the
    // example passes.
    const { remedies } = await buildModule({ root }).catch(error => error)
    const [expected, takes] = remedies
    assert.ok(
      expected.startsWith('Expected ') && expected.includes(` at calls["${key}"]`),
      expected,
    )
    const [, example = ''] = takes.split(' such as ')
    assert.ok(takes.startsWith(`calls["${key}"] takes `), takes)
    checkSampleData({ version: 1, calls: { [key]: JSON.parse(example) } })
  }

  const calls = { 'sessions.list': [session], 'usage.get': usage, 'serviceStatus.get': [service] }
  await buildModule({ root: tempModule(t, { 'sample-data.json': json({ version: 1, calls }) }) })
})

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')

function command(root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [cli, ...args], { cwd: root, encoding: 'utf8' })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

test('theCommandBuildsAndSaysHowToUseIt', async t => {
  const root = tempModule(t)
  const built = command(root, 'build')
  assert.equal(built.status, 0, built.stderr)
  const code = readFileSync(join(root, 'dist', 'module.js'))
  const line = `Built dist: module.js is ${code.length} bytes, with codeSha256 ${sha256(code)}.\n`
  assert.equal(built.stdout, line)

  for (const args of [[], ['release'], ['build', 'now'], ['publish'], ['release', 'v1', 'v2']]) {
    const done = command(root, ...args)
    assert.deepEqual([done.status, done.stdout], [2, ''], `${args}`)
    assert.match(done.stderr, usageLine, `${args}`)
  }

  // A refusal prints its text, and a tag that isn't the version stops before gh would run.
  const refused = tempModule(t, { 'bifrost-module.json': json(manifest({ id: 'bifrost' })) })
  const badID = `${manifestRefusals.badID}\n`
  assert.deepEqual(command(refused, 'build'), { status: 1, stdout: '', stderr: badID })
  const tag = command(root, 'release', 'v9.9.9')
  assert.equal(tag.status, 1)
  assert.match(tag.stderr, /^The tag v9\.9\.9 doesn't match the manifest's version, 1\.2\.0, /)
})

// What the bundler says about a module comes back with the bundle: nothing for a tsconfig whose
// target is ES2026 or later, a warning, under Rolldown's own code, for one whose extends is
// missing, which doesn't stop the bundle, and an error at its place for code that doesn't parse,
// which does.
test('theBundlerSaysWhatItFindsInTheModule', async t => {
  const config = (compilerOptions: object, more: object = {}) => ({
    'tsconfig.json': json({ compilerOptions, ...more }),
  })
  for (const target of ['ES2026', 'ES2027']) {
    const quiet = await bundleChecked({ root: tempModule(t, config({ target })) })
    assert.deepEqual(quiet.findings, [], target)
  }
  const base = config({ target: 'ES2026' }, { extends: './missing.json' })
  const missingRoot = tempModule(t, base)
  const missing = await bundleChecked({ root: missingRoot })
  assert.equal(missing.findings.length, 1)
  const [warning] = missing.findings
  assert.equal(warning?.code, 'TSCONFIG_ERROR')
  assert.equal(warning?.level, 'warn')
  assert.equal(warning?.file, 'src/module.tsx')
  assert.match(
    warning?.message ?? '',
    /^Failed to load tsconfig '.*missing\.json': Tsconfig not found$/,
  )
  // The public bundle prints it, as it has nowhere else to give it.
  const entry = pathToFileURL(join(import.meta.dirname, '..', 'src', 'build', 'index.ts')).href
  const script = `await (await import(${JSON.stringify(entry)})).bundle({ root: '.' })`
  const apart = spawnSync(process.execPath, ['--input-type=module', '--eval', script], {
    cwd: missingRoot,
    encoding: 'utf8',
  })
  assert.equal(apart.status, 0, apart.stderr)
  assert.match(apart.stderr, /^src\/module\.tsx - TSCONFIG_ERROR: Failed to load tsconfig /)

  const broken = bundleChecked({ root: tempModule(t, { 'src/module.tsx': 'export const = 1\n' }) })
  const error = await broken.then(
    () => assert.fail('the bundle went ahead'),
    (thrown: unknown) => thrown as BuildError,
  )
  assert.equal(error.name, 'BuildError')
  const [refusal] = error.findings
  assert.deepEqual(
    { ...refusal, message: undefined, frame: undefined, id: undefined },
    {
      code: 'PLUGIN_ERROR',
      level: 'error',
      plugin: 'builtin:vite-transform',
      file: 'src/module.tsx',
      line: 1,
      column: 14,
      pos: 13,
      message: undefined,
      frame: undefined,
      id: undefined,
    },
  )
  assert.match(refusal?.message ?? '', /^Unexpected token\n/)
})

// The bundler follows a module's extends through the framework's package exports, as tsc does, and
// takes how class fields behave from the target there: ES2022 and later keep a field a field,
// where an older target turns it into an assignment in the constructor. So the build reads the
// module config, and the quiet ES2026 above isn't the bundler ignoring it.
test('theBuildReadsTheModuleConfigTheModuleExtends', async t => {
  const config = JSON.parse(
    readFileSync(join(import.meta.dirname, '..', 'tsconfig.module.json'), 'utf8'),
  )
  const installed = (target: string) =>
    tempModule(t, {
      'node_modules/@bifrost-modules/module-framework/package.json': json({
        name: '@bifrost-modules/module-framework',
        exports: { './tsconfig.module.json': './tsconfig.module.json' },
      }),
      'node_modules/@bifrost-modules/module-framework/tsconfig.module.json': json({
        compilerOptions: { ...config.compilerOptions, target },
      }),
      'tsconfig.json': json({ extends: '@bifrost-modules/module-framework/tsconfig.module.json' }),
      'src/module.tsx': 'class Count { value = 1 }\n__bifrostSend([new Count().value])\n',
    })
  const kept = await bundle({ root: installed(config.compilerOptions.target) })
  assert.match(kept, /value=1/)
  assert.doesNotMatch(kept, /this\.value=1/)
  const older = await bundle({ root: installed('ES2020') })
  assert.match(older, /this\.value=1/)
})

// The bundle is for ES2026. Its output shows the edition is at least ES2024, as a regexp with the
// v flag stays a literal where es2022 turns it into new RegExp, and beyond ES2025, as a using
// declaration is kept rather than lowered to a helper that needs Symbol.dispose, which the host
// hasn't got. JavaScriptCore on macOS 26.0 can't parse it either, so the guard refuses it, at its
// place in the module's source.
test('theBundleIsForES2026', async t => {
  assert.equal(bundleTarget, 'es2026')
  const letters = 'const letters = /[\\p{L}--[a-z]]/v\n__bifrostSend([letters.flags])\n'
  const code = await bundle({ root: tempModule(t, { 'src/module.tsx': letters }) })
  assert.match(code, /\/\[\\p\{L\}--\[a-z\]\]\/v/)
  assert.doesNotMatch(code, /new RegExp/)
  const held = [
    'function held(value: Disposable) {',
    '  using kept = value',
    '  return kept === value',
    '}',
    '__bifrostSend([held({ [Symbol.dispose]() {} })])',
    '',
  ].join('\n')
  await assert.rejects(bundle({ root: tempModule(t, { 'src/module.tsx': held }) }), {
    name: 'BuildError',
    findings: [
      {
        code: 'BF-SYN-001',
        file: 'src/module.tsx',
        line: 2,
        column: 3,
        message: "macOS 26.0 can't run 'using' declarations in module.js.",
        node: 'VariableDeclaration',
        form: "'using' declarations",
      },
    ],
  })
})
