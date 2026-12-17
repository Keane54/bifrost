// The module config and what can widen it, through the module compiler and the fixture project
// (see module-compiler-fixture.ts). A project that extends the framework's tsconfig.module.json,
// as the scaffold's does, is checked with exactly the built-ins macOS 26.0's JavaScriptCore has,
// both by the compiler and by tsc, and an edit to the config it extends is seen. An author's own
// lib or types replaces the config's, as TypeScript has it. Then the two leaks: a dependency whose
// declarations say /// <reference lib="es2026" /> brings back the APIs the config leaves out, and
// one whose declarations say /// <reference types="node" /> brings in Node's globals, whatever
// the module's types setting says. Those two tests assert today's leaky behaviour, so they prove
// the fixtures are real, and they'll change when something catches the leaks. The last tests
// are for the spike's widening search (CompilerSession.widening), which finds both leaks, and an
// author's own lib or types, in the program the compiler already builds, with what brought each
// one in.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import type { TestContext } from 'node:test'

import { CompilerSession } from '../src/build/compiler/adapter.ts'
import { clientDeclarations } from '../src/build/compiler/declarations.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import type { Diagnostics } from '../src/build/compiler/index.ts'
import { minimumsFor } from '../src/build/compiler/requirements.ts'
import type { Cause, Widening } from '../src/build/compiler/widening.ts'
import {
  catalogue,
  extendingTsconfig,
  moduleConfig,
  project,
  sdk,
} from './module-compiler-fixture.ts'
import type { ProjectChanges } from './module-compiler-fixture.ts'

// One line for each thing the module runtime lacks: four that macOS 26.0 doesn't have yet, two
// that a JSContext never has, and three that aren't ECMAScript at all.
const runtime = [
  "// Each line uses something JavaScriptCore lacks on macOS 26.0, or never has in a module.",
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

const newerLib = (name: string, type: string, column: number, line: number, lib = 'es2026') =>
  `TS2550 ${line}:${column} Property '${name}' does not exist on type '${type}'. Do you need ` +
  `to change your target library? Try changing the 'lib' compiler option to '${lib}' or later.`
const sharedMemory = (name: string, column: number, line: number) =>
  `TS2583 ${line}:${column} Cannot find name '${name}'. Do you need to change your target ` +
  "library? Try changing the 'lib' compiler option to 'es2017' or later."

const nodeTypes = join(import.meta.dirname, '..', '..', 'node_modules', '@types', 'node')

// What the module config makes of each line, which is every one of them refused.
const unsupported = {
  sumPrecise: newerLib('sumPrecise', 'Math', 32, 2),
  getOrInsert: newerLib('getOrInsert', 'Map<number, number>', 54, 3),
  getOrInsertComputed: newerLib('getOrInsertComputed', 'WeakMap<object, number>', 66, 4),
  concat: newerLib('concat', 'IteratorConstructor', 32, 5),
  shared: sharedMemory('SharedArrayBuffer', 27, 6),
  atomics: sharedMemory('Atomics', 26, 7),
  process:
    "TS2591 8:20 Cannot find name 'process'. Do you need to install type definitions for node? " +
    "Try `npm i --save-dev @types/node` and then add 'node' to the types field in your tsconfig.",
  fetch: "TS2304 9:24 Cannot find name 'fetch'.",
  stack: "TS2304 10:26 Cannot find name 'DisposableStack'.",
}

// What's still refused once Node's types are in: the ES2026 APIs macOS 26.0 lacks, and
// Atomics.waitAsync, which Node's es2020 reference doesn't reach.
const withNode = [
  unsupported.sumPrecise,
  unsupported.getOrInsert,
  unsupported.getOrInsertComputed,
  unsupported.concat,
  newerLib('waitAsync', 'Atomics', 34, 7, 'es2024'),
]

function compiler(t: TestContext): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
  t.after(() => made.close())
  return made
}

