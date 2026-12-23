// Uses of an API the module runtime lacks that TypeScript refuses in a way that would mislead an
// author come back as BF-CAP-006 for the names module-runtime.ts's table has, and only those:
// TypeScript's "only refers to a type" where React's real types declare an empty interface of the
// name, and its advice to widen lib when it's about the object of a property the table names, as
// for Atomics.waitAsync. Anything the table doesn't name keeps TypeScript's own error. Then a
// compiler that fails to close still reports why the check failed. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/runtime-names.test.ts, from modules/.
import assert from 'node:assert/strict'

import { onTestFinished, test, vi } from 'vitest'

import { CompilerSession } from '../src/build/compiler/adapter.ts'
import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler, ModuleCompilerError } from '../src/build/compiler/index.ts'
import { catalogue, project, sdk, withRealReact } from './module-compiler-fixture.ts'

async function check(code: string): Promise<readonly ModuleDiagnostic[]> {
  const root = project({ onTestFinished }, { files: { 'src/uses.ts': code } })
  withRealReact(root)
  const compiler = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => compiler.close())
  const { diagnostics } = await compiler.check({ root })
  return diagnostics.filter(each => each.file === 'src/uses.ts')
}

const cantUse = (api: string, typescript: string): ModuleDiagnostic => ({
  code: 'BF-CAP-006',
  category: 'error',
  file: 'src/uses.ts',
  line: 1,
  column: 21,
  message: `Bifrost modules can't use ${api}.`,
  api,
  typescript,
})

test.each([{ name: 'Blob' }, { name: 'FormData' }, { name: 'EventTarget' }, { name: 'Event' }])(
  '$name, which React only declares as a type, is BF-CAP-006',
  async ({ name }) => {
    assert.deepEqual(await check(`export const used = ${name}\n`), [cantUse(name, 'TS2693')])
  },
)

test('atomicsWaitAsyncIsBfCap006ThoughTypeScriptsAdviceIsAboutAtomics', async () => {
  const found = await check('export const used = Atomics.waitAsync\n')
  assert.deepEqual(found, [cantUse('Atomics.waitAsync', 'TS2583')])
})

// Atomics.load isn't in the table, so TypeScript's own error stays, as nothing says a module lacks
// it.
test('aPropertyTheTableDoesntNameKeepsTypeScriptsError', async () => {
  const found = await check('export const used = Atomics.load\n')
  assert.deepEqual(
    found.map(each => each.code),
    ['TS2583'],
  )
})

// B12's Minor 4: when the compiler has died, closing it can fail as well, and the reason the
// check failed is what comes back, not the failure to close.
test('aFailingCloseLeavesTheReasonTheCheckFailed', async () => {
  const root = project(
    { onTestFinished },
    { files: { 'tsconfig.json': JSON.stringify({ files: [], references: [{ path: './lib' }] }) } },
  )
  // The compiler's process still goes, so the test leaves nothing running.
  const closing = CompilerSession.prototype.close
  const close = vi.spyOn(CompilerSession.prototype, 'close').mockImplementation(function (
    this: CompilerSession,
  ) {
    closing.call(this)
    throw new Error('The compiler had already gone.')
  })
  const compiler = new ModuleCompiler({ catalogue, sdk })
  await assert.rejects(
    compiler.check({ root }),
    new ModuleCompilerError(
      'No project in tsconfig.json includes src/module.tsx. ' +
        'Add it to the include of the project that builds it.',
    ),
  )
  assert.ok(close.mock.calls.length > 0)
  close.mockRestore()
  compiler.close()
})

// A type of the module's own that happens to share a runtime global's name is the module's to
// explain, so using it as a value keeps TypeScript's "only refers to a type".
test('aModulesOwnTypeNamedLikeARuntimeGlobalKeepsTypeScriptsError', async () => {
  const found = await check(
    'interface Event {\n  readonly kind: string\n}\nexport const used = Event\n',
  )
  assert.deepEqual(
    found.map(each => each.code),
    ['TS2693'],
  )
})
