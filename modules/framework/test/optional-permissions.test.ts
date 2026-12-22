// What a permission a module can do without means to each part of the SDK, over the case table the
// Swift tests read too. Four facts stay apart: what a Bifrost has is its host inventory, what the
// module can't do without is its minimum, what it asks for is the manifest, and what the user
// allowed is the grant. So the manifest check, the compiler, Eir and the harness all have to take
// and refuse the same lists, only a permission the module needs ever sets a minimum, and only the
// user ever grants one. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/optional-permissions.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, describe, test } from 'vitest'

import type { Catalogue } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import type { PermissionId, RequestedPermission, Requires } from '../src/build/manifest.ts'
import { checkManifest, ManifestError, manifestRefusals } from '../src/build/manifest.ts'
import { plan } from '../src/eir/index.ts'
import { inventoryAt, runModule } from '../src/testing/index.ts'
import { incompatibleLine, playedHost, unknownTo, unmetOf } from '../src/testing/inventory.ts'
import type { PermissionCase } from './manifest-cases.ts'
import { permissionCases, readingBase, readingCases } from './manifest-cases.ts'
import { project, sdk, catalogue as slackOnly } from './module-compiler-fixture.ts'
import { plainAnswer } from './plain-answer.ts'

// Where each permission would come in if none of them were in the baseline, which the real
// catalogue can't show yet, with llm-jobs-auto after the llm-jobs it needs beside it.
const brings: Record<string, { capability: string; revision: number }> = {
  notify: { capability: 'notify', revision: 1 },
  'read-usage': { capability: 'bifrost-data', revision: 1 },
  'llm-jobs': { capability: 'jobs', revision: 1 },
  'llm-jobs-auto': { capability: 'jobs', revision: 2 },
  'slack-read': { capability: 'slack', revision: 3 },
  'open-links': { capability: 'links', revision: 1 },
}
const baseline = { slack: 1, notify: 0, 'bifrost-data': 0, jobs: 0, links: 0 }

const catalogue: Catalogue = {
  ...slackOnly,
  capabilities: [
    ...slackOnly.capabilities,
    ...['notify', 'bifrost-data', 'jobs', 'links'].map(name => ({
      name,
      title: name,
      baseline: 0,
      latest: 2,
    })),
  ],
  permissions: Object.entries(brings).map(([id, { capability, revision }]) => ({
    id,
    capability,
    introduced: revision,
  })),
}

// What the row says of this SDK: its refusal, or the ids the module needs and the optional ones.
function expected(row: PermissionCase) {
  const { refusal, shown = '' } = row.sdk ?? row
  if (refusal !== null) {
    const message = manifestRefusals[refusal].replace(/\{\w+\}/, shown)
    return { refused: { name: 'ManifestError', refusal, message } }
  }
  const known = row.known ?? []
  return {
    needs: known.filter(id => !id.endsWith('?')),
    optional: known.filter(id => id.endsWith('?')).map(id => id.slice(0, -1)),
  }
}

// The minimums a module that needs these has, worked out from the table above.
function minimumsOf(needs: readonly string[]): Record<string, number> {
  const minimums: Record<string, number> = { ...baseline }
  for (const id of needs) {
    const { capability, revision } = brings[id] ?? { capability: '', revision: 0 }
    minimums[capability] = Math.max(minimums[capability] ?? 0, revision)
  }
  return minimums
}

const fields = {
  framework: 1,
  id: 'fixture-module',
  name: 'Fixture module',
  version: '0.1.0',
  panels: [{ id: 'main', title: 'Fixture' }],
}

// Each permission's call, and what it answers in these runs.
const calls: Record<string, [string, object]> = {
  notify: ['notify', { title: 'Hi' }],
  'read-usage': ['usage.get', {}],
  'llm-jobs': ['llm.job', { prompt: 'Sum it up.' }],
  'slack-read': ['slack.channels', {}],
}
const code = `
  console.log('started')
  for (const [name, args] of ${JSON.stringify(Object.values(calls))}) {
    __bifrostCall(name, args).then(
      () => console.log(name, 'answered'),
      error => console.log(name, error.code),
    )
  }`

