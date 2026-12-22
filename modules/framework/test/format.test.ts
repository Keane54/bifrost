// Tests the diagnostics' formatter: the layout with each part of a place left out cleanly, what
// goes under a message, every approved text word for word, one order whatever order the findings
// came in, and the JSON with every field kept, and then what it makes of a real check. Vitest runs
// this file as it is: pnpm exec vitest run framework/test/format.test.ts, from modules/.
import assert from 'node:assert/strict'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { unmeetable } from '../src/build/compiler/requirements.ts'
import type { Finding, Report } from '../src/format.ts'
import {
  alreadyInPlace,
  buildFailed,
  fixMessage,
  formatDiff,
  formatFix,
  formatJSON,
  formatText,
  machineReport,
  moduleSize,
  typeCheckFailed,
  typeDiagnosticsHidden,
  updatedUnverified,
} from '../src/format.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'
import { see } from './temp-module.ts'

const capabilities = [{ name: 'slack', title: 'Slack' }]

const search: ModuleDiagnostic = {
  code: 'BF-CAP-001',
  file: 'src/dashboard.tsx',
  line: 42,
  column: 23,
  operation: 'slack.search',
  capability: 'slack',
  minimum: 2,
  introduced: 3,
  source: 'requires',
  manifest: 'bifrost-module.json',
  call: 'bifrost.slack.search',
  fixes: ['guard', 'raise-minimum'],
}

const typeError: ModuleDiagnostic = {
  code: 'TS2322',
  category: 'error',
  file: 'src/module.tsx',
  line: 9,
  column: 14,
  message: "Type 'string' is not assignable to type 'number'.",
}

const text = (report: Report) => formatText(report, { capabilities })

// What a finding that stops the build has in the JSON beyond its own fields, and one that doesn't.
const stops = { category: 'error', blocks: true }
const warns = { category: 'warning', blocks: false }

// The line under every BF-CAP-001, which names the call as a module makes it.
const guardSearch = 'Store bifrost.slack.search in a local constant and check it before calling it.'

// A place reads as far as the finding has it, and a part after one that's missing never shows, as
// a column without a line, or a line without a file, says nothing on its own.
const at = (place: Partial<Finding>): Finding => ({ code: 'BF-X', message: 'Why.', ...place })
const places: { what: string; finding: Finding; reads: string }[] = [
  {
    what: 'a file, a line and a column',
    finding: at({ file: 'src/a.ts', line: 3, column: 7 }),
    reads: 'src/a.ts:3:7 - BF-X: Why.',
  },
  {
    what: 'a file and a line',
    finding: at({ file: 'src/a.ts', line: 3 }),
    reads: 'src/a.ts:3 - BF-X: Why.',
  },
  {
    what: 'a file, a line and a null column',
    finding: at({ file: 'src/a.ts', line: 3, column: null }),
    reads: 'src/a.ts:3 - BF-X: Why.',
  },
  { what: 'only a file', finding: at({ file: 'src/a.ts' }), reads: 'src/a.ts - BF-X: Why.' },
  {
    what: 'a file and a column but no line',
    finding: at({ file: 'src/a.ts', line: null, column: 7 }),
    reads: 'src/a.ts - BF-X: Why.',
  },
  { what: 'no place', finding: at({}), reads: 'BF-X: Why.' },
  {
    what: 'a line and a column but no file',
    finding: at({ file: null, line: 3, column: 7 }),
    reads: 'BF-X: Why.',
  },
  {
    what: 'a file and no code',
    finding: { file: 'bifrost-module.json', message: 'Why.' },
    reads: 'bifrost-module.json - Why.',
  },
  { what: 'neither a place nor a code', finding: { message: 'Why.' }, reads: 'Why.' },
  {
    what: 'nothing in its message, as the bundler could leave one',
    finding: { code: 'ODD', file: 'src/a.ts', line: 3, column: 7, message: ' \n' },
    reads: 'src/a.ts:3:7 - ODD: No details were given.',
  },
]

test.each(places)('a finding with $what', ({ finding, reads }) => {
  assert.equal(formatText({ findings: [finding] }), reads)
})

test('anEmptyReportReadsAsNothing', () => {
  assert.equal(formatText({}), '')
})

