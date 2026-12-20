// A non-null assertion (!) on an SDK call the manifest doesn't guarantee tells TypeScript the call
// is there, so TypeScript says nothing, though the call still fails on an older host. The module
// compiler flags it as BF-CAP-001 itself, marked as asserted, so the capability check doesn't rest
// on a linter refusing the !. A ! on a call the minimum guarantees is left alone. Each case is the
// compiler fixture's project, which requires Slack 2, where search arrives in Slack 3. Vitest runs
// this file as it is: pnpm exec vitest run framework/test/asserted-calls.test.ts, from modules/.
import assert from 'node:assert/strict'

import { onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'

const module = (...body: string[]) =>
  [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    'export async function find(query: string) {',
    ...body,
    '}',
    '',
  ].join('\n')

const asserted = (line: number, column: number): ModuleDiagnostic => ({
  code: 'BF-CAP-001',
  file: 'src/module.tsx',
  line,
  column,
  operation: 'slack.search',
  capability: 'slack',
  minimum: 2,
  introduced: 3,
  source: 'requires',
  manifest: 'bifrost-module.json',
  fixes: ['guard', 'raise-minimum'],
  asserted: 'non-null',
})

const cases: { how: string; body: string[]; found: ModuleDiagnostic[] }[] = [
  {
    how: 'on the call',
    body: ['  return bifrost.slack.search!(query)'],
    found: [asserted(4, 24)],
  },
  {
    how: 'on the call in parentheses',
    body: ['  return (bifrost.slack.search)!(query)'],
    found: [asserted(4, 25)],
  },
  {
    how: 'on the call by its name in brackets',
    body: ["  return bifrost.slack['search']!(query)"],
    found: [asserted(4, 24)],
  },
  {
    how: 'on a const that holds the call',
    body: ['  const search = bifrost.slack.search', '  return search!(query)'],
    found: [asserted(5, 10)],
  },
  {
    how: 'on a destructured const',
    body: ['  const { search } = bifrost.slack', '  return search!(query)'],
    found: [asserted(5, 10)],
  },
  {
    how: 'on a call the minimum guarantees',
    body: ['  return bifrost.slack.history!(query)'],
    found: [],
  },
]

test.each(cases)('a non-null assertion $how', async ({ body, found }) => {
  const root = project({ onTestFinished }, { files: { 'src/module.tsx': module(...body) } })
  const compiler = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => compiler.close())
  const { diagnostics } = await compiler.check({ root })
  assert.deepEqual(diagnostics, found)
})

// With Slack 3 required, search is guaranteed, so its ! asserts nothing the host can lack.
test('aNonNullAssertionOnACallTheManifestNowGuaranteesIsFine', async () => {
  const files = { 'src/module.tsx': module('  return bifrost.slack.search!(query)') }
  const root = project({ onTestFinished }, { files, slack: 3 })
  const compiler = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => compiler.close())
  assert.deepEqual((await compiler.check({ root })).diagnostics, [])
})
