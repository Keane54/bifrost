// Makes a small module in a new temporary folder for the build and release tests: a manifest and
// a src/module.tsx with plain code that needs nothing installed, a tsconfig that extends the
// framework's module config, as every module's does, and the two host globals the plain code uses
// declared in src/host.d.ts, so the build's type check passes it, plus any other files a test
// gives. The folder goes when the test ends. The tests that run the command also share the shape
// of its usage line from here.
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import type { TestContext } from 'vitest'

// The command's usage on stderr, whatever its words: one line that starts by naming the command.
// commands.test.ts holds the words themselves, so a change to them is one change there.
export const usageLine = /^Usage: bifrost-module \S[^\n]*\n$/

// A manifest Bifrost takes, which a test can change a field of.
export function manifest(fields: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    framework: 1,
    id: 'demo-module',
    name: 'Demo module',
    version: '1.2.0',
    panels: [{ id: 'main', title: 'Demo module', icon: 'list' }],
    ...fields,
  }
}

// What the JSON adds to a finding that stops the build, whichever kind it is.
export const stops = { category: 'error', blocks: true }

// The module's code, which sends one Panel when it runs.
export const code = `
const panel: [string, number, string, object] = ['create', 1, 'Panel', { id: 'main' }]
__bifrostSend([panel, ['append', 0, 1]])
`

// The framework's own module config, by its full path, which the check knows as the SDK's.
const moduleConfig = join(import.meta.dirname, '..', 'tsconfig.module.json')

export const tsconfig = `${JSON.stringify(
  {
    extends: moduleConfig,
    compilerOptions: { noEmit: true, allowImportingTsExtensions: true },
    include: ['src'],
  },
  null,
  2,
)}\n`

// What the host gives a script, as far as the plain code uses it.
export const hostGlobals = [
  'declare function __bifrostSend(batch: unknown[]): void',
  'declare const console: { log(...values: unknown[]): void }',
  '',
].join('\n')

// The workspace's own Vitest, linked into the module's node_modules as an install would put it, so
// bifrost-module test finds it from the module's folder.
export function linkVitest(root: string): string {
  const workspace = join(import.meta.dirname, '..', '..', 'node_modules', 'vitest')
  mkdirSync(join(root, 'node_modules'), { recursive: true })
  symlinkSync(realpathSync(workspace), join(root, 'node_modules', 'vitest'))
  return root
}

export function tempModule(
  t: Pick<TestContext, 'onTestFinished'>,
  files: Record<string, string | Uint8Array> = {},
): string {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-module-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const all = {
    'bifrost-module.json': `${JSON.stringify(manifest(), null, 2)}\n`,
    'tsconfig.json': tsconfig,
    'src/host.d.ts': hostGlobals,
    'src/module.tsx': code,
    ...files,
  }
  for (const [name, contents] of Object.entries(all)) {
    mkdirSync(dirname(join(root, name)), { recursive: true })
    writeFileSync(join(root, name), contents)
  }
  return root
}

// The last line under a diagnostic in the text, with what inspect takes to say more about it.
export const see = (reference: string): string => `  See bifrost-module inspect ${reference}`

// What the text has for a file outside the module's view, which is all it says of one.
export const refusedOutside = (file: string, message: string): string =>
  `${file} - BF-INP-001: ${message}\n${see('BF-INP-001')}`
