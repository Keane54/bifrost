// One module through every way into the shared module compiler, D2's third acceptance test: the
// bifrost-module command's build, a programmatic build through the build entry, fix's dry run and
// fix's apply. Each runs in a process of its own with fixtures/recording-hook.ts loaded first,
// which makes ModuleCompiler a recording adapter around the shared one and takes Slack and notify
// out of the framework baseline, as a host from before them had, since no call on today's client
// can be past a module's minimum otherwise. Each entry point has to open the compiler with the
// framework's own catalogue and SDK, ask it what D1 says it asks (a build checks once, a dry run
// checks and previews, an apply checks, previews and checks the saved manifest again), and give
// the same BF-CAP-001, by code, operation and place, as the compiler gives when it's asked itself.
//
// Then fix as an author reads it, which has to be what the fix formatter makes of Eir's result
// rather than its diagnostics alone (R34): the change as a diff on stdout, and nothing at all for a
// stale plan, whose preview's diagnostics would read as the cause.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/entry-points.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { catalogueFrom, frameworkSdk, ModuleCompiler } from '../src/build/compiler/index.ts'
import type { Catalogue as Generated } from '../src/client/generated/catalogue.ts'
import { catalogue as generated } from '../src/client/generated/catalogue.ts'
import { see } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')
const cli = join(framework, 'src', 'cli.ts')
const hook = join(import.meta.dirname, 'fixtures', 'recording-hook.ts')
const buildEntry = pathToFileURL(join(framework, 'src', 'build', 'index.ts')).href
const template = join(framework, '..', 'create-module', 'template', 'tsconfig.json')
const below = ['slack', 'notify']

const manifest = [
  '{',
  '  "framework": 1,',
  '  "id": "entry-points",',
  '  "name": "Entry points",',
  '  "version": "1.0.0",',
  '  "panels": [{ "id": "main", "title": "Main", "icon": "list" }]',
  '}',
  '',
].join('\n')

// An unguarded Slack call, past the minimum on a host without Slack.
const code = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export const channels = () => bifrost.slack.channels()',
  '',
].join('\n')

// A module linked to this framework and its React, as pnpm installs them, with the scaffold's
// tsconfig, so it type checks against the built lib/ and bundles as a module does. Its folder by
// its real path, which is the one the command works from.
function linkedModule(): string {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-entry-points-')))
  onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
  const root = join(temp, 'module')
  mkdirSync(join(root, 'src'), { recursive: true })
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(framework, join(root, 'node_modules', frameworkSdk.specifier))
  symlinkSync(join(framework, 'node_modules', 'react'), join(root, 'node_modules', 'react'))
  const dependencies = { [frameworkSdk.specifier]: '0.0.0', react: '19.3.1' }
  writeFileSync(join(root, 'package.json'), JSON.stringify({ name: 'entry-points', dependencies }))
  cpSync(template, join(root, 'tsconfig.json'))
  writeFileSync(join(root, 'bifrost-module.json'), manifest)
  writeFileSync(join(root, 'src', 'module.tsx'), code)
  return root
}

interface Run {
  readonly status: number | null
  readonly stdout: string
  readonly stderr: string
  // What the recording adapter saw, a line of JSON each.
  readonly recorded: readonly Recorded[]
}

type Recorded =
  | { readonly call: 'open'; readonly framework: boolean }
  | {
      readonly call: 'check' | 'simulate'
      readonly module: { readonly root: string }
      readonly changes?: unknown
      readonly diagnostics?: readonly Brief[]
      readonly threw?: string
    }

// A diagnostic as the entry points have to agree on it.
interface Brief {
  readonly code: string
  readonly operation: string | null
  readonly file: string | null
  readonly line: number | null
  readonly column: number | null
}

const brief = (each: ModuleDiagnostic | Brief): Brief => ({
  code: each.code,
  operation: 'operation' in each ? (each.operation ?? null) : null,
  file: each.file ?? null,
  line: each.line ?? null,
  column: each.column ?? null,
})

