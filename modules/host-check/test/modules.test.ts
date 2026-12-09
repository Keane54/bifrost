// Tests the two modules as Bifrost gets them: the test module's script, bundled the way build.ts
// bundles it, and the demo's manifest. The test module takes the framework from its built lib/, as
// an author's module does, so run pnpm build in modules first, as pnpm test there does itself.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import vm from 'node:vm'

import { bundle } from '@bifrost-modules/module-framework/build'

import { testModule } from '../build.ts'

// An op as the host gets it: its name, then the node ids and values it carries.
type Op = [string, ...unknown[]]

const readJSON = (name: string) =>
  JSON.parse(readFileSync(join(import.meta.dirname, '..', name), 'utf8'))

// The nodes a first batch appends to the root, node 0, each with the type and props it was
// created with. The first batch carries the whole first tree, so each of them is created in it.
function rootsOf(batch: Op[]) {
  return batch.flatMap(op => {
    if (op[0] !== 'append' || op[1] !== 0) return []
    const created = batch.find(each => each[0] === 'create' && each[1] === op[2])
    assert.ok(created, `node ${op[2]} wasn't created`)
    return [{ type: created[2], props: created[3] }]
  })
}

// Bundles app.tsx the way build.ts does and runs it in a context of its own, with only what the
// host gives a module, so this is the script the host gets.
test('theAppHasOnePanelAtTheRoot', async () => {
  const code = await bundle({ root: join(import.meta.dirname, '..'), entry: testModule.entry })
  const batches: Op[][] = []
  const errors: unknown[] = []
  const context = vm.createContext({
    __bifrostSend: (ops: Op[]) => batches.push(JSON.parse(JSON.stringify(ops))),
    __bifrostCall: () => new Promise(() => {}),
    __bifrostEnvironment: Object.freeze({ locale: 'en-GB', timeZone: 'Europe/London' }),
    console: { log: () => {}, error: (...args: unknown[]) => errors.push(args) },
    setTimeout,
    clearTimeout,
    queueMicrotask,
  })
  vm.runInContext(code, context)
  await new Promise(resolve => setTimeout(resolve, 20))

  assert.deepEqual(errors, [])
  assert.ok(batches.length > 0, 'the app sent its first tree')
  assert.deepEqual(rootsOf(batches[0]), [{ type: 'Panel', props: { id: 'main' } }])
  const panels = readJSON('bifrost-module.json').panels as { id: string }[]
  assert.deepEqual(
    panels.map(each => each.id),
    ['main'],
  )
})

// ModulePermission's raw values, in the order Bifrost lists them.
const PERMISSIONS = [
  'notify',
  'read-sessions',
  'read-usage',
  'read-service-status',
  'llm-jobs',
  'llm-jobs-auto',
  'discuss',
]

test('theDemoManifestAsksForEveryPermission', () => {
  const manifest = readJSON('demo-module.json')
  assert.equal(manifest.framework, 1)
  assert.equal(manifest.id, 'heimdall-demo')
  assert.equal(manifest.name, 'Heimdall demo')
  assert.deepEqual(
    manifest.panels.map((panel: { id: string }) => panel.id),
    ['main'],
  )

  const permissions = manifest.permissions as Record<string, unknown>[]
  assert.deepEqual(
    permissions.map(permission => permission.id),
    PERMISSIONS,
  )
  // Each reason is what Load takes: 1 to 200 units on one line with no hidden character, and in
  // plain text that names no provider and has no em dash.
  for (const permission of permissions) {
    assert.deepEqual(Object.keys(permission).sort(), ['id', 'reason'])
    const reason = permission.reason
    assert.ok(typeof reason === 'string' && reason.trim().length > 0, String(permission.id))
    assert.ok(reason.length <= 200, reason)
    assert.doesNotMatch(reason, /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u2014]/u)
    assert.doesNotMatch(reason, /claude|anthropic/i)
  }

  // suggests holds only the keys Load reads, each a value it takes.
  const suggests = manifest.suggests as Record<string, unknown>
  assert.ok(Object.keys(suggests).every(key => key === 'model' || key === 'dailyCap'))
  if ('model' in suggests) assert.ok(['opus', 'sonnet', 'haiku'].includes(String(suggests.model)))
  if ('dailyCap' in suggests) {
    const cap = suggests.dailyCap
    assert.ok(Number.isInteger(cap) && (cap as number) >= 1 && (cap as number) <= 500)
  }
})
