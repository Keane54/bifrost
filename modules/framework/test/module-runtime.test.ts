// The module config and what can widen it, through the module compiler and the fixture project
// (see module-compiler-fixture.ts), whose tsconfig extends the framework's tsconfig.module.json as
// the scaffold's does. A module is checked with exactly the built-ins macOS 26.0's JavaScriptCore
// has, by the compiler and by tsc alike, and a use of something the runtime lacks that the table in
// module-runtime.ts names is BF-CAP-006 in place of TypeScript's advice to widen lib or add Node's
// types. Declarations beyond the config, which a dependency or the module's own lib or types
// setting brings in, are BF-CAP-005, a warning, and a use they let through that the table names is
// BF-CAP-006, wherever in the module it is: a binding in another file can't hide it. A module's own
// replacement isn't flagged, types and imports aren't uses, a literal element access is, and a
// name worked out at run time can't be seen.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type {
  Diagnostics,
  ExtraDeclarationsDiagnostic,
  UnavailableDiagnostic,
} from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { floorLimited, hostExcluded } from '../src/build/module-runtime.ts'
import type { ProjectChanges } from './module-compiler-fixture.ts'
import { catalogue, nodeTypes, project, sdk, withRealReact } from './module-compiler-fixture.ts'

// One line for each thing the module runtime lacks: four that macOS 26.0 doesn't have yet, two
// that a JSContext never has, one it has but the config hides, and three that aren't ECMAScript.
const runtime = [
  '// Each line uses something JavaScriptCore lacks on macOS 26.0, or never has in a module.',
  'export const sumPrecise = Math.sumPrecise([1])',
  'export const getOrInsert = new Map<number, number>().getOrInsert(1, 1)',
  'export const getOrInsertComputed = ' +
    'new WeakMap<object, number>().getOrInsertComputed({}, () => 1)',
  'export const concat = Iterator.concat([1])',
  'export const shared = new SharedArrayBuffer(1)',
  'export const waitAsync = Atomics.waitAsync',
  'export const pid = process.pid',
  "export const request = fetch('https://example.invalid')",
  'export const stack = new DisposableStack()',
  '',
].join('\n')

const later = (api: string, macOS: string, line: number, column: number) =>
  `BF-CAP-006 ${line}:${column} ${api} requires macOS ${macOS}. This module supports 26.0.`
const never = (api: string, line: number, column: number) =>
  `BF-CAP-006 ${line}:${column} Bifrost modules can't use ${api}.`

// What the module config makes of each line: the table's APIs as BF-CAP-006, and TypeScript's own
// error for the rest, Atomics among them, as the runtime has it and only the config hides it.
const refused = {
  sumPrecise: later('Math.sumPrecise', '26.2', 2, 32),
  getOrInsert: later('Map.prototype.getOrInsert', '26.2', 3, 54),
  getOrInsertComputed: later('WeakMap.prototype.getOrInsertComputed', '26.2', 4, 66),
  concat: later('Iterator.concat', '26.4', 5, 32),
  shared: never('SharedArrayBuffer', 6, 27),
  atomics:
    "TS2583 7:26 Cannot find name 'Atomics'. Do you need to change your target library? " +
    "Try changing the 'lib' compiler option to 'es2017' or later.",
  process: never('process', 8, 20),
  fetch: "TS2304 9:24 Cannot find name 'fetch'.",
  stack: "TS2304 10:26 Cannot find name 'DisposableStack'.",
}

function compiler(t: TestContext): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
  t.onTestFinished(() => made.close())
  return made
}

// The fixture project with the runtime file, at Slack 3 so the fixture's own unguarded call is
// fine, and with any other changes given.
function withRuntime(t: TestContext, changes: ProjectChanges = {}): string {
  return project(t, {
    slack: 3,
    ...changes,
    files: { 'src/runtime.ts': runtime, ...changes.files },
  })
}

// A file's diagnostics, as code, place and message.
const inFile = (file: string, { diagnostics }: Diagnostics) =>
  diagnostics.flatMap(each =>
    each.file === file && 'message' in each
      ? [`${each.code} ${each.line}:${each.column} ${each.message}`]
      : [],
  )
