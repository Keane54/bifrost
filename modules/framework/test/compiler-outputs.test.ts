// What the module compiler gives any caller beyond its diagnostics, which Eir builds on without the
// compiler knowing it's there: the manifest a preview checks, on the compiler's public face; a
// fingerprint of what a check read, the same for the same files in any folder and after a touch,
// and the full path of each file it read; where each member is in a JSON or JSONC text, and what
// taking one out removes; a preview of a change to the module's tsconfig, read in place of the
// file on disk; and what a preview of requires gives of what its own program read. Each case is the
// compiler fixture's project. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/compiler-outputs.test.ts, from modules/.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'

import { CompilerSession } from '../src/build/compiler/adapter.ts'
import type { Diagnostics, JsonObjectLayout } from '../src/build/compiler/index.ts'
import { ModuleCompiler, proposedManifest } from '../src/build/compiler/index.ts'
import { readManifest } from '../src/build/manifest.ts'
import {
  catalogue,
  changingAfterRead,
  edit,
  helperTypes,
  project,
  sdk,
  tree,
  withDependency,
} from './module-compiler-fixture.ts'

const t = { onTestFinished }

function compiler(): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => made.close())
  return made
}

// The manifest a preview checks is the one proposedManifest makes, so saving it gives a project
// whose check matches the preview. An entry at or below the minimum is kept as it is, as a manifest
// with one is valid, and the key goes when nothing's left to require.
test('theManifestAPreviewChecksIsOnTheCompilersPublicFace', async () => {
  const root = project(t, { slack: 2 })
  const saved = readManifest(root)
  const proposed = proposedManifest(saved, { slack: 3 })
  assert.deepEqual(proposed.requires, { slack: 3 })
  const preview = await compiler().simulate({ root }, { requires: { slack: 3 } })
  const other = project(t, { slack: 2 })
  writeFileSync(join(other, 'bifrost-module.json'), JSON.stringify(proposed))
  assert.deepEqual(preview, await compiler().check({ root: other }))
  assert.deepEqual(proposedManifest(saved, { slack: 1 }).requires, { slack: 1 })
  const none = readManifest(project(t, { slack: null }))
  assert.equal('requires' in proposedManifest(none, {}), false)
})

async function fingerprinted(root: string): Promise<NonNullable<Diagnostics['fingerprint']>> {
  const { fingerprint } = await compiler().check({ root }, { fingerprint: true })
  assert.ok(fingerprint !== undefined)
  return fingerprint
}

// A check only reads what it reads for a fingerprint when it's asked to.
test('aCheckHasAFingerprintOnlyWhenAskedForOne', async () => {
  const root = project(t)
  assert.equal('fingerprint' in (await compiler().check({ root })), false)
  const { inputs, digest, typescript } = await fingerprinted(root)
  assert.match(digest, /^[0-9a-f]{64}$/)
  assert.equal(typescript, '7.1.2')
  const names = inputs.map(each => each.name)
  for (const name of [
    'bifrost-module.json',
    'tsconfig.json',
    'src/module.tsx',
    'src/label.ts',
    '../store/sdk/tsconfig.module.json',
    '../store/sdk/lib/module-client.d.ts',
    'typescript/lib/lib.es5.d.ts',
  ]) {
    assert.ok(names.includes(name), `${name} isn't among ${names.join(', ')}`)
  }
  // Named the same wherever the module is: never a full path or the temporary folder.
  for (const name of names) {
    assert.ok(!name.startsWith('/') && !name.includes(tmpdir()), name)
  }
  assert.deepEqual(
    names,
    [...names].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)),
  )
})

