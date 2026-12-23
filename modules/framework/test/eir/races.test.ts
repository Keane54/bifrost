// What happens when the module changes while Eir works on it, with the change made from inside
// Eir's own reads and writes, which this file wraps so a test can step in: a manifest saved after
// the check but before Eir reads it, which the plan can't rest on, a module file saved after Eir's
// write but before its check afterwards, which the check finds and the result says wasn't what the
// preview showed, a helper saved between the check and the preview, which only the preview reads,
// so a plan resting on it goes stale when it changes, and a dependency or a tsconfig changed under
// the compiler, between what it checked and the fingerprint, which mustn't let a stale plan
// through. Vitest runs this file as it is: pnpm exec vitest run framework/test/eir/races.test.ts,
// from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'

import { CompilerSession } from '../../src/build/compiler/adapter.ts'
import { ModuleCompiler } from '../../src/build/compiler/index.ts'
import { apply, plan } from '../../src/eir/index.ts'
import {
  catalogue,
  changingAfterRead,
  helperTypes,
  project,
  sdk,
  tree,
  withDependency,
} from '../module-compiler-fixture.ts'

// What a test does just before Eir reads a file, and just after it writes one.
const during = vi.hoisted(() => ({
  read: undefined as ((path: string) => void) | undefined,
  written: undefined as ((path: string) => void) | undefined,
}))

vi.mock('../../src/eir/files.ts', async importOriginal => {
  const original = await importOriginal<typeof import('../../src/eir/files.ts')>()
  return {
    ...original,
    readFile(path: string) {
      during.read?.(path)
      return original.readFile(path)
    },
    compareAndSwap(path: string, expected: string, bytes: Uint8Array) {
      const done = original.compareAndSwap(path, expected, bytes)
      during.written?.(path)
      return done
    },
  }
})

const options = { catalogue, sdk }
const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
const edited = (text: string) => text.replace('"version": "0.1.0"', '"version": "0.3.0"')

// A manifest saved after the check read it and before Eir does isn't what the check judged, so
// there's no plan, the result says which file changed, and the author's save is what's left.
test.each([
  { how: 'a dry run', run: (root: string) => plan({ root }, raise, options) },
  { how: 'an apply', run: (root: string) => apply({ root }, raise, options) },
])('a manifest saved after the check refuses $how as changed', async ({ run }) => {
  const root = project({ onTestFinished })
  const manifest = join(root, 'bifrost-module.json')
  const before = readFileSync(manifest, 'utf8')
  during.read = path => {
    if (path === manifest) writeFileSync(path, edited(readFileSync(path, 'utf8')))
    during.read = undefined
  }
  onTestFinished(() => {
    during.read = undefined
  })
  const saved = tree(root)
  const result = await run(root)
  assert.equal(result.outcome, 'refused')
  assert.equal(result.refusal, 'changed')
  assert.equal(result.file, 'bifrost-module.json')
  assert.equal(readFileSync(manifest, 'utf8'), edited(before))
  const names = (lines: readonly string[]) => lines.map(line => line.split(' ')[0])
  assert.deepEqual(names(tree(root)), names(saved))
})

// A module file saved after Eir's write and before its check afterwards gives that check
// something the preview didn't have, which the result says, with what the check found.
test('aCheckAfterTheWriteThatDiffersFromThePreviewSaysSo', async () => {
  const root = project({ onTestFinished })
  during.written = () => {
    writeFileSync(join(root, 'src', 'label.ts'), 'export const label: string = 1\n')
    during.written = undefined
  }
  onTestFinished(() => {
    during.written = undefined
  })
  const result = await apply({ root }, raise, options)
  assert.equal(result.outcome, 'applied')
  assert.equal(result.previewed, false)
  assert.deepEqual(
    result.diagnostics.filter(each => each.file === 'src/label.ts').map(each => each.code),
    ['TS2322'],
  )
})

