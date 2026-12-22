// Tests the type check the build makes before it publishes: what stops a build, with the last one
// left exactly as it was, what an allowUnchecked build lets through and how it's marked, and the
// inputs the check reads, a custom manifest, an entry other than src/module.tsx, a tsconfig and an
// older JavaScript module among them. Each build runs ModuleCompiler on a small module in a
// temporary folder. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/build-check.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'
import { inView, keepCompiler } from '../src/build/check.ts'
import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import type { CheckError } from '../src/build/index.ts'
import { BuildError, buildModule } from '../src/build/index.ts'
import { blocks } from '../src/build/severity.ts'
import { manifest, tempModule, tsconfig } from './temp-module.ts'

const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`
const listing = (folder: string) => readdirSync(folder).sort()
const lastBuild = { 'dist/old.js': 'the last build' }
const t = { onTestFinished }

// The codes of what the check found, in its order.
const codes = (diagnostics: readonly ModuleDiagnostic[]) => diagnostics.map(each => each.code)

async function refused(root: string, options: object = {}): Promise<CheckError> {
  const error = await buildModule({ root, ...options }).then(
    () => assert.fail('the build went ahead'),
    (thrown: unknown) => thrown as CheckError,
  )
  assert.equal(error.name, 'CheckError', error.message)
  return error
}

// The temporary module's tsconfig with more compiler options.
function withOptions(more: object): string {
  const config = JSON.parse(tsconfig)
  return json({ ...config, compilerOptions: { ...config.compilerOptions, ...more } })
}

const stopped: { what: string; files: Record<string, string>; codes: string[] }[] = [
  {
    what: 'a type error',
    files: { 'src/module.tsx': "const count: number = 'one'\n__bifrostSend([count])\n" },
    codes: ['TS2322'],
  },
  {
    what: "a requires entry the SDK can't meet",
    files: { 'bifrost-module.json': json(manifest({ requires: { slack: 99 } })) },
    codes: ['BF-CAP-002'],
  },
  {
    what: 'strictNullChecks off',
    files: { 'tsconfig.json': withOptions({ strictNullChecks: false }) },
    codes: ['BF-CAP-003'],
  },
  {
    what: 'a file with // @ts-nocheck',
    files: { 'src/module.tsx': "// @ts-nocheck\n__bifrostSend([['create', 1, 'Panel', {}]])\n" },
    codes: ['BF-CAP-004'],
  },
  {
    what: 'JavaScript while checkJs is off',
    files: {
      'tsconfig.json': withOptions({ allowJs: true }),
      'src/module.js': "__bifrostSend([['create', 1, 'Panel', { id: 'main' }]])\n",
    },
    codes: ['BF-CAP-004'],
  },
]

test.each(stopped)(
  'a build with $what is refused and leaves the last one',
  async ({ files, codes: found }) => {
    const entry = 'src/module.js' in files ? { entry: 'src/module.js' } : {}
    const root = tempModule(t, { ...lastBuild, ...files })
    const error = await refused(root, entry)
    assert.equal(error.message, 'Type check failed. dist unchanged.')
    assert.deepEqual(codes(error.diagnostics), found)
    assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
  },
)

// Allowing unchecked files lets BF-CAP-004 through, and only that: the build is marked partially
// validated, with the files it couldn't check among its diagnostics, while an error still stops
// it.
test('allowingUncheckedFilesLetsOnlyThemThroughAndMarksTheBuildPartial', async () => {
  const javascript = tempModule(t, {
    'tsconfig.json': withOptions({ allowJs: true }),
    'src/module.js': "__bifrostSend([['create', 1, 'Panel', { id: 'main' }]])\n",
  })
  const built = await buildModule({
    root: javascript,
    entry: 'src/module.js',
    allowUnchecked: true,
  })
  assert.equal(built.validation, 'partial')
  assert.deepEqual(codes(built.diagnostics), ['BF-CAP-004'])
  assert.deepEqual(listing(built.out), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])

  const both = tempModule(t, {
    ...lastBuild,
    'src/module.tsx': "const count: number = 'one'\n__bifrostSend([count])\n",
    'src/other.ts': '// @ts-nocheck\nexport const other = 1\n',
  })
  const error = await refused(both, { allowUnchecked: true })
  assert.deepEqual(codes(error.diagnostics).sort(), ['BF-CAP-004', 'TS2322'])
  assert.deepEqual(listing(join(both, 'dist')), ['old.js'])
})

// An older JavaScript module that asks for checking with // @ts-check, or turns checkJs on, is
// checked like TypeScript, so it builds fully validated.
test.each([
  { how: 'with // @ts-check', options: { allowJs: true }, head: '// @ts-check\n' },
  { how: 'with checkJs on', options: { allowJs: true, checkJs: true }, head: '' },
])('a JavaScript module $how is fully validated', async ({ options, head }) => {
  const root = tempModule(t, {
    'tsconfig.json': withOptions(options),
    'src/module.js': `${head}__bifrostSend([['create', 1, 'Panel', { id: 'main' }]])\n`,
  })
  const built = await buildModule({ root, entry: 'src/module.js' })
  assert.equal(built.validation, 'full')
  assert.deepEqual(built.diagnostics, [])
})

// The check reads the manifest, the entry and the tsconfig the build is given, and names them
// from the module's folder, and the message names the out folder the build left alone.
test('theCheckReadsTheManifestEntryAndTsconfigTheBuildIsGiven', async () => {
  const root = tempModule(t, {
    'config/module.json': json(manifest({ requires: { slack: 99 } })),
    'src/main.tsx': "const count: number = 'one'\n__bifrostSend([count])\n",
    'tsconfig.app.json': tsconfig,
    'build/old.js': 'the last build',
  })
  const options = {
    manifest: 'config/module.json',
    entry: 'src/main.tsx',
    tsconfig: 'tsconfig.app.json',
    out: 'build',
  }
  const error = await refused(root, options)
  assert.equal(error.message, 'Type check failed. build unchanged.')
  const places = error.diagnostics.map(({ code, file }) => [code, file])
  assert.deepEqual(places, [
    ['BF-CAP-002', 'config/module.json'],
    ['TS2322', 'src/main.tsx'],
  ])
  assert.deepEqual(listing(join(root, 'build')), ['old.js'])
})

// A warning never stops a build: a lib the module adds itself, beyond the module config's, gets
// BF-CAP-005 for the APIs it declares, and the build goes ahead, fully validated, with the warning
// among its diagnostics.
test('aWarningDoesntStopTheBuild', async () => {
  const config = join(import.meta.dirname, '..', 'tsconfig.module.json')
  const { lib } = JSON.parse(readFileSync(config, 'utf8')).compilerOptions
  const root = tempModule(t, { 'tsconfig.json': withOptions({ lib: [...lib, 'es2026.math'] }) })
  const built = await buildModule({ root })
  assert.equal(built.validation, 'full')
  assert.deepEqual(codes(built.diagnostics), ['BF-CAP-005'])
})

// A module the check can't read at all, such as one with no tsconfig, is refused with the
// compiler's reason, and the last build stays.
test('aModuleWithNoTsconfigIsRefused', async () => {
  const root = tempModule(t, lastBuild)
  rmSync(join(root, 'tsconfig.json'))
  await assert.rejects(buildModule({ root }), {
    name: 'ModuleCompilerError',
    message: `There's no tsconfig.json in ${realpathSync(root)}.`,
  })
  assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
})