// The fixture project extending the module config, with the runtime file, at Slack 3 so the
// fixture's own unguarded call is fine, and with any other changes given.
function extending(t: TestContext, changes: ProjectChanges = {}): string {
  return project(t, {
    slack: 3,
    ...changes,
    files: { 'tsconfig.json': extendingTsconfig, 'src/runtime.ts': runtime, ...changes.files },
  })
}

// The runtime file's diagnostics, as code, place and message.
const inRuntime = ({ diagnostics }: Diagnostics) =>
  diagnostics.flatMap(each =>
    each.file === 'src/runtime.ts' && 'message' in each
      ? [`${each.code} ${each.line}:${each.column} ${each.message}`]
      : [],
  )

test('aModuleThatExtendsTheModuleConfigIsCheckedWithIt', async t => {
  const root = extending(t, { slack: 2 })
  const service = compiler(t)
  const checked = await service.check({ root })
  assert.deepEqual(inRuntime(checked), Object.values(unsupported))
  // The capability check works the same through the extended config.
  const codes = checked.diagnostics.filter(each => each.file !== 'src/runtime.ts')
  assert.deepEqual(codes.map(each => `${each.code} ${each.file}:${each.line}`), [
    'BF-CAP-001 src/module.tsx:6',
    'TS2322 src/module.tsx:9',
  ])
  const previewed = await service.simulate({ root }, { requires: { slack: 3 } })
  assert.deepEqual(previewed.diagnostics.map(each => `${each.code} ${each.file}:${each.line}`), [
    'TS2322 src/module.tsx:9',
    ...checked.diagnostics.filter(each => each.file === 'src/runtime.ts')
      .map(each => `${each.code} ${each.file}:${each.line}`),
  ])

  // tsc, which follows the same extends through the same link, says exactly the same.
  const tsc = join(import.meta.dirname, '..', 'node_modules', '.bin', 'tsc')
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  const fromTsc = done.stdout
    .split('\n')
    .filter(line => line.startsWith('src/runtime.ts'))
    .map(line => line.replace(/^src\/runtime\.ts\((\d+),(\d+)\): error (TS\d+): /, '$3 $1:$2 '))
  assert.deepEqual(fromTsc, Object.values(unsupported))
})

// The config the module extends is read again whenever the module's settings are, so a preview
// after the framework's config changed, as an update of the framework would change it, answers
// for the new one rather than the baseline's.
test('aPreviewSeesAnEditToTheConfigTheModuleExtends', async t => {
  const root = extending(t)
  const service = compiler(t)
  const before = await service.check({ root })
  assert.ok(inRuntime(before).includes(unsupported.sumPrecise))
  const installed = realpathSync(
    join(root, 'node_modules', sdk.specifier, 'tsconfig.module.json'),
  )
  const config = JSON.parse(readFileSync(installed, 'utf8'))
  config.compilerOptions.lib.push('es2026.math')
  writeFileSync(installed, JSON.stringify(config))
  const previewed = await service.simulate({ root }, { requires: { slack: 3 } })
  const rest = Object.values(unsupported).filter(each => each !== unsupported.sumPrecise)
  assert.deepEqual(inRuntime(previewed), rest)
  assert.deepEqual(previewed, await compiler(t).check({ root }))
})

// TypeScript replaces a list with the author's own rather than merging the two, so an author's
// lib or types widens the module's program however the module config is written, and a target
// on its own leaves the config's lib as it is.
test('anAuthorsOwnLibTypesOrTargetReplacesTheConfigs', async t => {
  const target = extending(t, { compilerOptions: { target: 'ES2022' } })
  assert.deepEqual(inRuntime(await compiler(t).check({ root: target })), Object.values(unsupported))

  const lib = extending(t, { compilerOptions: { lib: ['es2026'] } })
  const { process, fetch, stack } = unsupported
  assert.deepEqual(inRuntime(await compiler(t).check({ root: lib })), [process, fetch, stack])

  // TypeScript's own hint for a missing built-in is to widen lib, which is how an author is
  // most likely to end up here.
  assert.match(unsupported.sumPrecise, /Try changing the 'lib' compiler option to 'es2026'/)

  const types = extending(t, { compilerOptions: { types: ['node'] } })
  mkdirSync(join(types, 'node_modules', '@types'), { recursive: true })
  symlinkSync(realpathSync(nodeTypes), join(types, 'node_modules', '@types', 'node'))
  assert.deepEqual(inRuntime(await compiler(t).check({ root: types })), withNode)
})