// A check gives the full path of every file it read when it's asked to, whatever it found, so a
// caller can watch them: the module's own code, its tsconfig and the one it extends, the SDK's
// declarations, TypeScript's libraries and the manifest.
test('aCheckGivesTheFilesItReadOnlyWhenAskedForThem', async () => {
  const root = realpathSync(project(t))
  assert.equal('files' in (await compiler().check({ root })), false)
  writeFileSync(join(root, 'src', 'label.ts'), "export const label: number = 'one'\n")
  const { files, diagnostics } = await compiler().check({ root }, { files: true })
  assert.ok(diagnostics.length > 0)
  assert.ok(files !== undefined)
  for (const name of ['bifrost-module.json', 'tsconfig.json', 'src/module.tsx', 'src/label.ts']) {
    assert.ok(files.includes(join(root, name)), `${name} isn't among ${files.join(', ')}`)
  }
  const store = realpathSync(join(root, '..', 'store', 'sdk'))
  assert.ok(files.includes(join(store, 'tsconfig.module.json')))
  assert.ok(files.includes(join(store, 'lib', 'module-client.d.ts')))
  assert.ok(files.some(file => file.endsWith('/lib.es5.d.ts')))
  assert.equal(new Set(files).size, files.length)
})

test('theSameModuleInTwoFoldersAndAfterATouchHasOneFingerprint', async () => {
  const one = project(t)
  const other = project(t)
  const first = await fingerprinted(one)
  assert.deepEqual(await fingerprinted(other), first)
  const later = new Date(Date.now() + 60_000)
  for (const file of ['bifrost-module.json', 'tsconfig.json', 'src/module.tsx', 'src/label.ts']) {
    utimesSync(join(one, file), later, later)
  }
  utimesSync(join(dirname(one), 'store', 'sdk', 'tsconfig.module.json'), later, later)
  assert.deepEqual(await fingerprinted(one), first)
})

// Any input with other content gives another digest: the module's code, its manifest, its
// tsconfig, and a config its tsconfig extends from outside its folder.
test.each([
  {
    what: 'a module file',
    change: (root: string) =>
      edit(root, { files: { 'src/label.ts': "export const label = ''\n" } }),
  },
  { what: 'the manifest', change: (root: string) => edit(root, { slack: 3 }) },
  {
    what: 'the tsconfig',
    change: (root: string) => edit(root, { compilerOptions: { noUnusedLocals: false } }),
  },
  {
    what: 'the config it extends',
    change: (root: string) => {
      const config = join(dirname(root), 'store', 'sdk', 'tsconfig.module.json')
      writeFileSync(config, `${readFileSync(config, 'utf8')}\n`)
    },
  },
])('changing $what changes the fingerprint', async ({ change }) => {
  const root = project(t)
  const before = await fingerprinted(root)
  change(root)
  assert.notEqual((await fingerprinted(root)).digest, before.digest)
})

// The configs in the fingerprint are the ones TypeScript followed, so with ./x in extends and a
// folder x beside x.json, it's x.json that counts, as that's the file TypeScript read.
test('aConfigBesideAFolderOfItsNameIsInTheFingerprint', async () => {
  const root = project(t)
  const own = join(root, 'tsconfig.json')
  const config = JSON.parse(readFileSync(own, 'utf8'))
  mkdirSync(join(root, 'x'))
  writeFileSync(join(root, 'x.json'), JSON.stringify({ extends: config.extends }))
  writeFileSync(own, JSON.stringify({ ...config, extends: './x' }))
  const before = await fingerprinted(root)
  assert.ok(before.inputs.some(each => each.name === 'x.json'))
  writeFileSync(join(root, 'x.json'), `${JSON.stringify({ extends: config.extends })}\n`)
  assert.notEqual((await fingerprinted(root)).digest, before.digest)
})

// A JSONC text with comments, a trailing comma and members of each kind, and what taking out each
// top-level member leaves.
const jsonc = [
  '// The module settings',
  '{',
  '  /* where from */ "extends": "./base.json",',
  '  "compilerOptions": {',
  '    "target": "ES2022", // old',
  '    "lib": ["dom", "es2022"],',
  '    "strict": true,',
  '  },',
  '  "include": ["src"]',
  '}',
  '',
].join('\n')

async function layoutOf(text: string): Promise<JsonObjectLayout> {
  const layout = await compiler().layout(text)
  assert.ok(layout !== undefined)
  return layout
}

