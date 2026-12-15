// The host check workflow, read job by job from module-host-check.yml. A pull request runs the
// branch's own code, so the contract job it starts holds no secret and can't ask for a token, and
// the three jobs of the signed run only ever start by hand on main. Every workflow pins the same
// Xcode, and a change to any of them starts a contract run. No job in this workflow or the Release
// one unpacks a ZIP before check-zip.sh has checked it in the same step, leaves the folder
// unchecked after, or can carry on past a failed check through its shell, a set or
// continue-on-error. The sign jobs in both remove the key files, and the Release one its
// provisioning profile too, before they delete the keychain, which a run of the real step, with a
// security that fails, proves.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'
import { test } from 'node:test'
import type { TestContext } from 'node:test'
import {
  checkedUnpacks,
  job,
  jobKeys,
  namesSecrets,
  readJobs,
  step,
  steps,
  under,
  unpacksIn,
  workflowHead,
} from './workflow.ts'

const workflows = join(import.meta.dirname, '..', '..', '.github', 'workflows')
const workflow = readFileSync(join(workflows, 'module-host-check.yml'), 'utf8')
const release = readFileSync(join(workflows, 'release.yml'), 'utf8')

const signedRun = "github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main'"

test('theSignedRunOnlyStartsByHandOnMain', () => {
  const jobs = readJobs(workflow)
  assert.deepEqual([...jobs.keys()], ['build', 'sign', 'check', 'contract'])
  for (const name of ['build', 'sign', 'check']) {
    assert.equal(jobKeys(job(workflow, name)).get('if'), signedRun, name)
  }
  // Only the sign job holds secrets, through the release environment, which allows only main.
  for (const [name, body] of jobs) {
    const signs = name === 'sign'
    assert.equal(jobKeys(body).get('environment'), signs ? 'release' : undefined, name)
    assert.equal(namesSecrets(body), signs, name)
  }
  // Nor does anything above jobs:, such as a workflow-level env, which every job would get.
  assert.equal(namesSecrets(workflowHead(workflow)), false)
  // A run by hand takes no inputs, so nothing typed into the form reaches a job.
  const on = under(workflow.split('\n'), 'on', 0)
  assert.deepEqual(under(on, 'workflow_dispatch', 0), [])
})

