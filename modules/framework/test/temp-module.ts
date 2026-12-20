// Makes a small module in a new temporary folder for the build and release tests: a manifest and
// a src/module.tsx with plain code that needs nothing installed, plus any other files a test
// gives. The folder goes when the test ends.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import type { TestContext } from 'vitest'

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

// The module's code, which sends one Panel when it runs.
export const code = `
const panel: [string, number, string, object] = ['create', 1, 'Panel', { id: 'main' }]
__bifrostSend([panel, ['append', 0, 1]])
`

export function tempModule(
  t: Pick<TestContext, 'onTestFinished'>,
  files: Record<string, string | Uint8Array> = {},
): string {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-module-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const all = {
    'bifrost-module.json': `${JSON.stringify(manifest(), null, 2)}\n`,
    'src/module.tsx': code,
    ...files,
  }
  for (const [name, contents] of Object.entries(all)) {
    mkdirSync(dirname(join(root, name)), { recursive: true })
    writeFileSync(join(root, name), contents)
  }
  return root
}
