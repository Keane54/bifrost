// Tests the bifrost-module command as Node runs it: what it prints and where, and what it exits
// with, for a clean build, a build the type check stops, a manifest Bifrost refuses, a usage it
// doesn't take and the tools' own failures, the same in JSON with --json, and --allow-unchecked,
// and then dev, which runs until it's stopped, and a build run beside it.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/cli.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { spawn, spawnSync } from 'node:child_process'
import {
  existsSync,
  lstatSync,
  readdirSync,
  readFileSync,
  renameSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { sha256 } from '../src/build/index.ts'
import { manifestRefusals } from '../src/build/manifest.ts'
import { manifest, see, stops, tempModule, tsconfig, usageLine } from './temp-module.ts'

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
const t = { onTestFinished }
const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

function command(root: string, ...args: string[]) {
  return commandWith([], root, ...args)
}

// The command with options for Node itself first, such as an --import. One that would run on, as
// dev does, is stopped after a minute, so it fails a test rather than hang it.
function commandWith(node: readonly string[], root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [...node, cli, ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
  })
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
  blocks: true,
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
  see('BF-CAP-004'),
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

// What the bundler finds about the module's imports and code, as build shows it and in its JSON.
// Rolldown reads a .tsx with its types and comments gone, so what it says about the module's own
// file is put back where it is in the file as written, with Rolldown's frame of the code it read
// left off and its help kept under the message, and its own warnings about an import the input
// rule refuses are left out, as the refusal already says it. The guard reads a changed form, such
// as a static import defer, from the source at that place, so it names the right one too. The
// words after each code are the bundler's own or the input rule's, and the guard's form name is
// held by its field.
const moved = (...lines: string[]) =>
  ['type Count = number', '', 'const count: Count = 1', '// @ts-ignore', ...lines, ''].join('\n')
interface FoundCase {
  readonly finding: string
  readonly files: Record<string, string>
  readonly status: number
  readonly stderr: readonly RegExp[]
  readonly found: readonly Record<string, unknown>[]
}
test.each<FoundCase>([
  {
    finding: 'a package that isnt installed',
    files: {
      'src/module.tsx': moved(
        "import { thing } from 'not-installed'",
        '__bifrostSend([thing, count])',
      ),
    },
    status: 1,
    stderr: [
      /^Build failed\. dist unchanged\.$/,
      /^src\/module\.tsx - BF-INP-001: Can't bundle not-installed\. It's outside the module's /,
      /^ {2}See bifrost-module inspect BF-INP-001$/,
    ],
    found: [{ code: 'BF-INP-001', file: 'src/module.tsx', input: 'not-installed' }],
  },
  {
    finding: 'a file of its own that isnt there',
    files: {
      'src/module.tsx': moved(
        "import { thing } from './missing.ts'",
        '__bifrostSend([thing, count])',
      ),
    },
    status: 1,
    stderr: [
      /^Build failed\. dist unchanged\.$/,
      /^src\/module\.tsx:5:23 - UNRESOLVED_IMPORT: Could not resolve '\.\/missing\.ts'/,
    ],
    found: [{ code: 'UNRESOLVED_IMPORT', file: 'src/module.tsx', line: 5, column: 23 }],
  },
  {
    finding: 'a missing file imported by another of its own',
    files: {
      'src/other.ts': moved(
        "import { thing } from './gone.ts'",
        'export const more = [thing, count]',
      ),
      'src/module.tsx': "import { more } from './other.ts'\n__bifrostSend([more])\n",
    },
    status: 1,
    stderr: [
      /^Build failed\. dist unchanged\.$/,
      /^src\/other\.ts:5:23 - UNRESOLVED_IMPORT: Could not resolve '\.\/gone\.ts'/,
      /^ {2}Help: 'src\/other\.ts' is imported by the following path:$/,
      /^ {10}- src\/other\.ts$/,
      /^ {10}- src\/module\.tsx$/,
    ],
    found: [{ code: 'UNRESOLVED_IMPORT', file: 'src/other.ts', line: 5, column: 23 }],
  },
  {
    finding: 'a warning below lines the bundler never saw',
    files: { 'src/module.tsx': moved("__bifrostSend([eval('1'), count])") },
    status: 0,
    stderr: [/^src\/module\.tsx:5:16 - EVAL: Use of direct `eval`/, /^ {2}Help: \S/],
    found: [{ code: 'EVAL', file: 'src/module.tsx', line: 5, column: 16 }],
  },
  {
    finding: 'a static import defer below them',
    files: {
      'src/other.ts': 'export const other = 1\n',
      'src/module.tsx': moved(
        "import defer * as later from './other.ts'",
        '__bifrostSend([later, count])',
      ),
    },
    status: 1,
    stderr: [
      /^Build failed\. dist unchanged\.$/,
      /^src\/module\.tsx:5:1 - BF-SYN-001: /,
      /^ {2}See bifrost-module inspect BF-SYN-001$/,
    ],
    found: [
      { code: 'BF-SYN-001', file: 'src/module.tsx', line: 5, column: 1, form: 'import defer' },
    ],
  },
  {
    finding: 'import.meta below them',
    files: { 'src/module.tsx': moved('__bifrostSend([import.meta.url, count])') },
    status: 1,
    stderr: [
      /^Build failed\. dist unchanged\.$/,
      /^src\/module\.tsx:5:16 - BF-SYN-001: /,
      /^ {2}See bifrost-module inspect BF-SYN-001$/,
    ],
    found: [
      { code: 'BF-SYN-001', file: 'src/module.tsx', line: 5, column: 16, form: 'import.meta' },
    ],
  },
])('$finding reads where it is in the module', ({ files, status, stderr, found }) => {
  const root = tempModule(t, files)
  const shown = command(root, 'build')
  assert.equal(shown.status, status, shown.stderr)
  const lines = shown.stderr.trimEnd().split('\n')
  assert.equal(lines.length, stderr.length, shown.stderr)
  for (const [index, line] of lines.entries()) assert.match(line, stderr[index] ?? /^$/)
  const machine = command(root, 'build', '--json')
  assert.equal(machine.status, status, machine.stderr)
  const { diagnostics } = JSON.parse(machine.stdout)
  assert.deepEqual(
    diagnostics.map((each: Record<string, unknown>) =>
      Object.fromEntries(Object.keys(found[0] ?? {}).map(key => [key, each[key]])),
    ),
    found,
  )
  // Rolldown's frame and its offset are in the code it read, so neither goes into the JSON, and
  // the message is the one line the text shows, with any help as the finding's remedies.
  for (const each of diagnostics) {
    assert.equal('frame' in each || 'pos' in each, false, JSON.stringify(each))
    assert.doesNotMatch(each.message, /\n/)
  }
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
  assert.deepEqual([done.status, done.stdout], [2, ''])
  assert.match(done.stderr, usageLine)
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
  assert.match(done.stderr, usageLine)
  assert.deepEqual(JSON.parse(done.stdout), {
    schemaVersion: 1,
    outcome: 'usage',
    diagnostics: [{ message: done.stderr.trimEnd(), ...stops }],
  })
})

// The tools' own failures exit 3, with their reason, whether a package won't load, as the bundler
// failing to load is, or TypeScript is missing, which the compiler marks as the toolchain's rather
// than the module's. In JSON each is the one document, failed, with the reason as its finding.
const tools = [
  {
    failure: 'Vite failing to load',
    hook: failing('vite', "new Error('vite was loaded')"),
    reason: 'vite was loaded',
  },
  {
    failure: 'TypeScript missing',
    hook: failing('typescript', "new Error('typescript was loaded')"),
    reason:
      "The module compiler needs TypeScript 7.1.2, which isn't installed. " +
      "Run pnpm add -D typescript@7.1.2, then start dev again if it's running.",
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
    diagnostics: [{ message: reason, ...stops }],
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
        {
          file: 'bifrost-module.json',
          message: manifestRefusals.badID,
          refusal: 'badID',
          ...stops,
        },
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

// A sample of the wrong shape is refused in Bifrost's own words, then with the shape to give it.
test('aSampleOfTheWrongShapeIsToldTheRightOne', () => {
  const sample = json({ version: 1, calls: { 'slack.user': [{ id: 'U0123ABCD' }] } })
  const root = tempModule(t, { 'sample-data.json': sample })
  const says = 'calls["slack.user"] takes string for each user, such as { "U0123ABCD": "user-a" }'
  const place = 'Expected an object at calls["slack.user"].'
  const done = command(root, 'build')
  assert.equal(done.status, 1)
  const refused =
    "sample-data.json has an answer that isn't the shape the real call gives: slack.user"
  assert.equal(done.stderr, `${refused}\n${place}\n${says}\n`)
  const { diagnostics } = JSON.parse(command(root, 'build', '--json').stdout)
  assert.deepEqual(diagnostics[0].remedies, [place, says])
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
      message: 'Capability checks skipped for this file.',
      category: 'error',
      blocks: false,
      remedies: ['Enable checkJs or add // @ts-check.'],
      reference: 'BF-CAP-004',
    },
  ])
  const refused = command(root, 'build', '--json')
  assert.equal(refused.status, 1, refused.stderr)
  assert.deepEqual(JSON.parse(refused.stdout).diagnostics, [
    { ...report.diagnostics[0], blocks: true },
  ])
})

