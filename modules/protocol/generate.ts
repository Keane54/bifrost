// Checks core.json and every capability spec it lists. Once the emitters land it also writes the
// Swift, the TypeScript, the examples and the docs tables they describe, and --check only looks
// for stale output, but until then both ways just check the specs and write nothing.
//
// Usage: node modules/protocol/generate.ts [--check]
import { parseArgs } from 'node:util'

import { loadSpecs, SpecError } from './src/check.ts'

try {
  parseArgs({ options: { check: { type: 'boolean' } } })
} catch (error) {
  console.error(`${(error as Error).message}\nusage: node modules/protocol/generate.ts [--check]`)
  process.exit(2)
}

try {
  const { specs } = loadSpecs(import.meta.dirname)
  const count = specs.length === 1 ? '1 capability spec' : `${specs.length} capability specs`
  console.log(`checked core.json and ${count}`)
} catch (error) {
  if (!(error instanceof SpecError)) throw error
  console.error(error.message)
  process.exit(1)
}