test('theContractRunsOnEveryChangeToTheRendererOrTheHost', () => {
  const on = under(workflow.split('\n'), 'on', 0)
  assert.deepEqual(
    on.filter(line => !line.startsWith(' ')),
    ['workflow_dispatch:', 'pull_request:', 'push:'],
  )
  const paths = [
    'modules/pnpm-lock.yaml',
    'modules/package.json',
    'modules/pnpm-workspace.yaml',
    'modules/tsconfig.base.json',
    'modules/framework/package.json',
    'modules/framework/tsconfig*.json',
    'modules/framework/src/**',
    'modules/host-check/**',
    'tools/module-host-check/**',
    'Packages/Bifrost/Package.swift',
    'Packages/Bifrost/Package.resolved',
    'Packages/Bifrost/Sources/BifrostModuleHost*/**',
    'scripts/module-host-check/**',
    'scripts/release/lib.sh',
    '.github/workflows/module-host-check.yml',
    '.github/workflows/ci.yml',
    '.github/workflows/release.yml',
  ]
  for (const event of ['pull_request', 'push']) {
    const trigger = under(on, event, 0)
    assert.deepEqual(trigger.filter(line => !line.startsWith(' ')), [
      'branches: [main]',
      'paths:',
    ], event)
    assert.deepEqual(under(trigger, 'paths', 0), paths.map(path => `- ${path}`), event)
  }

  const contract = job(workflow, 'contract')
  const keys = jobKeys(contract)
  // Pull requests and pushes only: a run by hand is the signed run, which checks the same host.
  assert.equal(keys.get('if'), "github.event_name != 'workflow_dispatch'")
  assert.equal(keys.get('runs-on'), 'macos-26')
  assert.equal(keys.get('timeout-minutes'), '30')
  assert.equal(keys.has('needs'), false)
  assert.equal(keys.has('environment'), false)
  assert.equal(namesSecrets(contract), false)
  assert.doesNotMatch(contract, /id-token/)
  // A new push to a pull request stops that PR's old run, and a run on main is never stopped.
  assert.deepEqual(under(contract.split('\n'), 'concurrency', 4), [
    'group: module-host-check-contract-${{ github.event.pull_request.number || github.ref }}',
    "cancel-in-progress: ${{ github.event_name == 'pull_request' }}",
  ])
  // The signed run has no group, so nothing a contract run does can stop it.
  for (const name of ['build', 'sign', 'check']) {
    assert.equal(jobKeys(job(workflow, name)).has('concurrency'), false, name)
  }
  assert.equal(workflow.split('\n').includes('concurrency:'), false)
  // The Xcode the build job pins.
  const developerDir = (body: string) => under(body.split('\n'), 'env', 4)
  assert.deepEqual(developerDir(contract), developerDir(job(workflow, 'build')))

  // Only GitHub's and pnpm's own actions, and one real step, which is the contract script.
  const found = steps(contract)
  assert.deepEqual(found.flatMap(each => (each.uses ? [each.uses.split('@')[0]] : [])), [
    'actions/checkout',
    'pnpm/action-setup',
    'actions/setup-node',
    'actions/upload-artifact',
  ])
  assert.deepEqual(step(contract, 'Checkout code').with, ['persist-credentials: false'])
  assert.deepEqual(step(contract, 'Setup Node.js').with, [
    'node-version: "24"',
    'package-manager-cache: false',
  ])
  assert.deepEqual(
    found.flatMap(each => (each.run ? [each.name] : [])),
    ['Check the Xcode version', 'Run the renderer contract'],
  )
  assert.equal(
    step(contract, 'Check the Xcode version').run,
    step(job(workflow, 'build'), 'Check the Xcode version').run,
  )
  assert.equal(
    step(contract, 'Run the renderer contract').run,
    'scripts/module-host-check/contract.sh',
  )
  // The report goes up after a failed contract too.
  const upload = step(contract, 'Upload the report')
  assert.equal(upload.if, 'always()')
  assert.deepEqual(upload.with, [
    'name: module-host-check-contract',
    'path: .build/module-host-check/contract-report.json',
    'retention-days: 7',
  ])
})

// Every workflow that builds or signs pins one Xcode, and the contract job runs on a change to any
// of them, so a new pin always gets a contract run (T4a).
test('theXcodePinIsTheSameEverywhere', () => {
  const pins: string[] = []
  for (const file of ['ci.yml', 'release.yml', 'module-host-check.yml']) {
    const text = readFileSync(join(workflows, file), 'utf8')
    const found = text.split('\n').flatMap(line => {
      const pin = /^ +DEVELOPER_DIR: (.*)$/.exec(line)?.[1]
      return pin === undefined ? [] : [pin]
    })
    assert.ok(found.length > 0, `${file} pins no Xcode`)
    pins.push(...found)
    // Nor does a step set it some other way, such as through GITHUB_ENV.
    assert.doesNotMatch(text, /DEVELOPER_DIR=/, file)
  }
  // ci.yml's one job, release.yml's build and sign jobs, and this one's build, sign and contract.
  assert.equal(pins.length, 6)
  assert.deepEqual([...new Set(pins)], [pins[0]])
  assert.match(pins[0] ?? '', /^\/Applications\/Xcode_\d+(?:\.\d+)*\.app\/Contents\/Developer$/)

  const on = under(workflow.split('\n'), 'on', 0)
  for (const event of ['pull_request', 'push']) {
    const paths = under(under(on, event, 0), 'paths', 0)
    for (const file of ['ci.yml', 'release.yml', 'module-host-check.yml']) {
      assert.ok(paths.includes(`- .github/workflows/${file}`), `${event} misses ${file}`)
    }
  }
})