// Remedies go under the message, two spaces in, and so do the lines after the first of a message
// that has several, as TypeScript's chained messages do, each keeping its own indentation, or
// taking two spaces when it has none, so it can't read as a diagnostic of its own.
test('remediesAndAMessagesOtherLinesGoUnderIt', () => {
  const chained: ModuleDiagnostic = {
    ...typeError,
    message: [
      "Type '{ a: string; }' is not assignable to type 'Shape'.",
      "  Types of property 'a' are incompatible.",
      "    Type 'string' is not assignable to type 'number'.",
    ].join('\n'),
  }
  assert.equal(
    text({ diagnostics: [chained] }),
    [
      "src/module.tsx:9:14 - TS2322: Type '{ a: string; }' is not assignable to type 'Shape'.",
      "  Types of property 'a' are incompatible.",
      "    Type 'string' is not assignable to type 'number'.",
    ].join('\n'),
  )
  const finding: Finding = {
    file: 'src/a.ts',
    message: 'First line.\nSecond line.',
    remedies: ['Do this.', 'Or that.'],
  }
  assert.equal(
    text({ findings: [finding] }),
    ['src/a.ts - First line.', '  Second line.', '  Do this.', '  Or that.'].join('\n'),
  )
})

// Rolldown's messages can end with a line break and carry a code frame with spaces at the ends of
// its lines, which read as nothing but stray indented lines, so the text leaves them off and keeps
// a blank line inside a message blank. The JSON keeps the message as it came.
test('aMessagesTrailingBlankLinesAndSpacesAreLeftOff', () => {
  const warning: Finding = {
    code: 'EVAL',
    file: 'src/module.tsx',
    line: 1,
    column: 16,
    message: 'Use of eval.\n   |  \n\n 1 | eval("1")   \n\n',
  }
  assert.equal(
    text({ findings: [warning] }),
    ['src/module.tsx:1:16 - EVAL: Use of eval.', '   |', '', '   1 | eval("1")'].join('\n'),
  )
  assert.deepEqual(machineReport({ findings: [warning] }).diagnostics, [{ ...warning, ...stops }])
})

// BF-CAP-002 is the compiler's own message, so its cases come from requirements.ts.
const unmet = (requires: Record<string, number>): ModuleDiagnostic[] => {
  const slack = { name: 'slack', title: 'Slack', baseline: 1, latest: 3 }
  const known = { capabilities: [slack], operations: [], permissions: [], releases: [] }
  return unmeetable(requires, known).map(
    (each): ModuleDiagnostic => ({
      code: 'BF-CAP-002',
      category: 'error',
      file: 'bifrost-module.json',
      line: null,
      column: null,
      ...each,
    }),
  )
}

const skipped = (
  file: string,
  reason: 'ts-nocheck' | 'checkJs' | 'references',
  project?: string,
): ModuleDiagnostic => ({
  code: 'BF-CAP-004',
  file,
  line: null,
  column: null,
  reason,
  ...(project === undefined ? {} : { project }),
  tsconfig: 'tsconfig.json',
})

const twelve = Array.from({ length: 12 }, (_, index) => `api${index + 1}`)

const use = (fields: object): ModuleDiagnostic => ({
  code: 'BF-CAP-006',
  category: 'error',
  file: 'src/module.tsx',
  line: 4,
  column: 1,
  message: 'Math.sumPrecise requires macOS 26.2. This module supports 26.0.',
  api: 'Math.sumPrecise',
  macOS: '26.2',
  ...fields,
})
const declared = (cause: object) => ({
  declaration: { file: 'node_modules/leaky-lib/index.d.ts', line: 3, ...cause },
})
const sumPrecise =
  'src/module.tsx:4:1 - BF-CAP-006: Math.sumPrecise requires macOS 26.2. This module supports 26.0.'

