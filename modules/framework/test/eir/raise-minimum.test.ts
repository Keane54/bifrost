// Raising the module's minimum of a capability through Eir, on the compiler fixture's project,
// which requires Slack 2 and calls search, from Slack 3: what a plan would change and what it
// leaves alone, the requests it finds nothing to do for, the ones the preview refuses, and the
// releases a raise leaves behind. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/eir/raise-minimum.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import type { Catalogue } from '../../src/build/compiler/index.ts'
import { ManifestError } from '../../src/build/manifest.ts'
import type { Result } from '../../src/eir/index.ts'
import { apply, plan } from '../../src/eir/index.ts'
import { excluded } from '../../src/eir/raise-minimum.ts'
import { catalogue, catalogueWith, project, sdk, tree } from '../module-compiler-fixture.ts'

const t = { onTestFinished }

const raise = (capability: string, revision: number) =>
  ({ remedy: 'raise-minimum', capability, revision }) as const

// The fixture's catalogue with a second capability, notes, which the baseline leaves out.
const withNotes: Catalogue = Object.freeze({
  ...catalogue,
  capabilities: [
    { name: 'notes', title: 'Notes', baseline: 0, latest: 2 },
    ...catalogue.capabilities,
  ],
})

const manifestOf = (root: string) => readFileSync(join(root, 'bifrost-module.json'), 'utf8')

function planned(result: Result): Extract<Result, { outcome: 'planned' }> {
  assert.equal(result.outcome, 'planned', JSON.stringify(result))
  return result as Extract<Result, { outcome: 'planned' }>
}

// Where the revision goes, with every other byte of the manifest left as it was.
test.each([
  {
    how: 'in place of the entry requires has',
    manifest: undefined,
    against: catalogue,
    request: raise('slack', 3),
    after: (text: string) =>
      text.replace('"requires": { "slack": 2 }', '"requires": { "slack": 3 }'),
  },
  {
    how: 'as requires, at the end, when the manifest has none',
    manifest: [
      '{',
      '  "framework": 1,',
      '  "id": "fixture-module",',
      '  "name": "Fixture module",',
      '  "panels": [{ "id": "main", "title": "Fixture", "icon": "check" }],',
      '  "version": "0.1.0"',
      '}',
      '',
    ].join('\n'),
    against: catalogue,
    request: raise('slack', 3),
    after: (text: string) =>
      text.replace('"version": "0.1.0"\n', '"version": "0.1.0",\n  "requires": { "slack": 3 }\n'),
  },
  {
    how: 'as requires, at the end, with the CRLF the manifest uses',
    manifest: [
      '{',
      '  "framework": 1,',
      '  "id": "fixture-module",',
      '  "name": "Fixture module",',
      '  "panels": [{ "id": "main", "title": "Fixture", "icon": "check" }],',
      '  "version": "0.1.0"',
      '}',
      '',
    ].join('\r\n'),
    against: catalogue,
    request: raise('slack', 3),
    after: (text: string) =>
      text.replace(
        '"version": "0.1.0"\r\n',
        '"version": "0.1.0",\r\n  "requires": { "slack": 3 }\r\n',
      ),
  },
  {
    how: 'among the entries requires has, in code point order',
    manifest:
      '{ "framework": 1, "id": "fixture-module", "name": "Fixture module", ' +
      '"panels": [{ "id": "main", "title": "Fixture" }], ' +
      '"requires": {\n    "notes": 1\n  }, "version": "0.1.0" }',
    against: withNotes,
    request: raise('slack', 3),
    after: (text: string) => text.replace('"notes": 1\n', '"notes": 1,\n    "slack": 3\n'),
  },
])('a raise puts the revision $how', async ({ manifest, against, request, after }) => {
  const root = project(t)
  if (manifest !== undefined) writeFileSync(join(root, 'bifrost-module.json'), manifest)
  const before = manifestOf(root)
  const folder = tree(join(root, '..'))
  const result = planned(await plan({ root }, request, { catalogue: against, sdk }))
  assert.deepEqual(result.changes, [{ file: 'bifrost-module.json', before, after: after(before) }])
  assert.notEqual(after(before), before)
  // A plan writes nothing.
  assert.deepEqual(tree(join(root, '..')), folder)
  // The preview no longer has search's BF-CAP-001.
  assert.equal(
    result.diagnostics.some(each => each.code === 'BF-CAP-001'),
    false,
  )
  assert.match(result.planId, /^[0-9a-f]{64}$/)
})

