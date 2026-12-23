// The scaffolded module's release workflow, read as text. It pins its actions as Bifrost does,
// runs only on a version tag and stops a tag that isn't the version before it installs anything.
// A job's token is there for every step in it, so the author's tests and type check run in a job
// that can only read, and the one job that can write runs nothing but the install and the release.
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, dirname, join } from 'node:path'

import { test } from 'vitest'

import { checkTag } from '../../framework/src/build/version.ts'
import { runStep } from '../../test/workflow.ts'

const createModule = join(import.meta.dirname, '..')
const workflowPath = join(createModule, 'template', 'github', 'workflows', 'release.yml')
const ciPath = join(createModule, '..', '..', '.github', 'workflows', 'ci.yml')

// One key of a block mapping, or one item of a sequence (key '-'), with what's nested under it.
// A scalar item, such as a tag pattern, has the key ''.
interface Entry {
  key: string
  value: string
  children: Entry[]
}

// Reads the plain block YAML a workflow is written in: mappings, sequences of mappings or of
// scalars, and comments, which is all these files use. Values stay as written, quotes included.
function readYAML(text: string): Entry[] {
  const root: Entry = { key: '', value: '', children: [] }
  const open: { indent: number; entry: Entry }[] = [{ indent: -1, entry: root }]
  const add = (indent: number, entry: Entry) => {
    while ((open.at(-1)?.indent ?? -1) >= indent) open.pop()
    open.at(-1)?.entry.children.push(entry)
    open.push({ indent, entry })
  }
  for (const line of text.split('\n')) {
    let rest = line.trim()
    if (rest === '' || rest.startsWith('#')) continue
    let indent = line.length - line.trimStart().length
    while (rest.startsWith('- ')) {
      add(indent, { key: '-', value: '', children: [] })
      indent += 2
      rest = rest.slice(2)
    }
    const pair = /^([\w-]+):(?: +(.*))?$/.exec(rest)
    const value = pair === null ? rest : (pair[2] ?? '')
    add(indent, { key: pair?.[1] ?? '', value, children: [] })
  }
  return root.children
}

function child(entries: readonly Entry[], key: string): Entry {
  const found = entries.filter(entry => entry.key === key)
  assert.equal(found.length, 1, `expected one ${key}, found ${found.length}`)
  return found[0] as Entry
}

const keys = (entries: readonly Entry[]) => entries.map(entry => entry.key)
const pairs = (entries: readonly Entry[]) => entries.map(entry => `${entry.key}: ${entry.value}`)

// The lines of a step's run: | block, as the shell gets them.
function runBlock(text: string, stepName: string): string {
  const lines = text.split('\n')
  const start = lines.findIndex(line => line.trim() === `- name: ${stepName}`)
  const run = lines.findIndex((line, index) => index > start && line.trim() === 'run: |')
  assert.ok(start >= 0 && run > start, `no run: | block in the step ${stepName}`)
  const indent = (line: string) => line.length - line.trimStart().length
  const block: string[] = []
  for (const line of lines.slice(run + 1)) {
    if (line.trim() !== '' && indent(line) <= indent(lines[run] ?? '')) break
    block.push(line.trim())
  }
  return block.join('\n')
}

// The uses: lines of a workflow, trimmed and without a leading "- ".
const usesLines = (text: string) =>
  text
    .split('\n')
    .map(line => line.trim().replace(/^- /, ''))
    .filter(line => line.startsWith('uses:'))