const removed = (text: string, ranges: readonly { start: number; end: number }[]) =>
  [...ranges]
    .sort((a, b) => b.start - a.start)
    .reduce((kept, { start, end }) => kept.slice(0, start) + kept.slice(end), text)

test('aLayoutSaysWhereEachMemberAndValueIs', async () => {
  const layout = await layoutOf(jsonc)
  const at = ({ start, end }: { start: number; end: number }) => jsonc.slice(start, end)
  assert.equal(at(layout), jsonc.slice(jsonc.indexOf('{'), jsonc.lastIndexOf('}') + 1))
  assert.deepEqual(
    layout.members.map(member => [member.name, at(member), at(member.value)]),
    [
      ['extends', '"extends": "./base.json"', '"./base.json"'],
      [
        'compilerOptions',
        jsonc.slice(jsonc.indexOf('"compilerOptions"'), jsonc.indexOf('  },') + 3),
        jsonc.slice(jsonc.indexOf('{\n    "target"'), jsonc.indexOf('  },') + 3),
      ],
      ['include', '"include": ["src"]', '["src"]'],
    ],
  )
  const options = layout.members[1]?.value.object
  assert.ok(options !== undefined)
  assert.deepEqual(
    options.members.map(member => [member.name, at(member.value)]),
    [
      ['target', '"ES2022"'],
      ['lib', '["dom", "es2022"]'],
      ['strict', 'true'],
    ],
  )
  assert.deepEqual((options.members[1]?.value.elements ?? []).map(at), ['"dom"', '"es2022"'])
})

test.each([
  {
    member: 'target',
    left: jsonc.replace('"target": "ES2022", ', ''),
  },
  { member: 'lib', left: jsonc.replace('    "lib": ["dom", "es2022"],\n', '') },
  { member: 'strict', left: jsonc.replace('    "strict": true,\n', '') },
])('taking out $member leaves every other byte', async ({ member, left }) => {
  const options = (await layoutOf(jsonc)).members[1]?.value.object
  const found = options?.members.find(each => each.name === member)
  assert.ok(found !== undefined)
  assert.equal(removed(jsonc, found.removal), left)
})

test.each([
  {
    how: 'the last member on its own line',
    text: '{\n  "a": 1, // one\n  "b": 2\n}\n',
    name: 'b',
    left: '{\n  "a": 1 // one\n}\n',
  },
  { how: 'the last member on one line', text: '{ "a": 1, "b": 2 }', name: 'b', left: '{ "a": 1 }' },
  {
    how: 'the first member on one line',
    text: '{ "a": 1, "b": 2 }',
    name: 'a',
    left: '{ "b": 2 }',
  },
  { how: 'the only member', text: '{\n  "a": 1\n}\n', name: 'a', left: '{\n}\n' },
  {
    how: 'the last member with CRLF line breaks',
    text: '{\r\n  "a": 1,\r\n  "b": 2\r\n}\r\n',
    name: 'b',
    left: '{\r\n  "a": 1\r\n}\r\n',
  },
  {
    how: 'a member with CRLF line breaks',
    text: '{\r\n  "a": 1,\r\n  "b": 2\r\n}\r\n',
    name: 'a',
    left: '{\r\n  "b": 2\r\n}\r\n',
  },
  {
    how: 'the last member with a comment after it',
    text: '{\n  "a": 1,\n  "b": 2 // two\n}\n',
    name: 'b',
    left: '{\n  "a": 1\n  // two\n}\n',
  },
  {
    how: 'a member after a character outside the Basic Multilingual Plane',
    text: '{ "name": "\u{1F600}", "requires": { "slack": 2 } }',
    name: 'requires',
    left: '{ "name": "\u{1F600}" }',
  },
])('taking out $how', async ({ text, name, left }) => {
  const found = (await layoutOf(text)).members.find(each => each.name === name)
  assert.ok(found !== undefined)
  assert.equal(removed(text, found.removal), left)
})

