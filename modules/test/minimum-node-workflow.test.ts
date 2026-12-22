// The minimum Node workflow, read from minimum-node.yml. Everything else in CI runs on the newest
// patch of the major in .node-version, so this is the one job that runs on the oldest Node the
// packages accept, and it runs what a module author's machine does with it: create-module's whole
// suite, whatever that suite runs, the clean-machine test's offline install included, and a quick
// check of the framework's command. The version it runs can't drift from what the packages
// declare: every package.json's engines, the scaffold's, create-module's oldestNode and the job's
// node-version say the same, on the major CI's other jobs run.
import assert from 'node:assert/strict'
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, dirname, join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'

import type { TestContext } from 'vitest'
import { test } from 'vitest'
import { createVitest } from 'vitest/node'

import { scaffold } from '../create-module/src/scaffold.ts'
import { oldestNode } from '../create-module/src/versions.ts'
import {
  job,
  jobKeys,
  namesSecrets,
  readJobs,
  runStep,
  step,
  steps,
  under,
  workflowHead,
} from './workflow.ts'

const workspace = join(import.meta.dirname, '..')
const repo = join(workspace, '..')
const workflows = join(repo, '.github', 'workflows')
const workflow = readFileSync(join(workflows, 'minimum-node.yml'), 'utf8')
const minimum = `${oldestNode.major}.${oldestNode.minor}`