test('theWorkflowPinsTheSameActionsAsBifrost', () => {
  const ours = usesLines(readFileSync(workflowPath, 'utf8'))
  const bifrost = usesLines(readFileSync(ciPath, 'utf8'))
  const pinned = /^uses: ([\w.-]+\/[\w.-]+)@[0-9a-f]{40} # v\d+(?:\.\d+)*$/
  const actions = ours.map(line => {
    const action = pinned.exec(line)?.[1]
    assert.ok(action !== undefined, `not pinned to a commit with its tag: ${line}`)
    const theirs = bifrost.filter(other => other.startsWith(`uses: ${action}@`))
    assert.ok(theirs.length > 0, `Bifrost's ci.yml doesn't use ${action}`)
    for (const other of theirs) assert.equal(line, other)
    return action
  })
  const setUp = ['actions/checkout', 'pnpm/action-setup', 'actions/setup-node']
  assert.deepEqual(actions, [...setUp, ...setUp])
})

// The steps of one job, each as the entries under its item.
function jobSteps(job: readonly Entry[]): Entry[][] {
  return child(job, 'steps').children.map(step => step.children)
}

const stepNames = (steps: readonly Entry[][]) => steps.map(step => child(step, 'name').value)
const stepRuns = (steps: readonly Entry[][]) =>
  steps.flatMap(step => step.filter(entry => entry.key === 'run').map(entry => entry.value))

test('onlyTheReleaseJobCanWriteAndItRunsNoTests', () => {
  const text = readFileSync(workflowPath, 'utf8')
  const top = readYAML(text)
  assert.deepEqual(keys(top), ['name', 'on', 'concurrency', 'permissions', 'jobs'])

  // Only a pushed tag of v and a version, or a bare version, starts it.
  const on = child(top, 'on')
  assert.deepEqual(keys(on.children), ['push'])
  const push = child(on.children, 'push')
  assert.deepEqual(keys(push.children), ['tags'])
  const tags = child(push.children, 'tags').children
  assert.deepEqual(
    tags.map(tag => tag.children.map(pattern => pattern.value)),
    [['"v*"'], ['"[0-9]*"']],
  )

  // A tag pushed again waits for the run that's going, rather than releasing beside it.
  assert.deepEqual(pairs(child(top, 'concurrency').children), [
    'group: release-${{ github.ref }}',
    'cancel-in-progress: false',
  ])
  assert.deepEqual(pairs(child(top, 'permissions').children), ['contents: read'])
  const jobs = child(top, 'jobs').children
  assert.deepEqual(keys(jobs), ['check', 'release'])
  const check = child(jobs, 'check').children
  const release = child(jobs, 'release').children

  // The check job reads, and the release job, the only one that writes, waits for it.
  assert.deepEqual(pairs(child(check, 'permissions').children), ['contents: read'])
  assert.equal(keys(check).includes('needs'), false)
  assert.equal(child(release, 'needs').value, 'check')
  assert.deepEqual(pairs(child(release, 'permissions').children), ['contents: write'])
  assert.equal(text.match(/contents: write/g)?.length, 1)
  for (const job of [check, release]) {
    assert.equal(keys(job).includes('env'), false)
    assert.equal(keys(job).includes('environment'), false)
  }

  // The token is the job's own, and nothing else in the file names a secret.
  assert.doesNotMatch(text, /secrets\./i)
  assert.deepEqual(
    [...new Set(text.match(/\$\{\{[^}]*\}\}/g))],
    ['${{ github.ref }}', '${{ github.token }}'],
  )

  // The tag check comes before the install, and the author's type check and tests run only here.
  const checkSteps = jobSteps(check)
  assert.deepEqual(stepNames(checkSteps), [
    'Checkout code',
    'Install pnpm',
    'Setup Node.js',
    'Check the tag is the version',
    'Install dependencies',
    'Check the types',
    'Run the tests',
  ])
  assert.deepEqual(stepRuns(checkSteps), [
    '|',
    'pnpm install --frozen-lockfile --ignore-scripts',
    'pnpm typecheck',
    'pnpm test',
  ])

  // Beside the write token there's only the install, with no package's scripts, and the release.
  const releaseSteps = jobSteps(release)
  assert.deepEqual(stepNames(releaseSteps), [
    'Checkout code',
    'Install pnpm',
    'Setup Node.js',
    'Install dependencies',
    'Attach the build to the release',
  ])
  assert.deepEqual(stepRuns(releaseSteps), [
    'pnpm install --frozen-lockfile --ignore-scripts',
    'pnpm exec bifrost-module release "$GITHUB_REF_NAME"',
  ])
  for (const run of stepRuns(releaseSteps)) assert.doesNotMatch(run, /typecheck|tsc|test/)

  // The release step is the one that's handed the token, and the token's name is nowhere else.
  const last = releaseSteps.at(-1) ?? []
  assert.deepEqual(pairs(child(last, 'env').children), ['GH_TOKEN: ${{ github.token }}'])
  const others = [...checkSteps, ...releaseSteps.slice(0, -1)]
  assert.deepEqual(
    others.filter(step => keys(step).includes('env')),
    [],
  )
  assert.equal(text.match(/GH_TOKEN|GITHUB_TOKEN/g)?.length, 1)

  // Each job's checkout leaves no credentials behind for the steps that follow it, and neither
  // job's Node keeps a cache another run could have filled.
  for (const steps of [checkSteps, releaseSteps]) {
    const uses = (step: readonly Entry[], action: string) =>
      step.some(entry => entry.key === 'uses' && entry.value.startsWith(`${action}@`))
    const checkout = steps.filter(step => uses(step, 'actions/checkout'))
    assert.equal(checkout.length, 1)
    assert.deepEqual(pairs(child(checkout[0] ?? [], 'with').children), [
      'persist-credentials: false',
    ])
    const node = steps.filter(step => uses(step, 'actions/setup-node'))
    assert.equal(node.length, 1)
    assert.deepEqual(pairs(child(node[0] ?? [], 'with').children), [
      'node-version: "26"',
      'check-latest: true',
      'package-manager-cache: false',
    ])
  }
})