// Node with the hook first, then the args given, in the module's folder.
function node(root: string, args: readonly string[]): Run {
  const record = join(root, '..', `record-${Math.random().toString(36).slice(2)}.jsonl`)
  writeFileSync(record, '')
  const env = {
    ...process.env,
    BIFROST_TEST_BELOW_BASELINE: below.join(','),
    BIFROST_TEST_RECORD: record,
  }
  const done = spawnSync(process.execPath, ['--import', hook, ...args], {
    cwd: root,
    encoding: 'utf8',
    env,
    timeout: 60_000,
  })
  const recorded = readFileSync(record, 'utf8')
    .split('\n')
    .filter(line => line !== '')
    .map(line => JSON.parse(line) as Recorded)
  return { status: done.status, stdout: done.stdout, stderr: done.stderr, recorded }
}

const command = (root: string, ...args: string[]) => node(root, [cli, ...args])

// The build entry as a module's own script would call it, printing what the build threw.
const programmaticBuild = (root: string) =>
  node(root, [
    '--input-type=module',
    '--eval',
    [
      `const { buildModule } = await import(${JSON.stringify(buildEntry)})`,
      'try {',
      '  await buildModule({ root: process.cwd() })',
      "  console.log(JSON.stringify({ name: 'built' }))",
      '} catch (error) {',
      '  console.log(JSON.stringify({ name: error.name, diagnostics: error.diagnostics }))',
      '}',
    ].join('\n'),
  ])

// What the compiler itself gives for the module, asked directly in this process with the same
// older catalogue the hook makes, so the hook's change is held to what it says it does.
async function compilersOwn(root: string): Promise<Brief[]> {
  const baselines = Object.fromEntries(
    Object.entries(generated.baselines).map(([name, revisions]) => [
      name,
      Object.fromEntries(Object.entries(revisions).filter(([each]) => !below.includes(each))),
    ]),
  )
  const older: Generated = { ...generated, baselines }
  const catalogue = catalogueFrom(older)
  const compiler = new ModuleCompiler({ catalogue, sdk: frameworkSdk })
  try {
    return (await compiler.check({ root })).diagnostics.map(brief)
  } finally {
    compiler.close()
  }
}

const unguarded: Brief = {
  code: 'BF-CAP-001',
  operation: 'slack.channels',
  file: 'src/module.tsx',
  line: 3,
  column: 45,
}

const opened = { call: 'open', framework: true } as const
const raise = { requires: { notify: 1 } }

// Each entry point with what it has to ask the compiler and where its diagnostics come out.
const entryPoints: {
  readonly entry: string
  readonly run: (root: string) => Run
  readonly status: number
  readonly asked: readonly { readonly call: string; readonly changes?: unknown }[]
  readonly found: (run: Run) => readonly Brief[]
}[] = [
  {
    entry: "the command's build",
    run: root => command(root, 'build', '--json'),
    status: 1,
    asked: [{ call: 'check' }],
    found: ({ stdout }) => JSON.parse(stdout).diagnostics.map(brief),
  },
  {
    entry: 'a programmatic build',
    run: programmaticBuild,
    status: 0,
    asked: [{ call: 'check' }],
    found: ({ stdout }) => {
      const thrown = JSON.parse(stdout)
      assert.equal(thrown.name, 'CheckError')
      return thrown.diagnostics.map(brief)
    },
  },
  {
    entry: "fix's dry run",
    run: root => command(root, 'fix', '--require', 'notify@1', '--dry-run', '--json'),
    status: 0,
    asked: [{ call: 'check' }, { call: 'simulate', changes: raise }],
    found: ({ stdout }) => JSON.parse(stdout).diagnostics.map(brief),
  },
  {
    entry: "fix's apply",
    run: root => command(root, 'fix', '--require', 'notify@1', '--apply', '--json'),
    status: 0,
    asked: [{ call: 'check' }, { call: 'simulate', changes: raise }, { call: 'check' }],
    found: ({ stdout }) => JSON.parse(stdout).diagnostics.map(brief),
  },
]

test('theCompilerItselfFindsTheUnguardedCall', { timeout: 60_000 }, async () => {
  assert.deepEqual(await compilersOwn(linkedModule()), [unguarded])
})

