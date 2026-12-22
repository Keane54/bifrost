// Module code that uses an API the module runtime lacks fails the module's type check: one case
// for each entry of the table in module-runtime.ts, named by its API, so adding an entry adds a
// case. Each use is a file of its own in one module linked to this framework with the scaffold's
// tsconfig, as an author's module is, and both tsc and the module compiler check it. tsc has to
// report one error, at the use. The compiler reports BF-CAP-006 for an API the minimum macOS lacks,
// with the macOS that brings it, as TypeScript knows those from es2026's own libs and advises a
// wider lib for them. For an API a module never has, the compiler reports BF-CAP-006 where
// TypeScript's error at the API's own name is its advice to widen the lib or add Node's types, or
// its "only refers to a type", which Blob, FormData, EventTarget and Event get as React's types
// declare empty interfaces of those names, and where its advice is about the global an API is a
// property of, as Atomics.waitAsync's is about Atomics, which the module config hides, at that
// global. A name it only says it can't find, such as fetch, is BF-CAP-006 too. It leaves
// TypeScript's error as it is anywhere else, as for a method the console hasn't got. process alone
// gets nothing from tsc, as the SDK gives it a type for process.env.NODE_ENV's sake
// (node-env.test.ts), so the compiler's BF-CAP-006 is the only refusal of it.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, beforeAll, describe, test } from 'vitest'

import { frameworkCatalogue, frameworkSdk, ModuleCompiler } from '../src/build/compiler/index.ts'
import { floorLimited, hostExcluded, minimumMacOS } from '../src/build/module-runtime.ts'

const framework = join(import.meta.dirname, '..')
const template = join(framework, '..', 'create-module', 'template', 'tsconfig.json')
const tsc = join(framework, 'node_modules', '.bin', 'tsc')

// TypeScript's errors the compiler maps: those that advise a wider lib or Node's types, for a
// property or a name that needs another lib, one that needs the DOM, and Node's types with and
// without the types field, "only refers to a type, but is being used as a value here" and "Cannot
// find name".
const mapped = new Set(['TS2550', 'TS2583', 'TS2584', 'TS2580', 'TS2591', 'TS2693', 'TS2304'])

const cases = [
  ...floorLimited.map(({ name, macOS }) => ({ name, macOS: macOS as string | undefined })),
  ...hostExcluded.map(name => ({ name, macOS: undefined })),
]

const fileOf = (name: string) => `src/uses/${name}.ts`
const use = 'export const used = '
// Where the last part of the API's name starts on the use's line, which is where TypeScript puts
// an error about the API itself.
const columnOf = (name: string) => use.length + name.lastIndexOf('.') + 2
// Where the global an API of two parts is a property of starts, which is where TypeScript puts an
// error about that global, as for Atomics in Atomics.waitAsync.
const objectColumnOf = (name: string) => (name.split('.').length === 2 ? use.length + 1 : 0)

interface Found {
  readonly code: string
  readonly line: number
  readonly column: number
  readonly message: string
}

let temp = ''
const fromTsc = new Map<string, Found[]>()
const fromCompiler = new Map<string, Found[]>()
const add = (map: Map<string, Found[]>, file: string, found: Found) =>
  map.set(file, [...(map.get(file) ?? []), found])

// The module and both checks, once for every case, as each check reads the whole program.
beforeAll(async () => {
  temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-runtime-type-check-')))
  const root = join(temp, 'module')
  mkdirSync(join(root, 'src', 'uses'), { recursive: true })
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(framework, join(root, 'node_modules', frameworkSdk.specifier))
  writeFileSync(join(root, 'package.json'), '{ "name": "runtime-check", "type": "module" }\n')
  cpSync(template, join(root, 'tsconfig.json'))
  const manifest = {
    framework: 1,
    id: 'runtime-check',
    name: 'Runtime check',
    panels: [{ id: 'main', title: 'Main', icon: 'check' }],
    version: '0.1.0',
  }
  writeFileSync(join(root, 'bifrost-module.json'), `${JSON.stringify(manifest, null, 2)}\n`)
  // The entry imports the SDK, which brings in the globals the framework declares for a module.
  writeFileSync(
    join(root, 'src', 'module.tsx'),
    "import { bifrost } from '@bifrost-modules/module-framework'\n\nexport const host = bifrost\n",
  )
  for (const { name } of cases) writeFileSync(join(root, fileOf(name)), `${use}${name}\n`)

  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  for (const line of done.stdout.split('\n')) {
    const error = /^(src\/uses\/.+\.ts)\((\d+),(\d+)\): error (TS\d+): (.*)$/.exec(line)
    if (error === null) continue
    const [, file = '', at = '', column = '', code = '', message = ''] = error
    add(fromTsc, file, { code, line: Number(at), column: Number(column), message })
  }

  const compiler = new ModuleCompiler({ catalogue: frameworkCatalogue, sdk: frameworkSdk })
  try {
    const { diagnostics } = await compiler.check({ root })
    for (const each of diagnostics) {
      if (!each.file?.startsWith('src/uses/') || !('message' in each)) continue
      const { code, line, column, message } = each
      add(fromCompiler, each.file, { code, line: line ?? 0, column: column ?? 0, message })
    }
  } finally {
    compiler.close()
  }
}, 120_000)

afterAll(() => {
  if (temp !== '') rmSync(temp, { recursive: true, force: true })
})

const shown = ({ code, line, column, message }: Found) => `${code} ${line}:${column} ${message}`

describe('everyApiTheRuntimeLacksFailsTheModuleTypeCheck', () => {
  test.each(cases)('$name', ({ name, macOS }) => {
    const file = fileOf(name)
    const typescript = fromTsc.get(file) ?? []
    if (name === 'process') {
      const refused = `BF-CAP-006 1:${columnOf(name)} Bifrost modules can't use process.`
      assert.deepEqual([typescript, (fromCompiler.get(file) ?? []).map(shown)], [[], [refused]])
      return
    }
    assert.equal(typescript.length, 1, `tsc gave ${typescript.map(shown).join('; ') || 'nothing'}`)
    const [error] = typescript
    assert.ok(error !== undefined)
    assert.equal(error.line, 1)
    const aboutTheApi =
      mapped.has(error.code) &&
      (error.column === columnOf(name) || error.column === objectColumnOf(name))
    const unavailable =
      macOS === undefined
        ? `Bifrost modules can't use ${name}.`
        : `${name} requires macOS ${macOS}. This module supports ${minimumMacOS}.`
    // TypeScript knows every API the minimum macOS lacks from a lib the config leaves out.
    if (macOS !== undefined) assert.ok(aboutTheApi, `tsc gave ${shown(error)}`)
    const expected = aboutTheApi
      ? { code: 'BF-CAP-006', line: 1, column: error.column, message: unavailable }
      : error
    assert.deepEqual((fromCompiler.get(file) ?? []).map(shown), [shown(expected)])
  })
})