// Every unpack in every job of both workflows is checked before and after (checkedUnpacks): the
// two sign jobs, the host check's check job and the Release workflow's check-app job.
test('everyUnpackIsCheckedFirst', () => {
  const unpacked: string[] = []
  for (const [file, text] of [['module-host-check.yml', workflow], ['release.yml', release]]) {
    const found = checkedUnpacks(text)
    assert.deepEqual(found.problems, [], file)
    unpacked.push(...found.unpacked.map(name => `${file} ${name}`))
  }
  assert.deepEqual(unpacked, [
    'module-host-check.yml sign',
    'module-host-check.yml check',
    'release.yml sign',
    'release.yml check-app',
  ])
})

// A check that can't fail, or isn't there, doesn't count.
test('anUnpackCheckThatCantFailDoesntCount', () => {
  const good = [
    'scripts/release/check-zip.sh "$zip" Bifrost.app',
    'ditto -x -k "$zip" "$RUNNER_TEMP/app"',
    'scripts/release/check-unpack.sh "$RUNNER_TEMP/app" Bifrost.app',
  ]
  assert.deepEqual(unpacksIn(good.join('\n'), undefined), {
    unpacks: ['"$zip" into "$RUNNER_TEMP/app"'],
    problems: [],
  })
  const [zipCheck = '', unpack = '', unpackCheck = ''] = good
  const bad: [string, string[], string?][] = [
    ['a zip check that ends in || true', [`${zipCheck} || true`, unpack, unpackCheck]],
    ['a zip check after the unpack', [unpack, zipCheck, unpackCheck]],
    ['a zip check of another ZIP', [zipCheck.replace('$zip', '$other'), unpack, unpackCheck]],
    ['a zip check behind !', [`! ${zipCheck}`, unpack, unpackCheck]],
    ['an unpack check that ends in || true', [zipCheck, unpack, `${unpackCheck} || true`]],
    ['an unpack check of another top', [zipCheck, unpack, unpackCheck.replace('Bifrost', 'O')]],
    ['a line between the unpack and its check', [zipCheck, unpack, 'echo hi', unpackCheck]],
    ['no unpack check', [zipCheck, unpack]],
    ['set +e first', ['set +e', ...good]],
    ['a shell that keeps going', good, 'bash {0}'],
    ['ditto -xk', [zipCheck, 'ditto -xk "$zip" "$RUNNER_TEMP/app"', unpackCheck]],
  ]
  // Each of these turns -e off among other options, which an ordinary edit could do.
  for (const line of [
    'set +eu',
    'set +ex',
    'set +ue',
    'set -u +e',
    'set -x +eu',
    'set +o errexit',
    'set -u +o errexit',
    'set -e; set +e',
    'shopt -u -o errexit',
  ]) {
    bad.push([line, [line, ...good]])
  }
  for (const [label, lines, shell] of bad) {
    assert.notDeepEqual(unpacksIn(lines.join('\n'), shell).problems, [], label)
  }
  // Options that leave -e on still count.
  for (const line of ['set -eu', 'set -euo pipefail', 'set +x', 'set +u', 'set +o pipefail']) {
    assert.deepEqual(unpacksIn([line, ...good].join('\n'), undefined).problems, [], line)
  }
})

