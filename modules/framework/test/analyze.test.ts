// Tests bifrost-module analyze as Node runs it: module.js's real size against Bifrost's limit, then
// each package's estimated bytes from the bundle's hidden source map, as text and as JSON, through
// the build's own bundle step and with nothing written. The estimates are checked to add up to the
// real size and to name the right packages, not to the byte. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/analyze.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { tempModule } from './temp-module.ts'

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
const t = { onTestFinished }
const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`
const usage = 'Usage: bifrost-module build, or bifrost-module release <tag>'

function command(root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [cli, ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
  })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

// A module that declares one dependency, installed in its node_modules with its types, and puts a
// long string of its own and a longer one of the dependency's in module.js.
function withDependency(files: Record<string, string> = {}): string {
  return tempModule(t, {
    'package.json': json({
      name: 'demo-package',
      version: '1.2.0',
      private: true,
      dependencies: { greeter: '2.0.0' },
    }),
    'node_modules/greeter/package.json': json({
      name: 'greeter',
      version: '2.0.0',
      type: 'module',
      main: 'index.js',
      types: 'index.d.ts',
    }),
    // A loop the minifier can't fold into the module's own code, called twice so it isn't inlined.
    'node_modules/greeter/index.js': [
      'export function greet(name) {',
      "  let text = ''",
      '  for (let index = 0; index < name.length; index += 1) {',
      `    text += name[index] + '${'hello from greeter '.repeat(40)}'`,
      '  }',
      '  return text',
      '}',
      '',
    ].join('\n'),
    'node_modules/greeter/index.d.ts': 'export declare function greet(name: string): string\n',
    'src/module.tsx': [
      "import { greet } from 'greeter'",
      `console.log(greet('one'), greet('two'), '${'the module itself '.repeat(10)}')`,
      '',
    ].join('\n'),
    ...files,
  })
}

interface Row {
  readonly bytes: number
  readonly name: string
}

// The analysis as text: the size line, the heading and a row for each package, the estimate
// right-aligned, and the bytes no package accounts for last, under a dash.
function rowsOf(stdout: string): { size: string; heading: string; rows: Row[] } {
  const [size = '', heading = '', ...rest] = stdout.split('\n')
  assert.equal(rest.pop(), '')
  const widths = new Set(rest.map(line => /^ +\d+/.exec(line)?.[0].length))
  assert.equal(widths.size, 1, stdout)
  const rows = rest.map(line => {
    const found = /^ +(\d+) {2}(\S+)$/.exec(line)
    assert.ok(found !== null, line)
    return { bytes: Number(found[1]), name: found[2] ?? '' }
  })
  return { size, heading, rows }
}

// The size comes first, as build counts it, then each package's estimate, largest first, the
// module's own code under its package's name, with the dash's last, and they add up to the size.
// Nothing's written, so there's no dist until build makes one, whose module.js is that size.
test('analyzeShowsTheRealSizeThenEachPackagesEstimate', () => {
  const root = withDependency()
  const analysed = command(root, 'analyze')
  assert.equal(analysed.status, 0, analysed.stderr)
  assert.equal(analysed.stderr, '')
  assert.equal(existsSync(join(root, 'dist')), false)
  const built = command(root, 'build')
  assert.equal(built.status, 0, built.stderr)
  const bytes = readFileSync(join(root, 'dist', 'module.js')).length

  const { size, heading, rows } = rowsOf(analysed.stdout)
  assert.equal(size, `module.js is ${bytes} bytes. Bifrost allows up to 4 MiB.`)
  assert.equal(heading, 'Estimated bytes by package')
  assert.deepEqual(
    rows.map(row => row.name),
    ['greeter@2.0.0', 'demo-package@1.2.0', '-'],
  )
  const [greeter, own] = rows
  assert.ok((greeter?.bytes ?? 0) > (own?.bytes ?? 0), analysed.stdout)
  assert.equal(
    rows.reduce((sum, row) => sum + row.bytes, 0),
    bytes,
  )
})

// The JSON holds the same: the real size and the limit, each package with its version, whether it's
// the module's own and its estimatedBytes, and the estimatedBytes no package accounts for, which
// add up to the size, with the text's numbers.
test('analyzeInJsonGivesTheSameAsData', () => {
  const root = withDependency()
  const done = command(root, 'analyze', '--json')
  assert.equal(done.status, 0, done.stderr)
  assert.equal(done.stderr, '')
  const report = JSON.parse(done.stdout)
  const { rows } = rowsOf(command(root, 'analyze').stdout)
  const bytes = rows.reduce((sum, row) => sum + row.bytes, 0)
  const [greeter, own, unattributed] = rows
  assert.deepEqual(report, {
    schemaVersion: 1,
    outcome: 'analyzed',
    bytes,
    limit: 4 * 1_048_576,
    packages: [
      { package: 'greeter', version: '2.0.0', module: false, estimatedBytes: greeter?.bytes },
      { package: 'demo-package', version: '1.2.0', module: true, estimatedBytes: own?.bytes },
    ],
    unattributed: { estimatedBytes: unattributed?.bytes },
    diagnostics: [],
  })
})

// analyze runs no type check, so a module with a type error is still measured.
test('aTypeErrorDoesntStopAnalyze', () => {
  const root = tempModule(t, {
    'src/module.tsx': "const count: number = 'one'\nconsole.log(count)\n",
  })
  const done = command(root, 'analyze')
  assert.equal(done.status, 0, done.stderr)
  assert.match(done.stdout, /^module\.js is \d+ bytes\. Bifrost allows up to 4 MiB\.\n/)
})

// A bundle the build would refuse is refused here too, with the same findings but no head line,
// as analyze leaves every folder as it was anyway, and the same as JSON.
test('aBundleTheBuildRefusesIsRefusedWithItsFindings', () => {
  const code = "import { readFileSync } from 'node:fs'\nconsole.log(readFileSync)\n"
  const root = tempModule(t, { 'src/module.tsx': code })
  const done = command(root, 'analyze')
  assert.equal(done.status, 1)
  assert.equal(done.stdout, '')
  assert.match(done.stderr, /^src\/module\.tsx - BF-INP-007: /)
  assert.doesNotMatch(done.stderr, /Build failed/)
  const asJSON = command(root, 'analyze', '--json')
  assert.equal(asJSON.status, 1)
  const report = JSON.parse(asJSON.stdout)
  assert.equal(report.outcome, 'refused')
  assert.deepEqual(
    report.diagnostics.map((each: { code: string }) => each.code),
    ['BF-INP-007'],
  )
})

// What the bundler says that doesn't stop it goes to stderr as build shows it, and the analysis
// still goes to stdout.
test('aBundlerWarningIsShownBesideTheAnalysis', () => {
  const root = tempModule(t, { 'src/module.tsx': "console.log(eval('1'))\n" })
  const done = command(root, 'analyze')
  assert.equal(done.status, 0, done.stderr)
  assert.match(done.stderr, /EVAL/)
  assert.match(done.stdout, /^module\.js is \d+ bytes\./)
})

// A module.js over the limit is what analyze is for, so it's analysed all the same, with the real
// size against the limit, and exits 0.
test('aModuleOverTheLimitIsStillAnalysed', { timeout: 60_000 }, () => {
  // Random text doesn't shrink, so the bundle is as big as the string.
  const text = randomBytes(3_200_000).toString('base64')
  const root = tempModule(t, { 'src/module.tsx': `console.log(${JSON.stringify(text)})` })
  const done = command(root, 'analyze', '--json')
  assert.equal(done.status, 0, done.stderr)
  const report = JSON.parse(done.stdout)
  assert.ok(report.bytes > report.limit, `${report.bytes}`)
  const estimates = report.packages.map((each: { estimatedBytes: number }) => each.estimatedBytes)
  const total = estimates.reduce((sum: number, each: number) => sum + each, 0)
  assert.equal(total + report.unattributed.estimatedBytes, report.bytes)
})

// analyze takes --json and nothing else, as it has no check to allow anything through.
test.each([
  { args: 'analyze --allow-unchecked' },
  { args: 'analyze src' },
  { args: 'analyze --json --json' },
])('$args is a usage it does not take', ({ args }) => {
  const done = command(tempModule(t), ...args.split(' '))
  assert.equal(done.status, 2)
  assert.equal(done.stderr, `${usage}\n`)
})