test('aTextThatIsntAnObjectHasNoLayout', async () => {
  assert.equal(await compiler().layout('["a"]'), undefined)
  assert.equal(await compiler().layout(''), undefined)
})

// A preview of the tsconfig reads the text given in place of the file, and gives what a check of
// the project saved with it gives, while the disk stays as it was. A preview of requires after it
// starts afresh rather than deriving from settings that were never saved.
test('aPreviewOfTheTsconfigMatchesACheckOfItSaved', async () => {
  const root = project(t)
  const text = readFileSync(join(root, 'tsconfig.json'), 'utf8')
  const config = JSON.parse(text)
  config.compilerOptions.strictNullChecks = false
  const changed = JSON.stringify(config, null, 2)
  const before = tree(dirname(root))
  const service = compiler()
  await service.check({ root })
  const preview = await service.simulate(
    { root },
    { tsconfig: { file: 'tsconfig.json', text: changed } },
  )
  assert.deepEqual(tree(dirname(root)), before)
  const saved = project(t)
  writeFileSync(join(saved, 'tsconfig.json'), changed)
  assert.deepEqual(preview, await compiler().check({ root: saved }))
  assert.ok(preview.diagnostics.some(each => each.code === 'BF-CAP-003'))
  const raised = await service.simulate({ root }, { requires: { slack: 3 } })
  const fresh = project(t, { slack: 3 })
  assert.deepEqual(raised, await compiler().check({ root: fresh }))
})

// What a check read also comes apart, beside the one list that holds it all: the program's
// sources, and the tsconfigs the project inherits, so a caller can tell a config the author chose
// from code a package brought in. A preview gives its own, so a parent config that new settings
// extend is in the preview's configs and not the check's, and a preview of requires reads what the
// check read while nothing has changed.
test('aCheckAndAPreviewEachSayWhichFilesAreSourcesAndWhichConfigs', async () => {
  const root = project(t)
  const parent = join(root, 'parent.json')
  writeFileSync(parent, '{ "compilerOptions": {} }\n')
  const own = join(root, 'tsconfig.json')
  const config = JSON.parse(readFileSync(own, 'utf8'))
  const changed = JSON.stringify({ ...config, extends: [config.extends, './parent.json'] })
  const service = compiler()

  const checked = await service.check({ root }, { files: true })
  const sources = checked.sourceFiles ?? []
  const configs = checked.configFiles ?? []
  assert.ok(sources.includes(join(root, 'src', 'module.tsx')))
  assert.ok(configs.includes(own))
  assert.equal(sources.includes(own), false)
  assert.equal(configs.includes(parent), false)
  assert.deepEqual(
    new Set(checked.files),
    new Set([...sources, ...configs, join(root, 'bifrost-module.json')]),
  )

  const preview = await service.simulate(
    { root },
    { tsconfig: { file: 'tsconfig.json', text: changed } },
    { files: true },
  )
  assert.ok(preview.configFiles?.includes(parent))
  assert.equal(preview.sourceFiles?.includes(parent), false)

  const raised = await service.simulate({ root }, { requires: { slack: 3 } }, { files: true })
  assert.deepEqual(new Set(raised.sourceFiles), new Set(sources))
  assert.deepEqual(new Set(raised.configFiles), new Set(configs))
})

