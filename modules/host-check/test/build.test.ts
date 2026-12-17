// Tests the module folders build.ts makes, which build-first.ts runs before these. Each manifest
// it writes has to name the module.js beside it by its SHA-256, as Bifrost
// refuses a module whose code doesn't match, and has the version and the panel icons Bifrost's
// strict manifest reads.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { icons } from '../../framework/src/blocks/schema.ts'

// The icons a panel can name. The framework's own test holds them to ModuleIcons.names.
const ICONS: readonly string[] = icons

const MODULES = [
  { folder: 'dist', source: 'bifrost-module.json' },
  { folder: 'dist-demo', source: 'demo-module.json' },
  { folder: 'dist-slack', source: 'slack-demo-module.json' },
]

// Apart from the hash, each built manifest is the one it was made from.
test('theBuiltManifestsCarryTheirCodeHash', () => {
  for (const { folder, source } of MODULES) {
    const path = join(import.meta.dirname, '..', folder)
    assert.ok(existsSync(path), `${folder} is missing, so run node build.ts first`)
    const code = readFileSync(join(path, 'module.js'))
    const manifest = JSON.parse(readFileSync(join(path, 'bifrost-module.json'), 'utf8'))
    const hash = createHash('sha256').update(code).digest('hex')
    assert.equal(manifest.codeSha256, hash, folder)
    assert.match(manifest.codeSha256, /^[0-9a-f]{64}$/)
    const original = JSON.parse(readFileSync(join(import.meta.dirname, '..', source), 'utf8'))
    assert.deepEqual(manifest, { ...original, codeSha256: hash }, folder)
    assert.match(manifest.version, /^\d+\.\d+\.\d+$/, folder)
    assert.ok(manifest.panels.length > 0, folder)
    for (const panel of manifest.panels as { icon?: string }[]) {
      assert.ok(ICONS.includes(String(panel.icon)), `${folder}: ${panel.icon}`)
    }
  }
})

// The demo's sample data as build.ts copies it beside the demo: version 1, only the keys Bifrost
// reads, under its 1 MiB cap, and an answer for every call the demo makes, a text job and a JSON
// job both, so Use sample data refuses none of them.
test('theDemoSampleDataParses', () => {
  const root = join(import.meta.dirname, '..')
  const path = join(root, 'dist-demo', 'sample-data.json')
  assert.ok(existsSync(path), 'dist-demo/sample-data.json is missing, so run node build.ts first')
  const text = readFileSync(path, 'utf8')
  assert.ok(Buffer.byteLength(text) <= 1_048_576)
  const sample = JSON.parse(text)
  assert.deepEqual(sample, JSON.parse(readFileSync(join(root, 'demo-sample-data.json'), 'utf8')))
  assert.equal(sample.version, 1)
  assert.deepEqual(Object.keys(sample).sort(), ['calls', 'storage', 'version'])
  assert.deepEqual(Object.keys(sample.calls).sort(), [
    'llm.job',
    'serviceStatus.get',
    'sessions.list',
    'usage.get',
  ])
  assert.deepEqual(Object.keys(sample.calls['llm.job']).sort(), ['json', 'text'])
  assert.equal(typeof sample.storage.count, 'number')
  for (const row of sample.calls['sessions.list']) {
    assert.deepEqual(Object.keys(row).sort(), ['branch', 'folder', 'name', 'state'])
  }
})

// Vitest and Vite are the workspace's test tools, and the workspace's node_modules holds them, so
// esbuild would bundle one into a module whose code imported it. None may reach the code Bifrost
// runs, so none of their names may appear in a built module.js.
test('noTestToolReachesAModuleBundle', () => {
  for (const { folder } of MODULES) {
    const code = readFileSync(join(import.meta.dirname, '..', folder, 'module.js'), 'utf8')
    assert.ok(code.length > 0, folder)
    // The name it found, rather than the whole bundle, which is what a failed match would print.
    const found = /vitest|vite[/:]|rolldown|__vite_/i.exec(code)?.[0]
    assert.equal(found, undefined, `${folder}/module.js holds ${found}`)
  }
})
