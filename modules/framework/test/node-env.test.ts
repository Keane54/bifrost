// process.env.NODE_ENV in a module's own code. The build puts "production" in its place, so it's
// the one part of process that works, and the SDK gives it a type so TypeScript doesn't tell the
// author to install Node's. Every other use of process is still BF-CAP-006, with Node's types in
// the program and without. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/node-env.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, realpathSync, symlinkSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { frameworkSdk } from '../src/build/compiler/index.ts'
import { buildModule } from '../src/build/index.ts'
import { checked, linkedModule } from './linked-module.ts'

const t = { onTestFinished }
const framework = join(import.meta.dirname, '..')
const tsc = join(framework, 'node_modules', '.bin', 'tsc')
const nodeTypes = dirname(
  realpathSync(
    createRequire(join(framework, '..', 'package.json')).resolve('@types/node/package.json'),
  ),
)
const sdk = `import { bifrost } from '${frameworkSdk.specifier}'\nexport const host = bifrost\n`

// The module, with a dependency that brings Node's types in when it's asked for.
function linked(code: string, node: boolean): string {
  const imports = node ? "import type {} from 'node-user'\n" : ''
  const root = linkedModule(t, {
    files: {
      'src/module.tsx': `${sdk}${code}\n${imports}`,
      ...(node
        ? {
            'node_modules/node-user/package.json': '{ "name": "node-user", "types": "index.d.ts" }',
            'node_modules/node-user/index.d.ts': '/// <reference types="node" />\nexport {}\n',
          }
        : {}),
    },
  })
  if (node) {
    mkdirSync(join(root, 'node_modules', '@types'), { recursive: true })
    symlinkSync(nodeTypes, join(root, 'node_modules', '@types', 'node'))
  }
  return root
}
const brief = async (root: string) =>
  (await checked(root)).flatMap(each => {
    if (each.code === 'BF-CAP-005') return []
    const about = each.code === 'BF-CAP-006' ? each.api : 'message' in each ? each.message : ''
    return [`${each.line}:${each.column} ${each.code} ${about}`]
  })

describe.each([
  ['withoutNodesTypes', false],
  ['withNodesTypes', true],
])('%s', (_, node) => {
  test.each([
    ['as it is', "export const dev = process.env.NODE_ENV !== 'production'"],
    ['by a string', "export const env = process.env['NODE_ENV']"],
    ['in brackets', 'export const env = (process.env).NODE_ENV'],
    ['with a ?.', 'export const env = process?.env?.NODE_ENV'],
    ['a process of its own', "const process = { cwd: () => '/' }\nexport const at = process.cwd()"],
    ['a method of that name', 'export const o = { process: () => 1 }\no.process()'],
  ])('%s is fine', async (_, code) => {
    assert.deepEqual(await brief(linked(code, node)), [])
  })

  test.each([
    ['another variable', 'export const home = process.env.HOME', '3:21'],
    ['another variable by a string', "export const home = process.env['HOME']", '3:21'],
    ['the whole environment', 'export const env = process.env', '3:20'],
    ['one taken out of it', 'export const { NODE_ENV } = process.env', '3:29'],
    ['a method', 'export const at = process.cwd()', '3:19'],
    ['process itself', 'export const it = process', '3:19'],
    ['a typeof test', "export const has = typeof process === 'object'", '3:27'],
    ['a property of globalThis', 'export const it = globalThis.process', '3:30'],
    ['a shorthand property', 'export const all = { process }', '3:22'],
    ['setting it', "process.env.NODE_ENV = 'test'", '3:1'],
    ['a near miss', 'export const env = process.env.NODE_ENVS', '3:20'],
  ])('%s is refused, once', async (_, code, at) => {
    assert.deepEqual(await brief(linked(code, node)), [`${at} BF-CAP-006 process`])
  })
})

// The declaration is the SDK's own, so there's nothing the author could do to it to point at.
test('itSaysNothingOfADeclarationOrAWarning', async () => {
  const diagnostics = await checked(linked('export const it = process', false))
  assert.deepEqual(diagnostics, [
    {
      code: 'BF-CAP-006',
      category: 'error',
      file: 'src/module.tsx',
      line: 3,
      column: 19,
      message: "Bifrost modules can't use process.",
      api: 'process',
    },
  ])
})

// pnpm typecheck and the editor are where an author meets it first, and tsc knows nothing of ours.
test('tscTakesItAndNothingElseOnProcess', () => {
  const run = (code: string) => {
    const { stdout } = spawnSync(tsc, ['-p', '.', '--pretty', 'false'], {
      cwd: linked(code, false),
      encoding: 'utf8',
      timeout: 60_000,
    })
    return stdout.split('\n').flatMap(line => /error (TS\d+)/.exec(line)?.[1] ?? [])
  }
  assert.deepEqual(run("export const dev = process.env.NODE_ENV !== 'production'"), [])
  const wrong = 'export const all = [process.env.HOME, process.cwd(), process.argv]'
  assert.deepEqual(run(wrong), ['TS2339', 'TS2339', 'TS2339'])
})

test('theBuildPutsProductionInItsPlace', async () => {
  const root = linked("console.log('mode', process.env.NODE_ENV, process.env['NODE_ENV'])", false)
  await buildModule({ root })
  const code = readFileSync(join(root, 'dist', 'module.js'), 'utf8')
  assert.match(code, /mode.{1,4}production.{1,4}production/)
  assert.doesNotMatch(code, /process\.env/)
})