// A preview of other requires builds on the check's program and reads the disk again, so it gives
// its own program's sources rather than the check's: a helper the module imports that wasn't there
// for the check, outside the tsconfig's include so the settings are the same, and the declaration
// outside the module it refers to, are in the preview's lists, so a caller judges the preview's
// diagnostics by what the preview read.
test('aPreviewOfRequiresGivesTheSourcesItRead', async () => {
  // Declarations are checked here, as what the preview finds wrong is in one.
  const files = { 'src/uses.ts': "import '../lib/helper'\n" }
  const compilerOptions = { skipLibCheck: false }
  const root = realpathSync(project(t, { files, compilerOptions }))
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  const service = compiler()
  const checked = await service.check({ root }, { files: true })
  const helper = join(root, 'lib', 'helper.ts')
  const outside = join(elsewhere, 'outside.d.ts')
  assert.equal(checked.sourceFiles?.includes(helper), false)
  writeFileSync(outside, 'declare const outside: NoSuchType\n')
  mkdirSync(dirname(helper))
  writeFileSync(helper, `/// <reference path="${outside}" />\nexport {}\n`)
  const raised = await service.simulate({ root }, { requires: { slack: 3 } }, { files: true })
  assert.ok(raised.diagnostics.some(each => each.code === 'TS2304'))
  for (const file of [helper, outside]) {
    assert.ok(raised.sourceFiles?.includes(file), `${file} isn't among the preview's sources`)
    assert.ok(raised.files?.includes(file), `${file} isn't among the files the preview read`)
  }
})

// The rest of what a preview of requires gives of what it read is its own program's too: a helper
// it found that the check didn't is in its fingerprint, by the text that program checked, and no
// longer among the imports it didn't find. So any change to the helper changes the preview's
// fingerprint, one that leaves what the preview found as it was as well as one that gives the
// module an error, and the same module in another folder still gives the same fingerprint. Every
// preview here builds on the check's program, as nothing the check read has changed.
test('aPreviewOfRequiresFingerprintsWhatItsOwnProgramRead', async () => {
  const baselines = vi.spyOn(CompilerSession.prototype, 'baseline')
  const options = { files: true, fingerprint: true }
  const withHelper = () =>
    realpathSync(project(t, { files: { 'src/uses.ts': "import '../lib/helper'\n" } }))
  const root = withHelper()
  const helper = join(root, 'lib', 'helper.ts')
  const service = compiler()
  const checked = await service.check({ root }, options)
  assert.ok(checked.missing?.includes(join(root, 'lib', 'helper')))
  assert.equal(
    checked.fingerprint?.inputs.some(each => each.name === 'lib/helper.ts'),
    false,
  )
  mkdirSync(dirname(helper))
  const preview = async (text: string) => {
    writeFileSync(helper, text)
    const previewed = await service.simulate({ root }, { requires: { slack: 3 } }, options)
    const input = previewed.fingerprint?.inputs.find(each => each.name === 'lib/helper.ts')
    assert.equal(input?.sha256, createHash('sha256').update(text).digest('hex'))
    assert.ok(previewed.sourceFiles?.includes(helper))
    assert.equal(previewed.missing?.includes(join(root, 'lib', 'helper')), false)
    return previewed
  }
  const ok = await preview("export const a: string = 'ok'\n")
  const other = await preview("export const a: string = 'new'\n")
  assert.deepEqual(other.diagnostics, ok.diagnostics)
  assert.notEqual(other.fingerprint?.digest, ok.fingerprint?.digest)
  const broken = await preview('export const a: string = 123\n')
  assert.ok(
    broken.diagnostics.some(each => each.code === 'TS2322' && each.file === 'lib/helper.ts'),
  )
  assert.notEqual(broken.fingerprint?.digest, other.fingerprint?.digest)
  assert.equal(baselines.mock.calls.length, 1)

  const elsewhere = withHelper()
  const again = compiler()
  await again.check({ root: elsewhere }, options)
  mkdirSync(join(elsewhere, 'lib'))
  writeFileSync(join(elsewhere, 'lib', 'helper.ts'), 'export const a: string = 123\n')
  const moved = await again.simulate({ root: elsewhere }, { requires: { slack: 3 } }, options)
  assert.deepEqual(moved.fingerprint, broken.fingerprint)
})

