// What bifrost-module fix says for each way Eir refuses: what happened, that nothing was written
// and the one thing to do next, which each test then does, to show it gets the author past the
// refusal. The table of tests is held to the Refusal type, so a new refusal can't come without its
// line or without a test of what the line says to do. Each case is the compiler fixture's project,
// which requires Slack 2 and calls search, from Slack 3. Vitest runs this file as it is: pnpm exec
// vitest run framework/test/eir/refusals.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  copyFileSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join, relative } from 'node:path'

import { describe, onTestFinished, test, vi } from 'vitest'

import { inView } from '../../src/build/check.ts'
import type { CheckRead, Refusal, Request, Result } from '../../src/eir/index.ts'
import { apply, plan } from '../../src/eir/index.ts'
import { refusalLine } from '../../src/eir/refusal-lines.ts'
import { catalogue, project, sdk, tree } from '../module-compiler-fixture.ts'

// What a test does just before Eir's write compares the file.
const during = vi.hoisted(() => ({ write: undefined as ((path: string) => void) | undefined }))

vi.mock('../../src/eir/files.ts', async importOriginal => {
  const original = await importOriginal<typeof import('../../src/eir/files.ts')>()
  return {
    ...original,
    compareAndSwap(path: string, expected: string, bytes: Uint8Array) {
      during.write?.(path)
      during.write = undefined
      return original.compareAndSwap(path, expected, bytes)
    },
  }
})

const t = { onTestFinished }
const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
const migrate = { remedy: 'extend-module-config' } as const
const again = 'pnpm exec bifrost-module fix --require slack@3 --dry-run --json'

// Eir as the command asks it, with what of each check can show judged the way a build judges it.
const judged = (root: string) => ({
  catalogue,
  sdk,
  shown: (read: CheckRead) => {
    const { diagnostics, refusals } = inView(root, read)
    return { diagnostics, findings: refusals }
  },
})

function planIdOf(result: Result): string {
  assert.ok(result.outcome === 'planned', JSON.stringify(result))
  return result.planId
}

// The line for a run that has to be refused, having written nothing.
async function lineFor(root: string, refusal: Refusal, run: () => Promise<Result>) {
  const before = tree(dirname(root))
  const result = await run()
  assert.ok(result.outcome === 'refused', JSON.stringify(result))
  assert.equal(result.refusal, refusal)
  assert.deepEqual(tree(dirname(root)), before)
  return refusalLine(result)
}

const save = (path: string) =>
  writeFileSync(path, readFileSync(path, 'utf8').replace('"0.1.0"', '"0.3.0"'))

// The fixture's project, declaring what it installs, with any more it's given.
function declared(files: Readonly<Record<string, string>> = {}, more: readonly string[] = []) {
  const names = ['@bifrost-modules/module-framework', 'react', ...more]
  const dependencies = Object.fromEntries(names.map(name => [name, '0.0.0']))
  const manifest = { name: 'fixture-module', private: true, type: 'module', dependencies }
  return { ...files, 'package.json': JSON.stringify(manifest) }
}

interface Case {
  readonly how: string
  readonly run: () => Promise<void>
}

