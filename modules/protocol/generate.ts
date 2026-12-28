// Works out the revision of core.json and of every capability spec it lists against the wire
// lock at a base commit, then writes the Swift, the TypeScript, the tables in
// docs/behaviour/modules.md, which has to be there, and the lock they describe. A change that
// would take something a release shipped away from a module that's already installed writes
// nothing and fails, with --check or without, whatever the base has, and prints each thing it
// refuses once, by the spec file to edit. What only the base has can still go, and shows as
// needing review. --check writes nothing either way and fails listing each file that's stale,
// which check.sh's capabilities step runs. Both print what the change does to each revision first,
// and a plain run whose change adds a call or a capability ends with the files that still need
// changing by hand.
//
// The base is wire.lock.json as the --base commit has it, which CI sets to the PR's base or the
// commit before the push, so a lock rewritten in the same change can't vouch for itself. In CI
// (CI=true) --base is a must. Without it a local run uses origin/main where this branch left it,
// or the main being merged in while a merge has stopped on a conflict, and with no origin/main it
// says so and takes the checkout's lock as the base. A base that really has no lock only stands for
// the lock's first commit, so the checkout's lock then has to be the reviewed seed. A change that
// moves the protocol folder names where the base had the lock with --base-lock, a path from the
// repo's root. When GitHub's GITHUB_STEP_SUMMARY is set, anything refused or needing review, and a
// base without a lock, also go in the step summary under headings of their own.
//
// What releases shipped comes from their tags. A change that moves the lock past a contract some
// tag has files that contract in released/, so a release leaves nothing to write down. CI counts
// every tag there is, and a local run those in its branch's history. The Release workflow runs
// --check against its own commit with every tag there, so a release can't take away what another
// shipped.
//
// --releases-up-to <version> writes nothing and prints each release with the module host, with that
// version last, as this checkout has it. The Release workflow puts that list in the packed SDK.
//
// Usage: node modules/protocol/generate.ts [--check] [--base <git ref>] [--base-lock <path>]
//        node modules/protocol/generate.ts --releases-up-to <version>
import { appendFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { BaseError, chosenBase, mergedFrom } from './src/base.ts'
import { SpecError } from './src/check.ts'
import { OutputError } from './src/outputs.ts'
import { stepSummary, summaryLines } from './src/plan.ts'
import { ReleaseError, releasesUpTo } from './src/releases.ts'
import { run } from './src/run.ts'

const usage =
  'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>] | --releases-up-to <version>'
let check: boolean
let given: string | undefined
let baseLock: string | undefined
let upTo: string | undefined
try {
  const { values } = parseArgs({
    options: {
      check: { type: 'boolean' },
      base: { type: 'string' },
      'base-lock': { type: 'string' },
      'releases-up-to': { type: 'string' },
    },
  })
  check = values.check === true
  given = values.base
  baseLock = values['base-lock']
  upTo = values['releases-up-to']
  if (upTo !== undefined && Object.keys(values).length > 1) {
    throw new Error('--releases-up-to goes alone')
  }
} catch (error) {
  console.error(`${(error as Error).message}\n${usage}`)
  process.exit(2)
}

const repo = join(import.meta.dirname, '..', '..')
const known = (error: unknown) =>
  error instanceof SpecError ||
  error instanceof OutputError ||
  error instanceof BaseError ||
  error instanceof ReleaseError

const ci = process.env.CI === 'true'
try {
  if (upTo !== undefined) {
    console.log(JSON.stringify(releasesUpTo(import.meta.dirname, repo, upTo)))
    process.exit(0)
  }
  const base = chosenBase(repo, given, ci)
  const result = run(import.meta.dirname, repo, check, { base, baseLock, everyTag: ci })
  const short = result.base?.commit.slice(0, 12)
  const merging = result.base !== undefined && result.base.commit === mergedFrom(repo)
  const found = merging ? 'the main being merged in' : 'origin/main where this branch left it'
  const named = `${given ?? found} (${short})`
  if (result.base === undefined) {
    console.log(
      "There's no origin/main to compare with, so this took the checkout's " +
        'wire.lock.json as the base.',
    )
  } else if (!result.base.hadLock) {
    console.log(
      `${named} has no wire.lock.json yet, so this is the lock's first commit and ` +
        "took the checkout's lock as the base.",
    )
  } else if (result.base.movedFrom !== undefined) {
    console.log(`Checked the specs against ${result.base.movedFrom} at ${named}.`)
  } else {
    console.log(`Checked the specs against wire.lock.json at ${named}.`)
  }
  for (const line of summaryLines(result.plan)) console.log(line)
  const summary = stepSummary(
    result.plan,
    result.breaches,
    result.base?.hadLock === false,
    result.releaseRefusals,
  )
  const summaryFile = process.env.GITHUB_STEP_SUMMARY
  if (summary !== '' && summaryFile !== undefined && summaryFile !== '') {
    appendFileSync(summaryFile, summary)
  }
  const count = result.specs === 1 ? '1 capability spec' : `${result.specs} capability specs`
  if (result.breaches.length > 0) {
    // Each breach once, by the spec file to edit, as the summary above leaves them out.
    for (const breach of result.breaches) console.error(breach)
    console.error(
      "Nothing was written. A release shipped these, so put them back, or add what's new beside " +
        'them.',
    )
    if (ci) console.error('If this commit is behind that release, merge main in instead.')
    process.exit(1)
  }
  if (result.releaseRefusals.length > 0) {
    // Each line says what to do about it.
    for (const line of result.releaseRefusals) console.error(line)
    console.error('Nothing was written.')
    process.exit(1)
  }
  if (check && result.stale.length > 0) {
    for (const path of result.stale) console.error(`stale: ${path}`)
    // Nothing but a release that came out before the change went in leaves this for main itself.
    const unfiled = result.stale.some(path => path.includes('/released/'))
    if (unfiled) {
      console.error(
        "A release shipped what this moves past, and released/ hasn't got it yet. On a branch, " +
          'merge main in first.',
      )
    }
    console.error(
      `Run ${unfiled ? 'git fetch --tags origin, then ' : ''}node modules/protocol/generate.ts ` +
        'and commit what it writes.',
    )
    process.exit(1)
  }
  for (const path of result.written) console.log(`wrote ${path}`)
  for (const path of result.removed) console.log(`removed ${path}`)
  console.log(`checked core.json and ${count}, and every generated file is up to date`)
  if (!check) for (const line of result.byHand) console.log(line)
} catch (error) {
  if (!known(error)) throw error
  console.error((error as Error).message)
  process.exit(1)
}
