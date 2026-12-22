// BF-CAP-006 for a global that only a dependency's types say is there and the runtime's own table
// hasn't got, such as requestAnimationFrame once a package brings the DOM in: TypeScript takes it,
// and the module would stop with a ReferenceError. A stop has to be certain, so most of this is
// what stays the BF-CAP-005 warning it was, above all a global a package with code of its own may
// well set. module-runtime.test.ts has the names in the table. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/declared-globals.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, realpathSync, symlinkSync, unlinkSync } from 'node:fs'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { frameworkCatalogue, frameworkSdk, ModuleCompiler } from '../src/build/compiler/index.ts'
import { buildModule } from '../src/build/index.ts'
import { blocks } from '../src/build/severity.ts'
import { plan } from '../src/eir/index.ts'
import { formatText, machineReport } from '../src/format.ts'
import { checked, linkedModule } from './linked-module.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'
import { tempModule } from './temp-module.ts'

const t = { onTestFinished }

// A package that brings the DOM's types in and has code of its own, as many do, and what a package
// of nothing but types and one that sets a global look like.
const library = (name: string, types: string, more: object = { exports: './index.js' }) => ({
  [`node_modules/${name}/package.json`]: JSON.stringify({ name, types: 'index.d.ts', ...more }),
  [`node_modules/${name}/index.d.ts`]: `${types}\nexport declare const version: string\n`,
  ...('exports' in more
    ? { [`node_modules/${name}/index.js`]: "export const version = '1'\n" }
    : {}),
})
const web = library('web', '/// <reference lib="dom" />')
const usesWeb = "import { version } from 'web'\nexport const v = version\n"

async function check(code: string, others: Readonly<Record<string, string>> = web) {
  const text = `${others === web ? usesWeb : ''}${code}\nexport {}\n`
  return checked(linkedModule(t, { files: { 'src/module.tsx': text, ...others } }))
}
// Each BF-CAP-006 as its place and API, once nothing but a warning is beside them.
async function refused(code: string, others?: Readonly<Record<string, string>>) {
  const found = await check(code, others)
  const others_ = found.filter(({ code: each }) => each !== 'BF-CAP-005' && each !== 'BF-CAP-006')
  assert.equal(formatText({ diagnostics: others_ }), '')
  return found.flatMap(each =>
    each.code === 'BF-CAP-006' ? [`${each.file}:${each.line}:${each.column} ${each.api}`] : [],
  )
}

test('aGlobalOnlyTheDomsTypesHaveIsRefused', async () => {
  const found = await check('requestAnimationFrame(() => {})')
  assert.ok(found.some(each => each.code === 'BF-CAP-005' && each.dependency === 'web'))
  const errors = found.filter(each => each.code !== 'BF-CAP-005')
  const [error] = errors
  assert.ok(errors.length === 1 && error?.code === 'BF-CAP-006')
  const { declaration, ...rest } = error
  assert.deepEqual(rest, {
    code: 'BF-CAP-006',
    category: 'error',
    file: 'src/module.tsx',
    line: 3,
    column: 1,
    message: "Bifrost modules can't use requestAnimationFrame.",
    api: 'requestAnimationFrame',
  })
  assert.equal(declaration?.dependency, 'web')
  assert.match(formatText({ diagnostics: errors }), /See bifrost-module inspect BF-CAP-006$/)
})