// Each text the user approved, word for word, made from the diagnostic's own fields.
const approved: { text: string; rendered: () => string; reads: string[] }[] = [
  {
    text: "BF-CAP-001, with the capability's title",
    rendered: () => text({ diagnostics: [search] }),
    reads: [
      'src/dashboard.tsx:42:23 - BF-CAP-001: slack.search requires Slack 3. ' +
        'This module guarantees Slack 2.',
      `  ${guardSearch}`,
      see('bifrost.slack.search'),
    ],
  },
  {
    text: 'BF-CAP-001 for a call a ! hides from TypeScript',
    rendered: () => text({ diagnostics: [{ ...search, asserted: 'non-null' }] }),
    reads: [
      'src/dashboard.tsx:42:23 - BF-CAP-001: slack.search requires Slack 3. ' +
        'This module guarantees Slack 2.',
      `  ${guardSearch}`,
      '  Remove the non-null assertion (!).',
      see('bifrost.slack.search'),
    ],
  },
  {
    text: 'BF-CAP-001 for a call a cast hides from TypeScript, under a directive',
    rendered: () =>
      text({
        diagnostics: [{ ...search, asserted: 'cast', suppressedBy: 'ts-expect-error' }],
      }),
    reads: [
      'src/dashboard.tsx:42:23 - BF-CAP-001: slack.search requires Slack 3. ' +
        'This module guarantees Slack 2.',
      `  ${guardSearch}`,
      '  Remove the cast.',
      '  Remove // @ts-expect-error.',
      see('bifrost.slack.search'),
    ],
  },
  {
    text: "BF-CAP-001, by the capability's name when the catalogue given doesn't name it",
    rendered: () => formatText({ diagnostics: [search] }),
    reads: [
      'src/dashboard.tsx:42:23 - BF-CAP-001: slack.search requires slack 3. ' +
        'This module guarantees slack 2.',
      `  ${guardSearch}`,
      see('bifrost.slack.search'),
    ],
  },
  {
    text: "BF-CAP-002 for a revision past the SDK's",
    rendered: () => text({ diagnostics: unmet({ slack: 4 }) }),
    reads: [
      'bifrost-module.json - BF-CAP-002: requires.slack exceeds SDK support ' +
        '(4 requested, 3 supported).',
      see('BF-CAP-002'),
    ],
  },
  {
    text: "BF-CAP-002 for a capability the SDK doesn't know",
    rendered: () => text({ diagnostics: unmet({ teams: 1 }) }),
    reads: [
      "bifrost-module.json - BF-CAP-002: requires.teams isn't a capability. Known: slack.",
      see('BF-CAP-002'),
    ],
  },
  {
    text: 'BF-CAP-003',
    rendered: () =>
      text({
        diagnostics: [
          {
            code: 'BF-CAP-003',
            file: 'tsconfig.json',
            line: null,
            column: null,
            setting: 'strictNullChecks',
          },
        ],
      }),
    reads: [
      'tsconfig.json - BF-CAP-003: Capability checks require strictNullChecks.',
      '  Set "strictNullChecks": true in tsconfig.json.',
      see('BF-CAP-003'),
    ],
  },
  {
    text: 'BF-CAP-004 for // @ts-nocheck',
    rendered: () => text({ diagnostics: [skipped('src/a.ts', 'ts-nocheck')] }),
    reads: [
      'src/a.ts - BF-CAP-004: Capability checks skipped for this file.',
      '  Remove // @ts-nocheck.',
      see('BF-CAP-004'),
    ],
  },
  {
    text: 'BF-CAP-004 for JavaScript while checkJs is off',
    rendered: () => text({ diagnostics: [skipped('src/b.js', 'checkJs')] }),
    reads: [
      'src/b.js - BF-CAP-004: Capability checks skipped for this file.',
      '  Enable checkJs or add // @ts-check.',
      see('BF-CAP-004'),
    ],
  },
  {
    text: 'BF-CAP-004 for a file a referenced project holds',
    rendered: () => text({ diagnostics: [skipped('src/c.ts', 'references', 'lib/tsconfig.json')] }),
    reads: [
      'src/c.ts - BF-CAP-004: Capability checks skipped for this file.',
      '  This file belongs to lib/tsconfig.json. Configure tsconfig.json to check it directly.',
      see('BF-CAP-004'),
    ],
  },
  {
    text: 'BF-CAP-005 for a dependency with more APIs than it lists',
    rendered: () =>
      text({
        diagnostics: [
          {
            code: 'BF-CAP-005',
            category: 'warning',
            file: 'node_modules/leaky-lib/index.d.ts',
            line: null,
            column: null,
            message: 'leaky-lib adds types for APIs Bifrost may not support.',
            dependency: 'leaky-lib',
            names: twelve,
          },
        ],
      }),
    reads: [
      'node_modules/leaky-lib/index.d.ts - BF-CAP-005: leaky-lib adds types for APIs Bifrost ' +
        'may not support.',
      `  APIs: ${twelve.slice(0, 10).join(', ')} and 2 more.`,
      see('BF-CAP-005'),
    ],
  },
  {
    text: "BF-CAP-005 for a module's own file",
    rendered: () =>
      text({
        diagnostics: [
          {
            code: 'BF-CAP-005',
            category: 'warning',
            file: 'src/dom.ts',
            line: 1,
            column: null,
            message: 'src/dom.ts adds types for APIs Bifrost may not support.',
            dependency: 'src/dom.ts',
            names: ['fetch', 'Request'],
          },
        ],
      }),
    reads: [
      'src/dom.ts:1 - BF-CAP-005: src/dom.ts adds types for APIs Bifrost may not support.',
      '  APIs: fetch, Request.',
      see('BF-CAP-005'),
    ],
  },
  {
    text: "BF-CAP-005 for a tsconfig that doesn't extend the module config",
    rendered: () =>
      text({
        diagnostics: [
          {
            code: 'BF-CAP-005',
            category: 'warning',
            file: 'tsconfig.json',
            line: null,
            column: null,
            message: "Use the SDK's module configuration in tsconfig.json.",
            setting: 'extends',
            extends: '@bifrost-modules/module-framework/tsconfig.module.json',
            remove: ['target', 'lib'],
          },
        ],
      }),
    reads: [
      "tsconfig.json - BF-CAP-005: Use the SDK's module configuration in tsconfig.json.",
      '  Set "extends": "@bifrost-modules/module-framework/tsconfig.module.json".',
      '  Remove these overrides: target, lib.',
      see('BF-CAP-005'),
    ],
  },
  {
    text: "BF-CAP-006 for a dependency's declaration, hidden by a directive",
    rendered: () =>
      text({
        diagnostics: [use({ ...declared({ dependency: 'leaky-lib' }), suppressedBy: 'ts-ignore' })],
      }),
    reads: [
      sumPrecise,
      '  Declared at node_modules/leaky-lib/index.d.ts:3.',
      '  Types added by leaky-lib.',
      '  // @ts-ignore suppresses TypeScript errors. Runtime checks still apply.',
      see('runtime.Math.sumPrecise'),
    ],
  },
  {
    text: "BF-CAP-006 for a tsconfig that doesn't extend the module config",
    rendered: () => text({ diagnostics: [use(declared({ setting: 'extends' }))] }),
    reads: [
      sumPrecise,
      '  Declared at node_modules/leaky-lib/index.d.ts:3.',
      "  tsconfig.json doesn't extend the SDK's module configuration.",
      see('runtime.Math.sumPrecise'),
    ],
  },
  {
    text: "BF-CAP-006 for the tsconfig's own lib",
    rendered: () => text({ diagnostics: [use(declared({ setting: 'lib' }))] }),
    reads: [
      sumPrecise,
      '  Declared at node_modules/leaky-lib/index.d.ts:3.',
      '  Types added by "lib" in tsconfig.json.',
      see('runtime.Math.sumPrecise'),
    ],
  },
  {
    text: 'the line a type error leaves the build with',
    rendered: () => typeCheckFailed('dist'),
    reads: ['Type check failed. dist unchanged.'],
  },
  {
    text: "module.js's size",
    rendered: () => moduleSize(155679),
    reads: ['module.js is 155679 bytes.'],
  },
  {
    text: 'the line a refused bundle leaves the build with',
    rendered: () => buildFailed('dist'),
    reads: ['Build failed. dist unchanged.'],
  },
]