const inRuntime = (result: Diagnostics) => inFile('src/runtime.ts', result)

const warnings = (result: Diagnostics) =>
  result.diagnostics.filter(
    (each): each is ExtraDeclarationsDiagnostic => each.code === 'BF-CAP-005',
  )
const unavailable = (result: Diagnostics) =>
  result.diagnostics.filter((each): each is UnavailableDiagnostic => each.code === 'BF-CAP-006')

// A file of the module's that imports a package's types, which is how a dependency's
// declarations get into the program, and a stand-in for a package that declares globals.
const imports = (name: string) => ({ [`src/${name}.ts`]: `export type * from '${name}'\n` })
const declaresGlobals = (name: string, globals: string) => ({
  [`node_modules/${name}/package.json`]: JSON.stringify({
    name,
    version: '1.0.0',
    type: 'module',
    exports: { '.': { types: './index.d.ts' } },
  }),
  [`node_modules/${name}/index.d.ts`]: `export declare const value: number\n${globals}`,
})
const globalFetch = 'declare global {\n  function fetch(url: string): Promise<unknown>\n}\n'

// The tsconfig a module was scaffolded with before the module config, with its own target, lib
// and types and no extends.
const scaffoldedBefore = (compilerOptions: object) =>
  JSON.stringify({
    compilerOptions: {
      strict: true,
      module: 'preserve',
      moduleResolution: 'bundler',
      jsx: 'react-jsx',
      verbatimModuleSyntax: true,
      noEmit: true,
      paths: { '~/*': ['./src/*'] },
      ...compilerOptions,
    },
    include: ['src'],
  })

test('aModuleIsCheckedWithTheModuleConfigByTheCompilerAndTscAlike', async t => {
  const root = withRuntime(t, { slack: 2 })
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.deepEqual(inRuntime(checked), Object.values(refused))
  // The capability check works the same through the extended config, and nothing is extra.
  const others = checked.diagnostics.filter(each => each.file !== 'src/runtime.ts')
  assert.deepEqual(
    others.map(each => `${each.code} ${each.file}:${each.line}`),
    ['BF-CAP-001 src/module.tsx:6', 'TS2322 src/module.tsx:9'],
  )
  const previewed = await service.simulate({ root }, { requires: { slack: 3 } })
  const kept = previewed.diagnostics.filter(each => each.file !== 'src/runtime.ts')
  assert.deepEqual(
    kept.map(each => each.code),
    ['TS2322'],
  )
  assert.deepEqual(inRuntime(previewed), Object.values(refused))

  // tsc follows the same extends through the same link, and errs in exactly the same places.
  const tsc = join(import.meta.dirname, '..', 'node_modules', '.bin', 'tsc')
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  const places = (lines: string[]) => lines.map(line => line.split(' ')[1])
  const fromTsc = done.stdout
    .split('\n')
    .filter(line => line.startsWith('src/runtime.ts'))
    .map(line => line.replace(/^src\/runtime\.ts\((\d+),(\d+)\): error (TS\d+): /, '$3 $1:$2 '))
  assert.deepEqual(places(fromTsc), places(Object.values(refused)))
})

// The config the module extends is read again whenever the module's settings are, so a preview
// after the installed copy changed answers for the new one rather than the baseline's. The
// compiler holds the module to its own framework's list, though, so es2026.math added to the
// installed copy alone is extra, and Math.sumPrecise is still refused, now as a use it lets
// through.
test('aPreviewSeesAnEditToTheConfigTheModuleExtends', async t => {
  const root = withRuntime(t)
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.ok(inRuntime(checked).includes(refused.sumPrecise))
  assert.equal(unavailable(checked)[0]?.declaration, undefined)
  const installed = realpathSync(join(root, 'node_modules', sdk.specifier, 'tsconfig.module.json'))
  const config = JSON.parse(readFileSync(installed, 'utf8'))
  config.compilerOptions.lib.push('es2026.math')
  writeFileSync(installed, JSON.stringify(config))
  const previewed = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(previewed, await compiler(t).check({ root }))
  assert.ok(inRuntime(previewed).includes(refused.sumPrecise))
  assert.deepEqual(unavailable(previewed)[0]?.declaration?.setting, 'lib')
  assert.deepEqual(
    warnings(previewed).map(each => [each.message, each.names]),
    [["Remove the lib override to use the SDK's module settings.", ['Math.sumPrecise']]],
  )
})

