// B3's build and preview evidence for each candidate, through the real module compiler: an
// unguarded later feature below the minimum is BF-CAP-001, raising the minimum one revision at a
// time makes only the newly guaranteed feature direct, each preview equals a fresh check of the
// project with that minimum, lowering it brings the errors back, an unrelated error stays
// throughout, and the project is left as it was. Then example 7: the diagnostic, its preview, an
// apply as a manifest write in a disposable copy, a fresh check and the build.
import assert from 'node:assert/strict'
import { cpSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, test } from 'vitest'

import type { CheckError } from '../../framework/src/build/index.ts'
import { buildModule, bundle } from '../../framework/src/build/index.ts'
import { tree } from '../../framework/test/module-compiler-fixture.ts'
import type { B3Diagnostics } from '../src/b3/compiler.ts'
import { OptionCompiler, readable } from '../src/b3/compiler.ts'
import type { Candidate } from '../src/b3/emit.ts'
import { candidates } from '../src/b3/emit.ts'
import { shortForm } from '../src/b3/expect.ts'
import {
  exampleFiles,
  moduleProject,
  removeWorkspace,
  workspace,
  writeManifest,
} from '../src/b3/workspace.ts'

let root = ''

beforeAll(() => {
  root = workspace()
})

afterAll(() => removeWorkspace(root))

// Both later features with nothing guarding them, beside an error that has nothing to do with
// them.
function unguarded(candidate: Candidate): string {
  const [page, recent] =
    candidate === 'separate'
      ? [
          'bifrost.slack.historyPage(channel, { cursor })',
          'bifrost.slack.historySince(channel, { since })',
        ]
      : ['bifrost.slack.history(channel, { cursor })', 'bifrost.slack.history(channel, { since })']
  return [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    `export const older = (channel: string, cursor: string) => ${page}`,
    `export const recent = (channel: string, since: number) => ${recent}`,
    "export const count: number = 'three'",
    '',
  ].join('\n')
}

const lines = ({ diagnostics }: B3Diagnostics) =>
  diagnostics.map(each => {
    const operation = 'operation' in each ? ` ${each.operation}` : ''
    return `${each.line}: ${shortForm(each)}${operation}`
  })

// A copy of the project with the minimum written into its manifest, checked afresh.
async function freshCheck(
  candidate: Candidate,
  folder: string,
  name: string,
  slack: number,
): Promise<B3Diagnostics> {
  const copy = join(root, 'copies', `${candidate}-${name}-${slack}`)
  cpSync(folder, copy, { recursive: true })
  writeManifest(copy, { slack })
  return new OptionCompiler(candidate).check({ root: copy })
}

for (const candidate of candidates) {
  test(`${candidate}: raising the minimum a revision at a time makes only it direct`, async () => {
    const folder = moduleProject(root, candidate, `raise-${candidate}`, {
      files: { 'src/module.tsx': unguarded(candidate) },
    })
    const before = tree(folder)
    const compiler = new OptionCompiler(candidate)
    const [page, recent] =
      candidate === 'separate'
        ? ['3: BF-CAP-001 slack.historyPage', '4: BF-CAP-001 slack.historySince']
        : ['3: BF-CAP-001 cursor slack.history', '4: BF-CAP-001 since slack.history']
    const unrelated = '5: TS2322'

    const checked = await compiler.check({ root: folder })
    assert.deepEqual(lines(checked), [page, recent, unrelated])
    const two = await compiler.simulate({ root: folder }, { requires: { slack: 2 } })
    assert.deepEqual(lines(two), [recent, unrelated])
    assert.deepEqual(two, await freshCheck(candidate, folder, 'raise', 2))
    const three = await compiler.simulate({ root: folder }, { requires: { slack: 3 } })
    assert.deepEqual(lines(three), [unrelated])
    assert.deepEqual(three, await freshCheck(candidate, folder, 'raise', 3))
    const back = await compiler.simulate({ root: folder }, { requires: { slack: 1 } })
    assert.deepEqual(back, checked)
    assert.deepEqual(tree(folder), before)
  })

  test(`${candidate}: example 7 goes from a diagnostic to a preview, apply and build`, async () => {
    const folder = moduleProject(root, candidate, `workflow-${candidate}`, {
      files: exampleFiles(candidate, true),
    })
    const before = tree(folder)
    const compiler = new OptionCompiler(candidate)
    // The diagnostic, as the author reads it. These are draft texts.
    const checked = await compiler.check({ root: folder })
    const [found] = checked.diagnostics
    assert.equal(checked.diagnostics.length, 1)
    assert.ok(found !== undefined)
    const guard = {
      supports: "bifrost.host.supports(history, 'cursor')",
      'with-options': "history.withOptions('cursor')",
      revision: 'bifrost.slack.atRevision(2)',
    }
    assert.equal(
      readable(found, candidate),
      candidate === 'separate'
        ? [
            'src/module.tsx:7:24  BF-CAP-001',
            'slack.historyPage needs Slack 2. This module guarantees Slack 1.',
            '  Keep Slack 1 support by guarding historyPage and choosing a fallback.',
            '  Require Slack 2 to call it directly. Older hosts will reject this update.',
          ].join('\n')
        : [
            'src/module.tsx:7:43  BF-CAP-001',
            "slack.history's cursor needs Slack 2. This module guarantees Slack 1.",
            `  Keep Slack 1 support with ${guard[candidate]} and a fallback.`,
            '  Require Slack 2 to use it directly. Older hosts will reject this update.',
          ].join('\n'),
    )
    // The preview of the fix that requires Slack 2.
    const preview = await compiler.simulate({ root: folder }, { requires: { slack: 2 } })
    assert.deepEqual(preview.diagnostics, [])
    assert.deepEqual(tree(folder), before)
    // The apply, which D1's CLI will do: the manifest write in a disposable copy, then a fresh
    // check, which has to agree with the preview.
    const applied = join(root, 'applied', candidate)
    cpSync(folder, applied, { recursive: true })
    writeManifest(applied, { slack: 2 })
    assert.deepEqual(await compiler.check({ root: applied }), preview)
    // The build: esbuild's bundle, the build's own step, takes it, and the manifest keeps the
    // requires the apply wrote. The whole build type checks the module against the real
    // framework's catalogue, which has no lab Slack 2, so it refuses the module with BF-CAP-002
    // rather than publish it, as it would refuse any module that needs a newer SDK than its own.
    const code = await bundle({ root: applied })
    assert.ok(code.length > 0)
    const manifest = JSON.parse(readFileSync(join(applied, 'bifrost-module.json'), 'utf8'))
    assert.deepEqual(manifest.requires, { slack: 2 })
    await assert.rejects(buildModule({ root: applied }), (error: unknown) => {
      const { name, diagnostics } = error as CheckError
      assert.equal(name, 'CheckError')
      const unmet = diagnostics.filter(each => each.code === 'BF-CAP-002')
      assert.deepEqual(
        unmet.map(each => [each.capability, each.requested, each.supported]),
        [['slack', 2, 1]],
      )
      return true
    })
  })
}