// Which of the compiler's diagnostics stop a build, with unchecked files allowed or not.
const place = { file: 'src/module.tsx', line: 1, column: 1 }
const kinds: { kind: string; diagnostic: ModuleDiagnostic; stops: [boolean, boolean] }[] = [
  {
    kind: 'BF-CAP-001',
    diagnostic: {
      code: 'BF-CAP-001',
      ...place,
      operation: 'slack.search',
      capability: 'slack',
      minimum: 1,
      introduced: 2,
      source: 'baseline',
      manifest: 'bifrost-module.json',
      call: 'bifrost.slack.search',
      fixes: ['guard', 'raise-minimum'],
    },
    stops: [true, true],
  },
  {
    kind: 'BF-CAP-003',
    diagnostic: {
      code: 'BF-CAP-003',
      file: 'tsconfig.json',
      line: null,
      column: null,
      setting: 'strictNullChecks',
    },
    stops: [true, true],
  },
  {
    kind: 'BF-CAP-004',
    diagnostic: {
      code: 'BF-CAP-004',
      file: 'src/a.js',
      line: null,
      column: null,
      reason: 'checkJs',
      tsconfig: 'tsconfig.json',
    },
    stops: [true, false],
  },
  {
    kind: 'a warning',
    diagnostic: {
      code: 'BF-CAP-005',
      category: 'warning',
      file: 'src/a.ts',
      line: 1,
      column: null,
      message: 'x',
    },
    stops: [false, false],
  },
  {
    kind: "TypeScript's error",
    diagnostic: { code: 'TS2322', category: 'error', ...place, message: 'x' },
    stops: [true, true],
  },
  {
    kind: "TypeScript's suggestion",
    diagnostic: { code: 'TS6133', category: 'suggestion', ...place, message: 'x' },
    stops: [false, false],
  },
]