// A step with no shell of its own runs in a defaults: block's, and continue-on-error lets a job
// carry on past a failed check, so each of these doesn't count either, wherever it's set.
test('aWorkflowThatKeepsGoingDoesntCount', () => {
  const workflowWith = (head: string[], jobLines: string[], stepLines: string[]) =>
    [
      'name: Example',
      ...head,
      'jobs:',
      '  sign:',
      '    runs-on: macos-26',
      ...jobLines,
      '    steps:',
      '      - name: Unpack the app',
      ...stepLines,
      '        run: |',
      '          scripts/release/check-zip.sh "$zip" Bifrost.app',
      '          ditto -x -k "$zip" "$RUNNER_TEMP/app"',
      '          scripts/release/check-unpack.sh "$RUNNER_TEMP/app" Bifrost.app',
      '      - name: Check the app',
      '        run: scripts/release/host-check.sh "$RUNNER_TEMP/app"',
    ].join('\n')
  assert.deepEqual(checkedUnpacks(workflowWith([], [], [])), { unpacked: ['sign'], problems: [] })
  // A defaults: block that only moves the working folder, a shell: bash default and an explicit
  // false change nothing.
  const fine: [string[], string[], string[]][] = [
    [['defaults:', '  run:', '    working-directory: modules'], [], []],
    [[], ['    defaults:', '      run:', '        shell: bash'], []],
    [[], ['    continue-on-error: false'], []],
    [[], [], ['        continue-on-error: false']],
  ]
  for (const [head, jobLines, stepLines] of fine) {
    const found = checkedUnpacks(workflowWith(head, jobLines, stepLines))
    assert.deepEqual(found.problems, [], [...head, ...jobLines, ...stepLines].join(' '))
  }
  const bad: [string, string[], string[], string[]][] = [
    ['a workflow default shell', ['defaults:', '  run:', '    shell: sh'], [], []],
    ['a job default shell', [], ['    defaults:', '      run:', '        shell: bash {0}'], []],
    ['a default in flow style', [], ['    defaults: { run: { shell: sh } }'], []],
    ['a default under run in flow style', [], ['    defaults:', '      run: { shell: sh }'], []],
    ['continue-on-error on the job', [], ['    continue-on-error: true'], []],
    ['continue-on-error from an expression', [], ['    continue-on-error: ${{ true }}'], []],
    ['continue-on-error on the unpack', [], [], ['        continue-on-error: true']],
  ]
  for (const [label, head, jobLines, stepLines] of bad) {
    const found = checkedUnpacks(workflowWith(head, jobLines, stepLines))
    assert.deepEqual(found.unpacked, ['sign'], label)
    assert.notDeepEqual(found.problems, [], label)
  }
  // continue-on-error on the check after the unpack counts as well.
  const later = `${workflowWith([], [], [])}\n        continue-on-error: true`
  assert.notDeepEqual(checkedUnpacks(later).problems, [])
})

test('theSecretsCheckSeesEveryWayAJobCanReadOne', () => {
  // The old check, a match for "secrets." anywhere in the job, missed each of these.
  for (const line of [
    "        run: echo ${{ secrets['APPLE_API_KEY_P8'] }} > key.p8",
    '          ALL: ${{ toJSON(secrets) }}',
    '    secrets: inherit',
  ]) {
    assert.equal(namesSecrets(line), true, line)
  }
  // GitHub's context names ignore case, so these read secrets too.
  for (const line of [
    '          KEY: ${{ SECRETS.APPLE_API_KEY_P8 }}',
    "        run: echo ${{ Secrets['CSC_LINK'] }}",
    '    secrets: Inherit',
    '    SECRETS: inherit',
  ]) {
    assert.equal(namesSecrets(line), true, line)
  }
  // A workflow-level env reaches every job, and the head is what's above jobs:.
  const head = workflowHead(
    ['name: Example', 'env:', '  KEY: ${{ secrets.KEY }}', 'jobs:', '  build:', '    steps:'].join(
      '\n',
    ),
  )
  assert.equal(head, 'name: Example\nenv:\n  KEY: ${{ secrets.KEY }}')
  assert.equal(namesSecrets(head), true)
  // GitHub expands an expression in a shell comment too, so the secret still reaches the job.
  assert.equal(namesSecrets('          # echo ${{ secrets.CSC_LINK }}'), true)
  assert.equal(namesSecrets('          KEY: ${{ secrets.APPLE_API_KEY_P8 }}'), true)
  // A comment or a name can say the word. The old check failed on the comment.
  for (const line of [
    '    # The job holds no secrets. It only builds.',
    '    name: Build the check app (no secrets)',
    '      - name: Check the host on ${{ matrix.image }} (no secrets)',
  ]) {
    assert.equal(namesSecrets(line), false, line)
  }
})