// A preview gathers what its program read only when it's asked for it: with neither files nor a
// fingerprint, derive hands back none of its sources, the imports it didn't find or a
// fingerprint's inputs, with a fingerprint only the inputs, and with files only the two lists.
test('aPreviewGathersWhatItReadOnlyWhenAskedForIt', async () => {
  const derived = vi.spyOn(CompilerSession.prototype, 'derive')
  const root = project(t)
  const service = compiler()
  const gathered = async (options: { files?: boolean; fingerprint?: boolean }) => {
    const previewed = await service.simulate({ root }, { requires: { slack: 3 } }, options)
    const kept = Object.keys(derived.mock.results.at(-1)?.value ?? {})
    const returned = Object.keys(previewed)
    return {
      kept: kept.filter(key => ['sourceFiles', 'missing', 'inputs'].includes(key)),
      returned: returned.filter(key => ['files', 'fingerprint'].includes(key)),
    }
  }
  assert.deepEqual(await gathered({}), { kept: [], returned: [] })
  assert.deepEqual(await gathered({ fingerprint: true }), {
    kept: ['inputs'],
    returned: ['fingerprint'],
  })
  assert.deepEqual(await gathered({ files: true }), {
    kept: ['sourceFiles', 'missing'],
    returned: ['files'],
  })
})

const sha256 = (text: string) => createHash('sha256').update(text).digest('hex')
const [baselineOf, deriveOf] = [
  CompilerSession.prototype.baseline,
  CompilerSession.prototype.derive,
]

// A fingerprint holds the text of each dependency the compiler checked, as it does the module's
// own code, so a dependency changed on disk the moment after the compiler read it, here an
// installed package's types, isn't taken for what was checked: a check's fingerprint has the text
// it checked, and so does a preview's built on that check's program. The change itself, which
// leaves what the check finds as it was, still gives a new fingerprint.
test('aFingerprintHoldsTheDependencyTextTheCompilerChecked', async () => {
  const hold = changingAfterRead()
  vi.spyOn(CompilerSession, 'open').mockImplementation(hold.open)
  const { root, types } = withDependency(t)
  const named = 'node_modules/sample-helper/index.d.ts'
  const inputOf = (found: Diagnostics) =>
    found.fingerprint?.inputs.find(each => each.name === named)?.sha256
  const options = { fingerprint: true }

  hold.change(types, helperTypes.commented)
  const checked = await compiler().check({ root }, options)
  assert.equal(hold.waiting(), 0)
  assert.equal(inputOf(checked), sha256(helperTypes.valid))

  const service = compiler()
  const again = await service.check({ root }, options)
  assert.deepEqual(again.diagnostics, checked.diagnostics)
  assert.notEqual(again.fingerprint?.digest, checked.fingerprint?.digest)

  hold.change(types, helperTypes.invalid)
  const previewed = await service.simulate({ root }, { requires: { slack: 3 } }, options)
  assert.equal(hold.waiting(), 0)
  assert.equal(inputOf(previewed), sha256(helperTypes.commented))
  assert.equal(
    previewed.diagnostics.some(each => each.file === 'src/uses.ts'),
    false,
  )
})