describe('whatElseIsRefused', () => {
  test.each([
    ['a call', "alert('Hi')", '3:1 alert'],
    ['a constructor', 'new MessageChannel()', '3:5 MessageChannel'],
    ['the object of a property', 'export const at = location.href', '3:19 location'],
    ['a name nobody declared', 'export const label = name', '3:22 name'],
    ['a shorthand property', 'export const all = { history }', '3:22 history'],
    [
      'an instanceof',
      'export const is = (a: unknown) => a instanceof HTMLElement',
      '3:48 HTMLElement',
    ],
  ])('%s', async (_, code, at) => {
    assert.deepEqual(await refused(code), [`src/module.tsx:${at}`])
  })

  test('fromAPackageOfNothingButTypes', async () => {
    const types = library('host-types', 'declare global {\n  var hostName: string\n}', {})
    const code = "import type {} from 'host-types'\nexport const name = hostName"
    assert.deepEqual(await refused(code, types), ['src/module.tsx:2:21 hostName'])
  })

  test('fromTypesWhoseOwnPackageIsntThere', async () => {
    const types = library('@types/legacy', 'declare global {\n  var legacy: string\n}', {
      main: '',
    })
    const code = "import type {} from 'legacy'\nexport const name = legacy"
    assert.deepEqual(await refused(code, types), ['src/module.tsx:2:21 legacy'])
  })
})

