// The thin caller's output and exit codes, against the module compiler's own fixture project:
// the readable BF-CAP-001, the JSON form with nothing else on stdout, a preview, and 2 for
// anything the command or the compiler can't take.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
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
      manifest: 'bifrost-module.json',
      fixes: ['guard', 'raise-minimum'],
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
      '  Set "strict": true or "strictNullChecks": true in tsconfig.json.',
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
      "  // @ts-expect-error hides TypeScript's error here, not this one.",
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
  const root = project(t, { slack: 9 })
  const done = run('--json', root)
  assert.deepEqual(done, {
    status: 2,
    stdout: '',
    stderr: 'bifrost-module.json: requires.slack must be an integer from 1 to 3, not 9.\n',
  })
})