function tempFolder(t: TestContext): string {
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-minimum-node-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

const engines = (path: string) => JSON.parse(readFileSync(path, 'utf8')).engines?.node

test('theJobRunsTheOldestNodeThePackagesAccept', async t => {
  const packages = readFileSync(join(workspace, 'pnpm-workspace.yaml'), 'utf8')
    .split('\n')
    .flatMap(line => /^ {2}- (\S+)$/.exec(line)?.[1] ?? [])
  const manifests = [
    join(repo, 'package.json'),
    join(workspace, 'package.json'),
    ...packages.map(name => join(workspace, name, 'package.json')),
  ]
  for (const path of manifests) assert.equal(engines(path), `>=${minimum}`, path)
  const { folder } = await scaffold({ folder: join(tempFolder(t), 'made'), framework: '1.0.0' })
  assert.equal(engines(join(folder, 'package.json')), `>=${minimum}`)
  // The floor is on the major the rest of CI runs.
  assert.equal(readFileSync(join(repo, '.node-version'), 'utf8').trim(), `${oldestNode.major}`)

  // Exactly that release, with no check-latest, as a newer patch would prove nothing about it.
  const body = job(workflow, 'create-module')
  assert.deepEqual(step(body, 'Setup Node.js').with, [
    `node-version: "${minimum}.0"`,
    'package-manager-cache: false',
  ])
})

test('theJobRunsCreateModulesWholeSuiteAndTheFrameworksCommand', async () => {
  assert.deepEqual([...readJobs(workflow).keys()], ['create-module'])
  const body = job(workflow, 'create-module')
  const keys = jobKeys(body)
  assert.equal(keys.get('runs-on'), 'ubuntu-latest')
  assert.equal(keys.has('permissions'), false)
  assert.equal(keys.has('environment'), false)
  assert.deepEqual(under(workflow.split('\n'), 'permissions', 0), ['contents: read'])
  assert.equal(namesSecrets(workflow), false)
  assert.doesNotMatch(workflow, /id-token/)
  assert.equal(namesSecrets(workflowHead(workflow)), false)

  // Pinned as ci.yml pins the same actions.
  const ci = readFileSync(join(workflows, 'ci.yml'), 'utf8')
  for (const each of steps(body).flatMap(one => (one.uses ? [one.uses] : []))) {
    assert.match(each, /^[\w.-]+\/[\w.-]+@[0-9a-f]{40} # v\d+(?:\.\d+)*$/, each)
    assert.ok(ci.includes(`uses: ${each}\n`), `ci.yml doesn't use ${each}`)
  }

  assert.deepEqual(
    steps(body).map(one => one.name),
    [
      'Checkout code',
      'Install pnpm',
      'Setup Node.js',
      'Install the module workspace',
      "Fill pnpm's cache for the offline test",
      'Build the packages',
      "Run create-module's tests",
      "Check the framework's command",
    ],
  )
  assert.deepEqual(step(body, 'Checkout code').with, ['persist-credentials: false'])
  assert.equal(
    step(body, 'Install the module workspace').run,
    'pnpm --dir modules install --frozen-lockfile --ignore-scripts',
  )
  assert.equal(
    step(body, "Fill pnpm's cache for the offline test").run,
    'pnpm --dir modules seed-offline',
  )
  assert.equal(step(body, 'Build the packages').run, 'pnpm --dir modules build')
  // Vitest's create-module project, so the job runs whatever create-module's suite becomes, and
  // the project finds every test file the package has, as Vitest's own search says.
  assert.equal(
    step(body, "Run create-module's tests").run,
    'pnpm --dir modules exec vitest run --project create-module',
  )
  const createModule = join(workspace, 'create-module')
  const files = readdirSync(join(createModule, 'test'))
    .filter(name => name.endsWith('.test.ts'))
    .map(name => join('test', name))
  const vitest = await createVitest('test', {
    root: workspace,
    config: join(workspace, 'vitest.config.ts'),
    watch: false,
  })
  try {
    const found = (await vitest.globTestSpecifications())
      .filter(each => each.project.name === 'create-module')
      .map(each => relative(createModule, each.moduleId))
    assert.deepEqual(found.sort(), files.sort())
  } finally {
    await vitest.close()
  }
})

// A change to anything a module's tools or create-module's tests run on, or that says which Node
// they need, starts a run.
test('theJobRunsOnEveryChangeToWhatTheModuleToolsRunOn', () => {
  const on = under(workflow.split('\n'), 'on', 0)
  assert.deepEqual(
    on.filter(line => !line.startsWith(' ')),
    ['pull_request:', 'push:'],
  )
  const paths = [
    '.node-version',
    '"**/package.json"',
    'modules/pnpm-lock.yaml',
    'modules/pnpm-workspace.yaml',
    'modules/**/tsconfig*.json',
    'modules/biome.json',
    'modules/create-module/**',
    'modules/framework/recipes/**',
    'modules/framework/src/**',
    'modules/framework/test/fixtures/recording-hook.ts',
    'modules/scripts/pack.ts',
    'modules/scripts/recipes.ts',
    'modules/scripts/seed-offline.ts',
    'modules/test/pack-first.ts',
    'modules/test/workflow.ts',
    'modules/vitest.config.ts',
    'modules/vitest.setup.ts',
    '.github/workflows/ci.yml',
    '.github/workflows/minimum-node.yml',
  ]
  for (const event of ['pull_request', 'push']) {
    const trigger = under(on, event, 0)
    assert.deepEqual(
      trigger.filter(line => !line.startsWith(' ')),
      ['branches: [main]', 'paths:'],
      event,
    )
    assert.deepEqual(
      under(trigger, 'paths', 0),
      paths.map(path => `- ${path}`),
      event,
    )
  }
})

// The list above is kept by hand, so it's held to what create-module's tests really read: every
// file they import, and every file those import in turn, followed through the repo, and every
// path they build from the workspace's folders with join, as the clean-machine test names the
// framework's recording hook. Each one outside create-module has to be under one of the job's
// paths, so a change to it starts a run on the oldest Node.
test('theJobsPathsCoverEverythingCreateModulesTestsRead', () => {
  const createModule = join(workspace, 'create-module')
  const tests = join(createModule, 'test')
  const read = new Set<string>()
  const queue = readdirSync(tests)
    .filter(name => name.endsWith('.ts'))
    .map(name => join(tests, name))
  const seen = new Set<string>()
  for (let file = queue.pop(); file !== undefined; file = queue.pop()) {
    if (seen.has(file)) continue
    seen.add(file)
    const text = readFileSync(file, 'utf8')
    for (const [, specifier = ''] of text.matchAll(/\b(?:from|import)\s*\(?\s*'(\.\.?\/[^']+)'/g)) {
      const target = join(dirname(file), specifier)
      read.add(target)
      if (/\.tsx?$/.test(target)) queue.push(target)
    }
    if (dirname(file) !== tests) continue
    const roots: Record<string, string> = { workspace, createModule, 'import.meta.dirname': tests }
    const joined = /\bjoin\(\s*(workspace|createModule|import\.meta\.dirname)((?:\s*,\s*'[^']*')+)/g
    for (const [, root = '', parts = ''] of text.matchAll(joined)) {
      read.add(
        join(roots[root] ?? '', ...[...parts.matchAll(/'([^']*)'/g)].map(each => each[1] ?? '')),
      )
    }
  }
  const files = [...read]
    .filter(path => statSync(path, { throwIfNoEntry: false })?.isFile() === true)
    .map(path => relative(repo, path))
    .filter(path => !path.startsWith('modules/create-module/'))
    .sort()
  assert.ok(files.includes('modules/framework/test/fixtures/recording-hook.ts'), files.join('\n'))
  const on = under(workflow.split('\n'), 'on', 0)
  const globs = under(under(on, 'push', 0), 'paths', 0).map(line =>
    globPattern(line.replace(/^- /, '').replace(/^"(.*)"$/, '$1')),
  )
  assert.deepEqual(
    files.filter(path => !globs.some(glob => glob.test(path))),
    [],
    "files create-module's tests read that no path of the job covers",
  )
})

// A path filter as GitHub reads one: ** for any number of folders, * for part of one name.
function globPattern(glob: string): RegExp {
  const pattern = glob
    .split(/(\*\*\/|\*\*|\*)/)
    .map(part => {
      if (part === '**/') return '(?:.*/)?'
      if (part === '**') return '.*'
      if (part === '*') return '[^/]*'
      return part.replace(/[.+?^${}()|[\]\\]/g, '\\$&')
    })
    .join('')
  return new RegExp(`^${pattern}$`)
}

// Runs the command check as GitHub runs a step, with the PATH's node first, or a stand-in for it.
// The checkout the step sees is a stand-in too, whose modules/framework/lib/cli.js only imports
// the framework's src/cli.ts, so the step never depends on a build of the real lib/, with the
// framework's module config and package.json beside it, which the smoke module's tsconfig extends.
function runCheck(t: TestContext, node?: string) {
  const temp = tempFolder(t)
  const bin = join(temp, 'bin')
  mkdirSync(bin)
  if (node !== undefined) {
    writeFileSync(join(bin, 'node'), node)
    chmodSync(join(bin, 'node'), 0o755)
  }
  const checkout = join(temp, 'checkout')
  const lib = join(checkout, 'modules', 'framework', 'lib')
  mkdirSync(lib, { recursive: true })
  writeFileSync(join(checkout, 'package.json'), '{ "type": "module" }\n')
  const cli = pathToFileURL(join(workspace, 'framework', 'src', 'cli.ts')).href
  writeFileSync(join(lib, 'cli.js'), `import ${JSON.stringify(cli)}\n`)
  for (const file of ['tsconfig.module.json', 'package.json']) {
    copyFileSync(join(workspace, 'framework', file), join(lib, '..', file))
  }
  const path = [bin, dirname(process.execPath), process.env.PATH].join(delimiter)
  const script = step(job(workflow, 'create-module'), "Check the framework's command").run ?? ''
  return runStep(script, {
    cwd: temp,
    env: { PATH: path, GITHUB_WORKSPACE: checkout, RUNNER_TEMP: join(temp, 'runner') },
  })
}

// The check passes with the real command, which gives its usage and builds a small module, and
// fails with a clear line when the command says anything else.
test('theCommandCheckPassesOnlyWhenTheCommandWorks', t => {
  const done = runCheck(t)
  assert.equal(done.status, 0, done.stderr)
  assert.match(
    done.stdout,
    /^Built dist: module\.js is \d+ bytes, with codeSha256 [0-9a-f]{64}\.\n$/,
  )

  const broken = runCheck(t, '#!/bin/sh\necho "Something else"\n')
  assert.equal(broken.status, 1)
  assert.match(broken.stdout, /^::error::bifrost-module said "Something else"/)
})

// A node that gives this usage with this status when it's run with the command alone, and runs
// the real node for anything else, so the module still builds.
const usageNode = (said: string, status: number) =>
  `#!/bin/sh\nif [ $# = 1 ]; then echo '${said}' >&2; exit ${status}; fi\n` +
  `exec '${process.execPath}' "$@"\n`

// The check holds the command to exiting 2 with a usage line that names all six commands, and
// not to its words, which the framework's own tests hold, so new words pass it, while a usage that
// exits 0, or one that leaves a command out, fails it.
test.for([
  {
    how: 'other words that name every command',
    said: 'Usage: bifrost-module build, dev, test, analyze, fix or release <tag>',
    status: 2,
    passes: true,
  },
  {
    how: 'the usage with status 0',
    said: 'Usage: bifrost-module build, dev, test, analyze, fix or release <tag>',
    status: 0,
    passes: false,
  },
  {
    how: 'a usage that leaves out release',
    said: 'Usage: bifrost-module build, dev, test, analyze or fix',
    status: 2,
    passes: false,
  },
  {
    how: 'a usage that only has the commands inside other words',
    said: 'Usage: bifrost-module rebuild, dev, test, analyze, fix or prerelease',
    status: 2,
    passes: false,
  },
  {
    how: 'the usage from before it named them all',
    said: 'Usage: bifrost-module build, or bifrost-module release <tag>',
    status: 2,
    passes: false,
  },
])('theCommandCheckHoldsTheUsageToItsCommands ($how)', ({ said, status, passes }, t) => {
  const done = runCheck(t, usageNode(said, status))
  if (passes) {
    assert.equal(done.status, 0, done.stderr)
    assert.match(done.stdout, /^Built dist: module\.js is \d+ bytes/)
  } else {
    assert.equal(done.status, 1)
    assert.equal(
      done.stdout,
      `::error::bifrost-module said "${said}" with status ${status}, not its usage.\n`,
    )
  }
})