// Nothing to change when the module's minimum is already at the revision or above, whatever set
// it, so Eir never adds an entry that does nothing.
test.each([
  {
    how: 'by requires',
    changes: { slack: 3 },
    against: catalogue,
    revision: 3,
    found: { minimum: 3, source: 'requires' },
  },
  {
    how: 'by requires, above the revision asked for',
    changes: { slack: 3 },
    against: catalogue,
    revision: 2,
    found: { minimum: 3, source: 'requires' },
  },
  {
    how: 'by the baseline',
    changes: { slack: null },
    against: catalogue,
    revision: 1,
    found: { minimum: 1, source: 'baseline' },
  },
  {
    how: 'by a permission',
    changes: { slack: null, permissions: ['slack-read'] },
    against: catalogueWith({ slackRead: 3 }),
    revision: 3,
    found: { minimum: 3, source: 'permission', permission: 'slack-read' },
  },
])(
  'a raise to a revision already guaranteed $how changes nothing',
  async ({ changes, against, revision, found }) => {
    const root = project(t, changes)
    const folder = tree(join(root, '..'))
    const result = await plan({ root }, raise('slack', revision), { catalogue: against, sdk })
    assert.deepEqual(
      { ...result, diagnostics: [], hints: [] },
      {
        outcome: 'unchanged',
        request: raise('slack', revision),
        reason: 'guaranteed',
        capability: 'slack',
        revision,
        ...found,
        diagnostics: [],
        hints: [],
      },
    )
    assert.deepEqual(tree(join(root, '..')), folder)
  },
)

// An optional permission guarantees nothing, so a raise to the revision that brought it is a real
// change, whose entry is all that sets the minimum afterwards, and a raise short of that revision
// stops where the author asked.
test.each([
  { revision: 2, left: ['slack.search'] },
  { revision: 3, left: [] },
])(
  'a raise to $revision beside an optional permission from 3 is made as asked',
  async ({ revision, left }) => {
    const against = catalogueWith({ slackRead: 3 })
    const root = project(t, { slack: null, permissions: ['slack-read?'] })
    const result = await apply({ root }, raise('slack', revision), { catalogue: against, sdk })
    assert.equal(result.outcome, 'applied', JSON.stringify(result))
    const manifest = JSON.parse(manifestOf(root))
    assert.deepEqual(manifest.requires, { slack: revision })
    assert.deepEqual(manifest.permissions, [
      { id: 'slack-read', reason: 'For the tests.', optional: true },
    ])
    assert.deepEqual(result.hints, [])
    const calls = result.diagnostics.flatMap(each =>
      each.code === 'BF-CAP-001' ? [[each.operation, each.minimum, each.source]] : [],
    )
    assert.deepEqual(
      calls,
      left.map(operation => [operation, revision, 'requires']),
    )
  },
)

// A revision this SDK can't meet, or a capability it doesn't know, is the preview's BF-CAP-002,
// and refused with it.
test.each([
  { how: 'above the newest this SDK supports', request: raise('slack', 4), supported: 3 },
  { how: "of a capability this SDK doesn't know", request: raise('teams', 1), supported: null },
])("a raise $how is refused with the preview's BF-CAP-002", async ({ request, supported }) => {
  const root = project(t)
  const result = await plan({ root }, request, { catalogue, sdk })
  assert.equal(result.outcome, 'refused')
  assert.equal(result.refusal, 'unsupported')
  const unmet = result.diagnostics.filter(each => each.code === 'BF-CAP-002')
  assert.deepEqual(
    unmet.map(each => [each.capability, each.requested, each.supported]),
    [[request.capability, request.revision, supported]],
  )
})

