// The module compiler draws one line around the module's own code for BF-CAP-001, the directive
// check and BF-CAP-004: everything outside node_modules, in the module's folder or not, so
// workspace source the module imports from beside its folder is checked as its own, a directive
// there can't hide an unguarded call, and a project the tsconfig references there isn't a clean
// result TypeScript never checked. Each case puts a file in a shared folder beside the compiler
// fixture's project, which reaches the same SDK through a node_modules of the workspace's own.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/module-boundary.test.ts,
// from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'

const search = (directive: string) =>
  [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    'export async function shared(query: string) {',
    ...(directive === '' ? [] : [`  ${directive}`]),
    '  return bifrost.slack.search(query)',
    '}',
    '',
  ].join('\n')

// The fixture's project with a shared folder beside it, which the module's entry imports, and a
// node_modules above both that links the same SDK, as a workspace's does.
function workspace(sharedFiles: Record<string, string>, tsconfig?: object): string {
  const root = project({ onTestFinished })
  const outer = join(root, '..')
  mkdirSync(join(outer, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(join(outer, 'store', 'sdk'), join(outer, 'node_modules', sdk.specifier))
  for (const [name, text] of Object.entries(sharedFiles)) {
    mkdirSync(join(outer, 'shared', name, '..'), { recursive: true })
    writeFileSync(join(outer, 'shared', name), text)
  }
  const entry = join(root, 'src', 'module.tsx')
  writeFileSync(
    entry,
    `import { shared } from '../../shared/search'\n${readFileSync(entry, 'utf8')}`,
  )
  if (tsconfig !== undefined) {
    const own = JSON.parse(readFileSync(join(root, 'tsconfig.json'), 'utf8'))
    writeFileSync(join(root, 'tsconfig.json'), JSON.stringify({ ...own, ...tsconfig }))
  }
  return root
}

const outside = (diagnostics: readonly ModuleDiagnostic[]) =>
  diagnostics.filter(each => each.file?.startsWith('../shared/') === true)

const call = (suppressedBy?: 'ts-ignore' | 'ts-expect-error'): ModuleDiagnostic => ({
  code: 'BF-CAP-001',
  file: '../shared/search.ts',
  line: suppressedBy === undefined ? 4 : 5,
  column: 24,
  operation: 'slack.search',
  capability: 'slack',
  minimum: 2,
  introduced: 3,
  source: 'requires',
  manifest: 'bifrost-module.json',
  call: 'bifrost.slack.search',
  fixes: ['guard', 'raise-minimum'],
  ...(suppressedBy === undefined ? {} : { suppressedBy }),
})

const unchecked = (reason: 'ts-nocheck' | 'references', project?: string): ModuleDiagnostic => ({
  code: 'BF-CAP-004',
  file: '../shared/search.ts',
  line: null,
  column: null,
  reason,
  ...(project === undefined ? {} : { project }),
  tsconfig: 'tsconfig.json',
})

const sharedProject = {
  'tsconfig.json': JSON.stringify({
    compilerOptions: {
      composite: true,
      strict: true,
      module: 'preserve',
      moduleResolution: 'bundler',
    },
    files: ['search.ts'],
  }),
}

const cases: {
  what: string
  files: Record<string, string>
  tsconfig?: object
  found: ModuleDiagnostic[]
}[] = [
  {
    what: 'an unguarded call',
    files: { 'search.ts': search('') },
    found: [call()],
  },
  {
    what: 'an unguarded call under // @ts-ignore',
    files: { 'search.ts': search('// @ts-ignore') },
    found: [call('ts-ignore')],
  },
  {
    what: 'an unguarded call under // @ts-expect-error',
    files: { 'search.ts': search('// @ts-expect-error') },
    found: [call('ts-expect-error')],
  },
  {
    what: 'a file with // @ts-nocheck',
    files: { 'search.ts': `// @ts-nocheck\n${search('')}` },
    found: [unchecked('ts-nocheck')],
  },
  {
    what: 'a file a referenced project holds',
    files: { 'search.ts': search(''), ...sharedProject },
    tsconfig: { references: [{ path: '../shared' }] },
    found: [unchecked('references', '../shared/tsconfig.json')],
  },
]

test.each(cases)(
  "workspace source beside the module with $what is the module's own",
  async ({ files, tsconfig, found }) => {
    const compiler = new ModuleCompiler({ catalogue, sdk })
    onTestFinished(() => compiler.close())
    const { diagnostics } = await compiler.check({ root: workspace(files, tsconfig) })
    assert.deepEqual(outside(diagnostics), found)
  },
)

// The line for trusting a declaration stays at the module's folder: a shared .d.ts beside the
// module that declares Node's process for another app is still extra declarations, BF-CAP-005,
// and the module's use of process is still BF-CAP-006, even though code there is the module's own
// for every check that looks for problems.
test('aWorkspaceDeclarationOfANodeGlobalIsStillExtra', async () => {
  const globals = 'declare var process: { env: Record<string, string | undefined> }\n'
  const root = workspace(
    { 'search.ts': search(''), 'globals.d.ts': globals },
    { include: ['src', '../shared/globals.d.ts'] },
  )
  writeFileSync(join(root, 'src', 'env.ts'), 'export const home = process.env.HOME\n')
  const compiler = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => compiler.close())
  const { diagnostics } = await compiler.check({ root })
  const runtime = diagnostics.flatMap(each =>
    each.code === 'BF-CAP-005'
      ? [[each.code, each.file, each.names]]
      : each.code === 'BF-CAP-006'
        ? [[each.code, each.file, each.api]]
        : [],
  )
  assert.deepEqual(runtime, [
    ['BF-CAP-005', '../shared/globals.d.ts', ['process']],
    ['BF-CAP-006', 'src/env.ts', 'process'],
  ])
})