// TypeScript replaces a list with the author's own rather than merging the two, so an author's lib
// or types brings declarations in, which is BF-CAP-005 naming the setting, and a use they let
// through is still BF-CAP-006. A target on its own leaves the config's lib as it is.
test('anAuthorsOwnLibOrTypesIsAWarningAndTheUsesItLetsThroughAreErrors', async t => {
  const target = withRuntime(t, { compilerOptions: { target: 'ES2022' } })
  const targeted = await compiler(t).check({ root: target })
  assert.deepEqual(inRuntime(targeted), Object.values(refused))
  assert.deepEqual(warnings(targeted), [])

  const lib = withRuntime(t, { compilerOptions: { lib: ['es2026'] } })
  const widened = await compiler(t).check({ root: lib })
  const [libWarning, ...noMore] = warnings(widened)
  assert.deepEqual(noMore, [])
  assert.deepEqual(
    { ...libWarning, names: [] },
    {
      code: 'BF-CAP-005',
      category: 'warning',
      file: 'tsconfig.json',
      line: null,
      column: null,
      message: "Remove the lib override to use the SDK's module settings.",
      setting: 'lib',
      names: [],
    },
  )
  for (const name of ['Math.sumPrecise', 'Iterator.concat', 'SharedArrayBuffer']) {
    assert.ok(libWarning?.names?.includes(name), name)
  }
  assert.deepEqual(
    unavailable(widened).map(each => [each.api, each.line, each.declaration?.setting]),
    [
      ['Math.sumPrecise', 2, 'lib'],
      ['Map.prototype.getOrInsert', 3, 'lib'],
      ['WeakMap.prototype.getOrInsertComputed', 4, 'lib'],
      ['Iterator.concat', 5, 'lib'],
      ['SharedArrayBuffer', 6, 'lib'],
      ['Atomics.waitAsync', 7, 'lib'],
      ['process', 8, undefined],
    ],
  )

  const types = withRuntime(t, { compilerOptions: { types: ['node'] } })
  mkdirSync(join(types, 'node_modules', '@types'), { recursive: true })
  symlinkSync(realpathSync(nodeTypes), join(types, 'node_modules', '@types', 'node'))
  const typed = await compiler(t).check({ root: types })
  assert.deepEqual(
    warnings(typed).map(each => [each.file, each.message]),
    [['tsconfig.json', "Remove the types override to use the SDK's module settings."]],
  )
  const nodeUses = unavailable(typed).filter(each => each.declaration !== undefined)
  assert.deepEqual(
    nodeUses.map(each => [each.api, each.declaration?.setting]),
    [
      ['SharedArrayBuffer', 'types'],
      ['process', 'types'],
      ['fetch', 'types'],
      ['DisposableStack', 'types'],
    ],
  )
})

// A package that's installed but that nothing imports isn't in the program, and a module with
// only the config, React's real types and the SDK has nothing extra.
test('aCleanModuleHasNothingExtraWithTheStandInOrReactsRealTypes', async t => {
  const installed = project(t, { leaky: ['leaky-lib', 'leaky-node'] })
  assert.deepEqual(warnings(await compiler(t).check({ root: installed })), [])
  const real = project(t)
  withRealReact(real)
  const checked = await compiler(t).check({ root: real })
  assert.deepEqual(
    checked.diagnostics.map(each => each.code),
    ['BF-CAP-001', 'TS2322'],
  )
})

