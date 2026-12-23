// The editor's types that go with a raised minimum of Blocks (src/requires.d.ts), through Eir on
// the compiler fixture's project, with a catalogue where a block came with ui 2 and a choice with
// ui 3: what fix writes and leaves alone, that the two files change together or not at all, and the
// hint when they've come apart. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/eir/editor-types.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import type { Catalogue } from '../../src/build/compiler/index.ts'
import { readFile } from '../../src/eir/files.ts'
import { editorHints } from '../../src/eir/hints.ts'
import { apply, plan } from '../../src/eir/index.ts'
import { writeAll } from '../../src/eir/write-all.ts'
import { catalogue, project, sdk, tree } from '../module-compiler-fixture.ts'

const t = { onTestFinished }

const blocks: Catalogue = Object.freeze({
  ...catalogue,
  capabilities: [
    ...catalogue.capabilities,
    { name: 'ui', title: 'Blocks', baseline: 1, latest: 3 },
  ],
  later: { Ribbon: 2, 'Badge.tone.festive': 3 },
})
const raise = (revision: number) =>
  ({ remedy: 'raise-minimum', capability: 'ui', revision }) as const

const types = 'src/requires.d.ts'
const textOf = (root: string, file: string) => readFileSync(join(root, file), 'utf8')
const uiOf = (root: string) => JSON.parse(textOf(root, 'bifrost-module.json')).requires?.ui
const hintsOf = (root: string, ui: number, its = blocks) =>
  editorHints({ minimums: { ui }, sources: {} }, { module: { root }, catalogue: its })

const written = `\
// Written by bifrost-module fix, so your editor and tsc know which Blocks bifrost-module.json asks
// for. Run fix again rather than edit it. A build doesn't read it.
import '@bifrost-modules/module-framework'

declare module '@bifrost-modules/module-framework' {
  interface GuaranteedRevisions {
    ui: 1 | 2
  }
}
`

test('raisingBlocksBringsTheEditorAlong', async () => {
  const root = project(t)
  const planned = await plan({ root }, raise(2), { catalogue: blocks, sdk })
  assert.equal(planned.outcome, 'planned', JSON.stringify(planned))
  if (planned.outcome !== 'planned') return
  const [first, second] = planned.changes
  assert.deepEqual(first, { file: types, before: '', after: written })
  assert.equal(second?.file, 'bifrost-module.json')
  assert.ok(!existsSync(join(root, types)), 'a plan writes nothing')

  const options = { catalogue: blocks, sdk, plan: planned.planId }
  const applied = await apply({ root }, raise(2), options)
  assert.equal(applied.outcome, 'applied', JSON.stringify(applied))
  assert.ok(applied.outcome === 'applied' && applied.previewed)
  assert.equal(textOf(root, types), written)
  assert.equal(uiOf(root), 2)
  assert.deepEqual(hintsOf(root, 2), [])

  const again = await apply({ root }, raise(2), { catalogue: blocks, sdk })
  assert.equal(again.outcome, 'unchanged')
})

test('onlyTheRevisionsChangeInAFileThatsThere', async () => {
  const own = written
    .replace('// Written', '// Ours now. Written')
    .replace('ui: 1 | 2', 'readonly ui:\n      | 1\n      | 2')
  const root = project(t, { files: { [types]: own } })
  const applied = await apply({ root }, raise(3), { catalogue: blocks, sdk })
  assert.equal(applied.outcome, 'applied', JSON.stringify(applied))
  assert.equal(textOf(root, types), own.replace('| 1\n      | 2', '1 | 2 | 3'))
  assert.equal(uiOf(root), 3)
})

// The manifest was edited by hand, or its requirement was taken out again, so only the types are
// behind or ahead of it.
test.each([
  { how: 'missing', file: undefined, ui: 2, asks: 2, after: written },
  { how: 'behind', file: written, ui: 3, asks: 3, after: written.replace('1 | 2', '1 | 2 | 3') },
  { how: 'ahead', file: written, ui: undefined, asks: 1, after: written.replace('1 | 2', '1') },
])('theyreBroughtBackInStepWhen, $how', async ({ file, ui, asks, after }) => {
  const root = project(t, { files: file === undefined ? {} : { [types]: file } })
  const manifest = JSON.parse(textOf(root, 'bifrost-module.json'))
  const requires = { ...manifest.requires, ...(ui === undefined ? {} : { ui }) }
  writeFileSync(join(root, 'bifrost-module.json'), JSON.stringify({ ...manifest, requires }))
  const before = textOf(root, 'bifrost-module.json')
  const [hint] = hintsOf(root, ui ?? 1)
  assert.deepEqual(hint, { hint: 'editor-types', capability: 'ui', file: types, revision: asks })

  const fixed = await apply({ root }, raise(asks), { catalogue: blocks, sdk })
  assert.equal(fixed.outcome, 'applied', JSON.stringify(fixed))
  assert.ok(fixed.outcome === 'applied')
  assert.deepEqual(
    fixed.changes.map(change => change.file),
    [types],
  )
  assert.equal(textOf(root, types), after)
  assert.equal(textOf(root, 'bifrost-module.json'), before)
  assert.deepEqual(fixed.hints, [])
})

test.each([
  { how: 'nothing has come later', later: undefined, own: undefined },
  { how: 'what came later is newer still', later: { Ribbon: 3 }, own: undefined },
  {
    how: "the file is the author's own",
    later: blocks.later,
    own: 'declare const mine: { ui: 1 }\n',
  },
])('onlyTheManifestChangesWhen, $how', async ({ later, own }) => {
  const { later: _, ...rest } = blocks
  const its = later === undefined ? rest : { ...rest, later }
  const root = project(t, own === undefined ? {} : { files: { [types]: own } })
  const before = tree(root).filter(line => !line.includes('bifrost-module.json'))
  const applied = await apply({ root }, raise(2), { catalogue: its, sdk })
  assert.equal(applied.outcome, 'applied', JSON.stringify(applied))
  assert.deepEqual(
    tree(root).filter(line => !line.includes('bifrost-module.json')),
    before,
  )
  assert.equal(uiOf(root), 2)
  assert.deepEqual(applied.hints, [])
})

// An author's save can land after the plan was checked and before the last file is written.
test('aRefusedWritePutsBackTheOnesBeforeIt', () => {
  const at = mkdtempSync(join(tmpdir(), 'bifrost-eir-editor-types-'))
  onTestFinished(() => rmSync(at, { recursive: true, force: true }))
  const path = (name: string) => join(at, name)
  writeFileSync(path('there'), 'old')
  writeFileSync(path('saved'), 'read')
  const writes = [
    { path: path('new'), read: undefined, bytes: Buffer.from('made') },
    { path: path('there'), read: readFile(path('there')), bytes: Buffer.from('changed') },
    { path: path('saved'), read: readFile(path('saved')), bytes: Buffer.from('changed') },
  ]
  writeFileSync(path('saved'), "the author's")
  assert.equal(writeAll(writes), writes[2])
  assert.deepEqual(
    readdirSync(at)
      .sort()
      .map(name => [name, readFileSync(path(name), 'utf8')]),
    [
      ['saved', "the author's"],
      ['there', 'old'],
    ],
  )
  writeFileSync(path('new'), 'made meanwhile')
  assert.equal(writeAll(writes), writes[0])
  assert.equal(readFileSync(path('new'), 'utf8'), 'made meanwhile')
})
