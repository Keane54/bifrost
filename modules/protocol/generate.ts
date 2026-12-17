// Works out the revision of core.json and of every capability spec it lists against the wire
// lock at a base commit, then writes the Swift, the TypeScript, the tables in
// docs/behaviour/modules.md, which has to be there, and the lock they describe. A change that
// would break a module that's already installed writes nothing and fails, with --check or
// without, and prints each thing it refuses once, by the spec file to edit. --check writes
// nothing either way and fails listing each file that's stale, which check.sh's capabilities step
// runs. Both print what the change does to each revision first.
//
// The base is wire.lock.json as the --base commit has it, which CI sets to the PR's base or the
// commit before the push, so a lock rewritten in the same change can't vouch for itself. In CI
// (CI=true) --base is a must. Without it a local run uses origin/main where this branch left it,
// and with no origin/main it says so and takes the checkout's lock as the base. A base that
// really has no lock only stands for the lock's first commit, so the checkout's lock then has to
// be the reviewed seed. A change that moves the protocol folder names where the base had the lock
// with --base-lock, a path from the repo's root. When GitHub's GITHUB_STEP_SUMMARY is set,
// anything refused or needing review, and a base without a lock, also go in the step summary
// under headings of their own.
//
// Usage: node modules/protocol/generate.ts [--check] [--base <git ref>] [--base-lock <path>]
import { appendFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { BaseError, chosenBase } from './src/base.ts'
import { SpecError } from './src/check.ts'
import { OutputError } from './src/outputs.ts'
import { stepSummary, summaryLines } from './src/plan.ts'
import { run } from './src/run.ts'

const usage = 'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>]'
let check: boolean
let given: string | undefined
let baseLock: string | undefined
try {
  const { values } = parseArgs({
    options: {
      check: { type: 'boolean' }, base: { type: 'string' }, 'base-lock': { type: 'string' },
    },
  })
  check = values.check === true
  given = values.base
  baseLock = values['base-lock']
} catch (error) {
  console.error(`${(error as Error).message}\n${usage}`)
  process.exit(2)
}

const repo = join(import.meta.dirname, '..', '..')
try {
  const base = chosenBase(repo, given, process.env.CI === 'true')
  const result = run(import.meta.dirname, repo, check, { base, baseLock })
  const short = result.base?.commit.slice(0, 12)
  const named = given === undefined ? `origin/main where this branch left it (${short})`
    : `${given} (${short})`
  if (result.base === undefined) {
    console.log('There\'s no origin/main to compare with, so this took the checkout\'s ' +
      'wire.lock.json as the base.')
  } else if (!result.base.hadLock) {
    console.log(`${named} has no wire.lock.json yet, so this is the lock's first commit and ` +
      'took the checkout\'s lock as the base.')
  } else if (result.base.movedFrom !== undefined) {
    console.log(`Checked the specs against ${result.base.movedFrom} at ${named}.`)
  } else {
    console.log(`Checked the specs against wire.lock.json at ${named}.`)
  }
  for (const line of summaryLines(result.plan)) console.log(line)
  const summary = stepSummary(result.plan, result.breaches, result.base?.hadLock === false)
  const summaryFile = process.env.GITHUB_STEP_SUMMARY
  if (summary !== '' && summaryFile !== undefined && summaryFile !== '') {
    appendFileSync(summaryFile, summary)
  }
  const count = result.specs === 1 ? '1 capability spec' : `${result.specs} capability specs`
  if (result.breaches.length > 0) {
    // Each breach once, by the spec file to edit, as the summary above leaves them out.
    for (const breach of result.breaches) console.error(breach)
    console.error('Nothing was written. Undo these changes, or add the new call or limit ' +
      'beside the old one.')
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