test.each(kinds)(
  '$kind stops a build as it should, unchecked files allowed or not',
  ({ diagnostic, stops }) => {
    assert.deepEqual([blocks(diagnostic, false), blocks(diagnostic, true)], stops)
  },
)

// The check and the bundle each read the files, so a save between the two would put code in dist
// that no check saw. Each of these saves runs as a build's check ends, one for each time it checks.
function savesAfterEachCheck(...saves: (() => void)[]) {
  const closing = ModuleCompiler.prototype.close
  const checking = ModuleCompiler.prototype.check
  const checked = new WeakSet<ModuleCompiler>()
  const check = vi.spyOn(ModuleCompiler.prototype, 'check').mockImplementation(async function (
    this: ModuleCompiler,
    module,
    options,
  ) {
    const result = await checking.call(this, module, options)
    checked.add(this)
    return result
  })
  vi.spyOn(ModuleCompiler.prototype, 'close').mockImplementation(function (this: ModuleCompiler) {
    closing.call(this)
    if (checked.has(this)) saves.shift()?.()
  })
  return check
}
const saysHello = "__bifrostSend([['create', 1, 'Panel', { id: 'main', title: 'hello' }]])\n"

test('aTypeErrorSavedAfterTheCheckIsStillRefused', async () => {
  const root = tempModule(t, lastBuild)
  const file = join(root, 'src', 'module.tsx')
  const wrong = `const count: number = 'one'\n${saysHello}`
  savesAfterEachCheck(() => writeFileSync(file, wrong))
  assert.deepEqual(codes((await refused(root)).diagnostics), ['TS2322'])
  assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
})

test('anEditSavedAfterTheCheckIsCheckedAndBuilt', async () => {
  const root = tempModule(t, { 'src/module.tsx': "import './part.ts'\n", 'src/part.ts': '' })
  const check = savesAfterEachCheck(() => writeFileSync(join(root, 'src', 'part.ts'), saysHello))
  assert.equal((await buildModule({ root })).validation, 'full')
  assert.match(readFileSync(join(root, 'dist', 'module.js'), 'utf8'), /hello/)
  assert.equal(check.mock.calls.length, 2)
})

// The sample data is in neither the check nor the bundle, and it goes into dist all the same.
test.each([
  ['changed', { 'sample-data.json': '{ "version": 1 }' }],
  ['added', {}],
])('sampleDataThatIs %s DuringABuildIsTheOnePublished', async (_, files) => {
  const root = tempModule(t, files)
  const sample = '{ "version": 1, "calls": {} }'
  const check = savesAfterEachCheck(() => writeFileSync(join(root, 'sample-data.json'), sample))
  await new Promise(resolve => setTimeout(resolve, 5))
  await buildModule({ root })
  assert.equal(readFileSync(join(root, 'dist', 'sample-data.json'), 'utf8'), sample)
  assert.equal(check.mock.calls.length, 2)
})

