// B3's type evidence for each candidate, against its SDK built from the real generator's output and
// checked by the real module compiler at the baseline: every line of the candidate's case file
// gives exactly the diagnostics written beside it, the six author examples compile clean, and an
// editor's plain tsc sees the baseline's types too.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, test } from 'vitest'

import { OptionCompiler } from '../src/b3/compiler.ts'
import type { Candidate } from '../src/b3/emit.ts'
import { candidates } from '../src/b3/emit.ts'
import { expectations, foundIn } from '../src/b3/expect.ts'
import { fixtureRoot } from '../src/b3/fixture.ts'
import { exampleFiles, moduleProject, removeWorkspace, workspace } from '../src/b3/workspace.ts'

const tsc = join(import.meta.dirname, '..', 'node_modules', '.bin', 'tsc')
let root = ''

beforeAll(() => {
  root = workspace()
})

afterAll(() => removeWorkspace(root))

const unavailableError =
  "error TS2322: Type 'string' is not assignable to type " +
  '\'Unavailable<"slack.history", "cursor", 2>\'.'

const caseText = (candidate: Candidate) =>
  readFileSync(join(fixtureRoot, 'cases', `${candidate}.ts`), 'utf8')

for (const candidate of candidates) {
  test(`${candidate}: each case gives exactly what it expects at the baseline`, async () => {
    const text = caseText(candidate)
    const folder = moduleProject(root, candidate, `cases-${candidate}`, {
      files: { 'src/module.tsx': 'export {}\n', 'src/cases.ts': text },
    })
    const { minimums, diagnostics } = await new OptionCompiler(candidate).check({ root: folder })
    assert.equal(minimums.slack, 1)
    assert.deepEqual(foundIn(diagnostics, 'src/cases.ts'), expectations(text))
    assert.deepEqual(
      diagnostics.filter(each => each.file !== 'src/cases.ts'),
      [],
    )
  })

  test(`${candidate}: the six author examples compile clean at the baseline`, async () => {
    const folder = moduleProject(root, candidate, `examples-${candidate}`, {
      files: exampleFiles(candidate),
    })
    const { diagnostics } = await new OptionCompiler(candidate).check({ root: folder })
    assert.deepEqual(diagnostics, [])
  })

  test(`${candidate}: an editor's plain tsc sees the baseline's types`, () => {
    const folder = moduleProject(root, candidate, `editor-${candidate}`, {
      files: exampleFiles(candidate, true),
    })
    const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
      cwd: folder,
      encoding: 'utf8',
    })
    assert.equal(done.status, 2)
    // withOptions' gate is never, which TypeScript shows as undefined while
    // exactOptionalPropertyTypes is off, and supports' and atRevision's is Unavailable.
    const expected = {
      separate: "error TS2722: Cannot invoke an object which is possibly 'undefined'.",
      'with-options': "error TS2322: Type 'string' is not assignable to type 'undefined'.",
      supports: unavailableError,
      revision: unavailableError,
    }[candidate]
    assert.ok(done.stdout.includes(expected), done.stdout)
  })
}

// withOptions' gate is never with exactOptionalPropertyTypes on as well, where TypeScript reads
// an optional never as never rather than undefined: the same lines give the same diagnostics, and
// the function withOptions hands back still fits where the baseline's is asked for.
test('with-options: each case gives the same with exactOptionalPropertyTypes on', async () => {
  const text = caseText('with-options')
  const folder = moduleProject(root, 'with-options', 'cases-exact', {
    files: { 'src/module.tsx': 'export {}\n', 'src/cases.ts': text },
  })
  const tsconfig = JSON.parse(readFileSync(join(folder, 'tsconfig.json'), 'utf8'))
  tsconfig.compilerOptions.exactOptionalPropertyTypes = true
  writeFileSync(join(folder, 'tsconfig.json'), JSON.stringify(tsconfig))
  const { diagnostics } = await new OptionCompiler('with-options').check({ root: folder })
  assert.deepEqual(foundIn(diagnostics, 'src/cases.ts'), expectations(text))
  assert.deepEqual(
    diagnostics.filter(each => each.file !== 'src/cases.ts'),
    [],
  )
  // The setting took: plain tsc now reads the gate as never.
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: folder,
    encoding: 'utf8',
  })
  assert.ok(done.stdout.includes("Type 'string' is not assignable to type 'never'."), done.stdout)
})

// The gate B3 started from, `cursor?: never`, refuses the same inline and variable cases as
// Unavailable, but TypeScript's error only says 'undefined', and a function that takes cursor
// still fits a variable of the baseline's type. Unavailable names what it stands for and gives
// that fit up, which is why withOptions, the chosen candidate, went back to never, with its
// option errors found through the checker instead (classify.ts).
test('neverRefusesTheSameButSaysLessThanUnavailable', () => {
  const folder = join(root, 'never-gate')
  mkdirSync(join(folder, 'src'), { recursive: true })
  writeFileSync(
    join(folder, 'tsconfig.json'),
    JSON.stringify({
      compilerOptions: { strict: true, target: 'es2022', lib: ['es2022'], types: [], noEmit: true },
      include: ['src'],
    }),
  )
  writeFileSync(
    join(folder, 'src', 'gate.ts'),
    [
      'declare const unavailable: unique symbol',
      'interface Unavailable<C, O, S> { readonly [unavailable]: [C, O, S] }',
      'type Never = (channel: string, given?: { cursor?: never }) => void',
      "type Named = (channel: string, given?: { cursor?: Unavailable<'h', 'cursor', 2> }) => void",
      'type Proven = (channel: string, given?: { cursor?: string }) => void',
      'declare const never: Never, named: Named, proven: Proven, cursor: string',
      'const options = { cursor }',
      'never("c", { cursor })',
      'never("c", options)',
      'named("c", { cursor })',
      'named("c", options)',
      'export const fitsNever: Never = proven',
      'export const fitsNamed: Named = proven',
      '',
    ].join('\n'),
  )
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: folder,
    encoding: 'utf8',
  })
  const errors = done.stdout.split('\n').filter(line => line.startsWith('src/'))
  assert.deepEqual(
    errors.map(line => line.replace(/^src\/gate\.ts\((\d+),\d+\): error (TS\d+).*$/, '$1 $2')),
    ['8 TS2322', '9 TS2345', '10 TS2322', '11 TS2345', '13 TS2322'],
  )
  assert.ok(errors[0]?.endsWith("Type 'string' is not assignable to type 'undefined'."))
  assert.ok(errors[2]?.includes('Unavailable<"h", "cursor", 2>'))
})