// A lib reference is global, so a dependency asking for es2026 brings back every API the config
// leaves out. That's one warning at the reference, and each use the table names is an error with
// the declaration it reached.
test('aDependencysLibReferenceIsAWarningAndTheUsesItLetsThroughAreErrors', async t => {
  const root = withRuntime(t, { leaky: ['leaky-lib'], files: imports('leaky-lib') })
  const result = await compiler(t).check({ root })
  const [warning, ...noMore] = warnings(result)
  assert.deepEqual(noMore, [])
  assert.deepEqual(
    { ...warning, names: [] },
    {
      code: 'BF-CAP-005',
      category: 'warning',
      file: '../store/leaky-lib/node_modules/leaky-lib/index.d.ts',
      line: 3,
      column: null,
      message: 'leaky-lib adds types for APIs Bifrost may not support.',
      dependency: 'leaky-lib',
      names: [],
    },
  )
  for (const name of [
    'Atomics',
    'Iterator.concat',
    'Map.prototype.getOrInsert',
    'Map.prototype.getOrInsertComputed',
    'Math.sumPrecise',
    'SharedArrayBuffer',
    'WeakMap.prototype.getOrInsert',
    'WeakMap.prototype.getOrInsertComputed',
  ]) {
    assert.ok(warning?.names?.includes(name), name)
  }
  assert.deepEqual(inRuntime(result), [
    refused.sumPrecise,
    refused.getOrInsert,
    refused.getOrInsertComputed,
    refused.concat,
    refused.shared,
    never('Atomics.waitAsync', 7, 34),
    refused.process,
    refused.fetch,
    refused.stack,
  ])
  const [sumPrecise] = unavailable(result)
  assert.equal(sumPrecise?.declaration?.dependency, 'leaky-lib')
  assert.match(sumPrecise?.declaration?.file ?? '', /\/lib\.es2026\.math\.d\.ts$/)
  assert.equal(typeof sumPrecise?.declaration?.line, 'number')
})

// Node's types are what declare the globals and reference the libs, but the warning names the
// dependency of the module's that asked for them, once.
test('aDependencysNodeTypesAreAWarningAndTheUsesTheyLetThroughAreErrors', async t => {
  const root = withRuntime(t, { leaky: ['leaky-node'], files: imports('leaky-node') })
  const result = await compiler(t).check({ root })
  const [warning, ...noMore] = warnings(result)
  assert.deepEqual(noMore, [])
  assert.deepEqual(
    { ...warning, names: [] },
    {
      code: 'BF-CAP-005',
      category: 'warning',
      file: '../store/leaky-node/node_modules/leaky-node/index.d.ts',
      line: 3,
      column: null,
      message: 'leaky-node adds types for APIs Bifrost may not support.',
      dependency: 'leaky-node',
      names: [],
    },
  )
  for (const name of ['SharedArrayBuffer', 'DisposableStack', 'process', 'fetch', 'Buffer']) {
    assert.ok(warning?.names?.includes(name), name)
  }
  assert.deepEqual(inRuntime(result), [
    refused.sumPrecise,
    refused.getOrInsert,
    refused.getOrInsertComputed,
    refused.concat,
    refused.shared,
    never('Atomics.waitAsync', 7, 34),
    refused.process,
    never('fetch', 9, 24),
    never('DisposableStack', 10, 26),
  ])
  const fetch = unavailable(result).find(each => each.api === 'fetch')
  assert.equal(fetch?.declaration?.dependency, 'leaky-node')
  assert.match(fetch?.declaration?.file ?? '', /@types\/node\//)
})

// The case the review found: the entry binds its own fetch, which hid the global fetch a
// dependency declares from a search that asked what the entry can see, though another file calls
// it. The search starts from a lib file now, where no module binding reaches.
test('aBindingInTheEntryDoesntHideAGlobalAnotherFileUses', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals('globalish', globalFetch),
      'src/module.tsx':
        "import type { value } from 'globalish'\n\nconst fetch = () => 42\n\n" +
        'export const original: number = fetch()\nexport type Value = typeof value\n',
      'src/runtime.ts': "export const answer = fetch('https://example.invalid')\n",
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    warnings(result).map(each => [each.message, each.file, each.line, each.names]),
    [
      [
        'globalish adds types for APIs Bifrost may not support.',
        'node_modules/globalish/index.d.ts',
        3,
        ['fetch'],
      ],
    ],
  )
  assert.deepEqual(inRuntime(result), [never('fetch', 1, 23)])
  assert.deepEqual(inFile('src/module.tsx', result), [])
})

