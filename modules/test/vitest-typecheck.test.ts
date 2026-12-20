// Holds the rule that only Vitest's exit status says whether a run passed, on a throwaway project
// in the workspace, so the real projects are never touched. Vitest's type-check mode is
// experimental and its summaries mislead: when a type project's tsc can't run, the run exits with
// 1 while the counts say the type tests passed and the JSON says success. Each case runs straight
// through Vitest, as pnpm test ends, and through scripts/vitest-partial.ts, as the partial
// commands do. If a new Vitest changes any of this, a test here says so.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { afterAll, beforeAll, test } from 'vitest'

const workspace = join(import.meta.dirname, '..')
const vitest = fileURLToPath(new URL('vitest.mjs', import.meta.resolve('vitest/package.json')))
const partial = join(workspace, 'scripts', 'vitest-partial.ts')
let fixture = ''

// The test's own environment less Vitest's variables, such as VITEST and VITEST_WORKER_ID, so the
// Vitest it starts runs as it would from a shell rather than as one of this run's workers.
const outsideVitest = Object.fromEntries(
  Object.entries(process.env).filter(([key]) => !key.startsWith('VITEST')),
)

// A config whose one project is a type project over the given files with the given tsconfig.
const config = (tsconfig: string, include: string[]) =>
  `export default ${JSON.stringify({
    test: {
      projects: [
        {
          test: {
            name: 'fixture:types',
            typecheck: { enabled: true, only: true, tsconfig, include },
          },
        },
      ],
    },
  })}\n`

// A tsconfig over the given files. It skips checking declaration files, as Vitest's own name a
// few globals, such as AbortSignal, that a program without Node's types hasn't got.
const tsconfig = (include: string[]) =>
  `${JSON.stringify({
    compilerOptions: {
      strict: true,
      noEmit: true,
      module: 'nodenext',
      moduleResolution: 'nodenext',
      lib: ['es2022'],
      types: [],
      skipLibCheck: true,
    },
    include,
  })}\n`

// Inside the workspace, so Vitest, its types and tsc resolve as they do for the real projects,
// and not in a dot folder, which Vitest's search skips.
beforeAll(() => {
  fixture = mkdtempSync(join(workspace, 'vitest-typecheck-'))
  const files = {
    'holds.json': tsconfig(['holds.test-d.ts']),
    'broken.json': tsconfig(['holds.test-d.ts', 'broken.test-d.ts']),
    'holds.test-d.ts':
      "import { expectTypeOf, test } from 'vitest'\n\n" +
      "test('aGuaranteeThatHolds', () => {\n  expectTypeOf<'a'>().toEqualTypeOf<'a'>()\n})\n",
    'broken.test-d.ts':
      "import { expectTypeOf, test } from 'vitest'\n\n" +
      "test('aBrokenGuarantee', () => {\n  expectTypeOf<'a'>().toEqualTypeOf<'b'>()\n})\n",
    'holds.config.ts': config('holds.json', ['holds.test-d.ts']),
    'missing.config.ts': config('missing.json', ['holds.test-d.ts']),
    'broken.config.ts': config('broken.json', ['holds.test-d.ts', 'broken.test-d.ts']),
  }
  for (const [name, text] of Object.entries(files)) writeFileSync(join(fixture, name), text)
})

afterAll(() => {
  if (fixture !== '') rmSync(fixture, { recursive: true, force: true })
})

interface Summary {
  success: boolean
  numFailedTests: number
  testResults: { assertionResults: { title: string; status: string }[] }[]
}

// Runs Vitest on one of the fixture's configs, straight or through the partial-run script, with
// the JSON written beside it, and gives the exit status, the output and the JSON.
function run(name: string, through: 'vitest' | 'partial') {
  const json = join(fixture, `${name}-${through}.json`)
  const args = ['run', '--root', fixture, '--config', join(fixture, `${name}.config.ts`)]
  const reporters = ['--reporter=default', '--reporter=json', `--outputFile.json=${json}`]
  const done = spawnSync(
    process.execPath,
    [through === 'vitest' ? vitest : partial, ...args, ...reporters],
    { cwd: workspace, encoding: 'utf8', env: { ...outsideVitest, NO_COLOR: '1' } },
  )
  const summary = JSON.parse(readFileSync(json, 'utf8')) as Summary
  return { status: done.status, output: done.stdout + done.stderr, summary }
}

const titles = (summary: Summary, status: string) =>
  summary.testResults.flatMap(file =>
    file.assertionResults.filter(each => each.status === status).map(each => each.title),
  )

// The control: the fixture works, so the failures below come from what each case breaks.
test('aTypeProjectThatHoldsPassesWithExitStatus0', () => {
  for (const through of ['vitest', 'partial'] as const) {
    const { status, summary, output } = run('holds', through)
    assert.equal(status, 0, output)
    assert.equal(summary.success, true)
    assert.deepEqual(titles(summary, 'passed'), ['aGuaranteeThatHolds'])
  }
})

// Only the exit status says this run failed: the counts and the JSON both read as passed.
test('aMissingTsconfigFailsOnlyByTheExitStatus', () => {
  for (const through of ['vitest', 'partial'] as const) {
    const { status, summary, output } = run('missing', through)
    assert.equal(status, 1, output)
    assert.match(output, /TS5058/)
    assert.equal(summary.success, true)
    assert.equal(summary.numFailedTests, 0)
    assert.deepEqual(titles(summary, 'passed'), ['aGuaranteeThatHolds'])
  }
})

test('aBrokenGuaranteeFailsNamingItsTest', () => {
  for (const through of ['vitest', 'partial'] as const) {
    const { status, summary, output } = run('broken', through)
    assert.equal(status, 1, output)
    assert.match(output, /aBrokenGuarantee/)
    assert.deepEqual(titles(summary, 'failed'), ['aBrokenGuarantee'])
    assert.deepEqual(titles(summary, 'passed'), ['aGuaranteeThatHolds'])
  }
})
