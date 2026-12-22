// Tests the generator's command line for the release table, releases.json, and the CI and Release
// steps that run it. The cases make their repos with releases-repo.ts. Vitest runs this file as it
// is: pnpm exec vitest run protocol/test/releases-steps.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { describe, test } from 'vitest'

import { job, runStep, step } from '../../test/workflow.ts'
import { run } from '../src/run.ts'
import {
  commit,
  edit,
  git,
  gitEnv,
  missingRow,
  refusals,
  repo,
  row180,
  scratch,
  shipped,
  shippedRepo,
  tableOf,
  withBase,
  writeTable,
} from './releases-repo.ts'

// The generator as the Release step and a person run it, from a copy of it in root's protocol
// folder, as it finds its repo from where it is. The real one is only run with options it refuses
// before reading anything.
const generator = join(import.meta.dirname, '..', 'generate.ts')
const usage =
  'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>] [--record-release <tag>] | --check-release [--dry-run]'
const cliEnv = {
  ...gitEnv,
  PATH: `${dirname(process.execPath)}:${process.env.PATH ?? ''}`,
  GITHUB_ACTIONS: 'false',
  GITHUB_STEP_SUMMARY: '',
}

function withGenerator(root: string) {
  const protocol = join(root, 'modules', 'protocol')
  cpSync(generator, join(protocol, 'generate.ts'))
  cpSync(join(import.meta.dirname, '..', 'src'), join(protocol, 'src'), { recursive: true })
}

const ran = (result: ReturnType<typeof spawnSync>) => [
  result.status,
  String(result.stdout),
  String(result.stderr),
]

// The script of a step in one of the repo's workflows, read and run with the workspace's own
// workflow helpers, as GitHub runs it, so a test holds the step as written rather than a copy.
const workflows = join(import.meta.dirname, '..', '..', '..', '.github', 'workflows')
function stepScript(workflow: string, jobName: string, name: string): string {
  const { run } = step(job(readFileSync(join(workflows, workflow), 'utf8'), jobName), name)
  assert.ok(run !== undefined, `${name} has no run`)
  return run
}

const runScript = (script: string, cwd: string, env: Record<string, string>) =>
  runStep(script, { cwd, env: { ...cliEnv, ...env } })

// The Release step fails a release while a row is missing, with each refusal as an error
// annotation on GitHub and the command that adds the row, while a dry run of the same workflow
// shows them as warnings and carries on, as it rehearses the build rather than releasing.
test('theReleaseStepStopsAReleaseButADryRunOnlyWarns', () => {
  const { root } = repo()
  withGenerator(root)
  git(root, 'tag', 'v1.8.0')
  const script = stepScript('release.yml', 'check', 'Check the module release table')
  const onGitHub = (mode: string) =>
    ran(runScript(script, root, { MODE: mode, GITHUB_ACTIONS: 'true' }))
  assert.deepEqual(onGitHub('release'), [1, '', `::error::${missingRow('v1.8.0')}\n`])
  assert.deepEqual(onGitHub('dry-run'), [
    0,
    '',
    `::warning::${missingRow('v1.8.0')}\nThis is a ` +
      'dry run, so it carries on, but a release would stop here.\n',
  ])
  // Off GitHub the lines go out as they are.
  const plain = spawnSync(
    process.execPath,
    [join(root, 'modules', 'protocol', 'generate.ts'), '--check-release'],
    { cwd: root, env: cliEnv, encoding: 'utf8' },
  )
  assert.deepEqual(ran(plain), [1, '', `${missingRow('v1.8.0')}\n`])
})

// Options that don't go together stop the generator before it reads anything, each with its own
// reason and the usage.
describe('theGeneratorRefusesOptionsThatDontGoTogether', () => {
  test.each(
    [
      {
        args: ['--check', '--record-release', 'v1.8.0'],
        message: "--record-release writes a row, so it can't go with --check",
      },
      { args: ['--check-release', '--check'], message: '--check-release only takes --dry-run' },
      {
        args: ['--check-release', '--base', 'main'],
        message: '--check-release only takes --dry-run',
      },
      { args: ['--dry-run'], message: '--dry-run only goes with --check-release' },
      { args: ['--check', '--dry-run'], message: '--dry-run only goes with --check-release' },
    ].map(each => ({ ...each, given: each.args.join(' ') })),
  )('$given', ({ args, message }) => {
    const result = spawnSync(process.execPath, [generator, ...args], {
      cwd: scratch,
      env: cliEnv,
      encoding: 'utf8',
    })
    assert.deepEqual(ran(result), [2, '', `${message}\n${usage}\n`])
  })
})