// A module that brings its own fetch declares it itself, so its uses are its own business, even
// beside a dependency that declares one too, which then adds nothing the module hasn't got.
test('aModulesOwnReplacementIsntFlagged', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals('globalish', globalFetch),
      ...imports('globalish'),
      'src/polyfill.ts':
        `${globalFetch}\n` + 'globalThis.fetch = async (url: string) => url\n\nexport {}\n',
      'src/runtime.ts': "export const answer = fetch('https://example.invalid')\n",
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(warnings(result), [])
  assert.deepEqual(inRuntime(result), [])
})

// A type, an import and an export are gone once the module's built, so naming fetch in one isn't
// a use, though the dependency's declaration is still a warning.
test('aTypeOnlyMentionIsntAUse', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals('globalish', globalFetch),
      ...imports('globalish'),
      'src/runtime.ts':
        'export type Fetch = typeof fetch\n' +
        'export let saved: typeof fetch | undefined\n' +
        'export interface Holder {\n  readonly fetch: typeof fetch\n}\n',
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    warnings(result).map(each => each.names),
    [['fetch']],
  )
  assert.deepEqual(inRuntime(result), [])
})

// An element access with a literal name is the same use as a property access. One whose name is
// worked out while the module runs can't be seen, which is the limit of any type check.
test('aLiteralElementAccessIsAUseAndAComputedNameIsntSeen', async t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-lib'],
    files: {
      ...imports('leaky-lib'),
      'src/runtime.ts': [
        "export const quoted = Math['sumPrecise']([1])",
        'export const template = Math[`sumPrecise`]([1])',
        "const name = ['sum', 'Precise'].join('') as 'sumPrecise'",
        'export const computed = Math[name]([1])',
        "export const anyGlobal = (globalThis as Record<string, unknown>)['fe' + 'tch']",
        '',
      ].join('\n'),
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(inRuntime(result), [
    later('Math.sumPrecise', '26.2', 1, 28),
    later('Math.sumPrecise', '26.2', 2, 30),
  ])
})

// A dependency can add to a global the config has with a declare global that merges into its
// interface, rather than bring in a lib. Those members are found under the global's name, with
// the declaration as the place, as nothing referenced them.
test('aDependencyAddingToAnExistingGlobalIsFound', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals(
        'augmenting',
        [
          'declare global {',
          '  interface Math {',
          '    sumPrecise(values: Iterable<number>): number',
          '  }',
          '  interface Map<K, V> {',
          '    getOrInsert(key: K, value: V): V',
          '  }',
          '}',
          '',
        ].join('\n'),
      ),
      ...imports('augmenting'),
      'src/runtime.ts':
        'export const sum = Math.sumPrecise([1])\n' +
        "export const value = new Map<string, number>().getOrInsert('a', 1)\n",
    },
  })
  const result = await compiler(t).check({ root })
  const found = warnings(result).map(each => [each.dependency, each.file, each.line, each.names])
  assert.deepEqual(found, [
    [
      'augmenting',
      'node_modules/augmenting/index.d.ts',
      4,
      ['Map.prototype.getOrInsert', 'Math.sumPrecise'],
    ],
  ])
  assert.deepEqual(inRuntime(result), [
    later('Math.sumPrecise', '26.2', 1, 25),
    later('Map.prototype.getOrInsert', '26.2', 2, 48),
  ])
  assert.deepEqual(unavailable(result)[0]?.declaration, {
    file: 'node_modules/augmenting/index.d.ts',
    line: 4,
    dependency: 'augmenting',
  })
})

// A global a dependency declares that the table doesn't name, which the module may well get from
// that dependency at run time, is the warning alone.
test('aDependencyGlobalTheTableDoesntNameIsOnlyAWarning', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals('configured', 'declare global {\n  var appConfig: { name: string }\n}\n'),
      ...imports('configured'),
      'src/runtime.ts': 'export const name = appConfig.name\n',
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    warnings(result).map(each => each.names),
    [['appConfig']],
  )
  assert.deepEqual(inRuntime(result), [])
})