test.each(approved)('$text reads word for word', ({ rendered, reads }) => {
  assert.equal(rendered(), reads.join('\n'))
})

// The findings come out in the order of their place, with what has no place first, a whole file
// before a line in it, then by code, and then by everything else they hold, whatever order they
// came in, in the text and the JSON alike.
test('theOrderIsTheSameWhateverOrderTheFindingsCameIn', () => {
  const findings: Finding[] = [
    { message: 'The out folder has to be inside the module.' },
    { file: 'bifrost-module.json', message: "bifrost-module.json isn't valid JSON." },
    { code: 'BF-X', file: 'src/a.ts', line: 2, message: 'B.', extra: 2 },
    { code: 'BF-X', file: 'src/a.ts', line: 2, message: 'B.', extra: 1 },
    { code: 'BF-X', file: 'src/a.ts', line: 10, column: 1, message: 'C.' },
    { code: 'BF-X', file: 'src/a.ts', line: 2, column: 5, message: 'D.' },
  ]
  const diagnostics = [typeError, search]
  const want = [
    'The out folder has to be inside the module.',
    "bifrost-module.json - bifrost-module.json isn't valid JSON.",
    'src/a.ts:2 - BF-X: B.',
    'src/a.ts:2 - BF-X: B.',
    'src/a.ts:2:5 - BF-X: D.',
    'src/a.ts:10:1 - BF-X: C.',
    'src/dashboard.tsx:42:23 - BF-CAP-001: slack.search requires Slack 3. ' +
      'This module guarantees Slack 2.',
    `  ${guardSearch}`,
    see('bifrost.slack.search'),
    "src/module.tsx:9:14 - TS2322: Type 'string' is not assignable to type 'number'.",
  ].join('\n')
  const first = machineReport({ diagnostics, findings })
  for (let turn = 0; turn < 6; turn++) {
    const shuffled = (list: readonly Finding[]) =>
      list.map((_, index) => list[(index + turn) % list.length] as Finding).reverse()
    const report = { diagnostics: [...diagnostics].reverse(), findings: shuffled(findings) }
    assert.equal(text(report), want, `turn ${turn}`)
    assert.deepEqual(machineReport(report), first, `turn ${turn}`)
  }
  // The two at the same place differ only in a field the text doesn't show, which still orders
  // them.
  const same = first.diagnostics.filter(each => 'message' in each && each.message === 'B.')
  assert.deepEqual(
    same.map(each => (each as Finding).extra),
    [1, 2],
  )
})

