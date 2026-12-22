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
  call: 'bifrost.slack.search',
  fixes: ['guard', 'raise-minimum'],
  asserted: how,
})

const search = '(query: string) => Promise<unknown>'

// A file of its own with one line of the body of find, as TypeScript, where an angle-bracket cast
// can go, or as checked JavaScript.
const inTs = (line: string) =>
  [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    'export function find(query: string) {',
    line,
    '}',
    '',
  ].join('\n')
const inJs = (line: string) =>
  [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    '/** @param {string} query */',
    'export function find(query) {',
    line,
    '}',
    '',
  ]
    .join('\n')
    .replace(/^/, '// @ts-check\n')

// A file that keeps the call in an exported const as any, for another file to use or not.
const heldModule = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export const held = bifrost.slack.search as any',
  '',
].join('\n')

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
  {
    how: 'as a cast to any that is called',
    body: ['  return (bifrost.slack.search as any)(query)'],
    found: [asserted(4, 25, 'cast')],
  },
  {
    how: 'as an angle-bracket cast to any that is called',
    body: ['  return query'],
    files: { 'src/cast.ts': inTs('  return (<any>bifrost.slack.search)(query)') },
    found: [asserted(4, 30, 'cast', 'src/cast.ts')],
  },
  {
    how: 'as a cast through unknown to the call type',
    body: [`  return (bifrost.slack.search as unknown as ${search})(query)`],
    found: [asserted(4, 25, 'cast')],
  },
  {
    how: 'as an angle-bracket cast through unknown',
    body: ['  return query'],
    files: {
      'src/cast.ts': inTs(`  return (<${search}><unknown>bifrost.slack.search)(query)`),
    },
    found: [asserted(4, 71, 'cast', 'src/cast.ts')],
  },
  {
    how: 'as a ! over a cast that keeps undefined',
    body: [`  return (bifrost.slack.search as (${search}) | undefined)!(query)`],
    found: [asserted(4, 25)],
  },
  {
    how: 'as a cast to any held by a const and called later',
    body: ['  const held = bifrost.slack.search as any', '  return held(query)'],
    found: [asserted(4, 30, 'cast')],
  },
  {
    how: 'as a cast over a const that holds the call as unknown',
    body: ['  const kept = bifrost.slack.search as unknown', `  return (kept as ${search})(query)`],
    found: [asserted(5, 11, 'cast')],
  },
  {
    how: 'as a cast to any passed on as it is',
    body: [
      '  const keep = (value: unknown) => value',
      '  return keep(bifrost.slack.search as any) === query',
    ],
    found: [],
  },
  // The rest of a cast's ways round are one step from the call, and the guide says these get past.
  {
    how: 'as a cast of the whole group, which gets past',
    body: ['  return (bifrost.slack as any).search(query)'],
    found: [],
  },
  {
    how: 'on a call copied into an object, which gets past',
    body: ['  const held = { search: bifrost.slack.search }', '  return held.search!(query)'],
    found: [],
  },
  {
    how: 'as a JSDoc cast to any in checked JavaScript',
    body: ['  return query'],
    files: { 'src/cast.js': inJs('  return /** @type {any} */ (bifrost.slack.search)(query)') },
    found: [asserted(6, 44, 'cast', 'src/cast.js')],
  },
  {
    how: 'as a JSDoc cast to Function in checked JavaScript with nothing else to give it away',
    body: ['  return query'],
    files: {
      'src/cast.js': inJs('  return /** @type {Function} */ (bifrost.slack.search)(query)'),
    },
    found: [asserted(6, 49, 'cast', 'src/cast.js')],
  },
  // Optional chaining after an assertion still checks for undefined when the module runs, so the
  // assertion hides nothing an older host could trip on.
  {
    how: 'as a cast to any before an optional call',
    body: ['  return (bifrost.slack.search as any)?.(query)'],
    found: [],
  },
  {
    how: 'as a cast to the call type before an optional call',
    body: [`  return (bifrost.slack.search as ${search})?.(query)`],
    found: [],
  },
  {
    how: 'as a cast to any before an optional property read',
    body: ['  return (bifrost.slack.search as any)?.length'],
    found: [],
  },
  {
    how: 'as a cast to any over one that keeps undefined, before an optional call',
    body: [`  return ((bifrost.slack.search as (${search}) | undefined) as any)?.(query)`],
    found: [],
  },
  {
    how: 'as a ! before an optional call',
    body: ['  return bifrost.slack.search!?.(query)'],
    found: [],
  },
  {
    how: 'as a cast to any held by a const and called through optional chaining',
    body: ['  const held = bifrost.slack.search as any', '  return held?.(query)'],
    found: [],
  },
  // A const of a cast to any only hides the undefined where the const is called or read from,
  // like the cast itself, wherever that is.
  {
    how: 'as a cast to any held by a const that is only passed on',
    body: ['  const held = bifrost.slack.search as any', '  return [held, query]'],
    found: [],
  },
  {
    how: 'as a cast to any held by an exported const that is never called',
    body: ['  return query'],
    files: { 'src/held.ts': heldModule },
    found: [],
  },
  {
    how: 'as a cast to any held by an exported const and called in another file',
    body: [],
    files: {
      'src/held.ts': heldModule,
      'src/module.tsx': [
        "import { held } from '~/held'",
        '',
        'export function find(query: string) {',
        '  return held(query)',
        '}',
        '',
      ].join('\n'),
    },
    found: [asserted(3, 35, 'cast', 'src/held.ts')],
  },
]

test.each(cases)('an assertion $how', async ({ body, found, files = {} }) => {
  const javascript = Object.keys(files).some(name => name.endsWith('.js'))
  const root = project(
    { onTestFinished },
    {
      files: { 'src/module.tsx': module(...body), ...files },
      ...(javascript ? { compilerOptions: { allowJs: true } } : {}),
    },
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