// Destructuring reads the property as surely as a property access does, nested or not, and so
// does a shorthand property, which reads the value of the name it repeats. A module's own object
// with a property of the same name is its own business.
test('aDestructuredOrShorthandUseIsAUse', async t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-lib', 'leaky-node'],
    files: {
      ...imports('leaky-lib'),
      ...imports('leaky-node'),
      'src/runtime.ts': [
        'const { sumPrecise } = Math',
        'export const sum = sumPrecise([1])',
        'const { fetch } = globalThis',
        "export const request = fetch('x')",
        'export const holder = { structuredClone }',
        'export function nested() {',
        '  const { math: { sumPrecise } } = { math: Math }',
        '  return sumPrecise([1])',
        '}',
        'const own = { fetch: (url: string) => url, structuredClone: 1 }',
        'export function mine() {',
        '  const { fetch, structuredClone } = own',
        "  return [fetch('x'), { structuredClone }]",
        '}',
        '',
      ].join('\n'),
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(inRuntime(result), [
    later('Math.sumPrecise', '26.2', 1, 9),
    never('fetch', 3, 9),
    never('structuredClone', 5, 25),
    later('Math.sumPrecise', '26.2', 7, 19),
  ])
})

// A module made before the module config has a tsconfig that doesn't extend it, so removing a
// setting can't help: it's told to use the module config, with the extends to add and only the
// settings of its own that would still override it, not a list of every default lib name. A
// tsconfig that does extend it and overrides lib keeps the other text (above), and a file of the
// module's own that references a lib gets its own.
test('aTsconfigThatDoesntExtendTheModuleConfigIsToldToUseIt', async t => {
  const legacy = {
    code: 'BF-CAP-005',
    category: 'warning',
    file: 'tsconfig.json',
    line: null,
    column: null,
    message: "Use the SDK's module configuration in tsconfig.json.",
    setting: 'extends',
    extends: '@bifrost-modules/module-framework/tsconfig.module.json',
  }
  const before = withRuntime(t, {
    files: { 'tsconfig.json': scaffoldedBefore({ target: 'es2022', lib: ['es2022'], types: [] }) },
  })
  const scaffolded = await compiler(t).check({ root: before })
  assert.deepEqual(warnings(scaffolded), [{ ...legacy, remove: ['target', 'lib'] }])
  const shared = unavailable(scaffolded).find(each => each.api === 'SharedArrayBuffer')
  assert.equal(shared?.declaration?.setting, 'extends')

  const noLib = withRuntime(t, {
    files: { 'tsconfig.json': scaffoldedBefore({ target: 'es2022', types: [] }) },
  })
  assert.deepEqual(warnings(await compiler(t).check({ root: noLib })), [
    { ...legacy, remove: ['target'] },
  ])

  const ownFile = project(t, {
    slack: 3,
    files: { 'src/sum.ts': '/// <reference lib="es2026.math" />\nexport const sum = 1\n' },
  })
  assert.deepEqual(warnings(await compiler(t).check({ root: ownFile })), [
    {
      code: 'BF-CAP-005',
      category: 'warning',
      file: 'src/sum.ts',
      line: 1,
      column: null,
      message: 'src/sum.ts adds types for APIs Bifrost may not support.',
      dependency: 'src/sum.ts',
      names: ['Math.sumPrecise'],
    },
  ])
})

// Bifrost doesn't look for packages that patch globals: a global only a dependency declares is
// an error at its use, whether the package has code or not, and whether the module imports it
// for its types or for the code that installs the global. A module that wants its own
// implementation imports it by name, or defines it in its own code (above).
test('aGlobalOnlyADependencyDeclaresIsAnErrorHoweverTheDependencyIsImported', async t => {
  const globals = 'declare global {\n  function structuredClone<T>(value: T): T\n}\n'
  const use = 'export const copy = structuredClone({ a: 1 })\n'
  const polyfill = {
    'node_modules/clone-polyfill/package.json': JSON.stringify({
      name: 'clone-polyfill',
      version: '1.0.0',
      type: 'module',
      exports: { '.': { types: './index.d.ts', default: './index.js' } },
    }),
    'node_modules/clone-polyfill/index.d.ts':
      `export declare function clone<T>(value: T): T\n` + globals,
    'node_modules/clone-polyfill/index.js':
      'export function clone(value) {\n  return JSON.parse(JSON.stringify(value))\n}\n' +
      'globalThis.structuredClone ??= clone\n',
  }
  const cases = {
    declarationOnly: { ...declaresGlobals('declared', globals), ...imports('declared') },
    typeOnlyImport: { ...polyfill, ...imports('clone-polyfill') },
    sideEffectImport: { ...polyfill, 'src/polyfill.ts': "import 'clone-polyfill'\n" },
  }
  for (const [name, files] of Object.entries(cases)) {
    const root = project(t, { slack: 3, files: { ...files, 'src/runtime.ts': use } })
    const result = await compiler(t).check({ root })
    assert.deepEqual(inRuntime(result), [never('structuredClone', 1, 21)], name)
  }

  const imported = project(t, {
    slack: 3,
    files: {
      ...polyfill,
      'src/runtime.ts':
        "import { clone } from 'clone-polyfill'\n\nexport const copy = " + 'clone({ a: 1 })\n',
    },
  })
  assert.deepEqual(inRuntime(await compiler(t).check({ root: imported })), [])
})