// A helper the module imports, saved after Eir's check and before its preview, as a save can land,
// is only in the preview's program, and the plan rests on what that program read. Changed before
// the apply so the module has an error, it makes the plan stale: the apply is refused and the
// manifest and every other file keep their bytes. Both previews build on their check's program.
test('aHelperOnlyThePreviewReadThatChangesMakesThePlanStale', async () => {
  const root = project({ onTestFinished }, { files: { 'src/uses.ts': "import '../lib/helper'\n" } })
  const helper = join(root, 'lib', 'helper.ts')
  mkdirSync(dirname(helper))
  const baselines = vi.spyOn(CompilerSession.prototype, 'baseline')
  const saved = { text: "export const a: string = 'ok'\n" }
  const simulate = ModuleCompiler.prototype.simulate
  vi.spyOn(ModuleCompiler.prototype, 'simulate').mockImplementation(function (
    this: ModuleCompiler,
    ...args
  ) {
    writeFileSync(helper, saved.text)
    return simulate.apply(this, args)
  })
  const planned = await plan({ root }, raise, options)
  assert.equal(planned.outcome, 'planned')
  assert.deepEqual(
    planned.diagnostics.filter(each => each.file === 'lib/helper.ts'),
    [],
  )
  rmSync(helper)
  saved.text = 'export const a: string = 123\n'
  const manifest = readFileSync(join(root, 'bifrost-module.json'))
  const others = () => tree(root).filter(line => !line.startsWith('lib'))
  const before = others()
  const result = await apply({ root }, raise, { ...options, plan: String(planned.planId) })
  assert.deepEqual([result.outcome, result.refusal], ['refused', 'stale-plan'])
  assert.deepEqual(
    result.diagnostics.filter(each => each.file === 'lib/helper.ts').map(each => each.code),
    ['TS2322'],
  )
  assert.ok(readFileSync(join(root, 'bifrost-module.json')).equals(manifest))
  assert.deepEqual(others(), before)
  // One baseline for each run's check, which its preview built on.
  assert.equal(baselines.mock.calls.length, 2)
})

// Every file's path, size and content hash, without its time, as a file put back as it was has the
// same bytes but a new time.
const contents = (root: string) =>
  tree(root).map(line =>
    line
      .split(' ')
      .filter((_, at) => at !== 2)
      .join(' '),
  )

// A plan rests on the text the compiler checked of every dependency, so an installed package's
// types changed under the compiler, the moment after it read them and before the fingerprint, can't
// carry an old plan through. Here the types give the module an error when the apply's preview reads
// them, and go back to the planned text on disk straight after, and once the same happens to the
// apply's own check. Each apply is refused as stale with nothing written, every file keeping its
// bytes.
test.each(['preview', 'check'])(
  'a dependency changed under the %s makes the plan stale',
  async under => {
    const hold = changingAfterRead()
    vi.spyOn(CompilerSession, 'open').mockImplementation(hold.open)
    const { root, types } = withDependency({ onTestFinished })
    const planned = await plan({ root }, raise, options)
    assert.equal(planned.outcome, 'planned')
    const manifest = readFileSync(join(root, 'bifrost-module.json'))
    const before = contents(root)
    const [simulate, derive] = [ModuleCompiler.prototype.simulate, CompilerSession.prototype.derive]
    if (under === 'check') {
      writeFileSync(types, helperTypes.invalid)
      hold.change(types, helperTypes.valid)
    } else {
      vi.spyOn(ModuleCompiler.prototype, 'simulate').mockImplementationOnce(function (
        this: ModuleCompiler,
        ...args
      ) {
        writeFileSync(types, helperTypes.invalid)
        return simulate.apply(this, args)
      })
      vi.spyOn(CompilerSession.prototype, 'derive').mockImplementationOnce(function (
        this: CompilerSession,
        ...args
      ) {
        hold.change(types, helperTypes.valid)
        return derive.apply(this, args)
      })
    }
    const result = await apply({ root }, raise, { ...options, plan: String(planned.planId) })
    assert.equal(hold.waiting(), 0)
    assert.deepEqual([result.outcome, result.refusal], ['refused', 'stale-plan'])
    if (under === 'preview') {
      assert.ok(result.diagnostics.some(each => each.file === 'src/uses.ts'))
    }
    assert.ok(readFileSync(join(root, 'bifrost-module.json')).equals(manifest))
    assert.deepEqual(contents(root), before)
  },
)