// MARK: dev

// The dev command in a process of its own, which runs until it's sent SIGINT, as Ctrl-C does, with
// what it has written so far.
function devCommand(root: string, ...args: string[]) {
  const child = spawn(process.execPath, [cli, 'dev', ...args], { cwd: root })
  t.onTestFinished(() => void child.kill('SIGKILL'))
  const output = { stdout: '', stderr: '' }
  child.stdout.on('data', data => {
    output.stdout += String(data)
  })
  child.stderr.on('data', data => {
    output.stderr += String(data)
  })
  const ended = new Promise<{ code: number | null; signal: string | null }>(resolve => {
    child.on('exit', (code, signal) => resolve({ code, signal }))
  })
  return { child, output, ended }
}

async function until(condition: () => boolean, within = 20_000): Promise<void> {
  const end = Date.now() + within
  while (!condition()) {
    if (Date.now() > end) assert.fail('it never happened')
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

// Saves the module's code as an editor's safe save does, so dev sees one change.
function save(root: string, text: string) {
  const temporary = join(root, 'src', '.module.tsx.saving')
  writeFileSync(temporary, text)
  renameSync(temporary, join(root, 'src', 'module.tsx'))
}

const askToStop =
  "If it's bifrost-module dev, ask whoever is running it to stop it with Ctrl-C, then build " +
  "again. Don't end the process yourself."

const published = (root: string) => existsSync(join(root, 'dist', 'bifrost-publication.json'))
const lines = (text: string) => text.split('\n').filter(line => line !== '')

// The first build that goes ahead says so in build's own line, and Ctrl-C ends the session with 0,
// its lock let go.
test('devSaysWhatItBuiltAndCtrlCEndsIt', async () => {
  const root = tempModule(t)
  const running = devCommand(root)
  await until(() => running.output.stdout.endsWith('\n'))
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
  assert.deepEqual(running.output, { stdout: builtLine(root), stderr: '' })
  assert.ok(!existsSync(join(root, 'dist', '.bifrost-publish.lock')))
})

// After an error it says so again once it's fixed, as the error would otherwise stay the last thing
// in the terminal, and a save after that says nothing more.
test('devSaysWhenAnErrorIsFixed', async () => {
  const root = tempModule(t, { 'src/module.tsx': typeError })
  const running = devCommand(root)
  await until(() => running.output.stderr.includes(typeErrorLine))
  assert.equal(running.output.stdout, '')
  save(root, "__bifrostSend(['fixed'])\n")
  await until(() => running.output.stdout.endsWith('\n'))
  const fixed = builtLine(root)
  assert.equal(running.output.stdout, fixed)
  save(root, "__bifrostSend(['saved'])\n")
  const code = join(root, 'dist', 'module.js')
  await until(() => readFileSync(code, 'utf8').includes('saved'))
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
  assert.equal(running.output.stdout, fixed)
})

// A build the check stops reads exactly as build's does, and the folder stays as it was.
test('devShowsABuildTheCheckStopsAsBuildDoes', async () => {
  const root = tempModule(t, { 'src/module.tsx': typeError, 'dist/old.js': 'the last build' })
  const running = devCommand(root)
  const wanted = `Type check failed. dist unchanged.\n${typeErrorLine}\n`
  await until(() => running.output.stderr.length >= wanted.length)
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
  assert.deepEqual(running.output, { stdout: '', stderr: wanted })
  assert.deepEqual(readdirSync(join(root, 'dist')), ['old.js'])
})

// What a build that went ahead found is shown as build shows it, and only again once it changes,
// so an edit that leaves the same warning, here one to the manifest, doesn't repeat it.
test('devShowsAWarningOnceUntilItChanges', async () => {
  const root = tempModule(t, { 'src/module.tsx': "__bifrostSend([eval('1')])\n" })
  const running = devCommand(root)
  const record = () => readFileSync(join(root, 'dist', 'bifrost-publication.json'), 'utf8')
  // Each warning's own line, with Rolldown's help under it, as Rolldown's frame of the code it read
  // is left off a module's own.
  const shown = () => lines(running.output.stderr).filter(line => /^src\/module\.tsx:/.test(line))
  await until(() => published(root) && shown().length === 1)
  assert.match(shown()[0] ?? '', /^src\/module\.tsx:1:16 - EVAL: Use of direct `eval` function/)

  const first = record()
  const manifestFile = join(root, 'bifrost-module.json')
  writeFileSync(`${manifestFile}.saving`, json(manifest({ version: '1.2.1' })))
  renameSync(`${manifestFile}.saving`, manifestFile)
  await until(() => record() !== first)
  const second = record()
  // The same warning a line further down is somewhere else, so it reads differently.
  save(root, "const three = '3'\n__bifrostSend([eval(three)])\n")
  await until(() => record() !== second && shown().length === 2)
  assert.match(shown()[1] ?? '', /^src\/module\.tsx:2:16 - EVAL: Use of direct `eval` function/)
  const help = lines(running.output.stderr).filter(line => /^ {2}Help: /.test(line))
  assert.equal(help.length, 2, running.output.stderr)
  assert.equal(lines(running.output.stderr).length, 4, running.output.stderr)
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
  assert.match(running.output.stdout, /^Built dist: .*\n$/)
})

// With --json, each build is one line of the formatter's JSON as it finishes: what it built, with
// how long each part took, or why it stopped, each with its generation.
test('devInJsonGivesALineForEachBuild', async () => {
  const root = tempModule(t)
  const running = devCommand(root, '--json')
  await until(() => lines(running.output.stdout).length === 1)
  const [first] = lines(running.output.stdout).map(line => JSON.parse(line))
  const code = readFileSync(join(root, 'dist', 'module.js'))
  assert.equal(first.schemaVersion, 1)
  assert.equal(first.outcome, 'built')
  assert.equal(first.generation, 1)
  assert.deepEqual(
    [first.out, first.bytes, first.codeSha256, first.validation],
    ['dist', code.length, sha256(code), 'full'],
  )
  assert.deepEqual(first.changed, ['module.js', 'bifrost-module.json'])
  assert.deepEqual(Object.keys(first.timings), ['check', 'bundle', 'publish', 'total'])
  assert.ok(first.startedAt >= first.seenAt)
  assert.deepEqual(first.diagnostics, [])

  save(root, typeError)
  await until(() => lines(running.output.stdout).length === 2)
  const second = JSON.parse(lines(running.output.stdout)[1] ?? '')
  assert.equal(second.outcome, 'refused')
  assert.ok(second.generation > 1)
  assert.deepEqual(second.diagnostics, [typeErrorRecord])
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
  assert.equal(running.output.stderr, '')
})

// The tools failing in the check's worker, as TypeScript missing does there, is the tools' failure
// and not the module's, as it would be for build, and the session carries on.
test('devInJsonSaysTheToolsFailedWhenTypeScriptIsMissing', async () => {
  const root = tempModule(t)
  const [, missing] = tools
  if (missing === undefined) assert.fail('no TypeScript case')
  const child = spawn(process.execPath, ['--import', missing.hook, cli, 'dev', '--json'], {
    cwd: root,
  })
  t.onTestFinished(() => void child.kill('SIGKILL'))
  let stdout = ''
  child.stdout.on('data', data => {
    stdout += String(data)
  })
  const ended = new Promise<number | null>(resolve => child.on('exit', resolve))
  await until(() => lines(stdout).length === 1)
  const report = JSON.parse(lines(stdout)[0] ?? '')
  assert.equal(report.outcome, 'failed')
  assert.deepEqual(report.diagnostics, [{ message: missing.reason, ...stops }])
  child.kill('SIGINT')
  assert.equal(await ended, 0)
})

// A module Node loads first, through --import, that runs in the check's worker too and changes
// what it does with the replies it sends: it stops the worker as it's about to send its stopAt-th
// reply, as a crash in the compiler would, or with null, says checking on stderr and drops every
// reply, as a check that never ends would.
const workerHook = (stopAt: number | null) =>
  `data:text/javascript,${encodeURIComponent(`
import { writeSync } from 'node:fs'
import { isMainThread, parentPort, workerData } from 'node:worker_threads'
if (!isMainThread && workerData?.role === 'bifrost-module-check') {
  const send = parentPort.postMessage.bind(parentPort)
  let replies = 0
  parentPort.postMessage = (...message) => {
    replies += 1
    if (${stopAt === null}) return void writeSync(2, 'checking\\n')
    if (replies === ${stopAt ?? 0}) process.exit(9)
    return send(...message)
  }
}
`)}`

// A module Node loads first, which runs the code given in dev's own thread once dev is listening
// for both signals, in a turn of its own.
const signalHook = (code: string) =>
  `data:text/javascript,${encodeURIComponent(`
import { writeSync } from 'node:fs'
import { isMainThread } from 'node:worker_threads'
const heard = name => {
  if (name !== 'SIGTERM') return
  process.off('newListener', heard)
  setImmediate(() => { ${code} })
}
if (isMainThread) process.on('newListener', heard)
`)}`

// dev in JSON with Node's own options first, as devCommand without them.
function devWith(node: readonly string[], root: string) {
  const child = spawn(process.execPath, [...node, cli, 'dev', '--json'], { cwd: root })
  t.onTestFinished(() => void child.kill('SIGKILL'))
  const output = { stdout: '', stderr: '' }
  child.stdout.on('data', data => {
    output.stdout += String(data)
  })
  child.stderr.on('data', data => {
    output.stderr += String(data)
  })
  const ended = new Promise<{ code: number | null; signal: string | null }>(resolve => {
    child.on('exit', (code, signal) => resolve({ code, signal }))
  })
  const reports = () => lines(output.stdout).map(line => JSON.parse(line))
  const says = (line: string) => until(() => lines(output.stderr).includes(line))
  return { child, reports, says, ended }
}

// How dev ended, or that it's still running after 10 seconds.
const endedSoon = (ended: Promise<{ code: number | null; signal: string | null }>) =>
  Promise.race([
    ended,
    new Promise<string>(resolve => setTimeout(() => resolve('still running'), 10_000)),
  ])

// A check worker that stops under a build has that build tried again with a new worker, so the
// edit is built rather than lost until the next save, and the worker after it goes on too. Here
// each worker stops as it's about to send its second reply.
test('devBuildsAgainWhenItsCheckWorkerStops', async () => {
  const root = tempModule(t)
  const running = devWith(['--import', workerHook(2)], root)
  await until(() => running.reports().length === 1)
  for (const label of ['one', 'two']) {
    const count = running.reports().length
    save(root, `__bifrostSend([['create', 1, 'Panel', { id: '${label}' }]])\n`)
    await until(() => running.reports().length === count + 1)
  }
  await new Promise(resolve => setTimeout(resolve, 300))
  assert.deepEqual(
    running.reports().map(report => report.outcome),
    ['built', 'built', 'built'],
  )
  assert.match(readFileSync(join(root, 'dist', 'module.js'), 'utf8'), /two/)
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
})

// When the new worker stops too, the build is the tools' failure, reported as one, and not dropped
// without a word to an agent reading the JSON.
test('devReportsABuildWhoseWorkersBothStop', async () => {
  const root = tempModule(t)
  const running = devWith(['--import', workerHook(1)], root)
  await until(() => running.reports().length === 1)
  const [report] = running.reports()
  assert.equal(report.outcome, 'failed')
  assert.equal(report.generation, 1)
  assert.deepEqual(report.diagnostics, [
    {
      message: 'The type check stopped before it finished, with exit code 9.',
      ...stops,
    },
  ])
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
})

// Either signal stops dev, and the next one of either ends it at once while it waits for a build to
// stop, here one whose check never comes back. Until dev listens for them a signal ends it there
// and then, as it would any program, so the first waits for dev to be listening and the check to be
// under way, and the second for dev to have taken the first, when it still holds its lock for the
// build. What ends dev is the second one's own name, so whatever started it can tell which it was.
test.each([
  { first: 'SIGTERM', second: 'SIGINT' },
  { first: 'SIGINT', second: 'SIGTERM' },
] as const)('$second after $first ends dev at once', async ({ first, second }) => {
  const root = tempModule(t)
  const saysWhen = `
    process.on('${first}', () => setImmediate(() => writeSync(2, 'took the first\\n')))
    writeSync(2, 'listening\\n')`
  const hooks = ['--import', workerHook(null), '--import', signalHook(saysWhen)]
  const running = devWith(hooks, root)
  await Promise.all([running.says('listening'), running.says('checking')])
  running.child.kill(first)
  await running.says('took the first')
  assert.equal(running.child.exitCode, null, 'dev stopped before its build did')
  assert.ok(existsSync(join(root, 'dist', '.bifrost-publish.lock')), 'dev let its lock go')
  running.child.kill(second)
  assert.deepEqual(await endedSoon(running.ended), { code: null, signal: second })
})

// Two signals that both come while dev is busy, as it can be for a while on a loaded Mac, are both
// waiting when it next looks, and the second still ends it. dev sends itself the two here, in one
// turn, so it can't have looked in between. Which of them it takes first is up to the system.
test('twoSignalsWhileDevIsBusyEndItAtOnce', async () => {
  const root = tempModule(t)
  const both = "process.kill(process.pid, 'SIGTERM'); process.kill(process.pid, 'SIGINT')"
  const hooks = ['--import', workerHook(null), '--import', signalHook(both)]
  const ended = await endedSoon(devWith(hooks, root).ended)
  assert.ok(typeof ended === 'object', String(ended))
  assert.equal(ended.code, null)
  assert.ok(ended.signal === 'SIGINT' || ended.signal === 'SIGTERM', String(ended.signal))
})

// Whoever reads dev's output reads a line at a time, whatever it's told.
test('devInJsonSaysAUsageOnOneLine', () => {
  const done = command(tempModule(t), 'dev', '--json', 'now')
  assert.equal(done.status, 2)
  assert.equal(lines(done.stdout).length, 1, done.stdout)
  assert.equal(JSON.parse(done.stdout).outcome, 'usage')
})

test.each([
  { wrong: 'an unknown flag', args: ['dev', '--verbose'] },
  { wrong: 'something after it', args: ['dev', 'now'] },
  { wrong: 'a flag twice', args: ['dev', '--json', '--json'] },
])('dev with $wrong exits 2 with the usage', ({ args }) => {
  const done = command(tempModule(t), ...args)
  assert.equal(done.status, 2)
  assert.match(done.stderr, usageLine)
})

// pnpm test builds first, so it has to work while somebody has dev open. dev has already put the
// same build in dist, so there's nothing to wait for or to write.
test('aBuildBesideDevFinishesWhenDevHasPublishedTheSame', { timeout: 60_000 }, async () => {
  const root = tempModule(t)
  const running = devCommand(root, '--json')
  await until(() => lines(running.output.stdout).length === 1)
  const dist = join(root, 'dist')
  const held = () =>
    [dist, ...readdirSync(dist).sort()].map(name => {
      const { ino, mtimeMs, ctimeMs } = lstatSync(resolve(dist, name))
      return [name, ino, mtimeMs, ctimeMs]
    })
  const before = held()
  const done = command(root, 'build', '--json')
  assert.equal(done.status, 0, done.stderr)
  assert.equal(JSON.parse(done.stdout).outcome, 'built')
  assert.equal(command(root, 'build').stdout, builtLine(root))
  assert.deepEqual(held(), before)
  running.child.kill('SIGINT')
  assert.deepEqual(await running.ended, { code: 0, signal: null })
})

// A second dev, or a build whose files aren't the ones in dist, waits for the lock the session
// holds and refuses once its wait runs out. It names the session's process and says to ask for it
// to be stopped, as an agent given only a process would end it. dev's lines stay one each.
test.each(['build', 'dev'])(
  'a different %s beside dev refuses',
  { timeout: 60_000 },
  async name => {
    const root = tempModule(t)
    const running = devCommand(root, '--json')
    await until(() => lines(running.output.stdout).length === 1)
    const code = Buffer.from('another build')
    writeFileSync(join(root, 'dist', 'module.js'), code)
    const started = Date.now()
    const beside = spawn(process.execPath, [cli, name, '--json'], { cwd: root })
    t.onTestFinished(() => void beside.kill('SIGKILL'))
    let stdout = ''
    beside.stdout.on('data', data => {
      stdout += String(data)
    })
    const status = await new Promise<number | null>(resolve => beside.on('exit', resolve))
    assert.equal(status, 1)
    assert.ok(Date.now() - started >= 10_000, 'it refused without waiting')
    if (name === 'dev') assert.equal(lines(stdout).length, 1, stdout)
    const report = JSON.parse(stdout)
    assert.equal(report.outcome, 'refused')
    const [finding] = report.diagnostics
    const by = `another build or bifrost-module dev is using it (process ${running.child.pid})`
    assert.deepEqual(
      [finding.code, finding.message, finding.folder, finding.pid],
      ['BF-PUB-001', `Couldn't update dist: ${by}.`, 'dist', running.child.pid],
    )
    assert.deepEqual(finding.remedies, [askToStop])
    assert.deepEqual(readFileSync(join(root, 'dist', 'module.js')), code)
    running.child.kill('SIGINT')
    assert.deepEqual(await running.ended, { code: 0, signal: null })
  },
)