// bundle() defines process.env.NODE_ENV, so that exact chain runs in Bifrost: it isn't a use of
// process with Node's types in, and TypeScript's own error stands without them.
test('processEnvNodeEnvIsLeftToTheBundle', async t => {
  const chain = "export const dev = process.env.NODE_ENV !== 'production'\n"
  const leaky = project(t, {
    slack: 3,
    leaky: ['leaky-node'],
    files: { ...imports('leaky-node'), 'src/runtime.ts': chain },
  })
  assert.deepEqual(inRuntime(await compiler(t).check({ root: leaky })), [])
  const plain = project(t, { slack: 3, files: { 'src/runtime.ts': chain } })
  const codes = (await compiler(t).check({ root: plain })).diagnostics
    .filter(each => each.file === 'src/runtime.ts')
    .map(each => each.code)
  assert.deepEqual(codes, ['TS2591'])
})

// A directive hides TypeScript's error, but the API is still missing on macOS 26.0, so the use is
// still BF-CAP-006, saying which directive hides it, as BF-CAP-001 does for a call.
test('aDirectiveDoesntHideAnUnavailableApi', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      'src/runtime.ts': [
        '// @ts-ignore',
        'export const ignored = Math.sumPrecise([1])',
        '// @ts-expect-error',
        'export const expected = Math.sumPrecise([1])',
        '',
      ].join('\n'),
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    unavailable(result).map(each => [each.line, each.api, each.suppressedBy]),
    [
      [2, 'Math.sumPrecise', 'ts-ignore'],
      [4, 'Math.sumPrecise', 'ts-expect-error'],
    ],
  )
})

// BF-CAP-005 lists what a module could call: globals with a value and their members, not the
// members of an interface that's only a type, such as ArrayBufferTypes or ImportMeta.
test('aWarningListsOnlyWhatHasAValue', async t => {
  for (const name of ['leaky-lib', 'leaky-node'] as const) {
    const root = project(t, { slack: 3, leaky: [name], files: imports(name) })
    const [warning] = warnings(await compiler(t).check({ root }))
    assert.ok(warning !== undefined, name)
    const names = warning.names ?? []
    const typeOnly = names.filter(each => /^(ArrayBufferTypes|ImportMeta)\./.test(each))
    assert.deepEqual(typeOnly, [], name)
  }
})

// The host's console has log, info, warn, error and debug and nothing else, so another method
// that Node's types declare is BF-CAP-006 under console's own name.
test('aConsoleMethodTheHostLacksIsUnavailable', async t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-node'],
    files: {
      ...imports('leaky-node'),
      // The SDK's console, as the real framework's globals declare it.
      'src/console.ts':
        'declare global {\n  interface Console {\n    log(...values: unknown[]): ' +
        'void\n  }\n  var console: Console\n}\n\nexport {}\n',
      'src/runtime.ts': "console.log('fine')\nconsole.table([])\n",
    },
  })
  assert.deepEqual(inRuntime(await compiler(t).check({ root })), [never('console.table', 2, 9)])
})