async function logsOf(options: Omit<Parameters<typeof runModule>[1], 'answer'>) {
  const run = runModule(code, { ...options, answer: plainAnswer })
  await run.settle()
  return [...run.logs].sort()
}

// The lines of a run whose module got the permissions given, and code for every other call.
const linesWith = (granted: readonly string[], code: string) =>
  [
    ...Object.entries(calls).map(
      ([id, [name]]) => `${name} ${granted.includes(id) ? 'answered' : code}`,
    ),
    'started',
  ].sort()

describe('theManifestTheCompilerEirAndTheHarnessAgree', () => {
  const cleanups: (() => void)[] = []
  let compiler: ModuleCompiler
  let root = ''
  beforeAll(() => {
    compiler = new ModuleCompiler({ catalogue, sdk })
    root = project({ onTestFinished: cleanup => cleanups.push(cleanup) }, { slack: null })
  })
  afterAll(() => {
    compiler.close()
    for (const cleanup of cleanups) cleanup()
  })

  test.each(permissionCases)('$name', async row => {
    const manifest = { ...fields, permissions: row.permissions }
    const file = join(root, 'bifrost-module.json')
    writeFileSync(file, `${JSON.stringify(manifest, null, 2)}\n`)
    const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
    const { refused, needs = [], optional = [] } = expected(row)
    if (refused !== undefined) {
      assert.throws(() => checkManifest(manifest), refused)
      await assert.rejects(compiler.check({ root }), refused)
      await assert.rejects(plan({ root }, raise, { catalogue, sdk }), refused)
      assert.throws(() => runModule(code, { manifest }), refused)
      return
    }

    assert.equal(checkManifest(manifest), manifest)

    // Only what it needs sets a minimum, and only that is named as having set one.
    const checked = await compiler.check({ root })
    assert.deepEqual(checked.minimums, minimumsOf(needs))
    for (const id of Object.values(checked.permissions ?? {})) assert.ok(needs.includes(id), id)
    const unguarded = checked.diagnostics.filter(each => each.code === 'BF-CAP-001')
    assert.equal(unguarded.length === 0, needs.includes('slack-read'))

    // Eir only calls the raise done already when a permission the module needs brings it.
    const raised = await plan({ root }, raise, { catalogue, sdk })
    assert.equal(raised.outcome, needs.includes('slack-read') ? 'unchanged' : 'planned')
    for (const hint of raised.hints) {
      if (hint.hint === 'permission-minimum') assert.ok(needs.includes(hint.permission))
    }

    // The harness grants whatever the module asks for unless the run says the user didn't.
    const asked = [...needs, ...optional]
    assert.deepEqual(await logsOf({ manifest }), linesWith(asked, 'not-allowed'))
    const denied = optional as PermissionId[]
    assert.deepEqual(await logsOf({ manifest, denied }), linesWith(needs, 'not-allowed'))

    // A Bifrost with none of them starts the module only when it needs none.
    const inventory = inventoryAt({ storage: 1 })
    const missing = needs.map(id => `${id} (unavailable)`).join(', ')
    assert.deepEqual(
      await logsOf({ manifest, inventory }),
      needs.length === 0
        ? linesWith([], 'unknown-call')
        : [`fixture-module 0.1.0 incompatible. Asks for ${missing}.`],
    )
  })
})

// Every way a minimum can move, with the optional permission left where it was: none of them ever
// counts it, and making it one the module needs is what does.
test('anOptionalPermissionNeverRaisesTheFloor', async t => {
  const service = new ModuleCompiler({ catalogue, sdk })
  t.onTestFinished(() => service.close())
  const permissions = ['llm-jobs', 'llm-jobs-auto?', 'slack-read?']
  const root = project(t, { slack: null, permissions })
  const own = { ...baseline, jobs: 1 }
  assert.deepEqual((await service.check({ root })).minimums, own)
  const previews: [Record<string, number>, Record<string, number>][] = [
    [{}, own],
    [{ slack: 2 }, { ...own, slack: 2 }],
    [{ jobs: 1 }, own],
    [{ notify: 1 }, { ...own, notify: 1 }],
  ]
  for (const [requires, minimums] of previews) {
    const preview = await service.simulate({ root }, { requires })
    assert.deepEqual(preview.minimums, minimums, JSON.stringify(requires))
    assert.notEqual(preview.permissions?.slack, 'slack-read')
  }

  const file = join(root, 'bifrost-module.json')
  writeFileSync(file, readFileSync(file, 'utf8').replaceAll(/,\s*"optional": true/g, ''))
  assert.deepEqual((await service.check({ root })).minimums, { ...own, jobs: 2, slack: 3 })
})

