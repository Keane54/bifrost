// Tests the CI and Release steps that hold a commit to the releases' tags, and that pack what they
// say into the SDK. The cases make their repos with releases-repo.ts. Vitest runs this file as it
// is: pnpm exec vitest run protocol/test/releases-steps.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { test } from 'vitest'

import { job, runStep, step } from '../../test/workflow.ts'
import { run } from '../src/run.ts'
import {
  edit,
  git,
  gitEnv,
  ownFolder,
  repo,
  save,
  scratch,
  shippedRepo,
  withBase,
} from './releases-repo.ts'

// The generator as the Release step and a person run it, from a copy of it in root's protocol
// folder, as it finds its repo from where it is. The real one is only run with options it refuses
// before reading anything.
const generator = join(import.meta.dirname, '..', 'generate.ts')
const usage =
  'usage: node modules/protocol/generate.ts [--check] [--base <git ref>] ' +
  '[--base-lock <path>] | --releases-up-to <version>'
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
function stepScript(workflow: string, jobName: string, id: string): string {
  const { run } = step(job(readFileSync(join(workflows, workflow), 'utf8'), jobName), id)
  assert.ok(run !== undefined, `${id} has no run`)
  return run
}

const runScript = (script: string, cwd: string, env: Record<string, string>) =>
  runStep(script, { cwd, env: { ...cliEnv, ...env } })

const slackLimit = (most: number) => (spec: { limits: Record<string, { range: number[] }> }) => {
  spec.limits.slackHistory.range[1] = most
}

// A repo a person could run the generator in, with 1.8.0 out.
function wholeRepo() {
  const at = shippedRepo()
  withGenerator(at.root)
  const docs = join('docs', 'behaviour', 'modules.md')
  mkdirSync(dirname(join(at.root, docs)), { recursive: true })
  cpSync(join(import.meta.dirname, '..', '..', '..', docs), join(at.root, docs))
  run(at.protocol, at.root, false, {})
  save(at.root, 'the docs too')
  return at
}

// What the release's check job says of the commit that's checked out.
const releaseStep = (root: string) =>
  ran(runScript(stepScript('release.yml', 'check', 'contracts'), root, { CI: 'true' }))

// The step before a release, with every tag there, passes a commit that keeps what each release
// shipped and stops one that takes any of it away.
test('theReleaseStepHoldsTheCommitToEveryTag', () => {
  const at = wholeRepo()
  const passed = releaseStep(at.root)
  assert.equal(passed[0], 0, passed.join('\n'))
  edit(at.protocol, 'slack', slackLimit(40))
  const taken = releaseStep(at.root)
  assert.equal(taken[0], 1)
  assert.match(String(taken[2]), /\(1\.8\.0 shipped slack 1\)/)
  // And with no tags, as a checkout that isn't given its history has, it stops.
  git(at.root, 'checkout', '-q', '--', '.')
  git(at.root, 'tag', '-d', 'v1.8.0')
  const untagged = releaseStep(at.root)
  assert.equal(untagged[0], 1)
  assert.match(String(untagged[2]), /There's no release tag here/)
})

// A change to a contract that went green before a release and is merged after it. Its CI never saw
// the tag, so the snapshot of what the release shipped is missing, and the limit's old value that's
// read from it. The next release stops on that and says what to run, and running it puts it right.
// main's CI says the same, as it runs the same check.
test('aContractMergedAfterAReleaseCameInBetweenSaysWhatToRun', () => {
  const at = wholeRepo()
  const landed = (most: number) => {
    edit(at.protocol, 'slack', slackLimit(most))
    const made = run(at.protocol, at.root, false, { base: 'HEAD' })
    assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
    save(at.root, `a limit of ${most}`)
  }
  landed(100)
  const released = git(at.root, 'rev-parse', 'HEAD')
  landed(120)
  git(at.root, 'tag', 'v1.9.0', released)

  const stopped = releaseStep(at.root)
  assert.equal(stopped[0], 1)
  const missing = [
    'modules/framework/src/client/generated/catalogue.json',
    'modules/framework/src/client/generated/catalogue.ts',
    'modules/protocol/released/slack/2.json',
  ]
  assert.equal(
    stopped[2],
    missing.map(path => `stale: ${path}\n`).join('') +
      "A release shipped what this moves past, and released/ hasn't got it yet. On a branch, " +
      'merge main in first.\n' +
      'Run git fetch --tags origin, then node modules/protocol/generate.ts and commit what it ' +
      'writes.\n',
  )
  const fixed = spawnSync(process.execPath, [join(at.protocol, 'generate.ts')], {
    cwd: at.root,
    env: { ...cliEnv, CI: '' },
    encoding: 'utf8',
  })
  assert.equal(fixed.status, 0, fixed.stderr)
  git(at.root, 'add', '-A')
  assert.deepEqual(git(at.root, 'diff', '--cached', '--name-only').split('\n'), missing)
  save(at.root, 'what 1.9.0 shipped')
  const passed = releaseStep(at.root)
  assert.equal(passed[0], 0, passed.join('\n'))
})

test('theListOfReleasesGoesAlone', () => {
  const result = spawnSync(process.execPath, [generator, '--releases-up-to', '2.0.0', '--check'], {
    cwd: scratch,
    env: cliEnv,
    encoding: 'utf8',
  })
  assert.deepEqual(ran(result), [2, '', `--releases-up-to goes alone\n${usage}\n`])
})

// A shallow clone of root with no tags, as CI's checkout is, and an empty GITHUB_ENV file for it.
function ciClone(root: string): { at: string; env: string } {
  const folder = ownFolder('ci-')
  const at = join(folder, 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', '--no-tags', `file://${root}`, at)
  const env = join(folder, 'github-env')
  writeFileSync(env, '')
  return { at, env }
}

// CI's base step also fetches, shallowly, the tag of each release from 2.0.0 on, in one go, and no
// other tag, which is all --check needs to hold the commit to them.
test('ciFetchesEveryReleaseWithTheModuleHost', () => {
  const at = shippedRepo()
  for (const tag of ['v2.0.0', 'v2.10.0', 'v10.0.0', 'v2.1.0-beta.1', 'nightly']) {
    git(at.root, 'tag', tag)
  }
  const ci = ciClone(at.root)
  const script = stepScript('ci.yml', 'typescript', 'baseline')
  const step = runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  assert.equal(step.status, 0, String(step.stderr))
  assert.deepEqual(git(ci.at, 'tag', '--list').split('\n').sort(), ['v10.0.0', 'v2.0.0', 'v2.10.0'])
  const protocol = join(ci.at, 'modules', 'protocol')
  const every = { ...withBase('HEAD'), everyTag: true }
  assert.deepEqual(run(protocol, ci.at, true, every).releaseRefusals, [])
  edit(protocol, 'slack', slackLimit(40))
  assert.match(
    run(protocol, ci.at, true, every).breaches.join('\n'),
    /\(10\.0\.0 shipped slack 1\)/,
  )
})

// A remote with no release tags isn't one where nothing has shipped, so the step stops.
test('ciStopsWithNoReleaseTags', () => {
  const { root } = repo()
  const ci = ciClone(root)
  const script = stepScript('ci.yml', 'typescript', 'baseline')
  const step = runScript(script, ci.at, { PR_BASE: '', BEFORE: '', GITHUB_ENV: ci.env })
  assert.notEqual(step.status, 0)
})
