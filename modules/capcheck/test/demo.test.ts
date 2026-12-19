// The thin caller's output and exit codes, against the module compiler's own fixture project:
// the readable BF-CAP-001, the JSON form with nothing else on stdout, the module runtime's
// diagnostics with their details, a preview, and 2 for anything the command or the compiler
// can't take.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { edit, project } from '../../framework/test/module-compiler-fixture.ts'

const demo = join(import.meta.dirname, '..', 'src', 'demo.ts')

function run(...args: string[]) {
  const done = spawnSync(process.execPath, [demo, ...args], { encoding: 'utf8' })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

const unrelated = {
  schemaVersion: 1,
  code: 'TS2322',
  file: 'src/module.tsx',
  line: 9,
  column: 14,
  message: "Type 'string' is not assignable to type 'number'.",
}

test('theJsonFormHoldsEachDiagnosticAndNothingElse', t => {
  const root = project(t)
  const done = run('--json', root)
  assert.deepEqual([done.status, done.stderr], [1, ''])
  assert.deepEqual(JSON.parse(done.stdout), [
    {
      schemaVersion: 1,
      code: 'BF-CAP-001',
      file: 'src/module.tsx',
      line: 6,
      column: 24,
      operation: 'slack.search',
      minimum: 2,
      introduced: 3,
      source: 'requires',
      manifest: 'bifrost-module.json',
      fixes: ['guard', 'raise-minimum'],
    },
    unrelated,
  ])
})

// A requires entry the SDK can't meet is BF-CAP-002 on the manifest, with nothing but its message
// in the readable form and its fields in the JSON one.
test('aRequirementTheSdkCantMeetIsShownOnTheManifest', t => {
  const root = project(t, { slack: 4 })
  const text = run(root)
  assert.equal(text.status, 1)
  assert.equal(
    text.stdout,
    [
      'bifrost-module.json  BF-CAP-002',
      '`requires.slack` exceeds SDK support (4 requested, 3 supported).',
      '',
      'src/module.tsx:9:14  TS2322',
      "Type 'string' is not assignable to type 'number'.",
      '',
    ].join('\n'),
  )
  const json = run('--json', root)
  assert.deepEqual(JSON.parse(json.stdout), [
    {
      schemaVersion: 1,
      code: 'BF-CAP-002',
      file: 'bifrost-module.json',
      line: null,
      column: null,
      message: '`requires.slack` exceeds SDK support (4 requested, 3 supported).',
      capability: 'slack',
      requested: 4,
      supported: 3,
    },
    unrelated,
  ])
})

test('theReadableFormSaysWhatToDo', t => {
  const root = project(t)
  const done = run(root)
  assert.equal(done.status, 1)
  assert.equal(
    done.stdout,
    [
      'src/module.tsx:6:24  BF-CAP-001',
      'slack.search needs Slack 3. This module guarantees Slack 2.',
      '  Keep Slack 2 support by guarding search and choosing a fallback.',
      '  Require Slack 3 to call it directly. Older hosts will reject this update.',
      '',
      'src/module.tsx:9:14  TS2322',
      "Type 'string' is not assignable to type 'number'.",
      '',
    ].join('\n'),
  )
})

test('aPreviewShowsWhatTheNewerMinimumLeaves', t => {
  const root = project(t)
  const done = run('--json', '--preview', 'slack@3', root)
  assert.deepEqual([done.status, JSON.parse(done.stdout)], [1, [unrelated]])
})

test('aCleanModuleExitsZero', t => {
  const root = project(t)
  edit(root, {
    files: {
      'src/module.tsx': [
        "import { bifrost } from '@bifrost-modules/module-framework'",
        '',
        'export async function find(query: string) {',
        '  const search = bifrost.slack.search',
        '  return search ? search(query) : bifrost.slack.history(query)',
        '}',
        '',
      ].join('\n'),
    },
  })
  assert.deepEqual(run('--json', root), { status: 0, stdout: '[]\n', stderr: '' })
  assert.deepEqual(run(root), { status: 0, stdout: '', stderr: '' })
})

test('settingsThatStopTheCheckAreAnErrorNotACleanResult', t => {
  const root = project(t, { compilerOptions: { strictNullChecks: false } })
  const json = run('--json', root)
  assert.equal(json.status, 1)
  assert.deepEqual(JSON.parse(json.stdout), [
    {
      schemaVersion: 1,
      code: 'BF-CAP-003',
      file: 'tsconfig.json',
      line: null,
      column: null,
      setting: 'strictNullChecks',
    },
    unrelated,
  ])
  const text = run(root)
  assert.equal(text.status, 1)
  assert.equal(
    text.stdout.split('\n\n')[0],
    [
      'tsconfig.json  BF-CAP-003',
      "Capability calls aren't checked: strictNullChecks is off.",
      '  Set "strictNullChecks": true in tsconfig.json.',
    ].join('\n'),
  )
})

test('aFileTypeScriptDoesntCheckIsNamedNotPassedOver', t => {
  const root = project(t, { files: { 'src/quiet.ts': '// @ts-nocheck\nexport const quiet = 1\n' } })
  const json = run('--json', root)
  assert.equal(json.status, 1)
  assert.deepEqual(JSON.parse(json.stdout)[0], {
    schemaVersion: 1,
    code: 'BF-CAP-004',
    file: 'src/quiet.ts',
    line: null,
    column: null,
    reason: 'ts-nocheck',
    tsconfig: 'tsconfig.json',
  })
  assert.equal(
    run(root).stdout.split('\n\n')[0],
    [
      'src/quiet.ts  BF-CAP-004',
      "Capability calls in this file aren't checked: it has // @ts-nocheck.",
      '  Remove // @ts-nocheck.',
    ].join('\n'),
  )
})

// The remedies name the tsconfig the check uses, here one a solution-style tsconfig references,
// and the referenced project that holds a file.
test('anUncheckedFileNamesTheProjectsInvolved', t => {
  const fixture = join(
    import.meta.dirname,
    '..',
    '..',
    'framework',
    'test',
    'module-compiler',
    'project',
    'tsconfig.json',
  )
  const own = JSON.parse(readFileSync(fixture, 'utf8'))
  const built = { composite: true, noEmit: false, emitDeclarationOnly: true }
  const settings = (options: Record<string, unknown>, more: Record<string, unknown>) => {
    const compilerOptions = { ...own.compilerOptions, ...built, ...options }
    return JSON.stringify({ ...own, compilerOptions, ...more })
  }
  const root = project(t, {
    files: {
      'tsconfig.json': JSON.stringify({ files: [], references: [{ path: './tsconfig.app.json' }] }),
      'tsconfig.app.json': settings(
        { allowJs: true, outDir: 'out/app' },
        { references: [{ path: './tsconfig.lib.json' }] },
      ),
      'tsconfig.lib.json': settings({ outDir: 'out/lib' }, { include: ['src/lib'] }),
      'src/lib/helper.ts': 'export const helper = 1\n',
      'src/quiet.js': 'export const quiet = 1\n',
    },
  })
  const unchecked = { schemaVersion: 1, code: 'BF-CAP-004', line: null, column: null }
  const json = JSON.parse(run('--json', root).stdout)
  assert.deepEqual(
    json.filter((each: { code: string }) => each.code === 'BF-CAP-004'),
    [
      { ...unchecked, file: 'src/quiet.js', reason: 'checkJs', tsconfig: 'tsconfig.app.json' },
      {
        ...unchecked,
        file: 'src/lib/helper.ts',
        reason: 'references',
        project: 'tsconfig.lib.json',
        tsconfig: 'tsconfig.app.json',
      },
    ],
  )
  assert.deepEqual(run(root).stdout.split('\n\n').slice(0, 2), [
    [
      'src/quiet.js  BF-CAP-004',
      "Capability calls in this file aren't checked: checkJs is off.",
      '  Set "checkJs": true in tsconfig.app.json, or add // @ts-check to the file.',
    ].join('\n'),
    [
      'src/lib/helper.ts  BF-CAP-004',
      "Capability calls in this file weren't checked.",
      '  This file belongs to tsconfig.lib.json. Configure tsconfig.app.json to check it directly.',
    ].join('\n'),
  ])
})

test('aCallADirectiveHidesSaysSo', t => {
  const root = project(t)
  edit(root, {
    files: {
      'src/module.tsx': [
        "import { bifrost } from '@bifrost-modules/module-framework'",
        '',
        'export async function find(query: string) {',
        '  // @ts-expect-error',
        '  return bifrost.slack.search(query)',
        '}',
        '',
      ].join('\n'),
    },
  })
  assert.equal(JSON.parse(run('--json', root).stdout)[0].suppressedBy, 'ts-expect-error')
  assert.equal(
    run(root).stdout,
    [
      'src/module.tsx:5:24  BF-CAP-001',
      'slack.search needs Slack 3. This module guarantees Slack 2.',
      '  Keep Slack 2 support by guarding search and choosing a fallback.',
      '  Require Slack 3 to call it directly. Older hosts will reject this update.',
      "  // @ts-expect-error above hides TypeScript's error for this call, not this check.",
      '',
    ].join('\n'),
  )
})

test('whatCantBeCheckedExitsTwoWithAnEmptyStdout', t => {
  for (const args of [[], ['--json'], ['a', 'b'], ['--preview', 'slack', 'x'], ['--nope', 'x']]) {
    const done = run(...args)
    assert.deepEqual([done.status, done.stdout], [2, ''], args.join(' '))
    assert.match(done.stderr, /^Usage: /)
  }
  // A manifest the build would refuse gets the build's own words.
  const root = project(t, { slack: 0 })
  const done = run('--json', root)
  assert.deepEqual(done, {
    status: 2,
    stdout: '',
    stderr: 'requires.slack must be an integer from 1 to 9999.\n',
  })
})

// A dependency's lib reference is a warning naming it and what it adds, and a use it lets through
// is an error with the macOS that has it and the declaration it reached.
test('theJsonFormCarriesTheRuntimeDiagnosticsDetails', t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-lib'],
    files: {
      'src/leak.ts': "export type * from 'leaky-lib'\n",
      'src/runtime.ts': 'export const sum = Math.sumPrecise([1])\n',
    },
  })
  const done = run('--json', root)
  assert.deepEqual([done.status, done.stderr], [1, ''])
  // The warning first, then the rest in TypeScript's order, by file and place.
  const [warning, typeError, error, ...rest] = JSON.parse(done.stdout)
  assert.deepEqual([typeError, rest], [unrelated, []])
  assert.deepEqual(
    { ...warning, names: warning.names.includes('Math.sumPrecise') },
    {
      schemaVersion: 1,
      code: 'BF-CAP-005',
      file: '../store/leaky-lib/node_modules/leaky-lib/index.d.ts',
      line: 3,
      column: null,
      message: 'leaky-lib adds types for APIs Bifrost may not support.',
      dependency: 'leaky-lib',
      names: true,
    },
  )
  assert.deepEqual(
    { ...error, declaration: { ...error.declaration, file: '', line: 0 } },
    {
      schemaVersion: 1,
      code: 'BF-CAP-006',
      file: 'src/runtime.ts',
      line: 1,
      column: 25,
      message: 'Math.sumPrecise requires macOS 26.2. This module supports 26.0.',
      api: 'Math.sumPrecise',
      macOS: '26.2',
      declaration: { file: '', line: 0, dependency: 'leaky-lib' },
    },
  )
  assert.match(error.declaration.file, /\/lib\.es2026\.math\.d\.ts$/)
})