// A member keeps the name of the global that declares it, however many other globals inherit it,
// so Math.sumPrecise stays the table's API when a dependency makes ErrorConstructor extend Math,
// and a member Error gets isn't listed again under TypeError, which inherits it.
test('anInheritedMemberKeepsItsOwnGlobalsName', async t => {
  const root = project(t, {
    slack: 3,
    files: {
      ...declaresGlobals(
        'reexposing',
        [
          'declare global {',
          '  interface Math {',
          '    sumPrecise(values: Iterable<number>): number',
          '  }',
          '  interface ErrorConstructor extends Math {}',
          '  interface Error {',
          '    extra(): void',
          '  }',
          '  interface TypeError {',
          '    own(): void',
          '  }',
          '}',
          '',
        ].join('\n'),
      ),
      ...imports('reexposing'),
      'src/runtime.ts':
        'export const sum = Math.sumPrecise([1])\n' +
        'const { sumPrecise } = Math\n' +
        'export const again = sumPrecise([1])\n',
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(
    warnings(result).map(each => each.names),
    [['Error.prototype.extra', 'Math.sumPrecise', 'TypeError.prototype.own']],
  )
  assert.deepEqual(inRuntime(result), [
    later('Math.sumPrecise', '26.2', 1, 25),
    later('Math.sumPrecise', '26.2', 2, 9),
  ])
})

// A method the module declares for console itself, through a base interface of its own, is the
// module's, even when Node's types declare one of the same name, as a module's own declaration
// and implementation are allowed. Node's other methods are still BF-CAP-006.
test('aConsoleMethodTheModuleDeclaresThroughItsOwnBaseIsAllowed', async t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-node'],
    files: {
      ...imports('leaky-node'),
      'src/console.ts':
        'declare global {\n  interface Console {\n    log(...values: unknown[]): ' +
        'void\n  }\n  var console: Console\n}\n\nexport {}\n',
      'src/own.ts': [
        'interface Grouping {',
        '  group(...label: any[]): void',
        '}',
        'declare global {',
        '  interface Console extends Grouping {}',
        '}',
        "console.group = (...label: unknown[]) => console.log('>', ...label)",
        'export {}',
        '',
      ].join('\n'),
      'src/runtime.ts': "console.group('fine')\nconsole.table([])\n",
    },
  })
  const result = await compiler(t).check({ root })
  assert.deepEqual(inFile('src/own.ts', result), [])
  assert.deepEqual(inRuntime(result), [never('console.table', 2, 9)])
  assert.ok(!warnings(result).some(each => each.names?.includes('console.group')))
})

// The module guide's compatibility reference lists exactly what the two tables hold: each API
// macOS 26.0 hasn't got yet with the macOS that brings it, in a table, and everything a module
// can't use on any macOS 26, after the colon in each item of the list that follows it. So a table
// entry added or taken away has to be in the guide too.
test('theGuidesCompatibilityReferenceListsBothTables', () => {
  const guide = readFileSync(
    join(import.meta.dirname, '..', '..', '..', 'docs', 'writing-modules.md'),
    'utf8',
  )
  const start = guide.indexOf('\n### Compatibility reference\n')
  assert.ok(start >= 0, 'the guide has no compatibility reference')
  const after = guide.slice(start + 1)
  const end = after.slice(1).search(/\n#{1,3} /)
  const section = (end < 0 ? after : after.slice(0, end + 1)).split('\n')
  const names = (text: string) => [...text.matchAll(/`([^`]+)`/g)].map(match => match[1])

  const rows = section.flatMap(line => {
    const row = /^\| `([^`]+)` \| ([\d.]+) \|$/.exec(line)
    return row === null ? [] : [{ name: row[1], macOS: row[2] }]
  })
  assert.deepEqual(
    rows,
    floorLimited.map(({ name, macOS }) => ({ name, macOS })),
  )

  const items: string[] = []
  for (const line of section) {
    if (line.startsWith('- ')) items.push(line.slice(2))
    else if (line.startsWith('  ') && items.length > 0) items[items.length - 1] += ` ${line.trim()}`
  }
  const listed = items.flatMap(item => names(item.slice(item.indexOf(': ') + 2)))
  assert.deepEqual([...listed].sort(), [...hostExcluded].sort())
  assert.equal(new Set(listed).size, listed.length)
})