describe('whatStaysAWarning', () => {
  // Whether it does can't be seen from here, and one that does would run.
  test('aGlobalAPackageWithCodeDeclares', async () => {
    const setter = library('sets-it', 'declare global {\n  var appVersion: string\n}')
    const code = "import 'sets-it'\nexport const name = appVersion"
    assert.deepEqual(await refused(code, setter), [])
    assert.equal((await check(code, setter)).length, 1)
  })

  test('aGlobalWhoseTypesHaveTheirPackageBesideThem', async () => {
    const legacy = {
      ...library('@types/legacy', 'declare global {\n  var legacy: string\n}', { main: '' }),
      'node_modules/legacy/package.json': '{ "name": "legacy", "main": "index.js" }',
      'node_modules/legacy/index.js': "globalThis.legacy = 'yes'\n",
    }
    const code = "import 'legacy'\nexport const name = legacy"
    assert.deepEqual(await refused(code, legacy), [])
  })

  test.each([
    [
      'a global the code looks for first',
      "export const go = () => {\n  if (typeof alert === 'function') alert('Hi')\n}",
    ],
    [
      'a property of globalThis',
      'globalThis.alert?.()\nexport const a = globalThis.history ?? null',
    ],
    ['a name every object has', 'export const is = toString === Object.prototype.toString'],
    ['a name of its own', "const location = 'here'\nexport const at = location"],
    ['a type', 'export const of = (a: HTMLElement): Location | null => (a ? null : null)'],
    ['a prop or a property of that name', "export const o = { name: 'a', alert: 1 }\no.alert += 1"],
  ])('%s', async (_, code) => {
    assert.deepEqual(await refused(code), [])
  })

  test('aFileTheModuleNeverRuns', async () => {
    const files = { ...web, 'src/spare.ts': `${usesWeb}alert('Hi')\n` }
    assert.deepEqual(await refused('export const a = 1', files), [])
  })

  test.each([
    ['in', "if ('requestAnimationFrame' in globalThis) requestAnimationFrame(() => {})"],
    [
      'Reflect.has',
      "if (Reflect.has(globalThis, 'requestAnimationFrame')) requestAnimationFrame(() => {})",
    ],
    [
      'hasOwnProperty',
      "if (globalThis.hasOwnProperty('requestAnimationFrame')) requestAnimationFrame(() => {})",
    ],
    [
      'a property behind a cast',
      'if ((globalThis as any).requestAnimationFrame) requestAnimationFrame(() => {})',
    ],
    [
      'a property by its string behind a cast',
      "if ((globalThis as any)['requestAnimationFrame']) requestAnimationFrame(() => {})",
    ],
    [
      'a property behind two casts',
      "if ((globalThis as unknown as Record<string, unknown>).alert) alert('Hi')",
    ],
    [
      'a destructuring behind a cast',
      "const { alert: say } = globalThis as any\nif (say) alert('Hi')",
    ],
    [
      'a property set behind a cast',
      ';(globalThis as any).requestAnimationFrame = () => 0\nrequestAnimationFrame(() => {})',
    ],
    [
      'an Object.assign of its own',
      "Object.assign(globalThis, { alert: (text: string) => text })\nalert('Hi')",
    ],
  ])('aGlobalTheCodeLooksForOrSetsWith %s', async (_, code) => {
    assert.deepEqual(await refused(code), [])
  })

  // A package's code is found by the files in it, as a package.json needn't say where any is.
  test.each(['polyfill.js', 'index.mjs', 'lib/set.cjs', 'src/set.ts'])(
    'aGlobalFromAPackageWithOnly %s',
    async file => {
      const setter = {
        ...library('raf-poly', 'declare global {\n  var raf: () => void\n}', {}),
        [`node_modules/raf-poly/${file}`]: 'globalThis.raf = () => {}\n',
      }
      const code = "import type {} from 'raf-poly'\nraf()"
      assert.deepEqual(await refused(code, setter), [])
    },
  )

  test('aGlobalWhosePackageIsInsideTheOneThatNeedsIt', async () => {
    const inside = 'node_modules/needs-it'
    const files = Object.fromEntries(
      Object.entries({
        ...library('@types/legacy', 'declare global {\n  var legacy: string\n}', { main: '' }),
        'node_modules/legacy/package.json': '{ "name": "legacy", "main": "index.js" }',
        'node_modules/legacy/index.js': "globalThis.legacy = 'yes'\n",
      }).map(([name, text]) => [`${inside}/${name}`, text]),
    )
    const needs = library('needs-it', '/// <reference types="legacy" />')
    const code = "import { version } from 'needs-it'\nexport const name = legacy + version"
    assert.deepEqual(await refused(code, { ...needs, ...files }), [])
  })

  // The way through for a package that really sets it, which BF-CAP-006's advice names.
  // Any kind of declaration will do, whichever the DOM's own is, as TypeScript doesn't say when the
  // two don't go together. AbortController is one the runtime's own table has.
  describe('oneTheModuleDeclaresItself', () => {
    const names = [
      ['requestAnimationFrame', 'requestAnimationFrame(() => {})'],
      ['MessageChannel', 'new MessageChannel()'],
      ['AbortController', 'new AbortController()'],
    ] as const
    const kinds = [
      (name: string) => `declare var ${name}: any`,
      (name: string) => `declare const ${name}: any`,
      (name: string) => `declare function ${name}(go: () => void): number`,
      (name: string) => `declare class ${name} {}`,
      (name: string) => `export {}\ndeclare global {\n  var ${name}: any\n}`,
    ]
    test.each(names.flatMap(([name, use]) => kinds.map(kind => [kind(name), use] as const)))(
      '%s',
      async (declared, use) => {
        const files = { ...web, 'src/globals.d.ts': `${declared}\n` }
        assert.deepEqual(await refused(`${usesWeb}${use}`, files), [])
      },
    )

    // One in a file that's a module is only that file's, and says nothing about globalThis.
    test('butNotOneThatOnlyItsOwnFileHas', async () => {
      const own = 'export {}\ndeclare var requestAnimationFrame: any\n'
      const files = { ...web, 'src/globals.d.ts': own }
      assert.deepEqual(await refused(`${usesWeb}requestAnimationFrame(() => {})`, files), [
        'src/module.tsx:3:1 requestAnimationFrame',
      ])
    })
  })
})

