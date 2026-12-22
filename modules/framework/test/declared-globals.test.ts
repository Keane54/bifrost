// BF-CAP-006 for a global that only a dependency's types say is there and the runtime's own table
// hasn't got, such as requestAnimationFrame once a package brings the DOM in: TypeScript takes it,
// and the module would stop with a ReferenceError. A stop has to be certain, so most of this is
// what stays the BF-CAP-005 warning it was, above all a global a package with code of its own may
// well set. module-runtime.test.ts has the names in the table. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/declared-globals.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, onTestFinished, test } from 'vitest'

import { formatText } from '../src/format.ts'
import { checked, linkedModule } from './linked-module.ts'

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

  // A package imported for nothing but what it does is most likely there to set something, and the
  // name can come from the DOM's types as well as its own.
  test('anyGlobalOnceAPackageIsImportedForWhatItDoes', async () => {
    const files = {
      ...web,
      'node_modules/raf-poly/package.json': '{ "name": "raf-poly", "main": "index.js" }',
      'node_modules/raf-poly/index.js': 'globalThis.requestAnimationFrame = () => 0\n',
    }
    const code = `${usesWeb}import 'raf-poly'\nrequestAnimationFrame(() => {})`
    assert.deepEqual(await refused(code, files), [])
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