const cases: Readonly<Record<Refusal, readonly Case[]>> = {
  'stale-plan': [
    {
      how: 'a plan from before an edit',
      async run() {
        const root = project(t)
        const options = { catalogue, sdk }
        const old = planIdOf(await plan({ root }, raise, options))
        save(join(root, 'bifrost-module.json'))
        const line = await lineFor(root, 'stale-plan', () =>
          apply({ root }, raise, { ...options, plan: old }),
        )
        assert.equal(
          line,
          'This plan is out of date, as something it rests on has changed. Nothing was written. ' +
            `Run ${again} for a new one.`,
        )
        const fresh = planIdOf(await plan({ root }, raise, options))
        assert.equal((await apply({ root }, raise, { ...options, plan: fresh })).outcome, 'applied')
      },
    },
  ],
  changed: [
    {
      how: 'a manifest saved during an apply',
      async run() {
        const root = project(t)
        during.write = save
        const result = await apply({ root }, raise, { catalogue, sdk })
        assert.ok(result.outcome === 'refused' && result.refusal === 'changed')
        assert.equal(
          refusalLine(result),
          'bifrost-module.json changed while fix ran. Nothing was written. Run the command again.',
        )
        assert.equal((await apply({ root }, raise, { catalogue, sdk })).outcome, 'applied')
        const saved = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
        assert.deepEqual([saved.version, saved.requires], ['0.3.0', { slack: 3 }])
      },
    },
    {
      // The same command would only find its plan stale.
      how: 'a manifest saved during an apply of a plan',
      async run() {
        const root = project(t)
        const options = { catalogue, sdk }
        const old = planIdOf(await plan({ root }, raise, options))
        during.write = save
        const result = await apply({ root }, raise, { ...options, plan: old })
        assert.ok(result.outcome === 'refused' && result.refusal === 'changed')
        assert.equal(
          refusalLine(result),
          'bifrost-module.json changed while fix ran. Nothing was written. ' +
            `Run ${again} for a new plan.`,
        )
        const fresh = planIdOf(await plan({ root }, raise, options))
        assert.equal((await apply({ root }, raise, { ...options, plan: fresh })).outcome, 'applied')
      },
    },
  ],
  unsupported: [
    {
      how: 'a revision above the newest',
      async run() {
        const root = project(t)
        const four = { ...raise, revision: 4 }
        const line = await lineFor(root, 'unsupported', () =>
          apply({ root }, four, { catalogue, sdk }),
        )
        assert.equal(
          line,
          "This framework doesn't have slack@4, as it stops at slack@3. Nothing was written. " +
            'Update the framework if a newer one has it.',
        )
        const [slack] = catalogue.capabilities
        const newer = { ...catalogue, capabilities: [{ ...slack, latest: 4 }] }
        assert.equal((await apply({ root }, four, { catalogue: newer, sdk })).outcome, 'applied')
      },
    },
    {
      how: "a capability this framework doesn't know",
      async run() {
        const root = project(t)
        const line = await lineFor(root, 'unsupported', () =>
          apply({ root }, { ...raise, capability: 'slakc' }, { catalogue, sdk }),
        )
        assert.equal(
          line,
          "This framework doesn't know a capability called slakc. Nothing was written. " +
            'Ask for one of those BF-CAP-002 lists.',
        )
        assert.equal((await apply({ root }, raise, { catalogue, sdk })).outcome, 'applied')
      },
    },
  ],
  unresolved: [
    {
      how: "a module config that isn't installed",
      async run() {
        const tsconfig = JSON.stringify({ include: ['src'] })
        const root = project(t, { files: { 'tsconfig.json': tsconfig } })
        const options = { catalogue, sdk: { ...sdk, specifier: '@bifrost-modules/not-installed' } }
        const line = await lineFor(root, 'unresolved', () => apply({ root }, migrate, options))
        assert.equal(
          line,
          "tsconfig.json still wouldn't use the framework's module settings after this change. " +
            'Nothing was written. Make sure ' +
            '@bifrost-modules/not-installed/tsconfig.module.json is installed, then try again.',
        )
        const modules = join(root, 'node_modules')
        symlinkSync(join(dirname(root), 'store', 'sdk'), join(modules, options.sdk.specifier))
        assert.equal((await apply({ root }, migrate, options)).outcome, 'applied')
      },
    },
  ],
  'outside-module': [
    ...['../shared/bifrost-module.json', 'node_modules/shared/bifrost-module.json'].map(target => ({
      how: `a manifest that links to ${target}`,
      async run() {
        const root = project(t)
        const [manifest, shared] = [join(root, 'bifrost-module.json'), join(root, target)]
        mkdirSync(dirname(shared), { recursive: true })
        renameSync(manifest, shared)
        symlinkSync(relative(root, shared), manifest)
        const line = await lineFor(root, 'outside-module', () =>
          apply({ root }, raise, { catalogue, sdk }),
        )
        assert.equal(
          line,
          `${target} isn't the module's own file, so fix won't change it. Nothing was written. ` +
            'Put a copy of it in place of the link, then run the command again.',
        )
        const before = readFileSync(shared, 'utf8')
        rmSync(manifest)
        copyFileSync(shared, manifest)
        assert.equal((await apply({ root }, raise, { catalogue, sdk })).outcome, 'applied')
        assert.equal(readFileSync(shared, 'utf8'), before)
      },
    })),
    {
      how: 'a tsconfig beside the module',
      async run() {
        const root = project(t)
        const shared = join(dirname(root), 'shared')
        mkdirSync(shared)
        const settings = { compilerOptions: { target: 'es2022' }, include: ['../module/src'] }
        writeFileSync(join(shared, 'tsconfig.json'), JSON.stringify(settings))
        const module = { root, tsconfig: '../shared/tsconfig.json' }
        const line = await lineFor(root, 'outside-module', () =>
          apply(module, migrate, { catalogue, sdk }),
        )
        assert.equal(
          line,
          "../shared/tsconfig.json isn't the module's own file, so fix won't change it. " +
            `Nothing was written. Set "extends": "${sdk.specifier}/tsconfig.module.json" in it ` +
            'yourself and take out target.',
        )
        symlinkSync(join(root, 'node_modules'), join(dirname(root), 'node_modules'))
        const changed = { extends: `${sdk.specifier}/tsconfig.module.json`, ...settings }
        writeFileSync(
          join(shared, 'tsconfig.json'),
          JSON.stringify({ ...changed, compilerOptions: {} }),
        )
        assert.equal((await plan(module, migrate, { catalogue, sdk })).outcome, 'unchanged')
      },
    },
  ],
  'outside-dependencies': [
    {
      how: 'a file beside the module',
      async run() {
        const reference = '/// <reference path="../../outside.d.ts" />\nexport {}\n'
        const root = project(t, { files: declared({ 'src/outside.ts': reference }) })
        const outside = join(dirname(root), 'outside.d.ts')
        writeFileSync(outside, 'declare const outside: NoSuchType\n')
        const line = await lineFor(root, 'outside-dependencies', () =>
          apply({ root }, raise, judged(root)),
        )
        assert.equal(
          line,
          'The check read ../outside.d.ts, outside the module and its declared dependencies, ' +
            "so fix can't vouch for this change. Nothing was written. " +
            'Move ../outside.d.ts into the module or take out what reads it, then run the ' +
            'command again.',
        )
        const without = project(t, { files: declared() })
        writeFileSync(join(dirname(without), 'outside.d.ts'), readFileSync(outside))
        assert.equal((await apply({ root: without }, raise, judged(without))).outcome, 'applied')
        renameSync(outside, join(root, 'src', 'outside.d.ts'))
        writeFileSync(join(root, 'src', 'outside.ts'), reference.replace('../../', './'))
        assert.equal((await apply({ root }, raise, judged(root))).outcome, 'applied')
      },
    },
    {
      how: "a package the module doesn't declare",
      async run() {
        const files = {
          'node_modules/@some/stray/package.json': JSON.stringify({
            name: '@some/stray',
            version: '0.0.0',
            types: 'index.d.ts',
          }),
          'node_modules/@some/stray/index.d.ts': 'export declare const stray: NoSuchType\n',
          'src/stray.ts': "export type { stray } from '@some/stray'\nexport const n: string = 1\n",
        }
        const root = project(t, { files: declared(files) })
        const line = await lineFor(root, 'outside-dependencies', () =>
          apply({ root }, raise, judged(root)),
        )
        assert.equal(
          line,
          'The check read node_modules/@some/stray/index.d.ts, outside the module and its ' +
            "declared dependencies, so fix can't vouch for this change. Nothing was written. " +
            'Add @some/stray to package.json, then run the command again.',
        )
        const { 'package.json': manifest } = declared({}, ['@some/stray'])
        writeFileSync(join(root, 'package.json'), manifest)
        assert.equal((await apply({ root }, raise, judged(root))).outcome, 'applied')
      },
    },
  ],
}

for (const [refusal, each] of Object.entries(cases)) {
  describe(refusal, () => {
    test.each(each)('$how is told what to do, and it works', ({ run }) => run())
  })
}

// A refusal that has no command to run again, as only raising a minimum has one, still says what to
// do.
test('aPlanWithNoCommandSaysToAskForAnother', () => {
  const result = {
    outcome: 'refused',
    refusal: 'stale-plan',
    request: migrate satisfies Request,
    diagnostics: [],
    hints: [],
  } as const
  assert.equal(
    refusalLine(result),
    'This plan is out of date, as something it rests on has changed. Nothing was written. ' +
      'Ask for a new one.',
  )
})