// The settings a program was made with were read when its session loaded, and its fingerprint
// takes in the tsconfigs as they are later, so a tsconfig changed in between, an inherited one or
// the module's own, mustn't leave the fingerprint describing settings the program never had: it
// can't match the fingerprint of a fresh check or preview with the new settings, which finds
// something else. Here noUnusedLocals goes on just after the settings are read, for a check, and
// for a preview built on a check's program.
test.each([
  { which: 'an inherited config', file: 'base.json' },
  { which: 'the module tsconfig', file: 'tsconfig.json' },
])(
  'a fingerprint never describes settings the program didnt have, changing $which',
  async ({ file }) => {
    const root = project(t, { files: { 'src/unused.ts': 'const unused = 1\nexport {}\n' } })
    const own = join(root, 'tsconfig.json')
    const config = JSON.parse(readFileSync(own, 'utf8'))
    const parent = { extends: config.extends, compilerOptions: { noUnusedLocals: false } }
    writeFileSync(join(root, 'base.json'), JSON.stringify(parent))
    const tsconfig = { ...config, extends: './base.json' }
    writeFileSync(own, JSON.stringify(tsconfig))
    const unusedOn = () => {
      const text =
        file === 'base.json'
          ? { ...parent, compilerOptions: { noUnusedLocals: true } }
          : { ...tsconfig, compilerOptions: { ...tsconfig.compilerOptions, noUnusedLocals: true } }
      writeFileSync(join(root, file), JSON.stringify(text))
    }
    const options = { fingerprint: true }
    const unused = (found: Diagnostics) => found.diagnostics.some(each => each.code === 'TS6133')
    const raise = { requires: { slack: 3 } }

    vi.spyOn(CompilerSession.prototype, 'baseline').mockImplementationOnce(function (
      this: CompilerSession,
      declarations,
    ) {
      unusedOn()
      return baselineOf.call(this, declarations)
    })
    const checked = await compiler().check({ root }, options)
    const fresh = await compiler().check({ root }, options)
    assert.deepEqual([unused(checked), unused(fresh)], [false, true])
    assert.notEqual(checked.fingerprint?.digest, fresh.fingerprint?.digest)

    writeFileSync(join(root, 'base.json'), JSON.stringify(parent))
    writeFileSync(own, JSON.stringify(tsconfig))
    const service = compiler()
    await service.check({ root }, options)
    vi.spyOn(CompilerSession.prototype, 'derive').mockImplementationOnce(function (
      this: CompilerSession,
      ...args
    ) {
      unusedOn()
      return deriveOf.apply(this, args)
    })
    const previewed = await service.simulate({ root }, raise, options)
    const freshPreview = await compiler().simulate({ root }, raise, options)
    assert.deepEqual([unused(previewed), unused(freshPreview)], [false, true])
    assert.notEqual(previewed.fingerprint?.digest, freshPreview.fingerprint?.digest)
  },
)

// A referenced project's tsconfig is read again by a preview's program, which builds on the
// check's, so a save to it between the two gives the preview the new setting, and its fingerprint
// is that setting's, the same as a fresh preview's, never the check's. A check keeps the text its
// own program was built from, even with the save landing before its fingerprint.
test('aReferencedTsconfigSavedAfterTheCheckIsThePreviewsOwn', async () => {
  const root = project(t, {
    files: {
      'ref/a.ts': 'export const a = 1\n',
      'src/uses.ts': "import { a } from '../ref/a.ts'\nexport const b = a\n",
    },
  })
  const own = join(root, 'tsconfig.json')
  const config = JSON.parse(readFileSync(own, 'utf8'))
  writeFileSync(own, JSON.stringify({ ...config, references: [{ path: './ref' }] }))
  const save = (composite: boolean) =>
    writeFileSync(
      join(root, 'ref', 'tsconfig.json'),
      JSON.stringify({ compilerOptions: { composite, declaration: true }, files: ['a.ts'] }),
    )
  const options = { files: true, fingerprint: true }
  const raise = { requires: { slack: 3 } }
  const codes = (found: Diagnostics) => found.diagnostics.map(each => each.code)

  save(false)
  const steadyOff = await compiler().check({ root }, options)
  const service = compiler()
  vi.spyOn(CompilerSession.prototype, 'diagnostics').mockImplementationOnce(function (
    this: CompilerSession,
  ) {
    save(true)
    return diagnosticsOf.call(this)
  })
  const held = await service.check({ root }, options)
  assert.deepEqual(
    [codes(held), held.fingerprint?.digest],
    [codes(steadyOff), steadyOff.fingerprint?.digest],
  )

  save(false)
  const reused = compiler()
  await reused.check({ root }, options)
  save(true)
  const previewed = await reused.simulate({ root }, raise, options)
  const steadyOn = await compiler().simulate({ root }, raise, options)
  assert.notDeepEqual(codes(steadyOn), codes(steadyOff))
  assert.deepEqual(
    [codes(previewed), previewed.fingerprint?.digest],
    [codes(steadyOn), steadyOn.fingerprint?.digest],
  )
})

const diagnosticsOf = CompilerSession.prototype.diagnostics
