// Measures what each B3 candidate costs, with the framework's own build, and prints a row per SDK:
// the bundle of a module that only takes bifrost, with today's framework for reference, the
// bundle of the author examples, the B3 runtime files minified (the client builder, the inventory
// reader and the baseline table, which C2 needs whichever candidate wins, with the candidate's
// helper), the helper alone, the lines of the candidate's types, and the lines of code in the
// compiler's declarations for Slack 1. Sizes are bytes, raw / gzipped.
//
// Usage: node src/b3/sizes.ts, once the framework's lib is built (pnpm build), as the row for
// today's framework bundles it.
import { mkdirSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'

import { clientDeclarations } from '../../../framework/src/build/compiler/declarations.ts'
import { bundle } from '../../../framework/src/build/index.ts'
import { bundleTarget } from '../../../framework/src/build/module-build.ts'
import type { Candidate } from './emit.ts'
import { candidates, compilerCatalogue, model } from './emit.ts'
import { buildSdk, exampleFiles, moduleProject, removeWorkspace, workspace } from './workspace.ts'

// esbuild is the framework's, as the lab doesn't install its own.
const framework = join(import.meta.dirname, '..', '..', '..', 'framework')
const { transformSync } = createRequire(join(framework, 'package.json'))(
  'esbuild',
) as typeof import('../../../framework/node_modules/esbuild/lib/main.js')

const onlyBifrost = {
  'src/module.tsx': [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    'Object.assign(globalThis, { bifrost })',
    '',
  ].join('\n'),
}

// The files each candidate adds to the client's runtime.
const runtimeFiles: Record<Candidate, readonly string[]> = {
  supports: ['b3-client.js', 'b3-support.js', 'b3-tables.js', 'b3-supports.js'],
  'with-options': ['b3-client.js', 'b3-support.js', 'b3-tables.js', 'b3-with-options.js'],
  revision: ['b3-client.js', 'b3-support.js', 'b3-tables.js', 'b3-revision.js'],
  separate: ['b3-client.js', 'b3-support.js', 'b3-tables.js'],
}

// The files each candidate adds that hold its types, hand-written and generated. The helpers hold
// runtime code too, which typeLines leaves out.
const typeFiles: Record<Candidate, readonly string[]> = {
  supports: ['b3-surface.ts', 'b3-options.ts', 'b3-supports.ts'],
  'with-options': ['b3-surface.ts', 'b3-with-options.ts'],
  revision: ['b3-surface.ts', 'b3-options.ts', 'b3-revision.ts'],
  separate: ['b3-surface.ts'],
}

const size = (text: string) => `${Buffer.byteLength(text)} / ${gzipSync(text).length}`
// Lines of code, leaving out blank lines and comments.
const lines = (text: string) =>
  text.split('\n').filter(line => line.trim() !== '' && !line.trim().startsWith('//')).length
// Lines of types: every line of a top-level type, interface, import type or declare, and none of
// the runtime code beside them, such as a function, a const or an import of values. A statement
// runs from a line that starts at the margin to the next one, and a closing bracket at the margin,
// as in `) => R` or `>(revision: R)`, still belongs to the statement it closes.
function typeLines(text: string): number {
  let types = false
  let count = 0
  for (const line of text.split('\n')) {
    if (line.trim() === '' || line.trim().startsWith('//')) continue
    const starts = !/^[\s)\]}>]/.test(line)
    if (starts) types = /^(export )?(type|interface|declare) |^import type /.test(line)
    if (types) count += 1
  }
  return count
}
const minified = (code: string) =>
  transformSync(code, { minify: true, format: 'esm', target: bundleTarget }).code

const root = workspace()
try {
  const rows: string[] = []
  // The same module against today's framework, as the workspace's own build made it.
  const real = join(root, 'modules', 'today')
  mkdirSync(join(real, 'node_modules', '@bifrost-modules'), { recursive: true })
  mkdirSync(join(real, 'src'), { recursive: true })
  symlinkSync(framework, join(real, 'node_modules', '@bifrost-modules', 'module-framework'))
  for (const [path, text] of Object.entries(onlyBifrost)) writeFileSync(join(real, path), text)
  rows.push(`| today's framework | ${size(await bundle({ root: real }))} | | | | | |`)
  for (const candidate of candidates) {
    const examples = moduleProject(root, candidate, `examples-${candidate}`, {
      files: exampleFiles(candidate),
    })
    const only = moduleProject(root, candidate, `only-${candidate}`, { files: onlyBifrost })
    const sdk = buildSdk(root, candidate)
    const read = (name: string) => readFileSync(join(sdk, 'lib', 'client', name), 'utf8')
    const runtime = runtimeFiles[candidate].map(name => minified(read(name))).join('')
    const helper = runtimeFiles[candidate]
      .slice(3)
      .map(name => minified(read(name)))
      .join('')
    const types = typeFiles[candidate]
      .map(name => typeLines(readFileSync(join(sdk, 'src', 'client', name), 'utf8')))
      .reduce((sum, count) => sum + count, 0)
    const made = model(candidate)
    const { catalogue, sdk: binding } = compilerCatalogue(made, { slack: 1 })
    const minimums = Object.fromEntries(catalogue.capabilities.map(each => [each.name, 1]))
    const declarations = lines(clientDeclarations(catalogue, binding, minimums).text)
    const [alone, all] = [await bundle({ root: only }), await bundle({ root: examples })]
    rows.push(
      `| ${candidate} | ${size(alone)} | ${size(all)} | ${size(runtime)} | ${size(helper)} ` +
        `| ${types} | ${declarations} |`,
    )
  }
  const columns = ['SDK', 'Only bifrost', 'Examples', 'B3 runtime', 'Helper', 'Types', 'Compiler']
  console.log(`| ${columns.join(' | ')} |`)
  console.log('| --- | --- | --- | --- | --- | --- | --- |')
  for (const row of rows) console.log(row)
} finally {
  removeWorkspace(root)
}
