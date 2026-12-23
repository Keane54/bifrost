// A hook Node loads with --import ahead of the bifrost-module command, or of a test's own script,
// for the tests that follow one module through every entry point: entry-points.test.ts with the
// framework's source, and create-module's clean-machine test with the packed framework's lib/. It
// changes two things, both only in the process it's loaded into, and both by URL, so it works the
// same for src/ and lib/.
//
// The framework's generated catalogue loses the capabilities BIFROST_TEST_BELOW_BASELINE lists
// (slack,notify) from its framework baseline, as a host from before them would have it. Every call
// on the real client is in today's baseline, so without this no call can be past a module's
// minimum, and BF-CAP-001 and a planned raise can't happen through the command at all.
//
// With BIFROST_TEST_RECORD naming a file, ModuleCompiler becomes a recording adapter around the
// shared one: each check and simulate runs exactly as it would, and a line of JSON for it goes to
// the file, with what it was asked and the code, operation and place of each diagnostic it gave.
// Opening one notes whether it was given the framework's own catalogue and SDK.
import { registerHooks } from 'node:module'

const below = (process.env.BIFROST_TEST_BELOW_BASELINE ?? '').split(',').filter(name => name !== '')
const record = process.env.BIFROST_TEST_RECORD ?? ''
// The query that asks for the module as it is, which the hook passes on untouched.
const real = '?bifrost-real'

registerHooks({
  load(url, context, nextLoad) {
    if (url.includes('?')) return nextLoad(url, context)
    if (below.length > 0 && /\/client\/generated\/catalogue\.[jt]s$/.test(url)) {
      return { format: 'module', source: olderCatalogue(url), shortCircuit: true }
    }
    if (record !== '' && /\/build\/compiler\/index\.[jt]s$/.test(url)) {
      return { format: 'module', source: recordingCompiler(url), shortCircuit: true }
    }
    return nextLoad(url, context)
  },
})

// The generated catalogue with each listed capability left out of every framework baseline, which
// the compiler reads as revision 0. Everything else is the real module's.
function olderCatalogue(url: string): string {
  const from = JSON.stringify(`${url}${real}`)
  return [
    `import { catalogue as generated } from ${from}`,
    `export * from ${from}`,
    `const below = ${JSON.stringify(below)}`,
    'const baselines = Object.fromEntries(',
    '  Object.entries(generated.baselines).map(([framework, revisions]) => [',
    '    framework,',
    '    Object.fromEntries(Object.entries(revisions).filter(([name]) => !below.includes(name))),',
    '  ]),',
    ')',
    'export const catalogue = { ...generated, baselines }',
    '',
  ].join('\n')
}

// The compiler's entry with ModuleCompiler swapped for a subclass that notes each call.
function recordingCompiler(url: string): string {
  const from = JSON.stringify(`${url}${real}`)
  return [
    "import { appendFileSync } from 'node:fs'",
    `import { ModuleCompiler as Shared, frameworkCatalogue, frameworkSdk } from ${from}`,
    `export * from ${from}`,
    `const file = ${JSON.stringify(record)}`,
    "const note = entry => appendFileSync(file, JSON.stringify(entry) + '\\n')",
    'const brief = each => ({',
    '  code: each.code,',
    '  operation: each.operation ?? null,',
    '  file: each.file ?? null,',
    '  line: each.line ?? null,',
    '  column: each.column ?? null,',
    '})',
    'export class ModuleCompiler extends Shared {',
    '  constructor(options) {',
    '    super(options)',
    '    const own = options.catalogue === frameworkCatalogue && options.sdk === frameworkSdk',
    "    note({ call: 'open', framework: own })",
    '  }',
    '  async check(module, options) {',
    "    return this.noted({ call: 'check', module }, () => super.check(module, options))",
    '  }',
    '  async simulate(module, changes, options) {',
    "    const asked = { call: 'simulate', module, changes }",
    '    return this.noted(asked, () => super.simulate(module, changes, options))',
    '  }',
    '  async noted(asked, run) {',
    '    try {',
    '      const result = await run()',
    '      note({ ...asked, diagnostics: result.diagnostics.map(brief) })',
    '      return result',
    '    } catch (error) {',
    '      note({ ...asked, threw: error?.name ?? String(error) })',
    '      throw error',
    '    }',
    '  }',
    '}',
    '',
  ].join('\n')
}
