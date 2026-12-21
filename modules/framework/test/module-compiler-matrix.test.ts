// BF-CAP-001 across minimums: one module calls every operation in the compiler fixture's catalogue
// unguarded, and the compiler checks it at each Slack minimum from the baseline to the newest
// revision, so each operation at each minimum is a test of its own. What a case expects comes from
// the table of when each operation came, written here rather than read from the catalogue the
// compiler reads, so a catalogue and a compiler that agreed on a wrong revision would still fail,
// and the table is held to the fixture so it can't fall behind it. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/module-compiler-matrix.test.ts, from modules/.
import assert from 'node:assert/strict'

import { afterAll, beforeAll, test } from 'vitest'

import type { Diagnostics, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogue, edit, project, sdk } from './module-compiler-fixture.ts'

// When each of the fixture's operations came, by the Slack revision that brought it.
const introduced: Record<string, number> = {
  'slack.channels': 1,
  'slack.history': 1,
  'slack.thread': 2,
  'slack.search': 3,
}

// The module, with each operation called unguarded on a line of its own.
const calls: Record<string, string> = {
  'slack.channels': 'bifrost.slack.channels()',
  'slack.history': "bifrost.slack.history('C0123ABCD')",
  'slack.thread': "bifrost.slack.thread('C0123ABCD', '1765101600.000100')",
  'slack.search': "bifrost.slack.search('plans')",
}
const lines = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export const made = [',
  ...Object.values(calls).map(each => `  ${each},`),
  ']',
  '',
]
const source = lines.join('\n')

// Where a BF-CAP-001 for the operation points: its line, and the column its member's name starts
// at, counted from 1, worked out from the module's text.
function placeOf(operation: string): { line: number; column: number } {
  const call = calls[operation] ?? ''
  const index = lines.findIndex(line => line.includes(call))
  const member = operation.slice('slack.'.length)
  return { line: index + 1, column: (lines[index] ?? '').indexOf(`.${member}(`) + 2 }
}

const minimums = Array.from({ length: catalogue.capabilities[0]?.latest ?? 0 }, (_, at) => at + 1)

const cleanups: (() => void)[] = []
const checked = new Map<number, Diagnostics>()
let compiler: ModuleCompiler | undefined

beforeAll(async () => {
  const root = project(
    { onTestFinished: cleanup => cleanups.push(cleanup) },
    { files: { 'src/module.tsx': source } },
  )
  compiler = new ModuleCompiler({ catalogue, sdk })
  for (const minimum of minimums) {
    edit(root, { slack: minimum })
    checked.set(minimum, await compiler.check({ root }))
  }
}, 60_000)

afterAll(() => {
  compiler?.close()
  for (const cleanup of cleanups.reverse()) cleanup()
})

test('theTableHasEveryOperationTheFixtureHasAtItsRevision', () => {
  const fixture = Object.fromEntries(catalogue.operations.map(each => [each.name, each.introduced]))
  assert.deepEqual(fixture, introduced)
  assert.deepEqual(minimums, [1, 2, 3])
})

// Each check gives BF-CAP-001s and nothing else, so no case passes because the module stopped
// compiling, and each check is at the minimum it was asked for.
test('eachCheckIsAtItsMinimumAndFindsOnlyCapabilityProblems', () => {
  for (const minimum of minimums) {
    const result = checked.get(minimum)
    assert.deepEqual(result?.minimums, { slack: minimum })
    const other = result?.diagnostics.filter(each => each.code !== 'BF-CAP-001')
    assert.deepEqual(other, [], `Slack ${minimum}`)
  }
})

const cases = Object.entries(introduced).flatMap(([operation, since]) =>
  minimums.map(minimum => ({ operation, since, minimum, past: since > minimum })),
)

test.each(cases)(
  '$operation from Slack $since, at a Slack $minimum minimum',
  ({ operation, since, minimum, past }) => {
    // Every diagnostic on the operation's line, so one of another kind there fails the case too.
    const { line } = placeOf(operation)
    const found = checked
      .get(minimum)
      ?.diagnostics.filter(each => each.file === 'src/module.tsx' && each.line === line)
    // A tie with the baseline goes to the baseline, so only a minimum above it comes from requires.
    const expected: ModuleDiagnostic = {
      code: 'BF-CAP-001',
      file: 'src/module.tsx',
      ...placeOf(operation),
      operation,
      capability: 'slack',
      minimum,
      introduced: since,
      source: minimum === 1 ? 'baseline' : 'requires',
      manifest: 'bifrost-module.json',
      call: `bifrost.${operation}`,
      fixes: ['guard', 'raise-minimum'],
    }
    assert.deepEqual(found, past ? [expected] : [])
  },
)