test('aTagThatIsntTheVersionStopsTheRunBeforeTheInstall', t => {
  const script = runBlock(readFileSync(workflowPath, 'utf8'), 'Check the tag is the version')
  const folder = mkdtempSync(join(tmpdir(), 'module-tag-check-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  // The step runs as GitHub runs it, from a file under bash -e (runStep), with this test's Node
  // first on the PATH.
  const path = [dirname(process.execPath), process.env.PATH].join(delimiter)
  const check = (version: string, tag: string) => {
    writeFileSync(join(folder, 'bifrost-module.json'), JSON.stringify({ version }))
    const done = runStep(script, { cwd: folder, env: { PATH: path, GITHUB_REF_NAME: tag } })
    return { passed: done.status === 0, stdout: done.stdout, stderr: done.stderr }
  }

  // It takes the same tags as the framework's checkTag for a good version. A bad version is the
  // release step's to refuse, as only the framework knows the version's rules.
  const cases = [
    ['0.1.0', 'v0.1.0'],
    ['0.1.0', '0.1.0'],
    ['0.1.0', 'v0.2.0'],
    ['0.1.0', '0.1'],
    ['0.1.0', 'V0.1.0'],
    ['0.1.0', 'release-0.1.0'],
    ['0.1.0', 'v0.1.0-beta.1'],
    ['1.0.0-beta.1', 'v1.0.0-beta.1'],
    ['1.0.0-beta.1', '1.0.0-beta.1'],
    ['1.0.0-beta.1', 'v1.0.0'],
  ] as const
  for (const [version, tag] of cases) {
    const done = check(version, tag)
    assert.equal(done.passed, checkTag(tag, version), `${tag} for ${version}: ${done.stderr}`)
  }

  const wrong = check('0.1.0', 'v0.2.0')
  assert.equal(
    wrong.stdout,
    "::error::The tag v0.2.0 doesn't match the manifest's version, 0.1.0, so nothing was " +
      'released. Tag the commit v0.1.0, or change the version and tag again.\n',
  )
})
