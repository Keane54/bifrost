// Checks core.json and every capability spec it lists against wire.lock.json, then writes the
// Swift, the TypeScript, the tables in docs/behaviour/modules.md, which has to be there, and the
// lock they describe. A change that would break a module that's already installed writes nothing
// and fails, with --check or without. --check writes nothing either way and fails listing each
// file that's stale, which check.sh's capabilities step runs.
//
// Usage: node modules/protocol/generate.ts [--check]
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { SpecError } from './src/check.ts'
import { OutputError } from './src/outputs.ts'
import { run } from './src/run.ts'

let check: boolean
try {
  check = parseArgs({ options: { check: { type: 'boolean' } } }).values.check === true
} catch (error) {
  console.error(`${(error as Error).message}\nusage: node modules/protocol/generate.ts [--check]`)
  process.exit(2)
}

try {
  const result = run(import.meta.dirname, join(import.meta.dirname, '..', '..'), check)
  const count = result.specs === 1 ? '1 capability spec' : `${result.specs} capability specs`
  if (result.breaches.length > 0) {
    for (const breach of result.breaches) console.error(`wire.lock.json: ${breach}`)
    console.error('Nothing was written. A change that breaks installed modules needs a new ' +
      'framework number rather than a spec edit.')
    process.exit(1)
  }
  if (check && result.stale.length > 0) {
    for (const path of result.stale) console.error(`stale: ${path}`)
    console.error('Run node modules/protocol/generate.ts and commit what it writes.')
    process.exit(1)
  }
  for (const path of result.written) console.log(`wrote ${path}`)
  for (const path of result.removed) console.log(`removed ${path}`)
  console.log(`checked core.json and ${count}, and every generated file is up to date`)
} catch (error) {
  if (!(error instanceof SpecError) && !(error instanceof OutputError)) throw error
  console.error(error.message)
  process.exit(1)
}