// The same for a tsconfig: the settings the apply's preview was made with come from an inherited
// config with noUnusedLocals on, which goes back off on disk before the preview's fingerprint, so
// the preview finds an unused name the plan's didn't. The apply is refused as stale with nothing
// written.
test('aSettingChangedUnderThePreviewMakesThePlanStale', async () => {
  const root = project(
    { onTestFinished },
    { files: { 'src/unused.ts': 'const unused = 1\nexport {}\n' } },
  )
  const own = join(root, 'tsconfig.json')
  const config = JSON.parse(readFileSync(own, 'utf8'))
  const parent = join(root, 'base.json')
  const save = (noUnusedLocals: boolean) =>
    writeFileSync(
      parent,
      JSON.stringify({ extends: config.extends, compilerOptions: { noUnusedLocals } }),
    )
  save(false)
  writeFileSync(own, JSON.stringify({ ...config, extends: './base.json' }))
  const planned = await plan({ root }, raise, options)
  assert.equal(planned.outcome, 'planned')
  const manifest = readFileSync(join(root, 'bifrost-module.json'))
  const before = contents(root)
  const [simulate, derive] = [ModuleCompiler.prototype.simulate, CompilerSession.prototype.derive]
  vi.spyOn(ModuleCompiler.prototype, 'simulate').mockImplementationOnce(function (
    this: ModuleCompiler,
    ...args
  ) {
    save(true)
    return simulate.apply(this, args)
  })
  vi.spyOn(CompilerSession.prototype, 'derive').mockImplementationOnce(function (
    this: CompilerSession,
    ...args
  ) {
    save(false)
    return derive.apply(this, args)
  })
  const result = await apply({ root }, raise, { ...options, plan: String(planned.planId) })
  assert.deepEqual([result.outcome, result.refusal], ['refused', 'stale-plan'])
  assert.ok(result.diagnostics.some(each => each.code === 'TS6133'))
  assert.ok(readFileSync(join(root, 'bifrost-module.json')).equals(manifest))
  assert.deepEqual(contents(root), before)
})

// A fingerprint with a tsconfig the compiler couldn't vouch for is never planned on, so two runs
// that each have a setting changed under their preview, and so each carry the changed mark, can't
// match. Here the plan's preview has noUnusedParameters on, which finds nothing more, and the
// apply's has noUnusedLocals on, which finds an unused name, each back off before the fingerprint.
// The dry run gives no plan id, and the apply is refused too, nothing written.
test('settingsChangedUnderBothPreviewsGiveNoPlan', async () => {
  const root = project(
    { onTestFinished },
    { files: { 'src/unused.ts': 'const unused = 1\nexport {}\n' } },
  )
  const own = join(root, 'tsconfig.json')
  const config = JSON.parse(readFileSync(own, 'utf8'))
  const parent = join(root, 'base.json')
  const save = (compilerOptions: object) =>
    writeFileSync(parent, JSON.stringify({ extends: config.extends, compilerOptions }))
  save({})
  writeFileSync(own, JSON.stringify({ ...config, extends: './base.json' }))
  const manifest = readFileSync(join(root, 'bifrost-module.json'))
  const before = contents(root)
  const [simulate, derive] = [ModuleCompiler.prototype.simulate, CompilerSession.prototype.derive]
  const underThePreview = (compilerOptions: object) => {
    vi.spyOn(ModuleCompiler.prototype, 'simulate').mockImplementationOnce(function (
      this: ModuleCompiler,
      ...args
    ) {
      save(compilerOptions)
      return simulate.apply(this, args)
    })
    vi.spyOn(CompilerSession.prototype, 'derive').mockImplementationOnce(function (
      this: CompilerSession,
      ...args
    ) {
      save({})
      return derive.apply(this, args)
    })
  }
  underThePreview({ noUnusedParameters: true })
  const planned = await plan({ root }, raise, options)
  assert.deepEqual([planned.outcome, planned.refusal], ['refused', 'changed'])
  underThePreview({ noUnusedLocals: true })
  const planId = typeof planned.planId === 'string' ? { plan: planned.planId } : {}
  const result = await apply({ root }, raise, { ...options, ...planId })
  assert.equal(result.outcome, 'refused')
  assert.ok(result.diagnostics.some(each => each.code === 'TS6133'))
  assert.ok(readFileSync(join(root, 'bifrost-module.json')).equals(manifest))
  assert.deepEqual(contents(root), before)
})