// A lib reference in any declaration file in the program is global, so a dependency asking for
// es2026 brings back every API the module config leaves out, the shared memory ones included.
test('aDependencysLibReferenceBringsBackTheUnsupportedApis', async t => {
  const control = extending(t, { leaky: ['leaky-lib'] })
  const unchanged = await compiler(t).check({ root: control })
  assert.deepEqual(inRuntime(unchanged), Object.values(unsupported))

  const leaky = extending(t, {
    leaky: ['leaky-lib'],
    files: { 'src/leak.ts': "export type { newest } from 'leaky-lib'\n" },
  })
  const { process, fetch, stack } = unsupported
  assert.deepEqual(inRuntime(await compiler(t).check({ root: leaky })), [process, fetch, stack])
})

// A types reference brings the package in whatever the module's types setting says, and Node's
// types bring Node's globals, a lib reference of their own to es2020, which declares
// SharedArrayBuffer and Atomics, and another to esnext.disposable, which declares
// DisposableStack. Only Atomics.waitAsync, from es2024, stays out.
test('aDependencysNodeTypesReferenceBringsInNodesGlobals', async t => {
  const control = extending(t, { leaky: ['leaky-node'] })
  const unchanged = await compiler(t).check({ root: control })
  assert.deepEqual(inRuntime(unchanged), Object.values(unsupported))

  const leaky = extending(t, {
    leaky: ['leaky-node'],
    files: { 'src/leak.ts': "export type { portable } from 'leaky-node'\n" },
  })
  assert.deepEqual(inRuntime(await compiler(t).check({ root: leaky })), withNode)
})

// The module config's lib list, which the widening search takes as what's allowed.
const allowed = JSON.parse(readFileSync(moduleConfig, 'utf8')).compilerOptions.lib as string[]

// What the search finds in a project's baseline, with each path shown from the project's
// temporary folder or Node's types, and Node's globals left to the test, as they change with
// each release of Node's types.
function widening(t: TestContext, root: string): Widening[] {
  const session = CompilerSession.open(root)
  t.after(() => session.close())
  const entry = join(root, 'src', 'module.tsx')
  session.load({ root, tsconfig: join(root, 'tsconfig.json'), entry }, sdk)
  session.baseline(clientDeclarations(catalogue, sdk, minimumsFor({ slack: 3 }, catalogue)).text)
  const temp = join(root, '..')
  const node = realpathSync(nodeTypes)
  const shown = (file: string) => file.replace(temp, '<temp>').replace(node, '<node>')
  const cause = ({ file, ...rest }: Cause): Cause => ({ file: shown(file), ...rest })
  return session.widening(allowed).map(({ via, ...each }) => ({
    ...cause(each),
    kind: each.kind,
    adds: each.adds,
    ...(via === undefined ? {} : { via: cause(via) }),
  }) as Widening)
}

// The six APIs' sub-libs, which es2026 brings with it.
const es2026Extras = [
  'es2017.sharedmemory',
  'es2020.sharedmemory',
  'es2024.sharedmemory',
  'es2026.collection',
  'es2026.iterator',
  'es2026.math',
]

test('aProgramWithJustTheModuleConfigIsNoWider', t => {
  assert.deepEqual(widening(t, extending(t)), [])
  // A package that's installed but not imported isn't in the program, so it isn't found either.
  assert.deepEqual(widening(t, extending(t, { leaky: ['leaky-lib', 'leaky-node'] })), [])
})