// The readable form gives a warning's place without a column it hasn't got, the APIs it's about,
// and for an unavailable use, where the declaration it reached is and what brought that in.
test('theReadableFormShowsTheRuntimeDiagnosticsDetails', t => {
  const root = project(t, {
    slack: 3,
    leaky: ['leaky-lib'],
    files: {
      'src/leak.ts': "export type * from 'leaky-lib'\n",
      'src/runtime.ts': 'export const sum = Math.sumPrecise([1])\n',
    },
  })
  const done = run(root)
  assert.equal(done.status, 1)
  const [warning = '', , unavailable = ''] = done.stdout.split('\n\n')
  const lines = warning.split('\n')
  assert.deepEqual(lines.slice(0, 2), [
    '../store/leaky-lib/node_modules/leaky-lib/index.d.ts:3  BF-CAP-005',
    'leaky-lib adds types for APIs Bifrost may not support.',
  ])
  assert.match(lines[2] ?? '', /^ {2}APIs: .*Math\.sumPrecise/)
  assert.doesNotMatch(done.stdout, /null/)
  const [place, message, declared, brought] = unavailable.split('\n')
  assert.deepEqual(
    [place, message, brought],
    [
      'src/runtime.ts:1:25  BF-CAP-006',
      'Math.sumPrecise requires macOS 26.2. This module supports 26.0.',
      '  Types added by leaky-lib.',
    ],
  )
  assert.match(declared ?? '', /^ {2}Declared at .*\/lib\.es2026\.math\.d\.ts:\d+\.$/)
})