// A shallow clone of root with no tags, as CI's checkout is, and an empty GITHUB_ENV file for it.
function ciClone(root: string): { at: string; env: string } {
  const folder = mkdtempSync(join(scratch, 'ci-'))
  const at = join(folder, 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', '--no-tags', `file://${root}`, at)
  const env = join(folder, 'github-env')
  writeFileSync(env, '')
  return { at, env }
}

// CI's base step also fetches, shallowly, the tag of each row releases.json names, so --check
// holds a row typed by hand, or recorded from a stale local tag, to its tag before it can reach
// main, and a row whose tag isn't there stops the step.
test('ciHoldsEachRowToItsTagBeforeItReachesMain', () => {
  const { root } = repo()
  const protocol = join(root, 'modules', 'protocol')
  git(root, 'tag', 'v1.8.0')
  const lower = { ...shipped, notes: 1 }
  writeTable(protocol, tableOf(lower, [{ ...row180, capabilities: lower }]))
  commit(root, 'a row typed by hand')
  const script = stepScript('ci.yml', 'checks', 'Fetch the base of the wire lock check')
  const clone = () => ciClone(root)
  const ci = clone()
  const fetched = runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  assert.equal(fetched.status, 0, String(fetched.stderr))
  const base = /^BIFROST_PROTOCOL_BASE=(\w+)$/m.exec(readFileSync(ci.env, 'utf8'))?.[1]
  assert.ok(base !== undefined)
  assert.equal(git(ci.at, 'tag', '--list'), 'v1.8.0')
  assert.deepEqual(refusals(join(ci.at, 'modules', 'protocol'), ci.at, withBase(base)), [
    'releases.json: 1.8.0 has notes at 1, but the lock at v1.8.0 has 2, so take out its row and ' +
      'run --record-release v1.8.0',
    "released/notes/1.json: isn't there, though 1.8.0 shipped notes 1, so put it back, or take " +
      "out 1.8.0's row and run --record-release v1.8.0",
  ])

  writeTable(protocol, tableOf(shipped, [row180, { ...row180, bifrost: '1.9.0' }]))
  commit(root, 'a row with no tag')
  const untagged = clone()
  const stopped = runScript(script, untagged.at, {
    PR_BASE: '',
    BEFORE: '',
    GITHUB_ENV: untagged.env,
  })
  assert.equal(stopped.status, 1)
  assert.ok(
    String(stopped.stdout)
      .split('\n')
      .includes(
        '::error::releases.json has a row for ' +
          "1.9.0, but there's no tag v1.9.0 to check it against.",
      ),
    String(stopped.stdout),
  )
})

// A checkout with one commit can't tell that a release came out with no row, so the step asks the
// remote and fetches the tag of each release since the first row, a patch to an older one included,
// or the newest release's while there's no row. That's what lets --check refuse a change that takes
// something away before the release has its record. A tag that isn't a release's, or that came
// before the first row, isn't fetched. It's a test for each of the three, as each starts dozens of
// git processes.
const afterCIFetches = (root: string) => {
  const script = stepScript('ci.yml', 'checks', 'Fetch the base of the wire lock check')
  const ci = ciClone(root)
  const step = runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  assert.equal(step.status, 0, String(step.stderr))
  return { ci, tags: git(ci.at, 'tag', '--list').split('\n').sort() }
}

// The shipped repo, with two releases and three other tags the table hasn't got.
const repoMissingRows = () => {
  const at = shippedRepo()
  for (const tag of ['v1.9.0', 'v1.10.0', 'v2.0.0-beta.1', 'nightly', 'v1.6.0']) {
    git(at.root, 'tag', tag)
  }
  return at
}

// A patch to an older release comes before the newest row, and can be missed all the same. This one
// goes first, as the first to use the shipped repo makes it, and the next is the longest.
test('ciFetchesAReleaseMissedBeforeTheNewestRow', () => {
  const at = repoMissingRows()
  writeTable(at.protocol, tableOf(shipped, [row180, { ...row180, bifrost: '1.10.0' }]))
  commit(at.root, 'a record that misses 1.9.0')
  assert.deepEqual(afterCIFetches(at.root).tags, ['v1.10.0', 'v1.8.0', 'v1.9.0'])
})

test('ciFetchesEachReleaseSinceTheFirstRow', () => {
  const { ci, tags } = afterCIFetches(repoMissingRows().root)
  assert.deepEqual(tags, ['v1.10.0', 'v1.8.0', 'v1.9.0'])
  // Main has a limit of 60 that no row has, where 1.8.0 shipped 50, and either release could have
  // it.
  const protocol = join(ci.at, 'modules', 'protocol')
  edit(protocol, 'slack', spec => {
    spec.limits.slackHistory.range[1] = 60
  })
  run(protocol, ci.at, false, withBase('HEAD'))
  const wider = commit(ci.at, 'a wider limit nobody has recorded')
  edit(protocol, 'slack', spec => {
    spec.limits.slackHistory.range[1] = 55
  })
  const unrecorded = refusals(protocol, ci.at, withBase(wider))
  assert.deepEqual(
    unrecorded.map(line => line.split(' ')[0]),
    ['v1.9.0', 'v1.10.0'],
  )
})

// With no row, the newest release says whether any has the module host.
test('ciFetchesTheNewestReleaseWhileThereIsNoRow', () => {
  const { root } = repo()
  assert.deepEqual(afterCIFetches(root).tags, ['v1.7.0'])
  git(root, 'tag', 'v1.8.0')
  assert.deepEqual(afterCIFetches(root).tags, ['v1.8.0'])
})

// The step reads releases.json where the protocol folder keeps it, so a change that takes the
// table from there, such as moving the folder, stops the step rather than letting it fetch no tag
// and leave --check easy on every row. A table that's there but doesn't read still goes on to
// check.sh, which says what's wrong with it.
test('ciStopsWhenTheReleaseTableIsntWhereItLooks', () => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  writeTable(protocol, tableOf(shipped, [row180]))
  commit(root, 'record 1.8.0')
  const script = stepScript('ci.yml', 'checks', 'Fetch the base of the wire lock check')
  const ciRun = () => {
    const ci = ciClone(root)
    return runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  }
  const fetched = ciRun()
  assert.equal(fetched.status, 0, String(fetched.stderr))

  writeFileSync(join(protocol, 'releases.json'), '{')
  commit(root, 'a table that does not read')
  const unread = ciRun()
  assert.equal(unread.status, 0, String(unread.stderr))

  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  commit(root, 'move the protocol')
  const moved = ciRun()
  assert.equal(moved.status, 1)
  assert.ok(
    String(moved.stdout)
      .split('\n')
      .includes(
        "::error::There's no " +
          "modules/protocol/releases.json, so this step can't fetch the tags of its rows. If the " +
          'protocol folder moved, move this path with it.',
      ),
    String(moved.stdout),
  )
})
