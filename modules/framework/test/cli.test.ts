// Tests the bifrost-module command as Node runs it: what it prints and where, and what it exits
// with, for a clean build, a build the type check stops, a manifest Bifrost refuses, a usage it
// doesn't take and the tools' own failures, the same in JSON with --json, and --allow-unchecked.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/cli.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { sha256 } from '../src/build/index.ts'
import { manifestRefusals } from '../src/build/manifest.ts'
import { manifest, tempModule, tsconfig } from './temp-module.ts'

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
const t = { onTestFinished }
const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

function command(root: string, ...args: string[]) {
  return commandWith([], root, ...args)
}

// The command with options for Node itself first, such as an --import.
function commandWith(node: readonly string[], root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [...node, cli, ...args], { cwd: root, encoding: 'utf8' })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

// A module Node loads first, through --import, that makes resolving a package throw the error
// given, so the command meets the tools failing as it would if the package were missing.
const failing = (name: string, error: string) =>
  `data:text/javascript,${encodeURIComponent(`
import { registerHooks } from 'node:module'
registerHooks({
  resolve(specifier, context, nextResolve) {
    const resolved = nextResolve(specifier, context)
    if (resolved.url.includes('/node_modules/${name}/')) throw ${error}
    return resolved
  },
})
`)}`

const usage = 'Usage: bifrost-module build, or bifrost-module release <tag>'

const typeError = "const count: number = 'one'\n__bifrostSend([count])\n"
const typeErrorLine =
  "src/module.tsx:1:7 - TS2322: Type 'string' is not assignable to type 'number'."
const typeErrorRecord = {
  code: 'TS2322',
  category: 'error',
  file: 'src/module.tsx',
  line: 1,
  column: 7,
  message: "Type 'string' is not assignable to type 'number'.",
}

// A module with JavaScript the check can't look at, as checkJs is off.
function withJavaScript(): string {
  const config = JSON.parse(tsconfig)
  return tempModule(t, {
    'tsconfig.json': json({
      ...config,
      compilerOptions: { ...config.compilerOptions, allowJs: true },
    }),
    'src/extra.js': 'export const extra = 1\n',
    'dist/old.js': 'the last build',
  })
}
const uncheckedLines = [
  'src/extra.js - BF-CAP-004: Capability checks skipped for this file.',
  '  Enable checkJs or add // @ts-check.',
]

const builtLine = (root: string) => {
  const code = readFileSync(join(root, 'dist', 'module.js'))
  return `Built dist: module.js is ${code.length} bytes, with codeSha256 ${sha256(code)}.\n`
}

// What the command prints for each outcome, and the code it exits with: 0 for a build, 1 for a
// refusal, with the check's head line and what it found on stderr, and 2 for a usage.
test('aCleanBuildPrintsItsOneLineAndExits0', () => {
  const root = tempModule(t)
  const built = command(root, 'build')
  assert.deepEqual(built, { status: 0, stdout: builtLine(root), stderr: '' })
})

// What the bundler says that doesn't stop the build goes to stderr with the one line on stdout,
// and into the JSON beside the type check's diagnostics, with Rolldown's own code and fields.
test('aBundlerWarningIsShownAndTheBuildGoesAhead', () => {
  const root = tempModule(t, { 'src/module.tsx': "__bifrostSend([eval('1')])\n" })
  const built = command(root, 'build')
  assert.equal(built.status, 0, built.stderr)
  assert.equal(built.stdout, builtLine(root))
  assert.match(
    built.stderr,
    /^src\/module\.tsx:1:16 - EVAL: Use of direct `eval` function is strongly discouraged/,
  )
  const machine = command(root, 'build', '--json')
  const report = JSON.parse(machine.stdout)
  assert.equal(report.outcome, 'built')
  const [warning] = report.diagnostics
  assert.deepEqual(
    { code: warning.code, level: warning.level, file: warning.file, line: warning.line },
    { code: 'EVAL', level: 'warn', file: 'src/module.tsx', line: 1 },
  )
})