// What the check can't follow, so it refuses it though it may well run, as guides/build.md says,
// and the declare var that lets each through.
describe('whatIsRefusedUntilTheModuleDeclaresIt', () => {
  const use = "alert('Hi')"
  const poly = {
    'node_modules/poly/package.json': '{ "name": "poly", "main": "index.js" }',
    'node_modules/poly/index.js': 'globalThis.alert = () => {}\nexport const on = true\n',
    'node_modules/poly/index.d.ts': 'export declare const on: boolean\n',
  }
  test.each([
    ['a constant that holds globalThis', `const all = globalThis as any\nif (all.alert) ${use}`],
    [
      'an Object.assign with a variable',
      `const own = { alert: () => {} }\nObject.assign(globalThis, own)\n${use}`,
    ],
    ['a package imported by name', `import { on } from 'poly'\nif (on) ${use}`],
    ['a package imported as it runs', `// @ts-ignore\nawait import('poly')\n${use}`],
    ['a try', `try {\n  ${use}\n} catch {}`],
  ])('%s', async (_, code) => {
    const files = { ...web, ...poly }
    const declared = { ...files, 'src/globals.d.ts': 'declare var alert: (text: string) => void' }
    assert.equal((await refused(`${usesWeb}${code}`, files)).length, 1)
    assert.deepEqual(await refused(`${usesWeb}${code}`, declared), [])
  })
})

