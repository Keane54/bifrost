// The Release workflow's two npm jobs, read job by job from release.yml. npm-pack runs the
// workspace's code, so it holds no secret, and npm-publish holds npm's publish token, so it runs
// just GitHub's own actions and npm on the tarballs it's handed, once each matches the SHA-256
// npm-pack gave for it. The steps that matter run here too: the one that writes each package's
// version and repository with the real npm, the checksums with the real sha256sum, and the publish
// and version checks with a fake npm, so nothing reaches the registry.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, dirname, join } from 'node:path'
import { test } from 'node:test'
import type { TestContext } from 'node:test'
import {
  job as jobOf,
  jobKeys,
  namesSecrets,
  readJobs,
  step,
  steps,
  under,
  workflowHead,
} from './workflow.ts'

const workspace = join(import.meta.dirname, '..')
const workflowPath = join(workspace, '..', '.github', 'workflows', 'release.yml')
const workflow = readFileSync(workflowPath, 'utf8')
const jobs = readJobs(workflow)
const job = (name: string) => jobOf(workflow, name)

function tempFolder(t: TestContext): string {
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-release-workflow-'))
  t.after(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

const numbers = ['no', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight']

test('theHeaderListsEveryJob', () => {
  const header = workflow.slice(0, workflow.indexOf('\non:')).replace(/\n# ?/g, ' ')
  assert.match(header, new RegExp(`has ${numbers[jobs.size]} jobs`))
  assert.deepEqual([...jobs.keys()], [
    'check',
    'build',
    'sign',
    'publish',
    'npm-pack',
    'npm-publish',
  ])
  for (const name of jobs.keys()) assert.match(header, new RegExp(`\\b${name}\\b`), name)
})

test('theReleaseJobsKeepTheirRoles', () => {
  const pack = job('npm-pack')
  const packKeys = jobKeys(pack)
  assert.equal(packKeys.get('needs'), 'check')
  // The build job's guard, so a release with nothing to release doesn't pack the last version
  // again, and a dry run still packs.
  assert.equal(packKeys.get('if'), "needs.check.outputs.version != '' || inputs.mode == 'dry-run'")
  assert.equal(packKeys.get('if'), jobKeys(job('build')).get('if'))
  assert.equal(packKeys.get('runs-on'), 'ubuntu-latest')
  assert.equal(packKeys.has('environment'), false)
  assert.deepEqual(under(pack, 'permissions', 4), ['contents: read'])
  assert.equal(namesSecrets(pack), false)
  assert.doesNotMatch(pack, /id-token/)
  assert.deepEqual(under(pack, 'env', 4), ['APP_VERSION: ${{ needs.check.outputs.app_version }}'])
  // Nothing above jobs: hands a job a secret either, such as a workflow-level env.
  assert.equal(namesSecrets(workflowHead(workflow)), false)

  const checkout = step(pack, 'Checkout code')
  assert.match(checkout.uses ?? '', /^actions\/checkout@/)
  assert.deepEqual(checkout.with, [
    'ref: ${{ needs.check.outputs.sha }}',
    'persist-credentials: false',
  ])
  const node = step(pack, 'Setup Node.js')
  assert.deepEqual(node.with, ['node-version: "24"', 'package-manager-cache: false'])
  assert.equal(
    step(pack, 'Install the module workspace').run,
    'pnpm --dir modules install --frozen-lockfile --ignore-scripts',
  )
  assert.equal(
    step(pack, 'Build and pack the packages').run,
    'node modules/scripts/pack.ts --out "$RUNNER_TEMP/npm"',
  )
  // Each tarball's SHA-256 leaves as a job output, which npm-publish reads.
  assert.deepEqual(under(pack, 'outputs', 4), [
    'module_framework_sha256: ${{ steps.checksums.outputs.module_framework_sha256 }}',
    'create_module_sha256: ${{ steps.checksums.outputs.create_module_sha256 }}',
  ])
  assert.match(pack, /^ {8}id: checksums$/m)
  assert.deepEqual(
    steps(pack).map(each => each.name).slice(-3),
    ['Build and pack the packages', "Record the packages' checksums", 'Upload the packages'],
  )
  const upload = step(pack, 'Upload the packages')
  assert.match(upload.uses ?? '', /^actions\/upload-artifact@/)
  assert.deepEqual(upload.with, [
    'name: npm-packages',
    'path: ${{ runner.temp }}/npm/',
    'if-no-files-found: error',
    'retention-days: 7',
  ])

  const publish = job('npm-publish')
  const publishKeys = jobKeys(publish)
  assert.equal(publishKeys.get('needs'), '[check, publish, npm-pack]')
  assert.equal(publishKeys.get('if'), "inputs.mode == 'release'")
  assert.equal(publishKeys.get('environment'), 'npm')
  assert.deepEqual(under(publish, 'permissions', 4), ['contents: read', 'id-token: write'])
  assert.equal(namesSecrets(publish), false)
  // Only GitHub's own actions, and no checkout, so none of the repo's code is there to run.
  const actions = steps(publish).flatMap(each => (each.uses ? [each.uses.split('@')[0]] : []))
  assert.deepEqual(actions, ['actions/setup-node', 'actions/download-artifact'])
  assert.deepEqual(step(publish, 'Setup Node.js').with, [
    'node-version: "24"',
    'registry-url: https://registry.npmjs.org',
    'package-manager-cache: false',
  ])
  assert.deepEqual(step(publish, 'Download the packages').with, [
    'name: npm-packages',
    'path: ${{ runner.temp }}/npm',
  ])
  // The tarballs are checked against npm-pack's job outputs, which no other job can change,
  // before anything's published.
  assert.deepEqual(steps(publish).map(each => each.name), [
    'Setup Node.js',
    'Check npm can use trusted publishing',
    'Download the packages',
    'Check the packages are the ones npm-pack made',
    'Publish the packages',
  ])
  assert.deepEqual(step(publish, 'Check the packages are the ones npm-pack made').env, [
    'MODULE_FRAMEWORK_SHA256: ${{ needs.npm-pack.outputs.module_framework_sha256 }}',
    'CREATE_MODULE_SHA256: ${{ needs.npm-pack.outputs.create_module_sha256 }}',
  ])
  // Nothing but npm --version, npm view and npm publish: no pnpm, no node, no install. A command
  // is npm when it starts a line, a $( or a pipe, rather than sitting in a message.
  const shell = steps(publish).flatMap(each => (each.run ? [each.run] : [])).join('\n')
  assert.doesNotMatch(shell, /\b(pnpm|node|npx|yarn|corepack)\b/)
  const npm = [...shell.matchAll(/(?:^|\$\(|[;&|])\s*npm +([^\s)]+)/gm)].map(match => match[1])
  assert.deepEqual([...new Set(npm)].sort(), ['--version', 'publish', 'view'])
  assert.match(shell, /npm publish "\$tarball" --access public --provenance --ignore-scripts$/m)

  // Only npm-publish can ask GitHub for an OIDC token.
  assert.equal(workflow.match(/id-token: write/g)?.length, 1)
})

test('everyActionIsPinnedToACommit', () => {
  const uses = workflow
    .split('\n')
    .map(line => line.trim().replace(/^- /, ''))
    .filter(line => line.startsWith('uses:'))
  assert.ok(uses.length > 0)
  for (const line of uses) {
    assert.match(line, /^uses: [\w.-]+\/[\w.-]+@[0-9a-f]{40} # v\d+(?:\.\d+)*$/, line)
  }
})

test('thePackJobWritesTheReleasesVersionAndRepository', t => {
  const script = step(job('npm-pack'), 'Set the version and the repository').run ?? ''
  const root = tempFolder(t)
  for (const name of ['framework', 'create-module']) {
    mkdirSync(join(root, 'modules', name), { recursive: true })
    copyFileSync(
      join(workspace, name, 'package.json'),
      join(root, 'modules', name, 'package.json'),
    )
  }
  // The real npm, with a cache and a user config of its own, so its logs and settings stay in
  // the temp folder.
  writeFileSync(join(root, 'npmrc'), '')
  const done = spawnSync('bash', ['-e', '-c', script], {
    cwd: root,
    env: {
      PATH: [dirname(process.execPath), process.env.PATH].join(delimiter),
      HOME: root,
      APP_VERSION: '1.4.0',
      GITHUB_REPOSITORY: 'example-owner/demo-module',
      npm_config_cache: join(root, 'npm-cache'),
      npm_config_userconfig: join(root, 'npmrc'),
      npm_config_update_notifier: 'false',
    },
    encoding: 'utf8',
  })
  assert.equal(done.status, 0, done.stderr)
  for (const name of ['framework', 'create-module']) {
    const written = JSON.parse(readFileSync(join(root, 'modules', name, 'package.json'), 'utf8'))
    const original = JSON.parse(readFileSync(join(workspace, name, 'package.json'), 'utf8'))
    assert.equal(written.version, '1.4.0', name)
    assert.deepEqual(
      written.repository,
      { type: 'git', url: 'git+https://github.com/example-owner/demo-module.git' },
      name,
    )
    // Nothing else changes.
    assert.deepEqual({ ...written, version: '0.0.0', repository: undefined }, {
      ...original,
      repository: undefined,
    })
  }
})

// Runs one of npm-publish's steps with a fake npm, which logs what it's asked, answers --version
// with the version given and view with the version only for the packages listed.
function runPublishStep(
  t: TestContext,
  name: string,
  options: { npmVersion?: string; listed?: string[]; tarballs?: string[] },
) {
  const root = tempFolder(t)
  const bin = join(root, 'bin')
  mkdirSync(bin)
  const npm = join(bin, 'npm')
  writeFileSync(
    npm,
    [
      '#!/bin/sh',
      'echo "$*" >> "$NPM_LOG"',
      'case "$1" in',
      '  --version) echo "$FAKE_NPM_VERSION" ;;',
      '  view)',
      '    case " $LISTED " in',
      '      *" $2 "*) echo "${2##*@}" ;;',
      '      *) echo "npm error code E404" >&2; exit 1 ;;',
      '    esac ;;',
      'esac',
      '',
    ].join('\n'),
  )
  chmodSync(npm, 0o755)
  const packages = join(root, 'temp', 'npm')
  mkdirSync(packages, { recursive: true })
  const tarballs = options.tarballs ?? [
    'bifrost-modules-module-framework-1.4.0.tgz',
    'bifrost-modules-create-module-1.4.0.tgz',
  ]
  for (const tarball of tarballs) writeFileSync(join(packages, tarball), 'packed')
  const log = join(root, 'npm.log')
  writeFileSync(log, '')
  const script = step(job('npm-publish'), name).run ?? ''
  const done = spawnSync('bash', ['-e', '-c', script], {
    cwd: root,
    env: {
      PATH: [bin, process.env.PATH].join(delimiter),
      RUNNER_TEMP: join(root, 'temp'),
      APP_VERSION: '1.4.0',
      NPM_LOG: log,
      FAKE_NPM_VERSION: options.npmVersion ?? '11.6.2',
      LISTED: (options.listed ?? []).join(' '),
    },
    encoding: 'utf8',
  })
  const calls = readFileSync(log, 'utf8').split('\n').filter(line => line !== '')
  return { status: done.status, stdout: done.stdout, calls, packages }
}

test('anOldNpmStopsThePublishWithAClearLine', t => {
  const step = 'Check npm can use trusted publishing'
  for (const version of ['11.5.1', '11.6.2', '11.10.0', '12.0.0']) {
    assert.equal(runPublishStep(t, step, { npmVersion: version }).status, 0, version)
  }
  for (const version of ['10.9.2', '11.5.0', '11.4.10']) {
    const done = runPublishStep(t, step, { npmVersion: version })
    assert.equal(done.status, 1, version)
    assert.equal(
      done.stdout,
      `::error::Trusted publishing needs npm 11.5.1 or later, and this runner's Node 24 has npm ` +
        `${version}. Pin a newer Node 24 in this job.\n`,
    )
  }
})

test('aRerunPublishesOnlyWhatNpmHasntGot', t => {
  const step = 'Publish the packages'
  const framework = '@bifrost-modules/module-framework@1.4.0'
  const create = '@bifrost-modules/create-module@1.4.0'
  const view = (spec: string) => `view ${spec} version --userconfig /dev/null`
  const publishOf = (packages: string, file: string) =>
    `publish ${join(packages, file)} --access public --provenance --ignore-scripts`

  // The first run publishes the framework, then the scaffold.
  const first = runPublishStep(t, step, {})
  assert.equal(first.status, 0)
  assert.deepEqual(first.calls, [
    view(framework),
    publishOf(first.packages, 'bifrost-modules-module-framework-1.4.0.tgz'),
    view(create),
    publishOf(first.packages, 'bifrost-modules-create-module-1.4.0.tgz'),
  ])

  // A rerun after the framework went up publishes only the scaffold.
  const rerun = runPublishStep(t, step, { listed: [framework] })
  assert.equal(rerun.status, 0)
  assert.deepEqual(rerun.calls, [
    view(framework),
    view(create),
    publishOf(rerun.packages, 'bifrost-modules-create-module-1.4.0.tgz'),
  ])
  assert.match(rerun.stdout, /@bifrost-modules\/module-framework 1\.4\.0 is on npm already/)

  // With both on npm, nothing's published, and a missing tarball stops the job.
  const done = runPublishStep(t, step, { listed: [framework, create] })
  assert.deepEqual([done.status, done.calls], [0, [view(framework), view(create)]])
  const missing = runPublishStep(t, step, {
    tarballs: ['bifrost-modules-module-framework-1.4.0.tgz'],
  })
  assert.equal(missing.status, 1)
  assert.match(
    missing.stdout,
    /The npm-packages artifact has no bifrost-modules-create-module-1\.4\.0\.tgz\./,
  )
})

// Runs npm-pack's checksum step on two tarballs, then npm-publish's check with the job outputs it
// wrote, as GitHub hands them over, after the test has had a chance to swap a tarball.
function checkTarballs(
  t: TestContext,
  change: { swap?: string; drop?: string; output?: string } = {},
) {
  const root = tempFolder(t)
  const packages = join(root, 'temp', 'npm')
  mkdirSync(packages, { recursive: true })
  const names = ['module-framework', 'create-module']
  for (const name of names) {
    writeFileSync(join(packages, `bifrost-modules-${name}-1.4.0.tgz`), `packed ${name}`)
  }
  const output = join(root, 'output')
  writeFileSync(output, '')
  const env = {
    PATH: process.env.PATH ?? '',
    RUNNER_TEMP: join(root, 'temp'),
    APP_VERSION: '1.4.0',
  }
  const run = (script: string, more: Record<string, string>) =>
    spawnSync('bash', ['-e', '-c', script], {
      cwd: root,
      env: { ...env, ...more },
      encoding: 'utf8',
    })

  const packed = run(step(job('npm-pack'), "Record the packages' checksums").run ?? '', {
    GITHUB_OUTPUT: output,
  })
  assert.equal(packed.status, 0, packed.stderr)
  const outputs = new Map(
    readFileSync(output, 'utf8')
      .split('\n')
      .filter(line => line !== '')
      .map(line => line.split('=') as [string, string]),
  )
  if (change.swap !== undefined) writeFileSync(join(packages, change.swap), 'something else')
  if (change.drop !== undefined) rmSync(join(packages, change.drop))
  if (change.output !== undefined) outputs.delete(change.output)
  const checkStep = step(job('npm-publish'), 'Check the packages are the ones npm-pack made')
  const check = run(checkStep.run ?? '', {
    MODULE_FRAMEWORK_SHA256: outputs.get('module_framework_sha256') ?? '',
    CREATE_MODULE_SHA256: outputs.get('create_module_sha256') ?? '',
  })
  return { outputs, status: check.status, stdout: check.stdout }
}

test('aTarballThatIsntWhatNpmPackMadeIsNeverPublished', t => {
  // npm-pack writes a SHA-256 for each tarball, and the same files pass npm-publish's check.
  const same = checkTarballs(t)
  assert.deepEqual([...same.outputs.keys()], ['module_framework_sha256', 'create_module_sha256'])
  for (const sum of same.outputs.values()) assert.match(sum, /^[0-9a-f]{64}$/)
  assert.deepEqual([same.status, same.stdout], [0, ''])

  // A tarball another job put in the artifact's place stops the job with a plain line.
  for (const name of ['module-framework', 'create-module']) {
    const file = `bifrost-modules-${name}-1.4.0.tgz`
    const swapped = checkTarballs(t, { swap: file })
    assert.equal(swapped.status, 1, file)
    assert.equal(
      swapped.stdout,
      `::error::${file} isn't the file npm-pack made, as its SHA-256 is different, so nothing ` +
        'was published.\n',
    )
  }

  // So does a missing tarball, or a checksum that didn't come through.
  const missing = checkTarballs(t, { drop: 'bifrost-modules-create-module-1.4.0.tgz' })
  assert.deepEqual(
    [missing.status, missing.stdout],
    [1, '::error::The npm-packages artifact has no bifrost-modules-create-module-1.4.0.tgz.\n'],
  )
  const noSum = checkTarballs(t, { output: 'module_framework_sha256' })
  assert.equal(noSum.status, 1)
  assert.match(noSum.stdout, /bifrost-modules-module-framework-1\.4\.0\.tgz isn't the file/)
})