test('theWorkflowCanOnlyReadTheRepo', () => {
  assert.deepEqual(under(workflow.split('\n'), 'permissions', 0), ['contents: read'])
  // No job widens it, and none can ask GitHub for an OIDC token.
  for (const [name, body] of readJobs(workflow)) {
    assert.equal(jobKeys(body).has('permissions'), false, name)
  }
  assert.doesNotMatch(workflow, /id-token/)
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

// Runs a sign job's cleanup step under bash -e, as GitHub runs it, with a fake security that logs
// what it's asked and exits with the code given. The temp folder holds the key files the job
// writes, and the keychain unless the run says it was never made.
function runCleanup(
  t: TestContext,
  script: string,
  options: { securityExits: number; keychain: boolean; keyFiles: string[] },
) {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-cleanup-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const bin = join(root, 'bin')
  const temp = join(root, 'temp')
  mkdirSync(bin)
  mkdirSync(temp)
  const security = join(bin, 'security')
  writeFileSync(
    security,
    `#!/bin/sh\necho "$*" >> "$SECURITY_LOG"\nexit ${options.securityExits}\n`,
  )
  chmodSync(security, 0o755)
  const files = [...options.keyFiles]
  if (options.keychain) files.push('signing.keychain-db')
  for (const file of files) writeFileSync(join(temp, file), 'secret')
  const log = join(root, 'security.log')
  writeFileSync(log, '')
  const done = spawnSync('bash', ['-e', '-c', script], {
    cwd: root,
    env: {
      PATH: [bin, process.env.PATH].join(delimiter),
      RUNNER_TEMP: temp,
      SECURITY_LOG: log,
    },
    encoding: 'utf8',
  })
  return {
    status: done.status,
    calls: readFileSync(log, 'utf8').split('\n').filter(line => line !== ''),
    keyFilesLeft: options.keyFiles.filter(file => existsSync(join(temp, file))),
    keychain: join(temp, 'signing.keychain-db'),
  }
}

test('theSignJobsRemoveTheKeyFilesBeforeTheKeychain', t => {
  for (const [file, text] of [['module-host-check.yml', workflow], ['release.yml', release]]) {
    const sign = job(text, 'sign')
    const cleanup = step(sign, 'Remove the signing keychain and the key files')
    assert.equal(cleanup.if, 'always()', file)
    const script = cleanup.run ?? ''
    const lines = script.split('\n')
    const removal = lines.findIndex(line => line.trim().startsWith('rm -f '))
    const deletion = lines.findIndex(line => line.trim().startsWith('security delete-keychain'))
    assert.ok(removal >= 0 && deletion >= 0, file)
    assert.ok(removal < deletion, `${file} deletes the keychain before it removes the key files`)
    // The rm command, with the lines a backslash at the end carries it on to.
    let end = removal
    while ((lines[end] ?? '').endsWith('\\') && end + 1 < deletion) end += 1
    const command = lines.slice(removal, end + 1).join('\n')
    // Every key or profile file the job writes into the runner's temp folder is in that command.
    const keyFile = /\$RUNNER_TEMP\/[\w.-]+\.(?:p8|p12|provisionprofile|plist)\b/g
    const written = [...new Set(sign.match(keyFile))].sort()
    assert.deepEqual(
      written,
      [...command.matchAll(/"(\$RUNNER_TEMP\/[^"]+)"/g)].map(m => m[1]).sort(),
      file,
    )
    const keyFiles = written.map(path => path.replace('$RUNNER_TEMP/', ''))
    // The Release workflow's sign job also writes the provisioning profile and its plist.
    const expected = ['AuthKey.p8', 'signing.p12']
    if (file === 'release.yml') expected.push('bifrost.provisionprofile', 'profile.plist')
    assert.deepEqual(keyFiles, expected.sort(), file)

    // A failed delete fails the step, so the run shows it, but the key files are gone already.
    const failed = runCleanup(t, script, { securityExits: 1, keychain: true, keyFiles })
    assert.notEqual(failed.status, 0, file)
    assert.deepEqual(failed.calls, [`delete-keychain ${failed.keychain}`], file)
    assert.deepEqual(failed.keyFilesLeft, [], file)

    const passed = runCleanup(t, script, { securityExits: 0, keychain: true, keyFiles })
    assert.deepEqual([passed.status, passed.keyFilesLeft], [0, []], file)

    // After a step that failed before the keychain was made, there's no keychain to delete.
    const early = runCleanup(t, script, { securityExits: 1, keychain: false, keyFiles })
    assert.deepEqual([early.status, early.calls, early.keyFilesLeft], [0, [], []], file)
  }
})
