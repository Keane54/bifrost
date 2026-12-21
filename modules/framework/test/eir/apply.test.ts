// Carrying out a plan through Eir: an apply writes exactly the change a dry run previewed and
// checks the module again, a second apply finds nothing to do, a plan's id is the same for the same
// module in any folder and after a touch, and a plan that no longer matches the module, as after an
// edit since the dry run, is refused before anything's written, as is a manifest that's a link to
// a file outside the module. A manifest saved with a byte order mark and its keys in an odd order
// keeps both. Each case is the compiler fixture's project, which
// requires Slack 2 and calls search, from Slack 3. Vitest runs this file as it is: pnpm exec vitest
// run framework/test/eir/apply.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import {
  mkdirSync,
  readFileSync,
  renameSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join, relative } from 'node:path'

import { onTestFinished, test } from 'vitest'

import type { Result } from '../../src/eir/index.ts'
import { apply, plan } from '../../src/eir/index.ts'
import { catalogue, edit, project, sdk, tree } from '../module-compiler-fixture.ts'

const t = { onTestFinished }
const options = { catalogue, sdk }
const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
const manifestOf = (root: string) => readFileSync(join(root, 'bifrost-module.json'))

function planIdOf(result: Result): string {
  assert.ok(result.outcome === 'planned' || result.outcome === 'applied', JSON.stringify(result))
  return result.planId
}

test('anApplyWritesThePlannedChangeAndChecksTheModuleAgain', async () => {
  const root = project(t)
  const planned = await plan({ root }, raise, options)
  assert.equal(planned.outcome, 'planned')
  const applied = await apply({ root }, raise, { ...options, plan: planIdOf(planned) })
  assert.equal(applied.outcome, 'applied')
  assert.equal(planIdOf(applied), planIdOf(planned))
  assert.deepEqual(applied.changes, planned.changes)
  const [change] = (applied.changes ?? []) as readonly { after: string }[]
  assert.equal(manifestOf(root).toString('utf8'), change?.after)
  // The check after the write finds what the preview did: search is guaranteed now.
  assert.equal(applied.previewed, true)
  assert.deepEqual(applied.diagnostics, planned.diagnostics)
})

// Apply on its own works out a fresh plan and carries it out, and a second apply, with the first
// plan's id or without one, finds nothing left to do and writes nothing.
test('aSecondApplyChangesNothing', async () => {
  const root = project(t)
  const first = await apply({ root }, raise, options)
  assert.equal(first.outcome, 'applied')
  const written = tree(dirname(root))
  for (const again of [
    await apply({ root }, raise, options),
    await apply({ root }, raise, { ...options, plan: planIdOf(first) }),
  ]) {
    assert.equal(again.outcome, 'unchanged')
    assert.equal(again.reason, 'guaranteed')
  }
  assert.deepEqual(tree(dirname(root)), written)
})

test('thePlanIdIsTheSameInTwoFoldersAndAfterATouch', async () => {
  const one = project(t)
  const other = project(t)
  const id = planIdOf(await plan({ root: one }, raise, options))
  assert.equal(planIdOf(await plan({ root: other }, raise, options)), id)
  const later = new Date(Date.now() + 60_000)
  for (const file of ['bifrost-module.json', 'tsconfig.json', 'src/module.tsx']) {
    utimesSync(join(one, file), later, later)
  }
  assert.equal(planIdOf(await plan({ root: one }, raise, options)), id)
  // Another request, or another catalogue, is another plan.
  const four = { ...catalogue, capabilities: [{ ...catalogue.capabilities[0], latest: 4 }] }
  assert.notEqual(planIdOf(await plan({ root: one }, raise, { ...options, catalogue: four })), id)
})

// A plan from before an edit isn't the plan the module gives now, so it's refused before anything
// is written, and the edit stays as the author made it.
test.each([
  {
    what: 'the manifest',
    change: (root: string) =>
      writeFileSync(
        join(root, 'bifrost-module.json'),
        manifestOf(root).toString('utf8').replace('"version": "0.1.0"', '"version": "0.2.0"'),
      ),
  },
  {
    what: 'the module code',
    change: (root: string) =>
      edit(root, { files: { 'src/label.ts': "export const label = 'Find'\n" } }),
  },
])(
  'an apply after an edit to $what since the dry run refuses the stale plan',
  async ({ change }) => {
    const root = project(t)
    const planned = planIdOf(await plan({ root }, raise, options))
    change(root)
    const edited = tree(dirname(root))
    const result = await apply({ root }, raise, { ...options, plan: planned })
    assert.equal(result.outcome, 'refused')
    assert.equal(result.refusal, 'stale-plan')
    assert.equal(result.plan, planned)
    assert.deepEqual(tree(dirname(root)), edited)
  },
)

// A manifest given by its full path is read and written at that path.
test('aManifestGivenByItsFullPathIsWrittenThere', async () => {
  const root = project(t)
  const manifest = join(root, 'bifrost-module.json')
  const result = await apply({ root, manifest }, raise, options)
  assert.equal(result.outcome, 'applied', JSON.stringify(result))
  assert.deepEqual(
    (result.changes as readonly { file: string }[]).map(change => change.file),
    ['bifrost-module.json'],
  )
  assert.match(manifestOf(root).toString('utf8'), /"requires": \{ "slack": 3 \}/)
})

// A manifest that's a link to a file beside the module, or one in its node_modules, belongs to
// more than the module, so it's refused rather than written through, as a tsconfig outside the
// module is, and the file the link points at is left as it was.
test.each([
  { where: 'beside the module', target: '../shared/bifrost-module.json' },
  { where: 'in node_modules', target: 'node_modules/shared/bifrost-module.json' },
])('aLinkedManifest $where is never written through', async ({ target }) => {
  const root = project(t)
  const shared = join(root, target)
  mkdirSync(dirname(shared), { recursive: true })
  renameSync(join(root, 'bifrost-module.json'), shared)
  symlinkSync(relative(root, shared), join(root, 'bifrost-module.json'))
  const before = tree(dirname(root))
  for (const result of [
    await plan({ root }, raise, options),
    await apply({ root }, raise, options),
  ]) {
    assert.equal(result.outcome, 'refused', JSON.stringify(result))
    assert.equal(result.refusal, 'outside-module')
    assert.equal(result.file, target)
  }
  assert.deepEqual(tree(dirname(root)), before)
})

// A manifest saved with a byte order mark and its keys in an odd order keeps both, and only the
// value of requires.slack changes.
test('aManifestWithAByteOrderMarkAndOddKeyOrderKeepsBoth', async () => {
  const root = project(t)
  const text =
    '{"version":"0.1.0","requires":{"slack":2},"panels":[{"title":"Fixture","id":"main"}],' +
    '"name":"Fixture module","id":"fixture-module","framework":1}'
  const bom = Buffer.from([0xef, 0xbb, 0xbf])
  writeFileSync(join(root, 'bifrost-module.json'), Buffer.concat([bom, Buffer.from(text)]))
  const result = await apply({ root }, raise, options)
  assert.equal(result.outcome, 'applied', JSON.stringify(result))
  const expected = text.replace('"requires":{"slack":2}', '"requires":{"slack":3}')
  assert.deepEqual(manifestOf(root), Buffer.concat([bom, Buffer.from(expected)]))
})