test('aDependencysLibReferenceIsFoundWhereItIs', t => {
  const root = extending(t, {
    leaky: ['leaky-lib'],
    files: { 'src/leak.ts': "export type { newest } from 'leaky-lib'\n" },
  })
  assert.deepEqual(widening(t, root), [
    {
      file: '<temp>/store/leaky-lib/node_modules/leaky-lib/index.d.ts',
      line: 3,
      reference: 'lib="es2026"',
      kind: 'lib',
      adds: es2026Extras,
    },
  ])
})

// Node's types are what declare the globals and reference the libs, but the place an author can
// do something about is the dependency of theirs that asked for them.
test('aDependencysNodeTypesAreFoundWithTheDependencyThatAskedForThem', t => {
  const root = extending(t, {
    leaky: ['leaky-node'],
    files: { 'src/leak.ts': "export type { portable } from 'leaky-node'\n" },
  })
  const asked = {
    file: '<temp>/store/leaky-node/node_modules/leaky-node/index.d.ts',
    line: 3,
    reference: 'types="node"',
  }
  const found = widening(t, root)
  const globals = found.filter(each => each.kind === 'global')
  assert.equal(globals.length, 1)
  const [nodeGlobals] = globals
  assert.deepEqual({ ...nodeGlobals, adds: [] }, { ...asked, kind: 'global', adds: [] })
  for (const name of ['process', 'fetch', 'Buffer', 'setInterval', 'structuredClone', 'require']) {
    assert.ok(nodeGlobals?.adds.includes(name), name)
  }
  assert.deepEqual(
    found.filter(each => each.kind === 'lib').map(({ line, ...each }) => {
      assert.equal(typeof line, 'number')
      return each
    }),
    [
      {
        file: '<node>/index.d.ts',
        reference: 'lib="es2020"',
        kind: 'lib',
        adds: ['es2017.sharedmemory', 'es2020.sharedmemory'],
        via: asked,
      },
      {
        file: '<node>/index.d.ts',
        reference: 'lib="esnext.disposable"',
        kind: 'lib',
        adds: ['esnext.disposable'],
        via: asked,
      },
    ],
  )
})

test('anAuthorsOwnLibOrTypesIsFoundInTheirTsconfig', t => {
  const lib = extending(t, { compilerOptions: { lib: ['es2026'] } })
  const tsconfig = { file: '<temp>/module/tsconfig.json', line: null }
  assert.deepEqual(widening(t, lib), [{ ...tsconfig, kind: 'lib', adds: es2026Extras }])

  const types = extending(t, { compilerOptions: { types: ['node'] } })
  mkdirSync(join(types, 'node_modules', '@types'), { recursive: true })
  symlinkSync(realpathSync(nodeTypes), join(types, 'node_modules', '@types', 'node'))
  const found = widening(t, types)
  assert.deepEqual(
    found.map(({ adds, line, ...each }) => ({ ...each, line: typeof line })),
    [
      { file: '<node>/index.d.ts', reference: 'lib="es2020"', kind: 'lib', line: 'number',
        via: tsconfig },
      { file: '<node>/index.d.ts', reference: 'lib="esnext.disposable"', kind: 'lib',
        line: 'number', via: tsconfig },
      { ...tsconfig, kind: 'global', line: 'object' },
    ],
  )
})

// A declare global needs no reference, so a package that adds a global that way is found where
// it declares it.
test('aDeclareGlobalInADependencyIsFoundWhereItIsDeclared', t => {
  const root = extending(t, {
    files: {
      'node_modules/globalish/package.json': JSON.stringify({
        name: 'globalish',
        version: '1.0.0',
        type: 'module',
        exports: { '.': { types: './index.d.ts' } },
      }),
      'node_modules/globalish/index.d.ts':
        'export declare const value: number\n' +
        'declare global {\n  function fetch(url: string): Promise<unknown>\n}\n',
      'src/leak.ts': "export type { value } from 'globalish'\n",
    },
  })
  assert.deepEqual(widening(t, root), [
    {
      file: '<temp>/module/node_modules/globalish/index.d.ts',
      line: null,
      kind: 'global',
      adds: ['fetch'],
    },
  ])
})
