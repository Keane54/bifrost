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

const asserted = (
  line: number,
  column: number,
  how: 'non-null' | 'cast' = 'non-null',
  file = 'src/module.tsx',
): ModuleDiagnostic => ({
  code: 'BF-CAP-001',
  file,
  line,
  column,
  operation: 'slack.search',
  capability: 'slack',
  minimum: 2,
  introduced: 3,
  source: 'requires',
  manifest: 'bifrost-module.json',
  fixes: ['guard', 'raise-minimum'],
  asserted: how,
})

const search = '(query: string) => Promise<unknown>'

// The same BF-CAP-001 TypeScript's own error gives, with no assertion behind it.
function unasserted(line: number, column: number): ModuleDiagnostic {
  const { asserted: _, ...plain } = asserted(line, column) as ModuleDiagnostic & {
    asserted?: string
  }
  return plain as ModuleDiagnostic
}

const cases: {
  how: string
  body: string[]
  found: ModuleDiagnostic[]
  files?: Record<string, string>
}[] = [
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
  {
    how: 'on a call a guard has already narrowed',
    body: ['  if (bifrost.slack.search) {', '    return bifrost.slack.search!(query)', '  }'],
    found: [],
  },
  {
    how: 'as a cast to the call type',
    body: [`  return (bifrost.slack.search as ${search})(query)`],
    found: [asserted(4, 25, 'cast')],
  },
  {
    how: 'as an angle-bracket cast in a .ts file',
    body: ['  return query'],
    files: {
      'src/cast.ts': [
        "import { bifrost } from '@bifrost-modules/module-framework'",
        '',
        'export function find(query: string) {',
        `  return (<${search}>bifrost.slack.search)(query)`,
        '}',
        '',
      ].join('\n'),
    },
    found: [asserted(4, 62, 'cast', 'src/cast.ts')],
  },
  {
    how: 'as a cast on a call a guard has narrowed',
    body: [
      '  if (bifrost.slack.search) {',
      `    return (bifrost.slack.search as ${search})(query)`,
      '  }',
    ],
    found: [],
  },
  {
    how: 'as a cast to unknown',
    body: ['  const kept = bifrost.slack.search as unknown', '  return kept'],
    found: [],
  },
  {
    how: 'as a cast that keeps undefined, which leaves the call unguarded',
    body: [`  return (bifrost.slack.search as (${search}) | undefined)(query)`],
    found: [unasserted(4, 25)],
  },
]

test.each(cases)('an assertion $how', async ({ body, found, files = {} }) => {
  const root = project(
    { onTestFinished },
    { files: { 'src/module.tsx': module(...body), ...files } },
  )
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

// An assertion on an optional member of the client that isn't a call, such as a field of an
// answer type the catalogue writes out, isn't a capability call, so it gives nothing, rather than
// an error with no message.
test('anAssertionOnAnOptionalMemberThatIsntACallGivesNothing', async () => {
  const history = catalogue.operations.find(each => each.name === 'slack.history')
  assert.ok(history !== undefined)
  const operations = catalogue.operations.map(each =>
    each === history ? { ...each, type: '(channel: string) => Promise<{ next?: string }>' } : each,
  )
  const code = module(
    "  const page = await bifrost.slack.history('C1')",
    '  return page.next!.length + query.length',
  )
  const root = project({ onTestFinished }, { files: { 'src/module.tsx': code } })
  const compiler = new ModuleCompiler({ catalogue: { ...catalogue, operations }, sdk })
  onTestFinished(() => compiler.close())
  assert.deepEqual((await compiler.check({ root })).diagnostics, [])
})
