// Eir on a module whose check read a file outside the module and its declared dependencies, judged
// as the command judges it: what the check found gives way to BF-INP-001, and Eir refuses rather
// than plan or write on what it can't show. The unchanged path and a plan are refused, an apply is
// refused before anything's written, and an apply whose check after the write can't be shown
// reports the change it made as not verified. A valid request with nothing outside goes as before,
// and a check that doesn't say what it read stops Eir rather than pass as one that read nothing.
// Each case is the compiler fixture's project, which requires Slack 2 and calls search, from Slack
// 3. Vitest runs this file as it is: pnpm exec vitest run framework/test/eir/outside.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'

import { inView } from '../../src/build/check.ts'
import type { Diagnostics } from '../../src/build/compiler/index.ts'
import { ModuleCompiler } from '../../src/build/compiler/index.ts'
import { readManifest } from '../../src/build/manifest.ts'
import type { CheckRead } from '../../src/eir/index.ts'
import { apply, plan, refusedBy } from '../../src/eir/index.ts'
import { typeDiagnosticsHidden } from '../../src/format.ts'
import { catalogue, project, sdk, tree } from '../module-compiler-fixture.ts'

const t = { onTestFinished }
const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
const guaranteed = { ...raise, revision: 2 } as const
const manifestOf = (root: string) => readFileSync(join(root, 'bifrost-module.json'))
const hidden = { code: 'BF-INP-001', file: '../outside.d.ts', message: typeDiagnosticsHidden }

// The command's own judgement, as fix passes it to Eir.
const judged = (root: string) => ({
  catalogue,
  sdk,
  shown: (read: CheckRead) => {
    const { diagnostics, refusals } = inView(root, read)
    return { diagnostics, findings: refusals }
  },
})

// The fixture's project, declaring the SDK and React it links as a module does, so its own check
// is in the module's view.
function declared(files: Readonly<Record<string, string>> = {}): string {
  const dependencies = { '@bifrost-modules/module-framework': '0.0.0', react: '0.0.0' }
  const manifest = { name: 'fixture-module', private: true, type: 'module', dependencies }
  return project(t, { files: { ...files, 'package.json': JSON.stringify(manifest) } })
}

// That project with a declaration beside it that one of its files refers to, which has a type
// error of its own, so every check of the module finds something.
function outsideModule(): string {
  const reference = '/// <reference path="../../outside.d.ts" />\nexport {}\n'
  const root = declared({ 'src/outside.ts': reference })
  writeFileSync(join(root, '..', 'outside.d.ts'), 'declare const outside: NoSuchType\n')
  return root
}

test('aRequestTheModuleAlreadyMeetsIsRefusedWhenItsCheckCantBeShown', async () => {
  const root = outsideModule()
  const result = await plan({ root }, guaranteed, judged(root))
  assert.equal(result.outcome, 'refused')
  assert.deepEqual(
    [result.refusal, result.diagnostics, result.findings],
    ['outside-dependencies', [], [hidden]],
  )
  assert.equal(refusedBy(result), true)
})

test('aPlanIsRefusedWhenItsPreviewCantBeShown', async () => {
  const root = outsideModule()
  const result = await plan({ root }, raise, judged(root))
  assert.equal(result.outcome, 'refused')
  assert.deepEqual(
    [result.refusal, result.diagnostics, result.findings],
    ['outside-dependencies', [], [hidden]],
  )
  assert.equal('planId' in result, false)
  assert.equal('changes' in result, false)
})

// Nothing is written: the manifest keeps every byte, and nothing else in the folder changes.
test('anApplyIsRefusedBeforeItWritesWhenItsPreviewCantBeShown', async () => {
  const root = outsideModule()
  const before = manifestOf(root)
  const folder = tree(dirname(root))
  const result = await apply({ root }, raise, judged(root))
  assert.equal(result.outcome, 'refused')
  assert.deepEqual([result.refusal, result.findings], ['outside-dependencies', [hidden]])
  assert.ok(manifestOf(root).equals(before))
  assert.deepEqual(tree(dirname(root)), folder)
})

// A check after the write that can't be shown, here once the raised manifest is on disk, leaves
// the change made and reported as it was written, not verified, with the refusal in place of what
// the check found.
test('anApplyWhoseCheckAfterTheWriteCantBeShownSaysItIsntVerified', async () => {
  const root = declared()
  const late = {
    catalogue,
    sdk,
    shown: (read: CheckRead) =>
      readManifest(root).requires?.slack === 3
        ? { diagnostics: [], findings: [hidden] }
        : { diagnostics: read.diagnostics, findings: [] },
  }
  const result = await apply({ root }, raise, late)
  assert.equal(result.outcome, 'applied')
  assert.deepEqual([result.verified, result.diagnostics, result.findings], [false, [], [hidden]])
  const [change] = (result.changes ?? []) as readonly { file: string; after: string }[]
  assert.equal(change?.file, 'bifrost-module.json')
  assert.equal(manifestOf(root).toString('utf8'), change?.after)
  assert.equal(refusedBy(result), true)
})

// With nothing outside, the command's judgement changes nothing: a request the module already
// meets is unchanged, and a raise is planned and applied, verified.
test('withNothingOutsideEachPathGoesAsBefore', async () => {
  const root = declared()
  const unchanged = await plan({ root }, guaranteed, judged(root))
  assert.equal(unchanged.outcome, 'unchanged')
  assert.equal(refusedBy(unchanged), false)
  const planned = await plan({ root }, raise, judged(root))
  assert.equal(planned.outcome, 'planned')
  assert.equal(refusedBy(planned), false)
  const applied = await apply({ root }, raise, judged(root))
  assert.equal(applied.outcome, 'applied')
  assert.equal('verified' in applied, false)
  assert.equal(refusedBy(applied), false)
})

// Without the files a check read there's nothing to judge its diagnostics by, so when the compiler
// leaves the lists out of its check and its preview, Eir stops with the compiler's internal error,
// a dry run and an apply alike, rather than hand the command an empty list that shows everything,
// and nothing's written.
test('aCheckThatDoesntSayWhatItReadStopsEir', async () => {
  const withoutLists = (diagnostics: Diagnostics) => {
    const { files: _, sourceFiles: __, configFiles: ___, ...rest } = diagnostics
    return rest
  }
  const [checking, simulating] = [ModuleCompiler.prototype.check, ModuleCompiler.prototype.simulate]
  vi.spyOn(ModuleCompiler.prototype, 'check').mockImplementation(async function (
    this: ModuleCompiler,
    ...args
  ) {
    return withoutLists(await checking.apply(this, args))
  })
  vi.spyOn(ModuleCompiler.prototype, 'simulate').mockImplementation(async function (
    this: ModuleCompiler,
    ...args
  ) {
    return withoutLists(await simulating.apply(this, args))
  })
  const root = outsideModule()
  const before = manifestOf(root)
  const folder = tree(dirname(root))
  const internal = "Module compiler internal error: a check didn't say what it read."
  await assert.rejects(plan({ root }, guaranteed, judged(root)), { message: internal })
  await assert.rejects(plan({ root }, raise, judged(root)), { message: internal })
  await assert.rejects(apply({ root }, raise, judged(root)), { message: internal })
  assert.ok(manifestOf(root).equals(before))
  assert.deepEqual(tree(dirname(root)), folder)
})
