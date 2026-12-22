// BF-CAP-006 for a global the module runtime lacks and TypeScript just can't find, such as a bare
// fetch, whose "Cannot find name" says nothing of what to do about it: which uses give it, with
// TypeScript's own code beside it, and what stays TypeScript's to say or isn't a problem at all,
// which is any name that leads to something else. runtime-type-check.test.ts goes through the whole
// table. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/unresolved-globals.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { formatText } from '../src/format.ts'
import { checked, linkedModule } from './linked-module.ts'

const t = { onTestFinished }

async function found(code: string, others: Readonly<Record<string, string>> = {}) {
  const root = linkedModule(t, { files: { 'src/module.tsx': `${code}\nexport {}\n`, ...others } })
  return checked(root)
}

// Each diagnostic's code and place, and for a BF-CAP-006 what it's about and TypeScript's code.
const brief = async (code: string, others: Readonly<Record<string, string>> = {}) =>
  (await found(code, others)).map(each => {
    const about = each.code === 'BF-CAP-006' ? ` ${each.api} ${each.typescript}` : ''
    return `${each.file}:${each.line}:${each.column} ${each.code}${about}`
  })

test('aBareFetchSaysWhatToUseInstead', async () => {
  const diagnostics = await found("await fetch('https://example.com')")
  assert.deepEqual(diagnostics, [
    {
      code: 'BF-CAP-006',
      category: 'error',
      file: 'src/module.tsx',
      line: 1,
      column: 7,
      message: "Bifrost modules can't use fetch.",
      api: 'fetch',
      typescript: 'TS2304',
    },
  ])
  const [says, remedy] = formatText({ diagnostics }).split('\n')
  assert.equal(says, "src/module.tsx:1:7 - BF-CAP-006: Bifrost modules can't use fetch.")
  assert.equal(remedy?.trim(), 'Use a supported SDK call for the data you need.')
})

// setInterval and the like have nothing to do with data, so their remedy is left to inspect.
test('onlyTheNetworkHasTheNetworksRemedy', async () => {
  const text = formatText({ diagnostics: await found('setInterval(() => {}, 1000)') })
  assert.doesNotMatch(text, /SDK call/)
})

describe('theUsesItCovers', () => {
  test.each([
    ['a constructor', "new URL('https://example.com')", '1:5', 'URL TS2304'],
    ['the object of a call', 'crypto.randomUUID()', '1:1', 'crypto TS2304'],
    ['a typeof test', "export const has = typeof fetch === 'function'", '1:27', 'fetch TS2304'],
    ['a shorthand property', 'export const kept = { fetch }', '1:23', 'fetch TS18004'],
    ['a property of globalThis', "globalThis.fetch('x')", '1:12', 'fetch TS7017'],
    ['an element of globalThis', "globalThis['fetch']('x')", '1:1', 'fetch TS7053'],
  ])('%s', async (_, code, at, about) => {
    assert.deepEqual(await brief(code), [`src/module.tsx:${at} BF-CAP-006 ${about}`])
  })

  test('aNameTypeScriptTakesForAMisspeltOne', async () => {
    const near = await brief('const URLs = 1\nexport const all = [URLs, URL]')
    assert.deepEqual(near, ['src/module.tsx:2:27 BF-CAP-006 URL TS2552'])
  })
})

describe('whatStaysAsItIs', () => {
  test.each([
    ['a local implementation', "const fetch = (url: string) => url\nfetch('x')"],
    ['a parameter', "export const get = (fetch: (url: string) => string) => fetch('x')"],
    [
      'a shadowed name',
      "{\n  const URL = class {\n    constructor(readonly href: string) {}\n  }\n  new URL('x')\n}",
    ],
    ["the module's own declaration", 'declare const fetch: (url: string) => string\nfetch("x")'],
  ])('%s', async (_, code) => {
    assert.deepEqual(await brief(code), [])
  })

  test('anImportedImplementation', async () => {
    const others = { 'src/get.ts': 'export const fetch = (url: string) => url\n' }
    assert.deepEqual(await brief("import { fetch } from './get.ts'\nfetch('x')", others), [])
  })

  test('aNameTheTableHasNot', async () => {
    assert.deepEqual(await brief("new Worker('x')"), ['src/module.tsx:1:5 TS2304'])
  })

  test('aType', async () => {
    assert.deepEqual(await brief('export type Get = typeof fetch'), ['src/module.tsx:1:26 TS2304'])
    const page = await brief('export let page: Response | undefined')
    assert.deepEqual(page, ['src/module.tsx:1:18 TS2304'])
  })

  test('anErrorOfAnotherKind', async () => {
    const code = "const fetch = (url: string) => url\nexport const n: number = fetch('x')"
    assert.deepEqual(await brief(code), ['src/module.tsx:2:14 TS2322'])
    const property = 'const own = { a: 1 }\nown.fetch'
    assert.deepEqual(await brief(property), ['src/module.tsx:2:5 TS2339'])
  })

  // It's what a module does to bring its own.
  test('aGlobalTheModuleSets', async () => {
    const code = "globalThis.fetch = () => 'mine'"
    assert.deepEqual(await brief(code), ['src/module.tsx:1:12 TS7017'])
  })

  test('aDependencysDeclarationsThatNameOne', async () => {
    const root = linkedModule(t, {
      files: {
        'package.json': JSON.stringify({
          name: 'linked',
          type: 'module',
          dependencies: { react: '*', '@bifrost-modules/module-framework': '*', pages: '*' },
        }),
        'src/module.tsx': "import { open } from 'pages'\nopen('x')\n",
        'node_modules/pages/package.json':
          '{ "name": "pages", "version": "1.0.0", "types": "index.d.ts" }',
        'node_modules/pages/index.d.ts':
          'export declare function open(url: string | URL): void\n' +
          'export declare const get: typeof fetch\n',
      },
    })
    assert.deepEqual(await checked(root), [])
  })

  // A module that hides the error builds today, and goes on building.
  test('aUseADirectiveHides', async () => {
    assert.deepEqual(await brief("// @ts-expect-error there's no fetch\nfetch('x')"), [])
    assert.deepEqual(await brief('// @ts-ignore\nexport const kept = { fetch }'), [])
  })
})

test('inspectProjectSaysItTooWithTheRemedy', () => {
  const root = linkedModule(t, { files: { 'src/module.tsx': "await fetch('x')\nexport {}\n" } })
  const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
  const run = (...args: string[]) =>
    spawnSync(process.execPath, [cli, 'inspect', 'project', '--check', ...args], {
      cwd: root,
      encoding: 'utf8',
    })
  const { status, stdout } = run()
  assert.equal(status, 1)
  assert.match(stdout, /BF-CAP-006: Bifrost modules can't use fetch\.\n +Use a supported SDK call/)
  assert.match(stdout, /More about it: bifrost-module inspect BF-CAP-006/)
  const { next, diagnostics } = JSON.parse(run('--json').stdout)
  assert.equal(next.code, 'BF-CAP-006')
  assert.deepEqual(diagnostics[0].remedies, ['Use a supported SDK call for the data you need.'])
})