test('aBuildNothingIsSavedDuringChecksOnce', async () => {
  const check = savesAfterEachCheck()
  const root = tempModule(t)
  // A file made in the millisecond the build starts in would count as saved since.
  await new Promise(resolve => setTimeout(resolve, 5))
  await buildModule({ root })
  assert.equal(check.mock.calls.length, 1)
})

test('aFileSavedDuringEveryTryIsRefused', async () => {
  const root = tempModule(t, lastBuild)
  const file = join(root, 'src', 'module.tsx')
  const save = (label: string) => () => writeFileSync(file, `// ${label}\n${saysHello}`)
  const check = savesAfterEachCheck(save('one'), save('two'), save('three'), save('four'))
  const error = await buildModule({ root }).then(
    () => assert.fail('the build went ahead'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof BuildError)
  assert.deepEqual(error.findings, [
    {
      code: 'BF-INP-011',
      file: 'src/module.tsx',
      message: 'src/module.tsx kept changing while the build read it, so nothing was published.',
      remedies: ["Build again once nothing's saving the module's files."],
    },
  ])
  assert.equal(check.mock.calls.length, 3)
  assert.deepEqual(listing(join(root, 'dist')), ['old.js'])
})

// A compiler that fails to close after the check doesn't take the place of what the check found,
// or of a build that went ahead.
test('aFailingCloseLeavesWhatTheCheckFound', async () => {
  // The closes check makes itself go as usual, and the close once the check is done fails, as a
  // compiler that has died would.
  const [checking, closing] = [ModuleCompiler.prototype.check, ModuleCompiler.prototype.close]
  const checked = new WeakSet<ModuleCompiler>()
  vi.spyOn(ModuleCompiler.prototype, 'check').mockImplementation(async function (
    this: ModuleCompiler,
    module,
    options,
  ) {
    const result = await checking.call(this, module, options)
    checked.add(this)
    return result
  })
  const close = vi.spyOn(ModuleCompiler.prototype, 'close').mockImplementation(function (
    this: ModuleCompiler,
  ) {
    closing.call(this)
    if (checked.has(this)) throw new Error('The compiler had already gone.')
  })
  const root = tempModule(t, { 'src/module.tsx': "const count: number = 'one'\n" })
  const error = await refused(root)
  assert.deepEqual(codes(error.diagnostics), ['TS2322'])
  const built = await buildModule({ root: tempModule(t) })
  assert.equal(built.validation, 'full')
  assert.ok(close.mock.calls.length >= 2)
})

// The view of what a check can show walks every package the module's types can come from, which a
// dev rebuild would pay for each time, so a check that found nothing returns before it's made, as
// there's nothing for it to judge. A check that found something still makes it, once.
test('theViewIsMadeOnlyForACheckThatFoundSomething', () => {
  const root = tempModule(t, { 'bifrost-module.json': json(manifest()) })
  const made: string[] = []
  const makeView = (folder: string) => {
    made.push(folder)
    return { outside: () => null }
  }
  assert.deepEqual(inView(root, { diagnostics: [], files: [] }, makeView), {
    diagnostics: [],
    refusals: [],
  })
  assert.deepEqual(made, [])
  const found: ModuleDiagnostic = {
    code: 'TS2322',
    category: 'error',
    file: 'src/module.tsx',
    line: 1,
    column: 7,
    message: "Type 'number' is not assignable to type 'string'.",
  }
  const shown = inView(root, { diagnostics: [found], files: [] }, makeView)
  assert.deepEqual(shown, { diagnostics: [found], refusals: [] })
  assert.deepEqual(made, [realpathSync(root)])
})

// A module whose tsconfig extends a base config in a folder of its own beside it, with an option
// TypeScript doesn't know, whose name its settings diagnostic quotes with no file, and the path of
// that config from the module.
function extendsAnOutsideConfig(): { root: string; config: string } {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-base-')))
  onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  const config = JSON.parse(tsconfig)
  const base = { extends: config.extends, compilerOptions: { ...config.compilerOptions, zzKey: 1 } }
  writeFileSync(join(elsewhere, 'base.json'), JSON.stringify(base))
  const root = realpathSync(tempModule(t))
  const extended = relative(root, join(elsewhere, 'base.json'))
  writeFileSync(join(root, 'tsconfig.json'), json({ extends: extended, include: ['src'] }))
  return { root, config: extended }
}

// The compiler's check, with the source and config lists taken out of what it gives, and with
// files the list of every file it read as well, as a compiler that gave none would.
function withoutTheLists(files = false): void {
  const checking = ModuleCompiler.prototype.check
  vi.spyOn(ModuleCompiler.prototype, 'check').mockImplementation(async function (
    this: ModuleCompiler,
    module,
    options,
  ) {
    const { sourceFiles: _, configFiles: __, ...rest } = await checking.call(this, module, options)
    if (!files) return rest
    const { files: ___, ...none } = rest
    return none
  })
}

const typesHidden =
  'Type diagnostics hidden. The check read a file outside the module and its declared dependencies.'
const cantShowTypes =
  "Can't show type errors for this file. It's outside the module and its declared dependencies."

// Without the compiler's source and config lists, a build's own check and a kept compiler's pass
// on nothing in their place, so every file the check read is judged as a source, and a base config
// outside the module hides everything rather than none of it.
test('aCheckWithoutItsListsJudgesEveryFileItReadAsASource', async () => {
  withoutTheLists()
  const { root, config } = extendsAnOutsideConfig()
  const error = await refused(root)
  assert.deepEqual(error.diagnostics, [])
  assert.deepEqual(error.findings, [{ code: 'BF-INP-001', file: config, message: typesHidden }])

  const kept = await keepCompiler()
  onTestFinished(() => kept.close())
  const checked = await kept.check({ root })
  assert.deepEqual([checked.sourceFiles, checked.configFiles], [undefined, undefined])
  assert.deepEqual(inView(root, checked).refusals, [
    { code: 'BF-INP-001', file: config, message: typesHidden },
  ])
})

// With the sources but no config list, a diagnostic with no file, which only settings give, is
// judged against every file the check read, so a config outside still keeps it from showing.
test('aMissingConfigListKeepsASettingsDiagnosticFromShowing', () => {
  const root = realpathSync(tempModule(t))
  const outside = join(root, '..', 'elsewhere', 'base.json')
  const makeView = () => ({ outside: (file: string) => (file === outside ? 'base.json' : null) })
  const settings: ModuleDiagnostic = {
    code: 'TS5023',
    category: 'error',
    file: null,
    line: null,
    column: null,
    message: "Unknown compiler option 'zzKey'.",
  }
  const source = join(root, 'src', 'module.tsx')
  const run = { diagnostics: [settings], files: [source, outside], sourceFiles: [source] }
  assert.deepEqual(inView(root, run, makeView), {
    diagnostics: [],
    refusals: [{ code: 'BF-INP-001', file: 'base.json', message: cantShowTypes }],
  })
})

// Nothing a check found can be judged without the files it read, so a build's own check and a kept
// compiler's stop when the compiler doesn't say, rather than show all of it.
test('aCheckThatDoesntSayWhatItReadStops', async () => {
  withoutTheLists(true)
  const { root } = extendsAnOutsideConfig()
  const internal = "Module compiler internal error: a check didn't say what it read."
  await assert.rejects(buildModule({ root }), { message: internal })
  const kept = await keepCompiler()
  onTestFinished(() => kept.close())
  await assert.rejects(kept.check({ root }), { message: internal })
})