// A revision outside the range Bifrost takes, above any it takes or 0, fails the build's own
// manifest check, with its refusal, before anything else is worked out, even when the module's
// minimum is already above it, and a plan or an apply writes nothing.
test.each([
  { how: 'above any Bifrost takes', revision: 10_000 },
  { how: '0, below a minimum the module has', revision: 0 },
])('a revision $how fails the manifest check', async ({ revision }) => {
  const root = project(t)
  const folder = tree(join(root, '..'))
  for (const run of [plan, apply]) {
    await assert.rejects(
      run({ root }, raise('slack', revision), { catalogue, sdk }),
      (error: unknown) => {
        assert.ok(error instanceof ManifestError)
        assert.equal(error.refusal, 'badRequiresRevision')
        return true
      },
    )
  }
  assert.deepEqual(tree(join(root, '..')), folder)
})

// A revision this SDK can't meet is refused with the preview's BF-CAP-002 even when the module
// already requires it, so Eir never calls it guaranteed, and an apply writes nothing.
test('aRevisionTheModuleRequiresButThisSdkCantMeetIsRefused', async () => {
  const root = project(t, { slack: 4 })
  const folder = tree(join(root, '..'))
  for (const run of [plan, apply]) {
    const result = await run({ root }, raise('slack', 4), { catalogue, sdk })
    assert.equal(result.outcome, 'refused', JSON.stringify(result))
    assert.equal(result.refusal, 'unsupported')
    const unmet = result.diagnostics.filter(each => each.code === 'BF-CAP-002')
    assert.deepEqual(
      unmet.map(each => [each.capability, each.requested, each.supported]),
      [['slack', 4, 3]],
    )
  }
  assert.deepEqual(tree(join(root, '..')), folder)
})

// The releases a raise leaves behind come from the catalogue's history: each that runs the module
// now and wouldn't once the minimum is raised, oldest first, and none to name without a history.
const releases: Catalogue['releases'] = [
  { bifrost: '1.0.0', core: 1, capabilities: { slack: 1 } },
  { bifrost: '1.1.0', core: 1, capabilities: { slack: 2 } },
  { bifrost: '1.2.0', core: 1, capabilities: { slack: 2, notes: 1 } },
  { bifrost: '1.3.0', core: 1, capabilities: { slack: 3, notes: 1 } },
]

test.each<{ how: string; minimums: Record<string, number>; revision: number; names: string[] }>([
  { how: 'from Slack 2 to 3', minimums: { slack: 2 }, revision: 3, names: ['1.1.0', '1.2.0'] },
  { how: 'with notes 1 as well', minimums: { slack: 2, notes: 1 }, revision: 3, names: ['1.2.0'] },
  { how: 'to a revision every release has', minimums: { slack: 1 }, revision: 1, names: [] },
])('a raise $how leaves behind $names', ({ minimums, revision, names }) => {
  const history = { ...catalogue, releases }
  assert.deepEqual(excluded(history, minimums, 'slack', revision), names)
})

test('aRaiseWithNoHistoryOfReleasesNamesNone', async () => {
  assert.equal(excluded(catalogue, { slack: 2 }, 'slack', 3), null)
  const root = project(t)
  const result = planned(await plan({ root }, raise('slack', 3), { catalogue, sdk }))
  assert.equal(result.excludes, null)
  const history = { ...catalogue, releases }
  const named = planned(await plan({ root }, raise('slack', 3), { catalogue: history, sdk }))
  assert.deepEqual(named.excludes, ['1.1.0', '1.2.0'])
})