// The JSON is the version and the diagnostics in the text's order, each with every field it had,
// and it's all the text there is, so it parses as it is.
test('theJsonKeepsEveryField', () => {
  const refusal: Finding = {
    file: 'bifrost-module.json',
    message: "bifrost-module.json isn't valid JSON.",
    refusal: 'notJSON',
  }
  const suppressed: ModuleDiagnostic = { ...search, suppressedBy: 'ts-expect-error' }
  const report = { diagnostics: [typeError, suppressed], findings: [refusal] }
  const json = formatJSON(report)
  assert.deepEqual(JSON.parse(json), {
    schemaVersion: 1,
    diagnostics: [
      { ...refusal, ...stops },
      {
        ...suppressed,
        ...stops,
        message: 'slack.search requires slack 3. This module guarantees slack 2.',
        remedies: [guardSearch, 'Remove // @ts-expect-error.'],
        reference: 'bifrost.slack.search',
      },
      { ...typeError, ...stops },
    ],
  })
  assert.deepEqual(JSON.parse(json), machineReport(report))
  assert.deepEqual(JSON.parse(formatJSON({})), { schemaVersion: 1, diagnostics: [] })
  // A command's own fields go between the version and the diagnostics, and can't take the place
  // of either.
  const fields = { outcome: 'built', schemaVersion: 2, diagnostics: [], bytes: 10 }
  const added = formatJSON(report, fields)
  assert.deepEqual(Object.keys(JSON.parse(added)), [
    'schemaVersion',
    'outcome',
    'bytes',
    'diagnostics',
  ])
  assert.deepEqual(JSON.parse(added), { ...machineReport(report), outcome: 'built', bytes: 10 })
  assert.match(json, /^\{\n {2}"schemaVersion": 1,\n/)
})

const strictOff: ModuleDiagnostic = {
  code: 'BF-CAP-003',
  file: 'tsconfig.json',
  line: null,
  column: null,
  setting: 'strictNullChecks',
}
const extra: ModuleDiagnostic = {
  code: 'BF-CAP-005',
  category: 'warning',
  file: 'src/dom.ts',
  line: 1,
  column: null,
  message: 'src/dom.ts adds types for APIs Bifrost may not support.',
  dependency: 'src/dom.ts',
  names: ['fetch'],
}
const extendsNothing: ModuleDiagnostic = {
  code: 'BF-CAP-005',
  category: 'warning',
  file: 'tsconfig.json',
  line: null,
  column: null,
  message: "Use the SDK's module configuration in tsconfig.json.",
  setting: 'extends',
  extends: '@bifrost-modules/module-framework/tsconfig.module.json',
  remove: ['lib'],
}

// Every kind of diagnostic and finding has a message, a category and whether it stops this build
// in the JSON, whichever of them it came with, with what to do about it when there's something to
// say, so an agent can filter on one field and print another without knowing each code. The words
// are the text's own.
const recorded: {
  kind: string
  report: Report
  adds: Record<string, unknown>
  whenAllowed?: Record<string, unknown>
}[] = [
  {
    kind: 'BF-CAP-001',
    report: { diagnostics: [search] },
    adds: {
      ...stops,
      message: 'slack.search requires Slack 3. This module guarantees Slack 2.',
      remedies: [guardSearch],
      reference: 'bifrost.slack.search',
    },
  },
  {
    kind: 'BF-CAP-002',
    report: { diagnostics: unmet({ slack: 4 }) },
    adds: { ...stops, reference: 'BF-CAP-002' },
  },
  {
    kind: 'BF-CAP-003',
    report: { diagnostics: [strictOff] },
    adds: {
      ...stops,
      message: 'Capability checks require strictNullChecks.',
      remedies: ['Set "strictNullChecks": true in tsconfig.json.'],
      reference: 'BF-CAP-003',
    },
  },
  {
    kind: 'BF-CAP-004, which a build can be told to let through',
    report: { diagnostics: [skipped('src/b.js', 'checkJs')] },
    adds: {
      ...stops,
      message: 'Capability checks skipped for this file.',
      remedies: ['Enable checkJs or add // @ts-check.'],
      reference: 'BF-CAP-004',
    },
    whenAllowed: { blocks: false },
  },
  {
    kind: 'BF-CAP-005',
    report: { diagnostics: [extra] },
    adds: { ...warns, reference: 'BF-CAP-005' },
  },
  {
    kind: 'BF-CAP-005 for a tsconfig on its own',
    report: { diagnostics: [extendsNothing] },
    adds: {
      ...warns,
      remedies: [
        'Set "extends": "@bifrost-modules/module-framework/tsconfig.module.json".',
        'Remove these overrides: lib.',
      ],
      reference: 'BF-CAP-005',
    },
  },
  {
    kind: 'BF-CAP-006',
    report: { diagnostics: [use(declared({ dependency: 'leaky-lib' }))] },
    adds: { ...stops, reference: 'runtime.Math.sumPrecise' },
  },
  { kind: "TypeScript's error", report: { diagnostics: [typeError] }, adds: stops },
  {
    kind: "TypeScript's suggestion",
    report: { diagnostics: [{ ...typeError, category: 'suggestion' }] },
    adds: { category: 'suggestion', blocks: false },
  },
  {
    kind: "the bundler's warning",
    report: { findings: [{ code: 'EVAL', level: 'warn', message: 'Use of eval.' }] },
    adds: warns,
  },
  {
    kind: "the bundler's error",
    report: { findings: [{ code: 'PARSE_ERROR', level: 'error', message: 'Unexpected token.' }] },
    adds: stops,
  },
  {
    kind: "a refusal of the build's own",
    report: { findings: [{ code: 'BF-INP-002', message: "a doesn't declare b as a dependency." }] },
    adds: { ...stops, reference: 'BF-INP-002' },
  },
  {
    kind: 'a finding with nothing in its message',
    report: { findings: [{ message: '' }] },
    adds: { ...stops, message: 'No details were given.' },
  },
]

test.each(recorded)('$kind says what it is and whether it stops the build in JSON', each => {
  const { report, adds, whenAllowed = {} } = each
  const [record] = [...(report.diagnostics ?? []), ...(report.findings ?? [])]
  const first = (allowUnchecked: boolean) =>
    machineReport(report, {}, { capabilities, allowUnchecked }).diagnostics[0]
  assert.deepEqual(first(false), { ...record, ...adds })
  assert.deepEqual(first(true), { ...record, ...adds, ...whenAllowed })
  const [line = '', ...under] = text(report).split('\n')
  assert.ok(line.endsWith(String(first(false)?.message)), line)
  const { reference } = first(false) ?? {}
  assert.equal(under.includes(see(String(reference))), reference !== undefined)
  for (const remedy of first(false)?.remedies ?? []) assert.ok(under.includes(`  ${remedy}`))
})

// What the formatter makes of a real check of the compiler's fixture, with the catalogue's
// titles: the unguarded search and the ordinary type error, in the order of their lines.
test('aRealCheckReadsAsTheLayoutSays', async (t: TestContext) => {
  const compiler = new ModuleCompiler({ catalogue, sdk })
  t.onTestFinished(() => compiler.close())
  const { diagnostics } = await compiler.check({ root: project(t) })
  assert.equal(
    formatText({ diagnostics }, { capabilities: catalogue.capabilities }),
    [
      'src/module.tsx:6:24 - BF-CAP-001: slack.search requires Slack 3. ' +
        'This module guarantees Slack 2.',
      `  ${guardSearch}`,
      see('bifrost.slack.search'),
      "src/module.tsx:9:14 - TS2322: Type 'string' is not assignable to type 'number'.",
    ].join('\n'),
  )
})

// A change Eir would make reads as a unified diff, with three lines of context around each run of
// changed lines, runs further apart than that in hunks of their own, and nothing for no change.
const lines = (count: number) => Array.from({ length: count }, (_, index) => `line ${index + 1}`)
const saved = (each: readonly string[]) => `${each.join('\n')}\n`

test.each([
  {
    how: 'a value changed',
    before: saved(lines(10)),
    after: saved(lines(10).map(line => (line === 'line 5' ? 'line five' : line))),
    diff: [
      '@@ -2,7 +2,7 @@',
      ' line 2',
      ' line 3',
      ' line 4',
      '-line 5',
      '+line five',
      ' line 6',
      ' line 7',
      ' line 8',
    ],
  },
  {
    how: 'a line added at the end',
    before: saved(lines(4)),
    after: saved([...lines(4), 'line 5']),
    diff: ['@@ -2,3 +2,4 @@', ' line 2', ' line 3', ' line 4', '+line 5'],
  },
  {
    how: 'a line taken out at the start',
    before: saved(lines(4)),
    after: saved(lines(4).slice(1)),
    diff: ['@@ -1,4 +1,3 @@', '-line 1', ' line 2', ' line 3', ' line 4'],
  },
  {
    how: 'two changes far apart',
    before: saved(lines(20)),
    after: saved(
      lines(20).map(line => (line === 'line 2' || line === 'line 18' ? `${line}!` : line)),
    ),
    diff: [
      '@@ -1,5 +1,5 @@',
      ' line 1',
      '-line 2',
      '+line 2!',
      ' line 3',
      ' line 4',
      ' line 5',
      '@@ -15,6 +15,6 @@',
      ' line 15',
      ' line 16',
      ' line 17',
      '-line 18',
      '+line 18!',
      ' line 19',
      ' line 20',
    ],
  },
])('a change with $how reads as a unified diff', ({ before, after, diff }) => {
  assert.equal(
    formatDiff({ file: 'bifrost-module.json', before, after }),
    ['--- bifrost-module.json', '+++ bifrost-module.json', ...diff].join('\n'),
  )
})

test('noChangeHasNoDiff', () => {
  assert.equal(formatDiff({ file: 'a.json', before: 'same\n', after: 'same\n' }), '')
})

// What fix prints: each change as a diff on stdout, and on stderr the diagnostics that go with it,
// but for a refusal only when they're why it was refused. A stale plan or a file that changed while
// fix ran isn't about what the check finds, so the preview's diagnostics would read as the cause.
const unmetSlack: ModuleDiagnostic = {
  code: 'BF-CAP-002',
  category: 'error',
  file: 'bifrost-module.json',
  line: null,
  column: null,
  message: 'requires.slack exceeds SDK support (4 requested, 3 supported).',
  capability: 'slack',
  requested: 4,
  supported: 3,
}
const changed = { file: 'bifrost-module.json', before: '{ "a": 1 }\n', after: '{ "a": 2 }\n' }
const diffOut = formatDiff(changed)
const typeErrorLine =
  "src/module.tsx:9:14 - TS2322: Type 'string' is not assignable to type 'number'."
const unmetLine =
  'bifrost-module.json - BF-CAP-002: requires.slack exceeds SDK support ' +
  `(4 requested, 3 supported).\n${see('BF-CAP-002')}`

test.each([
  { what: 'a plan', report: { outcome: 'planned', changes: [changed] }, out: diffOut, err: true },
  { what: 'an apply', report: { outcome: 'applied', changes: [changed] }, out: diffOut, err: true },
  {
    what: 'a stale plan',
    report: { outcome: 'refused', refusal: 'stale-plan' },
    out: '',
    err: false,
  },
  {
    what: 'a file that changed',
    report: { outcome: 'refused', refusal: 'changed' },
    out: '',
    err: false,
  },
  {
    what: 'a file outside the module',
    report: { outcome: 'refused', refusal: 'outside-module' },
    out: '',
    err: false,
  },
  {
    what: 'an unmet change',
    report: { outcome: 'refused', refusal: 'unresolved' },
    out: '',
    err: true,
  },
])('fix prints for $what', ({ report, out, err }) => {
  const printed = formatFix({ ...report, diagnostics: [typeError] }, { capabilities })
  assert.deepEqual(printed, { out, err: err ? typeErrorLine : '' })
})

// A fix that's already in place says so, by what already guarantees the revision, with the module's
// own diagnostics after it as for any other fix.
test.each([
  {
    source: 'requires',
    details: { minimum: 3 },
    line: 'This module already requires Slack 3.',
  },
  {
    source: 'baseline',
    details: { minimum: 1 },
    line: 'Every Bifrost that runs modules has Slack 1.',
  },
  {
    source: 'permission',
    details: { minimum: 3, permission: 'slack-read' },
    line: 'slack-read already guarantees Slack 3.',
  },
])('fix says $source already has it', ({ source, details, line }) => {
  const fields = { reason: 'guaranteed', capability: 'slack', revision: 1, source, ...details }
  const report = { outcome: 'unchanged', ...fields }
  assert.equal(alreadyInPlace(report, { capabilities }), line)
  assert.deepEqual(formatFix({ ...report, diagnostics: [typeError] }, { capabilities }), {
    out: line,
    err: typeErrorLine,
  })
})

// A refusal starts with what Eir says of it, ahead of any diagnostics that were why, and that's
// what the JSON's message is too.
test('fixStartsWithWhyItRefused', () => {
  const message = "This framework doesn't have slack@4."
  const report = { outcome: 'refused', refusal: 'unsupported', message, diagnostics: [unmetSlack] }
  assert.equal(fixMessage(report, { capabilities }), message)
  assert.deepEqual(formatFix(report, { capabilities }), {
    out: '',
    err: `${message}\n${unmetLine}`,
  })
  const stale = { ...report, refusal: 'stale-plan' }
  assert.deepEqual(formatFix(stale, { capabilities }), { out: '', err: message })
})

// An apply whose check afterwards wasn't what the preview showed wrote its change all the same, so
// it says both, and the check that couldn't be shown at all goes first when it's that too.
test('fixSaysWhenTheCheckAfterwardsWasntThePreviews', () => {
  const report = {
    outcome: 'applied',
    previewed: false,
    changes: [changed],
    diagnostics: [typeError],
  }
  const line =
    "Updated bifrost-module.json, but the check afterwards didn't match the preview. " +
    'Run pnpm exec bifrost-module build to check the module again.'
  assert.equal(fixMessage(report), line)
  assert.deepEqual(formatFix(report), { out: diffOut, err: `${line}\n${typeErrorLine}` })
  assert.equal(
    fixMessage({ ...report, verified: false }),
    updatedUnverified(['bifrost-module.json']),
  )
})

test('fixPrintsTheBfCap002ThatRefusedAnUnsupportedChange', () => {
  const report = { outcome: 'refused', refusal: 'unsupported', diagnostics: [unmetSlack] }
  assert.deepEqual(formatFix(report, { capabilities }), { out: '', err: unmetLine })
})

// An apply that wrote its change but whose check after the write can't be shown says so once,
// naming each file it wrote as the diff names it, before what the check gave in place of its
// findings. The diff still goes to stdout.
const hidden = { code: 'BF-INP-001', file: '../outside.d.ts', message: typeDiagnosticsHidden }
const outside = `../outside.d.ts - BF-INP-001: ${typeDiagnosticsHidden}`
const hiddenLine = `${outside}\n${see('BF-INP-001')}`
const unverified = { outcome: 'applied', verified: false, diagnostics: [], findings: [hidden] }
const config = { file: 'tsconfig.json', before: '{}\n', after: '{ "a": 1 }\n' }

test('fixSaysOnceBeforeTheDiagnosticsWhichFileItUpdatedButCouldntVerify', () => {
  const one = formatFix({ ...unverified, changes: [changed] }, { capabilities })
  const line =
    "Updated bifrost-module.json, but couldn't verify the change. Review the diagnostics below."
  assert.deepEqual(one, { out: diffOut, err: `${line}\n${hiddenLine}` })
  const two = formatFix({ ...unverified, changes: [changed, config] }, { capabilities })
  assert.equal(
    two.err,
    "Updated bifrost-module.json and tsconfig.json, but couldn't verify the change. " +
      `Review the diagnostics below.\n${hiddenLine}`,
  )
  assert.equal(two.err.split('Updated').length, 2)
})

// The line is only ever for an apply that wasn't verified: a verified apply, a plan and a refusal
// before anything was written, such as a preview that can't be shown, say nothing of the kind.
test.each([
  {
    what: 'a verified apply',
    report: { outcome: 'applied', previewed: true, changes: [changed] },
  },
  { what: 'a plan', report: { outcome: 'planned', verified: false, changes: [changed] } },
  {
    what: 'a refusal before the write',
    report: { outcome: 'refused', refusal: 'outside-dependencies', verified: false },
  },
])('fix says nothing of verifying for $what', ({ report }) => {
  const printed = formatFix({ ...report, diagnostics: [], findings: [hidden] }, { capabilities })
  assert.equal(printed.err, hiddenLine)
})
