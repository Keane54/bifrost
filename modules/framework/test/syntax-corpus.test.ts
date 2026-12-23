// Builds every form in the syntax corpus through the build's own bundle step, from a dependency
// and from the module's own source, and holds each to its verdict in syntax-corpus.ts: the build
// passes it, the guard or the build refuses it with the BF code and the name of the form, at its
// place and with the package it came from, or Rolldown refuses the bundle with its own code. So
// the guard is checked against what the bundler really leaves in module.js, and a change of
// bundler or Rolldown version that keeps a form it used to lower shows here. Vitest runs this file
// as it is: pnpm exec vitest run framework/test/syntax-corpus.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import { afterAll, test } from 'vitest'
import { bundleChecked } from '../src/build/module-build.ts'
import type { Finding } from '../src/format.ts'
import type { Form } from './syntax-corpus.ts'
import { forms } from './syntax-corpus.ts'

const top = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-corpus-')))
afterAll(() => rmSync(top, { recursive: true, force: true }))

const write = (path: string, text: string) => {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text.replaceAll('<U+2028>', String.fromCharCode(0x2028)))
}

// A module that runs the form, in a folder of its own: the form as its dependency syn-dep, or as
// its own src/form.ts.
function moduleFor(form: Form, variant: 'dependency' | 'source'): string {
  const root = join(top, `${form.id}-${variant}`)
  const text = [...(form.cjs ?? form.esm ?? []), ''].join('\n')
  write(
    join(root, 'package.json'),
    JSON.stringify({ name: 'corpus', dependencies: { 'syn-dep': '1.0.0' } }),
  )
  write(join(root, 'tsconfig.json'), JSON.stringify(form.tsconfig ?? { compilerOptions: {} }))
  const from = variant === 'dependency' ? 'syn-dep' : './form.ts'
  write(join(root, 'src', 'module.ts'), `import { run } from '${from}'\nconsole.log(run())\n`)
  const folder =
    variant === 'dependency' ? join(root, 'node_modules', 'syn-dep') : join(root, 'src')
  if (variant === 'dependency') {
    const type = form.cjs === undefined ? 'module' : 'commonjs'
    const json = { name: 'syn-dep', version: '1.0.0', type, main: 'index.js' }
    write(join(folder, 'package.json'), JSON.stringify(json))
  }
  write(join(folder, variant === 'dependency' ? 'index.js' : 'form.ts'), text)
  for (const [name, body] of Object.entries(form.files ?? {})) write(join(folder, name), body)
  return root
}

// What the build did, as a verdict: pass, the BF code with the forms it named, the code alone for
// a refusal with no form, or Rolldown's code for a bundle it refused.
function verdictOf(findings: readonly Finding[]): string {
  const refused = findings.filter(each => each.level !== 'warn')
  const rolldown = refused.find(each => each.level === 'error')
  if (rolldown !== undefined) return String(rolldown.code)
  const [first] = refused
  if (first === undefined) return 'pass'
  const named = [
    ...new Set(refused.map(each => each.form).filter(each => each !== undefined)),
  ].sort()
  return named.length === 0 ? String(first.code) : `${first.code}:${named.join(',')}`
}

async function build(root: string): Promise<{ verdict: string; findings: readonly Finding[] }> {
  try {
    const { findings } = await bundleChecked({ root, entry: 'src/module.ts' })
    return { verdict: verdictOf(findings), findings }
  } catch (error) {
    const findings = (error as { findings?: readonly Finding[] }).findings
    if (findings === undefined) throw error
    return { verdict: verdictOf(findings), findings }
  }
}

const cases = forms.flatMap(form => [
  { id: form.id, variant: 'dependency' as const, expected: form.dependency, form },
  ...(form.cjs !== undefined || form.source === 'skip'
    ? []
    : [
        { id: form.id, variant: 'source' as const, expected: form.source ?? form.dependency, form },
      ]),
])

test.each(cases)('$id from the $variant: $expected', async ({ form, variant, expected }) => {
  const { verdict, findings } = await build(moduleFor(form, variant))
  assert.equal(verdict, expected, JSON.stringify(findings, null, 2))
})

// A refusal says where the form is, in the module's own source or in the dependency, and names
// the package and version it came from, so an author knows whose code it is.
test('aRefusalSaysWhereTheFormIsAndWhoseCodeItIs', async () => {
  const decorators = forms.find(each => each.id === 'decorators-class')
  assert.ok(decorators !== undefined)
  const where = async (variant: 'dependency' | 'source') => {
    const { findings } = await build(moduleFor({ ...decorators, id: `where-${variant}` }, variant))
    const [found] = findings
    return {
      file: found?.file,
      line: found?.line,
      message: found?.message,
      package: found?.package,
      version: found?.version,
    }
  }
  assert.deepEqual(await where('dependency'), {
    file: 'node_modules/syn-dep/index.js',
    line: 2,
    message: "macOS 26.0 can't run decorators in module.js.",
    package: 'syn-dep',
    version: '1.0.0',
  })
  assert.deepEqual(await where('source'), {
    file: 'src/form.ts',
    line: 2,
    message: "macOS 26.0 can't run decorators in module.js.",
    package: undefined,
    version: undefined,
  })
})