test('aBuildTheCheckStopsExits1WithWhatItFound', () => {
  const root = tempModule(t, { 'src/module.tsx': typeError, 'dist/old.js': 'the last build' })
  assert.deepEqual(command(root, 'build'), {
    status: 1,
    stdout: '',
    stderr: `Type check failed. dist unchanged.\n${typeErrorLine}\n`,
  })
  assert.deepEqual(readdirSync(join(root, 'dist')), ['old.js'])
})

// A publication whose write fails is a refusal, with the approved line on stderr and, in JSON, its
// code and what failed as fields of its finding.
test('aPublicationThatCantWriteExits1WithCouldntUpdate', () => {
  // A folder where module.js goes can't be renamed over.
  const root = tempModule(t, { 'dist/module.js/inside.txt': 'in the way' })
  const done = command(root, 'build')
  assert.equal(done.status, 1)
  assert.equal(done.stdout, '')
  assert.match(done.stderr, /^Couldn't update dist: \S/)
  const machine = command(root, 'build', '--json')
  assert.equal(machine.status, 1)
  const report = JSON.parse(machine.stdout)
  assert.equal(report.outcome, 'refused')
  const [finding] = report.diagnostics
  assert.equal(finding.code, 'BF-PUB-002')
  assert.equal(finding.folder, 'dist')
  assert.equal(typeof finding.reason, 'string')
  assert.match(finding.message, /^Couldn't update dist: /)
})

test.each([
  { wrong: 'an unknown flag', args: ['build', '--verbose'] },
  { wrong: 'a release with no tag', args: ['release', '--allow-unchecked'] },
  { wrong: 'no command at all', args: [] },
])('$wrong exits 2 with the usage alone', ({ args }) => {
  const done = command(tempModule(t), ...args)
  assert.deepEqual(done, { status: 2, stdout: '', stderr: `${usage}\n` })
})

// A usage it doesn't take with --json anywhere in it still gives one JSON document on stdout.
test.each([
  { wrong: 'an unknown flag', args: ['build', '--json', '--verbose'] },
  { wrong: 'a flag twice', args: ['build', '--json', '--json'] },
  { wrong: '--json on release', args: ['release', 'v1.2.0', '--json'] },
  { wrong: '--json before the command', args: ['--json', 'build'] },
])('$wrong in JSON exits 2 with the usage as its one finding', ({ args }) => {
  const done = command(tempModule(t), ...args)
  assert.equal(done.status, 2)
  assert.deepEqual(JSON.parse(done.stdout), {
    schemaVersion: 1,
    outcome: 'usage',
    diagnostics: [{ message: usage }],
  })
  assert.equal(done.stderr, `${usage}\n`)
})

// The tools' own failures exit 3, with their reason, whether a package won't load, as the bundler
// failing to load is, an error that carries a list of errors as an AggregateError does, which
// isn't a refused bundle's, or TypeScript missing, which the compiler marks as the toolchain's
// rather than the module's. In JSON each is the one document, failed, with the reason as its
// finding.
const tools = [
  {
    failure: 'Vite failing to load',
    hook: failing('vite', "new Error('vite was loaded')"),
    reason: 'vite was loaded',
  },
  {
    failure: 'an error with a list of errors',
    hook: failing('vite', "new AggregateError([new Error('one')], 'vite was loaded')"),
    reason: 'vite was loaded',
  },
  {
    failure: 'TypeScript missing',
    hook: failing('typescript', "new Error('typescript was loaded')"),
    reason:
      "The module compiler needs TypeScript 7.1.2, which isn't installed. " +
      'Run pnpm add -D typescript@7.1.2.',
  },
]

test.each(tools)('$failure exits 3 with its reason', ({ hook, reason }) => {
  const done = commandWith(['--import', hook], tempModule(t), 'build')
  assert.deepEqual(done, { status: 3, stdout: '', stderr: `${reason}\n` })
})

test.each(tools)('$failure in JSON exits 3 as failed', ({ hook, reason }) => {
  const done = commandWith(['--import', hook], tempModule(t), 'build', '--json')
  assert.equal(done.status, 3, done.stderr)
  assert.deepEqual(JSON.parse(done.stdout), {
    schemaVersion: 1,
    outcome: 'failed',
    diagnostics: [{ message: reason }],
  })
})

// Unchecked files stop a build unless --allow-unchecked lets them through, when they're shown on
// stderr as the build goes ahead, and the one line on stdout says what it built. A release takes
// the flag too, and gets as far as its tag here.
test('allowUncheckedLetsUncheckedFilesThroughAndShowsThem', () => {
  const stopped = withJavaScript()
  assert.deepEqual(command(stopped, 'build'), {
    status: 1,
    stdout: '',
    stderr: ['Type check failed. dist unchanged.', ...uncheckedLines, ''].join('\n'),
  })
  const root = withJavaScript()
  const allowed = command(root, 'build', '--allow-unchecked')
  assert.deepEqual(allowed, {
    status: 0,
    stdout: builtLine(root),
    stderr: [...uncheckedLines, ''].join('\n'),
  })
  const release = command(root, 'release', '--allow-unchecked', 'v9.9.9')
  assert.equal(release.status, 1)
  assert.match(release.stderr, /^The tag v9\.9\.9 doesn't match the manifest's version, /)
})

// With --json, stdout holds the formatter's JSON and nothing else, for every outcome, with what
// was built or why not, and the exit code is the same as without it.
const machine: {
  outcome: string
  files: Record<string, string>
  args: string[]
  status: number
  wants: (root: string) => object
}[] = [
  {
    outcome: 'a clean build',
    files: {},
    args: [],
    status: 0,
    wants: root => {
      const code = readFileSync(join(root, 'dist', 'module.js'))
      return {
        schemaVersion: 1,
        outcome: 'built',
        out: 'dist',
        bytes: code.length,
        codeSha256: sha256(code),
        validation: 'full',
        diagnostics: [],
      }
    },
  },
  {
    outcome: 'a build the check stops',
    files: { 'src/module.tsx': typeError },
    args: [],
    status: 1,
    wants: () => ({ schemaVersion: 1, outcome: 'refused', diagnostics: [typeErrorRecord] }),
  },
  {
    outcome: 'a manifest Bifrost refuses',
    files: { 'bifrost-module.json': json(manifest({ id: 'bifrost' })) },
    args: [],
    status: 1,
    wants: () => ({
      schemaVersion: 1,
      outcome: 'refused',
      diagnostics: [
        { file: 'bifrost-module.json', message: manifestRefusals.badID, refusal: 'badID' },
      ],
    }),
  },
]

test.each(machine)('$outcome in JSON', ({ files, args, status, wants }) => {
  const root = tempModule(t, files)
  const done = command(root, 'build', '--json', ...args)
  assert.equal(done.status, status, done.stderr)
  assert.deepEqual(JSON.parse(done.stdout), wants(root))
  assert.equal(done.stderr, '')
})

// A partially validated build says so in its JSON, with the files it couldn't check.
test('aPartiallyValidatedBuildSaysSoInJson', () => {
  const root = withJavaScript()
  const done = command(root, 'build', '--json', '--allow-unchecked')
  assert.equal(done.status, 0, done.stderr)
  const report = JSON.parse(done.stdout)
  assert.equal(report.validation, 'partial')
  assert.deepEqual(report.diagnostics, [
    {
      code: 'BF-CAP-004',
      file: 'src/extra.js',
      line: null,
      column: null,
      reason: 'checkJs',
      tsconfig: 'tsconfig.json',
    },
  ])
})