describe('denied', () => {
  const manifest = {
    ...fields,
    permissions: [
      { id: 'notify', reason: 'Says hello.' },
      { id: 'slack-read', reason: 'Shows messages.', optional: true },
    ],
  }

  // The user can turn off one the module needs too, once it's installed.
  test('takesAnyPermissionTheManifestAsksFor', async () => {
    const denied = ['notify'] as const
    assert.deepEqual(await logsOf({ manifest, denied }), linesWith(['slack-read'], 'not-allowed'))
    assert.deepEqual(
      await logsOf({ manifest, denied: [] }),
      linesWith(['notify', 'slack-read'], 'not-allowed'),
    )
  })

  test('refusesOneItDoesntAskFor', () => {
    assert.throws(() => runModule(code, { manifest, denied: ['discuss'] }), {
      message: 'denied names "discuss", which the manifest doesn\'t ask for',
    })
  })

  // What the user allowed is never in the inventory, so the call is still on bifrost, and a
  // Bifrost that hasn't got the call says so before it looks at the permission.
  test('saysNothingAboutWhatThatBifrostHas', async () => {
    const without = inventoryAt({ storage: 1, notify: 1 })
    const logs = await logsOf({ manifest, inventory: without, denied: ['slack-read'] })
    assert.ok(logs.includes('slack.channels unknown-call'), logs.join(', '))
    assert.ok(logs.includes('notify answered'), logs.join(', '))
  })
})

// A Bifrost from before the inventory doesn't know the key, so its Load turns the manifest down as
// it does for requires, which it reads first.
test('aBifrostFromBeforeTheInventoryDoesntKnowOptional', async () => {
  const asking = {
    ...fields,
    permissions: [
      { id: 'notify', reason: 'Says hello.' },
      { id: 'read-usage', reason: 'Shows usage.', optional: true },
    ],
  }
  const refusal = (path: string) => [new ManifestError('unknownKey', path).message]
  assert.deepEqual(
    await logsOf({ manifest: asking, inventory: 'none' }),
    refusal('permissions[1].optional'),
  )
  const both = { ...asking, requires: { storage: 1 } }
  assert.deepEqual(await logsOf({ manifest: both, inventory: 'none' }), refusal('requires'))
})

// What a Bifrost lacks of requires and of the permissions goes in one line, as its Event log has
// it, each permission in the manifest's order.
test('oneLineSaysEverythingTheBifrostLacks', async () => {
  const manifest = {
    ...fields,
    requires: { jobs: 2 },
    permissions: [
      { id: 'slack-read', reason: 'Shows messages.' },
      { id: 'read-usage', reason: 'Shows usage.', optional: true },
      { id: 'notify', reason: 'Says hello.' },
    ],
  }
  assert.deepEqual(await logsOf({ manifest, inventory: inventoryAt({ storage: 1, jobs: 1 }) }), [
    'fixture-module 0.1.0 incompatible. Requires jobs@2 (available: 1). ' +
      'Asks for slack-read (unavailable), notify (unavailable).',
  ])
})

// The harness's line is the one Bifrost writes, held to the shared cases straight from what each
// manifest holds, as the build refuses the ones with something it doesn't know before a run.
test('theLineIsBifrostsForEverySharedCase', () => {
  const host = playedHost(inventoryAt({ storage: 1, notify: 1, links: 1 }))
  assert.ok(host !== null)
  const lines = readingCases.filter(each => each.logLine !== undefined)
  assert.ok(lines.length >= 8)
  for (const { name, fields, logLine = [] } of lines) {
    const read = { ...readingBase, ...fields } as {
      id: string
      version: string
      requires?: Requires
      permissions?: RequestedPermission[]
    }
    const unmet = unmetOf(host, read.requires ?? {})
    const unknown = unknownTo(host, read.permissions ?? [])
    assert.equal(incompatibleLine(read.id, read.version, unmet, unknown), logLine.join(''), name)
  }
})
