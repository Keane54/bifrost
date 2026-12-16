// Checks core.json and every capability spec it lists against the wire lock, then writes the
// Swift, the TypeScript, the tables in docs/behaviour/modules.md, which has to be there, and the
// lock they describe. A change that would break a module that's already installed writes nothing
// and fails, with --check or without. --check writes nothing either way and fails listing each
// file that's stale, which check.sh's capabilities step runs.
//
// The lock it checks against is wire.lock.json as the --base commit has it, which CI sets to the
// PR's base or the commit before the push, so a lock rewritten in the same change can't vouch for
// itself. Without --base it uses origin/main where this branch left it, and with no origin/main,
// or a base from before the lock, it says so and checks against the checkout's lock.
//
// Usage: node modules/protocol/generate.ts [--check] [--base <git ref>]
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { BaseError, defaultBase } from './src/base.ts'
import { SpecError } from './src/check.ts'
import { OutputError } from './src/outputs.ts'
import { run } from './src/run.ts'

const usage = 'usage: node modules/protocol/generate.ts [--check] [--base <git ref>]'
let check: boolean
let given: string | undefined
try {
  const { values } = parseArgs({
    options: { check: { type: 'boolean' }, base: { type: 'string' } },
  })
  check = values.check === true
  given = values.base
} catch (error) {
  console.error(`${(error as Error).message}\n${usage}`)
  process.exit(2)
}

const repo = join(import.meta.dirname, '..', '..')
try {
  const result = run(import.meta.dirname, repo, check, { base: given ?? defaultBase(repo) })
  const short = result.base?.commit.slice(0, 12)
  const named = given === undefined ? `origin/main where this branch left it (${short})`
    : `${given} (${short})`
  if (result.base === undefined) {
    console.log('There\'s no origin/main to compare with, so this checked the specs against the ' +
      'checkout\'s wire.lock.json only.')
  } else if (!result.base.hadLock) {
    console.log(`${named} has no wire.lock.json yet, so this checked the specs against the ` +
      'checkout\'s lock only.')
  } else {
    console.log(`Checked the specs against wire.lock.json at ${named}.`)
  }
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
  if (!(error instanceof SpecError) && !(error instanceof OutputError) &&
    !(error instanceof BaseError)) {
    throw error
  }
  console.error(error.message)
  process.exit(1)
}