test.each(entryPoints)(
  '$entry goes through the shared compiler and finds the same call',
  { timeout: 60_000 },
  ({ run, status, asked, found }) => {
    const root = linkedModule()
    const done = run(root)
    assert.equal(done.status, status, done.stderr)
    assert.deepEqual(found(done), [unguarded])
    const [first, ...calls] = done.recorded
    assert.deepEqual(first, opened)
    assert.deepEqual(
      calls.map(each =>
        'changes' in each ? { call: each.call, changes: each.changes } : each.call,
      ),
      asked.map(each => ('changes' in each ? each : each.call)),
    )
    for (const each of calls) {
      assert.ok(each.call !== 'open')
      assert.equal(each.module.root, root)
      assert.equal(each.threw, undefined)
      assert.deepEqual(each.diagnostics, [unguarded])
    }
  },
)

// The command's build as an author reads it says the same place and code as its JSON.
test('theBuildShowsTheCallWhereItsJsonPutsIt', { timeout: 60_000 }, () => {
  const done = command(linkedModule(), 'build')
  assert.deepEqual([done.status, done.stdout], [1, ''])
  assert.equal(done.stderr, `Type check failed. dist unchanged.\n${unguardedLine}\n`)
})

const unguardedLine =
  'src/module.tsx:3:45 - BF-CAP-001: slack.channels requires Slack 1. ' +
  'This module guarantees Slack 0.\n' +
  '  Store bifrost.slack.channels in a local constant and check it before calling it.\n' +
  see('bifrost.slack.channels')

// The change raising notify to 1 makes, as fix shows it.
const diff = [
  '--- bifrost-module.json',
  '+++ bifrost-module.json',
  '@@ -3,5 +3,6 @@',
  '   "id": "entry-points",',
  '   "name": "Entry points",',
  '   "version": "1.0.0",',
  '-  "panels": [{ "id": "main", "title": "Main", "icon": "list" }]',
  '+  "panels": [{ "id": "main", "title": "Main", "icon": "list" }],',
  '+  "requires": { "notify": 1 }',
  ' }',
  '',
].join('\n')

const staleId = 'f'.repeat(64)

// fix as an author reads it (R34), each a run of the command that a fix printing only its
// diagnostics would get wrong: a plan and an apply put their change on stdout as a diff, with the
// preview's or the fresh check's diagnostics on stderr, and a stale plan prints only its own line,
// though its preview found the call, which --json still carries.
test.each([
  {
    fix: 'a dry run',
    args: ['--dry-run'],
    status: 0,
    stdout: diff,
    stderr: `${unguardedLine}\n`,
    after: manifest,
  },
  {
    fix: 'an apply',
    args: ['--apply'],
    status: 0,
    stdout: diff,
    stderr: `${unguardedLine}\n`,
    after: manifest.replace(
      '"icon": "list" }]\n',
      '"icon": "list" }],\n  "requires": { "notify": 1 }\n',
    ),
  },
  {
    fix: 'an apply of a stale plan',
    args: ['--apply', '--plan', staleId],
    status: 1,
    stdout: '',
    stderr:
      'This plan is out of date, as something it rests on has changed. Nothing was written. ' +
      'Run pnpm exec bifrost-module fix --require notify@1 --dry-run --json for a new one.\n',
    after: manifest,
  },
])(
  '$fix prints what the fix formatter makes of it',
  { timeout: 60_000 },
  ({ args, status, stdout, stderr, after }) => {
    const root = linkedModule()
    const done = command(root, 'fix', '--require', 'notify@1', ...args)
    assert.deepEqual(
      { status: done.status, stdout: done.stdout, stderr: done.stderr },
      { status, stdout, stderr },
    )
    assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), after)
  },
)

// The stale plan above had more to show, so leaving it out is the formatter's call.
test('aStalePlansPreviewStillFindsTheCall', { timeout: 60_000 }, () => {
  const root = linkedModule()
  const done = command(root, 'fix', '--require', 'notify@1', '--apply', '--plan', staleId, '--json')
  assert.equal(done.status, 1, done.stderr)
  const report = JSON.parse(done.stdout)
  assert.deepEqual([report.outcome, report.refusal], ['refused', 'stale-plan'])
  assert.deepEqual(report.diagnostics.map(brief), [unguarded])
})
