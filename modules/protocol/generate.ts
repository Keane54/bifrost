// Works out the revision of core.json and of every capability spec it lists against the wire
// lock at a base commit, then writes the Swift, the TypeScript, the tables in
// docs/behaviour/modules.md, which has to be there, and the lock they describe. A change that
// would take something a release shipped away from a module that's already installed writes
// nothing and fails, with --check or without, whatever the base has, and prints each thing it
// refuses once, by the spec file to edit. What only the base has can still go, and shows as needing
// review. --check writes
// nothing either way and fails listing each file that's stale, which check.sh's capabilities step
// runs. Both print what the change does to each revision first, and a plain run whose change adds a
// call or a capability ends with the files that still need changing by hand.
//
// The base is wire.lock.json as the --base commit has it, which CI sets to the PR's base or the
// commit before the push, so a lock rewritten in the same change can't vouch for itself. In CI
// (CI=true) --base is a must. Without it a local run uses origin/main where this branch left it,
// or the main being merged in while a merge has stopped on a conflict, and with no origin/main it
// says so and takes the checkout's lock as the base. A base that
// really has no lock only stands for the lock's first commit, so the checkout's lock then has to
// be the reviewed seed. A change that moves the protocol folder names where the base had the lock
// with --base-lock, a path from the repo's root. When GitHub's GITHUB_STEP_SUMMARY is set,
// anything refused or needing review, and a base without a lock, also go in the step summary
// under headings of their own.
//
// The release table, releases.json, and the snapshots of what each release shipped in released/
// are checked with the specs, and one that breaks its rules writes nothing either, with each
// refusal saying what to do about it. --record-release <tag> puts that release's row and its
// snapshots in from its tag's lock and writes everything made from them, which is the only way
// either gets in. --check-release is the Release workflow's check, run with the full history: it
// fails while any release tag that bundles the module host has no row, giving the command that adds
// each, while a later tag has no lock, or while the checkout takes away anything a tag shipped.
// The workflow's dry run adds --dry-run, which shows the same refusals as warnings and doesn't
// fail, as a dry run rehearses the build rather than releasing.
//
// Usage: node modules/protocol/generate.ts [--check] [--base <git ref>] [--base-lock <path>]
//        node modules/protocol/generate.ts --record-release <tag> [--base <git ref>]
//        node modules/protocol/generate.ts --check-release [--dry-run]
import { appendFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { BaseError, chosenBase, mergedFrom } from './src/base.ts'
import { SpecError } from './src/check.ts'
import { OutputError } from './src/outputs.ts'
import { stepSummary, summaryLines } from './src/plan.ts'
import { ReleaseError, releaseCheck } from './src/releases.ts'
import { run } from './src/run.ts'

const usage =
  'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>] [--record-release <tag>] | --check-release [--dry-run]'
let check: boolean
let given: string | undefined
let baseLock: string | undefined
let record: string | undefined
let checkRelease: boolean
let dryRun: boolean
try {
  const { values } = parseArgs({
    options: {
      check: { type: 'boolean' },
      base: { type: 'string' },
      'base-lock': { type: 'string' },
      'record-release': { type: 'string' },
      'check-release': { type: 'boolean' },
      'dry-run': { type: 'boolean' },
    },
  })
  check = values.check === true
  given = values.base
  baseLock = values['base-lock']
  record = values['record-release']
  checkRelease = values['check-release'] === true
  dryRun = values['dry-run'] === true
  if (check && record !== undefined) {
    throw new Error("--record-release writes a row, so it can't go with --check")
  }
  if (
    checkRelease &&
    Object.keys(values).some(key => key !== 'check-release' && key !== 'dry-run')
  ) {
    throw new Error('--check-release only takes --dry-run')
  }
  if (dryRun && !checkRelease) throw new Error('--dry-run only goes with --check-release')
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

if (checkRelease) {
  try {
    const { lines, refused } = releaseCheck(import.meta.dirname, repo)
    for (const line of lines) console.log(line)
    // On GitHub each refusal is an annotation too, so it shows on the run's page: an error that
    // stops a release, or a warning for a dry run, which carries on.
    const annotate = process.env.GITHUB_ACTIONS === 'true'
    const kind = dryRun ? 'warning' : 'error'
    for (const line of refused) console.error(annotate ? `::${kind}::${line}` : line)
    if (dryRun && refused.length > 0) {
      console.error('This is a dry run, so it carries on, but a release would stop here.')
    }
    process.exit(refused.length > 0 && !dryRun ? 1 : 0)
  } catch (error) {
    if (!known(error)) throw error
    console.error((error as Error).message)
    process.exit(1)
  }
}

try {
  const base = chosenBase(repo, given, process.env.CI === 'true')
  const result = run(import.meta.dirname, repo, check, { base, baseLock, record })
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
    process.exit(1)
  }
  if (result.releaseRefusals.length > 0) {
    // Each line says what to do about it, as a baseline and a row need different things.
    for (const line of result.releaseRefusals) console.error(line)
    console.error('Nothing was written.')
    process.exit(1)
  }
  if (check && result.stale.length > 0) {
    for (const path of result.stale) console.error(`stale: ${path}`)
    console.error('Run node modules/protocol/generate.ts and commit what it writes.')
    process.exit(1)
  }
  if (result.recorded !== undefined) {
    console.log(`Recorded ${result.recorded.bifrost} from the lock at v${result.recorded.bifrost}.`)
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