// A package imported for nothing but what it does is how a polyfill comes in, and its name can come
// from the DOM's types as well as its own. Whether it sets one can't be seen, so a use builds with
// BF-CAP-009, which says what it rests on.
describe('aGlobalOnlyABareImportCouldSet', () => {
  type Conditional = Extract<ModuleDiagnostic, { code: 'BF-CAP-009' }>
  const uses = 'requestAnimationFrame(() => {})'
  const poly = (name: string, json: object = {}) => ({
    [`node_modules/${name}/package.json`]: JSON.stringify({ name, main: 'index.js', ...json }),
    [`node_modules/${name}/index.js`]: 'globalThis.requestAnimationFrame = () => 0\n',
  })
  // What the module's found out, apart from the package that brings the DOM's types: BF-CAP-006 or
  // the names of the imports in each BF-CAP-009.
  async function rests(imports: string, files: Readonly<Record<string, string>>) {
    const found = await check(`${usesWeb}${imports}\n${uses}`, { ...web, ...files })
    return found.flatMap(each => {
      if (each.code === 'BF-CAP-005') return []
      return [each.code === 'BF-CAP-009' ? each.imports.join() : each.code]
    })
  }

  test('isAWarningAtTheUse', async () => {
    const files = { ...web, ...poly('raf-poly') }
    const found = await check(`${usesWeb}import 'raf-poly'\n${uses}`, files)
    const conditional = found.filter((each): each is Conditional => each.code === 'BF-CAP-009')
    const message =
      "Bifrost doesn't have requestAnimationFrame, " +
      'so this only works if importing raf-poly sets it.'
    const place = { file: 'src/module.tsx', line: 4, column: 1 }
    const api = 'requestAnimationFrame'
    const warning = { code: 'BF-CAP-009', category: 'warning', ...place, message, api } as const
    assert.deepEqual(conditional, [{ ...warning, imports: ['raf-poly'] }])
    const report = { diagnostics: conditional }
    assert.equal(
      formatText(report),
      `src/module.tsx:4:1 - BF-CAP-009: ${message}\n  See bifrost-module inspect BF-CAP-009`,
    )
    assert.deepEqual(machineReport(report).diagnostics, [
      { ...warning, imports: ['raf-poly'], blocks: false, reference: 'BF-CAP-009' },
    ])
    assert.ok(found.every(each => !blocks(each, false)))
  })

  test.each([
    { names: ['a', 'b'], ending: 'so this only works if importing a or b sets it.' },
    {
      names: ['a', 'b', 'c'],
      ending: 'so this only works if importing a, or one of 2 others, sets it.',
    },
  ])('namesTwoAndCountsAnyMore: $ending', async ({ names, ending }) => {
    const files = Object.assign({ ...web }, ...names.map(name => poly(name)))
    const imports = [...names, 'a'].map(name => `import '${name}'`).join('\n')
    const [found] = (await check(`${usesWeb}${imports}\n${uses}`, files)).filter(
      (each): each is Conditional => each.code === 'BF-CAP-009',
    )
    assert.ok(found?.message.endsWith(ending), found?.message)
    assert.deepEqual(found.imports, names)
  })

  test.each<[string, string, Record<string, string>]>([
    ['a package', 'raf-poly', poly('raf-poly')],
    ['a file in one', 'raf-poly/index.js', poly('raf-poly')],
    ['a scoped package', '@some/poly', poly('@some/poly')],
    ['a sideEffects list', 'raf-poly', poly('raf-poly', { sideEffects: ['*.css'] })],
    // The bundler only goes by the package's own package.json, whatever one inside it says.
    [
      'false only in an inner package.json',
      'raf-poly',
      {
        ...poly('raf-poly', { main: 'esm/index.js' }),
        'node_modules/raf-poly/esm/package.json': '{ "sideEffects": false }',
        'node_modules/raf-poly/esm/index.js': 'globalThis.requestAnimationFrame = () => 0\n',
      },
    ],
  ])('counts %s', async (_, name, files) => {
    assert.deepEqual(await rests(`import '${name}'`, files), [name])
  })

  // The bundler keeps each of these for what the package does, as it keeps a bare import.
  test.each([
    "import {} from 'raf-poly'",
    "export {} from 'raf-poly'",
    "export * from 'raf-poly'",
    "import {} from './own.ts'",
  ])('counts %s', async line => {
    const files = {
      ...poly('raf-poly', { types: 'index.d.ts' }),
      'node_modules/raf-poly/index.d.ts': 'export {}\n',
      'src/own.ts': "import 'raf-poly'\nexport {}\n",
    }
    assert.deepEqual(await rests(line, files), ['raf-poly'])
  })

  test.each<[string, Record<string, string>]>([
    ['JavaScript of its own', {}],
    ['JavaScript of its own with types', { 'src/own.d.ts': 'export {}\n' }],
  ])('counts %s', async (_, files) => {
    const own = { 'src/own.js': 'globalThis.requestAnimationFrame = () => 0\n', ...files }
    assert.deepEqual(await rests("import './own.js'", own), ['./own.js'])
  })

  test('countsAPackageThatsALinkToAFolderOfItsOwn', async () => {
    const root = linkedModule(t, {
      files: { ...web, 'src/module.tsx': `${usesWeb}import 'raf-poly'\n${uses}\nexport {}\n` },
    })
    const elsewhere = tempModule(t, {
      'package.json': '{ "name": "raf-poly", "main": "index.js", "types": "index.d.ts" }',
      'index.js': 'globalThis.requestAnimationFrame = () => 0\n',
      'index.d.ts': 'export {}\n',
    })
    symlinkSync(elsewhere, join(root, 'node_modules', 'raf-poly'))
    const codes = (await checked(root))
      .map(({ code }) => code)
      .filter(code => code !== 'BF-CAP-005')
    assert.deepEqual(codes, ['BF-CAP-009'])
  })

  test.each<[string, string, Record<string, string>]>([
    [
      'JSON',
      'data/words.json',
      {
        'node_modules/data/package.json': '{ "name": "data" }',
        'node_modules/data/words.json': '{}',
      },
    ],
    [
      'JSON a package exports',
      'data',
      {
        'node_modules/data/package.json': '{ "name": "data", "exports": "./words.json" }',
        'node_modules/data/words.json': '{}',
      },
    ],
    ['a package with no side effects', 'raf-poly', poly('raf-poly', { sideEffects: false })],
    [
      'one whose inner package.json says otherwise',
      'raf-poly',
      {
        ...poly('raf-poly', { main: 'esm/index.js', sideEffects: false }),
        'node_modules/raf-poly/esm/package.json': '{ "sideEffects": true }',
        'node_modules/raf-poly/esm/index.js': 'globalThis.requestAnimationFrame = () => 0\n',
      },
    ],
    ['a file of its own', './own.ts', { 'src/own.ts': 'export const own = 1\n' }],
  ])('leavesOut %s', async (_, name, files) => {
    assert.deepEqual(await rests(`import '${name}'`, files), ['BF-CAP-006'])
  })

  test.each([
    "import type {} from 'raf-poly'",
    "export type * from 'raf-poly'",
    "import { nothing } from 'raf-poly'\nnothing",
    "export * as poly from 'raf-poly'",
  ])('leavesOut %s', async line => {
    const files = {
      ...poly('raf-poly', { types: 'index.d.ts' }),
      'node_modules/raf-poly/index.d.ts': 'export declare const nothing: 1\n',
    }
    assert.deepEqual(await rests(line, files), ['BF-CAP-006'])
  })

  test('leavesOutANameOfItsOwnForAPackageWithNoSideEffects', async () => {
    const files = {
      ...poly('raf-poly', { sideEffects: false }),
      'package.json': JSON.stringify({
        name: 'm',
        type: 'module',
        imports: { '#poly': 'raf-poly' },
      }),
    }
    assert.deepEqual(await rests("import '#poly'", files), ['BF-CAP-006'])
  })

  test.each(['linked', 'installed'])('leavesOutTheSDK %s', async how => {
    const code = `import '${sdk.specifier}'\n${usesWeb}${uses}\n`
    const root = project(t, { slack: null, files: { ...web, 'src/module.tsx': code } })
    if (how === 'installed') {
      const at = join(root, 'node_modules', sdk.specifier)
      const from = realpathSync(at)
      unlinkSync(at)
      cpSync(from, at, { recursive: true })
    }
    const compiler = new ModuleCompiler({ catalogue, sdk })
    onTestFinished(() => compiler.close())
    const codes = (await compiler.check({ root })).diagnostics.map(each => each.code)
    assert.deepEqual(codes, ['BF-CAP-005', 'BF-CAP-006'])
  })

  // The table's names stay refused whatever's imported.
  test('leavesTheRuntimesOwnTableAlone', async () => {
    const files = { ...web, ...poly('raf-poly') }
    const found = await check(`${usesWeb}import 'raf-poly'\nnew AbortController()`, files)
    assert.deepEqual(
      found.map(({ code }) => code).filter(code => code !== 'BF-CAP-005'),
      ['BF-CAP-006'],
    )
  })

  // The advice for one that really does set it.
  test('saysNothingOnceTheModuleDeclaresTheName', async () => {
    const own = { 'src/globals.d.ts': 'declare var requestAnimationFrame: any\n' }
    assert.deepEqual(await rests("import 'raf-poly'", { ...poly('raf-poly'), ...own }), [])
  })

  // The build carries it in its JSON, and Eir in the plan it gives.
  test('isInWhatTheBuildAndEirGive', async () => {
    const dependencies = { react: '*', [frameworkSdk.specifier]: '*', web: '*', 'raf-poly': '*' }
    const panel =
      `import { Panels, render, Text } from '${frameworkSdk.specifier}'\n` +
      'render(<Panels panels={{ main: () => <Text>Hi</Text> }} />)\n'
    const root = linkedModule(t, {
      files: {
        ...web,
        ...poly('raf-poly'),
        'package.json': JSON.stringify({ name: 'linked', type: 'module', dependencies }),
        'src/module.tsx': `${usesWeb}import 'raf-poly'\n${uses}\n${panel}`,
      },
    })
    const built = await buildModule({ root })
    const isConditional = (each: { code: string }) => each.code === 'BF-CAP-009'
    assert.equal(built.diagnostics.filter(isConditional).length, 1)
    // Without the baselines, so there's a minimum to raise.
    const capabilities = frameworkCatalogue.capabilities.map(each => ({ ...each, baseline: 0 }))
    const planned = await plan(
      { root },
      { remedy: 'raise-minimum', capability: 'slack', revision: 1 },
      { catalogue: { ...frameworkCatalogue, capabilities } },
    )
    assert.ok(planned.outcome === 'planned', planned.outcome)
    assert.equal(planned.diagnostics.filter(isConditional).length, 1)
  })
})
