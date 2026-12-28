// The Release workflow's check-app job, its two npm jobs and the sign job's profile step, read job
// by job from release.yml. The profile step takes the secret as base64 only and never prints it.
// check-app starts the signed app with no secret, and the release waits for it. npm-pack runs the
// workspace's code, so it holds no secret, and npm-publish holds npm's publish token, so it runs
// just GitHub's own actions and npm on the tarballs it's handed, once each matches the SHA-256
// npm-pack gave for it. The steps that matter run here too: the profile step with a fake security,
// check-app's keychain step with fake apps, the last look at a release's tag and files with a fake
// git and curl, the question about SDK Compatibility with a fake gh, the one that writes each
// package's version, repository and releases with the real npm, the checksums with the real
// sha256sum, and the publish and version checks with a fake npm, so nothing reaches GitHub or the
// registry.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  copyFileSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import {
  checkedUnpacks,
  jobKeys,
  job as jobOf,
  namesSecrets,
  readJobs,
  runStep,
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
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

const numbers = ['no', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight']

test('theHeaderListsEveryJob', () => {
  const header = workflow.slice(0, workflow.indexOf('\non:')).replace(/\n# ?/g, ' ')
  assert.match(header, new RegExp(`has ${numbers[jobs.size]} jobs`))
  assert.deepEqual(
    [...jobs.keys()],
    ['check', 'build', 'sign', 'check-app', 'publish', 'npm-pack', 'npm-publish', 'summary'],
  )
  for (const name of jobs.keys()) assert.match(header, new RegExp(`\\b${name}\\b`), name)
})

// One release at a time, so a job that hangs would hold the next one back for GitHub's six hours.
// Notarising may take two hours for the app and two for the DMG, and the sign job lets it.
test('everyReleaseJobHasATimeLimit', () => {
  for (const [name, body] of jobs) {
    const limit = Number(jobKeys(body).get('timeout-minutes'))
    assert.ok(limit > 0 && limit < 360, `${name} has a limit of ${limit}`)
  }
  assert.ok(Number(jobKeys(job('sign')).get('timeout-minutes')) > 240)
})

// GitHub cancels a Mac job that gets no runner in 15 minutes, and "Re-run failed jobs" is the way
// on, which needs what the jobs before it made. So every job's files stay for the seven days that
// docs/release.md gives, the unsigned app's too. The debug symbols stay for as long as GitHub keeps
// anything, as a crash report can come in weeks later and nothing else can read it.
test('everyJobsFilesStayForSevenDays', () => {
  const kept = [...jobs].flatMap(([name, body]) =>
    steps(body)
      .filter(each => each.uses?.startsWith('actions/upload-artifact@'))
      .map(each => [name, each.with.filter(line => line.startsWith('retention-days'))]),
  )
  assert.deepEqual(kept, [
    ['build', ['retention-days: 7']],
    ['build', ['retention-days: 90']],
    ['sign', ['retention-days: 7']],
    ['npm-pack', ['retention-days: 7']],
  ])
})

// check-app starts the signed app, so it holds no secret and can only read. It runs in both modes,
// and publish needs it, so nothing goes out, on GitHub or on npm, before it passes.
test('theCheckAppJobHoldsNoSecretAndThePublishWaitsForIt', () => {
  const checkApp = job('check-app')
  const keys = jobKeys(checkApp)
  assert.equal(keys.get('needs'), '[check, sign]')
  // No if, so a dry run checks the app too.
  assert.equal(keys.has('if'), false)
  assert.equal(keys.get('runs-on'), 'macos-26')
  assert.equal(keys.get('timeout-minutes'), '20')
  assert.equal(keys.has('environment'), false)
  assert.deepEqual(under(checkApp, 'permissions', 4), ['contents: read'])
  assert.equal(namesSecrets(checkApp), false)
  assert.doesNotMatch(checkApp, /id-token/)
  assert.deepEqual(under(checkApp, 'env', 4), [
    'APP_VERSION: ${{ needs.check.outputs.app_version }}',
  ])
  assert.equal(jobKeys(job('publish')).get('needs'), '[check, sign, check-app]')

  // Only GitHub's own actions, and the repo's scripts from the commit the app was built from.
  const found = steps(checkApp)
  assert.deepEqual(
    found.flatMap(each => (each.uses ? [each.uses.split('@')[0]] : [])),
    ['actions/checkout', 'actions/download-artifact'],
  )
  assert.deepEqual(step(checkApp, 'checkout').with, [
    'ref: ${{ needs.check.outputs.sha }}',
    'persist-credentials: false',
  ])
  assert.deepEqual(step(checkApp, 'download').with, [
    'name: bifrost-files',
    'path: ${{ runner.temp }}/files',
  ])
  assert.deepEqual(
    found.map(each => each.id),
    ['checkout', 'download', 'unpack', 'signature', 'host', 'keychain', 'start'],
  )
  // check-zip.sh before ditto unpacks anything, and check-unpack.sh right after it.
  const unpack = (step(checkApp, 'unpack').run ?? '').split('\n')
  const zipCheck = unpack.indexOf('scripts/release/check-zip.sh "$zip" Bifrost.app')
  const ditto = unpack.indexOf('ditto -x -k "$zip" "$RUNNER_TEMP/app"')
  const unpackCheck = unpack.indexOf(
    'scripts/release/check-unpack.sh "$RUNNER_TEMP/app" Bifrost.app',
  )
  assert.ok(zipCheck >= 0 && zipCheck < ditto && unpackCheck === ditto + 1)
  // Nor can a shell, a set or a continue-on-error let either job carry on past a failed check
  // (checkedUnpacks, which the host check's test also runs on this workflow).
  const unpacks = checkedUnpacks(workflow)
  assert.deepEqual(unpacks.problems, [])
  assert.deepEqual(unpacks.unpacked, ['sign', 'check-app'])
  assert.deepEqual((step(checkApp, 'signature').run ?? '').split('\n'), [
    'codesign --verify --deep --strict --verbose=2 "$APP"',
    'xcrun stapler validate "$APP"',
    'scripts/release/requirement-check.sh "$APP"',
  ])
  assert.equal(
    step(checkApp, 'host').run,
    'scripts/release/host-check.sh "$APP/Contents/Helpers/bifrost-module-host"',
  )
  // An app that hangs can't hold the runner for the whole job.
  assert.equal(step(checkApp, 'keychain').timeoutMinutes, '5')
  // The whole app starts last (scripts/test-release.sh runs the script on fake apps).
  assert.equal(step(checkApp, 'start').run, 'scripts/release/start-check.sh "$APP"')
  assert.equal(step(checkApp, 'start').timeoutMinutes, '5')
})

// Runs check-app's keychain step on a fake app, whose main executable logs its arguments, prints
// the line given (from a file, so no quoting gets in the way) and exits with the code given, or
// kills itself as macOS kills an app whose profile doesn't allow its entitlements.
function runKeychainStep(t: TestContext, app: { line?: string; exit: number | 'killed' }) {
  const root = tempFolder(t)
  const contents = join(root, 'app', 'Bifrost.app', 'Contents')
  mkdirSync(join(contents, 'MacOS'), { recursive: true })
  writeFileSync(
    join(contents, 'Info.plist'),
    [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<plist version="1.0">',
      '<dict><key>CFBundleExecutable</key><string>Bifrost</string></dict>',
      '</plist>',
      '',
    ].join('\n'),
  )
  const log = join(root, 'arguments.log')
  const text = join(root, 'line.txt')
  if (app.line !== undefined) writeFileSync(text, `${app.line}\n`)
  const main = join(contents, 'MacOS', 'Bifrost')
  writeFileSync(
    main,
    [
      '#!/bin/sh',
      `printf '%s\\n' "$#" "$@" > '${log}'`,
      ...(app.line === undefined ? [] : [`cat '${text}'`]),
      app.exit === 'killed' ? 'kill -KILL $$' : `exit ${app.exit}`,
      '',
    ].join('\n'),
  )
  chmodSync(main, 0o755)
  const summary = join(root, 'summary.md')
  writeFileSync(summary, '')
  const done = runStep(step(job('check-app'), 'keychain').run ?? '', {
    cwd: root,
    env: {
      PATH: process.env.PATH ?? '',
      APP: join(root, 'app', 'Bifrost.app'),
      GITHUB_STEP_SUMMARY: summary,
    },
  })
  return {
    status: done.status,
    stdout: done.stdout,
    summary: readFileSync(summary, 'utf8'),
    arguments: readFileSync(log, 'utf8'),
  }
}

test('theKeychainStepPassesSkipsOrFailsOnWhatTheAppSays', t => {
  const pass = 'PASS: the keychain kept the value, gave it back and deleted it.'
  const passed = runKeychainStep(t, { line: pass, exit: 0 })
  assert.equal(passed.status, 0)
  // The app gets exactly the one argument.
  assert.equal(passed.arguments, '1\n--check-keychain\n')
  assert.equal(passed.stdout, `${pass}\n`)
  assert.equal(passed.summary, `Keychain round trip: ${pass}\n`)

  // A runner's keychain that won't take part is a SKIP in the summary and a warning, not a
  // failure, as the hands-on covers it.
  const skip = 'SKIP: write: the keychain is locked or wants a person, so the hands-on checks this.'
  const skipped = runKeychainStep(t, { line: skip, exit: 3 })
  assert.equal(skipped.status, 0)
  assert.equal(skipped.stdout, `${skip}\n::warning::${skip}\n`)
  assert.equal(skipped.summary, `Keychain round trip: ${skip}\n`)

  const fail = "FAIL: read: the value that came back isn't the one it wrote."
  const failed = runKeychainStep(t, { line: fail, exit: 1 })
  assert.equal(failed.status, 1)
  assert.equal(failed.stdout, `${fail}\n::error::${fail}\n`)
  assert.equal(failed.summary, `Keychain round trip: ${fail}\n`)

  // An app that macOS stops before it prints anything fails with what that usually means.
  const killed = runKeychainStep(t, { exit: 'killed' })
  assert.equal(killed.status, 1)
  assert.match(killed.summary, /^Keychain round trip: FAIL: the app exited 137 and printed nothing/)
  assert.match(killed.stdout, /::error::FAIL: the app exited 137 and printed nothing/)

  // A line only counts with its own code, so a PASS with any other code fails, and the summary
  // never shows it as a pass.
  for (const [line, exit] of [
    [pass, 3],
    [skip, 0],
    [pass, 1],
    [fail, 3],
    ['Bifrost started normally.', 0],
  ] as const) {
    const odd = runKeychainStep(t, { line, exit })
    const said = `FAIL: the app exited ${exit} and printed: ${line}`
    assert.equal(odd.status, 1, `${exit} ${line}`)
    assert.equal(odd.summary, `Keychain round trip: ${said}\n`)
    assert.ok(odd.stdout.endsWith(`::error::${said}\n`), odd.stdout)
  }
})

// Runs the publish job's last look at the release with a fake git, which has the tag or hasn't, a
// fake curl, which gives a file once it's been asked for more than the times given, and a fake
// sleep, so nothing waits. calls holds each address asked for and each sleep, in order.
function runTagStep(t: TestContext, github: { tag: boolean; missing?: Record<string, number> }) {
  const root = tempFolder(t)
  const bin = join(root, 'bin')
  mkdirSync(bin)
  const log = join(root, 'calls.log')
  writeFileSync(log, '')
  const missing = Object.entries(github.missing ?? {}).map(([name, times]) => `${name}=${times}`)
  const fakes = {
    git: [
      '[ "$*" = "ls-remote --exit-code --tags origin refs/tags/v1.4.0" ] || exit 64',
      `exit ${github.tag ? 0 : 2}`,
    ],
    curl: [
      'for address in "$@"; do :; done',
      'echo "$address" >> "$CALLS_LOG"',
      'asked=$(grep -c -x -F -- "$address" "$CALLS_LOG")',
      `times=$(printf '%s\\n' ${missing.join(' ')} | sed -n "s|^\${address##*/}=||p")`,
      '[ "$asked" -gt "${times:-0}" ] || exit 22',
    ],
    sleep: ['echo "sleep $*" >> "$CALLS_LOG"'],
  }
  for (const [name, lines] of Object.entries(fakes)) {
    writeFileSync(join(bin, name), ['#!/bin/sh', ...lines, ''].join('\n'))
    chmodSync(join(bin, name), 0o755)
  }
  const done = runStep(step(job('publish'), 'tag').run ?? '', {
    cwd: root,
    env: {
      PATH: [bin, process.env.PATH].join(delimiter),
      CALLS_LOG: log,
      APP_VERSION: '1.4.0',
      GITHUB_SERVER_URL: 'https://github.com',
      GITHUB_REPOSITORY: 'owner/repo',
    },
  })
  const calls = readFileSync(log, 'utf8')
    .split('\n')
    .filter(line => line !== '')
  return { status: done.status, stdout: done.stdout, calls }
}

// The tag goes up before the files do, so after a failed upload a re-run finds it, does nothing and
// says all is well while the release is still a draft. So the job only passes once anybody can
// download each of the three files, and otherwise says how to get out of it.
test('aReleaseWhoseFilesCantBeDownloadedFails', t => {
  const at = (name: string) => `https://github.com/owner/repo/releases/download/v1.4.0/${name}`
  const zip = 'Bifrost-1.4.0-arm64-mac.zip'
  const files = ['Bifrost-arm64.dmg', zip, 'appcast.xml'].map(at)
  const out = runTagStep(t, { tag: true })
  assert.deepEqual([out.status, out.calls], [0, files])

  // GitHub can take a moment to give a file it's just been sent.
  const late = runTagStep(t, { tag: true, missing: { [zip]: 2 } })
  const waits = [at(zip), 'sleep 10', at(zip), 'sleep 10']
  assert.deepEqual([late.status, late.calls], [0, [files[0], ...waits, ...files.slice(1)]])

  // A draft gives nobody its files, and one that's only missing the last is as broken.
  for (const name of ['Bifrost-arm64.dmg', 'appcast.xml']) {
    const draft = runTagStep(t, { tag: true, missing: { [name]: 100 } })
    assert.equal(draft.status, 1, name)
    assert.equal(draft.calls.filter(call => call === at(name)).length, 6, name)
    assert.equal(draft.calls.at(-1), at(name), name)
    assert.equal(
      draft.stdout.split('\n').at(-2),
      `::error::The tag v1.4.0 is on GitHub, but ${name} can't be downloaded. Look at the ` +
        'releases page. If v1.4.0 is still a draft, leave the tag and release the next version ' +
        '(docs/release.md, "When a release stops halfway").',
      name,
    )
  }

  // With no tag nothing was released at all, so it asks for no file.
  const none = runTagStep(t, { tag: false })
  assert.deepEqual([none.status, none.calls], [1, []])
  assert.match(none.stdout, /^::error::There is no tag v1\.4\.0 on GitHub, so no release was /)
})

// npm never takes the same version twice, so a release that publishes to npm first asks whether the
// packages work on the oldest Node they promise. A release without npm and a dry run don't.
test('aReleaseToNpmWaitsForSDKCompatibility', t => {
  const asks = step(job('check'), 'sdk-compatibility')
  assert.equal(asks.if, jobKeys(job('npm-publish')).get('if'))
  const root = tempFolder(t)
  const run = (result: string) => {
    const gh = join(root, 'gh')
    writeFileSync(
      gh,
      `#!/bin/sh\ncase "$*" in\n  "run list --workflow minimum-node.yml --branch main "*) ;;\n` +
        `  *) exit 64 ;;\nesac\necho "${result}"\n`,
    )
    chmodSync(gh, 0o755)
    const env = { PATH: [root, process.env.PATH].join(delimiter) }
    const done = runStep(asks.run ?? '', { cwd: root, env })
    return [done.status, done.stdout]
  }
  assert.deepEqual(run('completed success'), [0, ''])
  for (const result of ['completed failure', 'in_progress ', 'null null']) {
    assert.deepEqual(run(result), [
      1,
      `::error::SDK Compatibility has not passed on main (result: ${result}). Wait for it, fix ` +
        'main first, or leave publish_npm off.\n',
    ])
  }
})

// The run waits at npm-publish for up to 30 days and no other release starts meanwhile. The summary
// job only runs after it, so the publish job is the one that says so on the run's page.
test('aReleaseToNpmSaysThatItHoldsBackTheNextOne', t => {
  const says = step(job('publish'), 'npm-approval')
  assert.equal(says.if, 'inputs.publish_npm == true')
  const root = tempFolder(t)
  const file = join(root, 'summary.md')
  const env = { PATH: process.env.PATH ?? '', GITHUB_STEP_SUMMARY: file }
  assert.equal(runStep(says.run ?? '', { cwd: root, env }).status, 0)
  assert.equal(
    readFileSync(file, 'utf8'),
    'npm-publish waits for your approval, and this run holds back the next release until you ' +
      'approve or reject it.\n',
  )
})

// Each step runs as GitHub runs it, from a file (runStep), so no startup file of the shell runs
// first. Under bash -c with Node's pipes, a ~/.bashrc would, and a macOS runner's calls brew.
test('aStepReadsNoStartupFile', t => {
  const root = tempFolder(t)
  writeFileSync(join(root, '.bashrc'), 'echo "read .bashrc" >&2\n')
  const done = runStep('echo ran', { cwd: root, env: { PATH: process.env.PATH ?? '', HOME: root } })
  assert.deepEqual([done.status, done.stdout, done.stderr], [0, 'ran\n', ''])
})

// Runs the sign job's profile step with the secret given, the real base64 and a fake security,
// which logs what it's asked and decodes only a file that holds the made-up profile.
function runProfileStep(t: TestContext, secret: string) {
  const root = tempFolder(t)
  const bin = join(root, 'bin')
  const temp = join(root, 'temp')
  mkdirSync(bin)
  mkdirSync(temp)
  const profile = join(root, 'made-up.provisionprofile')
  writeFileSync(profile, 'made-up profile - not base64\nsecond line\n')
  const security = join(bin, 'security')
  writeFileSync(
    security,
    [
      '#!/bin/sh',
      'echo "$*" >> "$SECURITY_LOG"',
      '[ "$1 $2 $3 $5" = "cms -D -i -o" ] && [ $# -eq 6 ] || exit 64',
      `cmp -s "$4" '${profile}' || { echo "security: can't decode it" >&2; exit 1; }`,
      'printf "<plist/>\\n" > "$6"',
      '',
    ].join('\n'),
  )
  chmodSync(security, 0o755)
  const log = join(root, 'security.log')
  const env = join(root, 'github-env')
  writeFileSync(log, '')
  writeFileSync(env, '')
  const done = runStep(profileStep().run ?? '', {
    cwd: root,
    env: {
      PATH: [bin, process.env.PATH].join(delimiter),
      RUNNER_TEMP: temp,
      GITHUB_ENV: env,
      SECURITY_LOG: log,
      BIFROST_PROFILE: secret,
    },
  })
  const written = join(temp, 'bifrost.provisionprofile')
  const plist = join(temp, 'profile.plist')
  return {
    status: done.status,
    output: done.stdout + done.stderr,
    calls: readFileSync(log, 'utf8')
      .split('\n')
      .filter(line => line !== ''),
    env: readFileSync(env, 'utf8'),
    profile: readFileSync(profile),
    written: existsSync(written) ? readFileSync(written) : undefined,
    writtenMode: existsSync(written) ? statSync(written).mode & 0o777 : undefined,
    plist: existsSync(plist) ? readFileSync(plist, 'utf8') : undefined,
    plistMode: existsSync(plist) ? statSync(plist).mode & 0o777 : undefined,
    paths: { written, plist },
  }
}

function profileStep() {
  return step(job('sign'), 'profile')
}

test('theProfileStepTakesBase64AndNeverPrintsIt', t => {
  const made = 'made-up profile - not base64\nsecond line\n'
  const base64 = Buffer.from(made).toString('base64')
  const setUp = (paths: { written: string; plist: string }) =>
    `BIFROST_PROFILE_PATH=${paths.written}\nBIFROST_PROFILE_PLIST=${paths.plist}\n`

  // base64, as the docs say to store it.
  const decoded = runProfileStep(t, base64)
  assert.equal(decoded.status, 0, decoded.output)
  assert.deepEqual(decoded.written, decoded.profile)
  assert.equal(decoded.plist, '<plist/>\n')
  assert.deepEqual([decoded.writtenMode, decoded.plistMode], [0o600, 0o600])
  assert.equal(decoded.env, setUp(decoded.paths))
  assert.equal(decoded.calls.length, 1)

  // The file itself, as a secret set straight from it would hold it, or anything else, stops the
  // step with what to do and leaves no file behind. A real profile holds NUL bytes, which a
  // secret can't carry, so only base64 can work.
  const stored =
    "::error::The BIFROST_PROFILE secret isn't a provisioning profile in base64. " +
    'Download the profile again from Apple and store it with: base64 -i <file> | gh secret set ' +
    'BIFROST_PROFILE --env release -R <owner>/<repo>\n'
  const raw = runProfileStep(t, made)
  const other = runProfileStep(t, 'something else entirely')
  for (const run of [raw, other]) {
    assert.equal(run.status, 1)
    assert.equal(run.output, stored)
    assert.deepEqual([run.written, run.plist, run.env], [undefined, undefined, ''])
  }
  const empty = runProfileStep(t, '')
  assert.equal(empty.status, 1)
  assert.equal(empty.output, '::error::The BIFROST_PROFILE secret is empty (docs/release.md).\n')
  assert.deepEqual(empty.calls, [])

  // Nothing the step prints holds the secret or the profile, in any of those cases.
  for (const run of [decoded, raw, other, empty]) {
    for (const text of [base64, made, 'made-up profile', 'something else']) {
      assert.equal(run.output.includes(text), false, text)
    }
  }
})

// The step reads just the one secret, writes under umask 077 and only ever sends the secret into
// base64 or the profile file, never to the log.
test('theProfileStepIsPinned', () => {
  const profile = profileStep()
  assert.deepEqual(profile.env, ['BIFROST_PROFILE: ${{ secrets.BIFROST_PROFILE }}'])
  const lines = (profile.run ?? '').split('\n').map(line => line.trim())
  const umask = lines.indexOf('umask 077')
  const firstWrite = lines.findIndex(line => line.includes('> "$profile"'))
  assert.ok(umask >= 0 && umask < firstWrite)
  const uses = lines.filter(line => /\$\{?BIFROST_PROFILE\b/.test(line))
  assert.deepEqual(uses, [
    'if [ -z "$BIFROST_PROFILE" ]; then',
    `if ! { printf '%s' "$BIFROST_PROFILE" | base64 --decode > "$profile" 2> /dev/null &&`,
  ])
  assert.deepEqual(
    lines.filter(line => line.startsWith('security ')),
    ['security cms -D -i "$profile" -o "$plist" > /dev/null 2>&1; }; then'],
  )
  assert.doesNotMatch(profile.run ?? '', /set -x|cat "\$(profile|plist)"/)
})

// The check job holds the commit to every release's tag, so its checkout has to have them all.
test('theCheckJobHasEveryTag', () => {
  const check = steps(job('check'))
  assert.ok(check[0]?.with?.includes('fetch-depth: 0'))
  assert.equal(
    check.find(each => each.id === 'contracts')?.run,
    'node modules/protocol/generate.ts --check --base HEAD',
  )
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

  const checkout = step(pack, 'checkout')
  assert.match(checkout.uses ?? '', /^actions\/checkout@/)
  assert.deepEqual(checkout.with, [
    'ref: ${{ needs.check.outputs.sha }}',
    '# Every tag, as they say which releases the SDK lists.',
    'fetch-depth: 0',
    'persist-credentials: false',
  ])
  const node = step(pack, 'node')
  assert.deepEqual(node.with, [
    'node-version-file: .node-version',
    'check-latest: true',
    'package-manager-cache: false',
  ])
  assert.equal(
    step(pack, 'install').run,
    'pnpm --dir modules install --frozen-lockfile --ignore-scripts',
  )
  assert.equal(step(pack, 'pack').run, 'node modules/scripts/pack.ts --out "$RUNNER_TEMP/npm"')
  // Each tarball's SHA-256 leaves as a job output, which npm-publish reads.
  assert.deepEqual(under(pack, 'outputs', 4), [
    'module_framework_sha256: ${{ steps.checksums.outputs.module_framework_sha256 }}',
    'create_module_sha256: ${{ steps.checksums.outputs.create_module_sha256 }}',
  ])
  assert.match(pack, /^ {8}id: checksums$/m)
  assert.deepEqual(
    steps(pack)
      .map(each => each.id)
      .slice(-3),
    ['pack', 'checksums', 'upload'],
  )
  const upload = step(pack, 'upload')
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
  assert.equal(publishKeys.get('if'), "inputs.mode == 'release' && inputs.publish_npm == true")
  assert.equal(publishKeys.get('environment'), 'npm')
  assert.deepEqual(under(publish, 'permissions', 4), ['contents: read', 'id-token: write'])
  assert.equal(namesSecrets(publish), false)
  // Only GitHub's own actions, and no checkout, so none of the repo's code is there to run.
  const actions = steps(publish).flatMap(each => (each.uses ? [each.uses.split('@')[0]] : []))
  assert.deepEqual(actions, ['actions/setup-node', 'actions/download-artifact'])
  assert.deepEqual(step(publish, 'node').with, [
    'node-version: "26"',
    'check-latest: true',
    'registry-url: https://registry.npmjs.org',
    'package-manager-cache: false',
  ])
  assert.deepEqual(step(publish, 'download').with, [
    'name: npm-packages',
    'path: ${{ runner.temp }}/npm',
  ])
  // The tarballs are checked against npm-pack's job outputs, which no other job can change,
  // before anything's published.
  assert.deepEqual(
    steps(publish).map(each => each.id),
    ['node', 'npm-version', 'download', 'verify', 'npm-latest', 'publish'],
  )
  assert.deepEqual(step(publish, 'verify').env, [
    'MODULE_FRAMEWORK_SHA256: ${{ needs.npm-pack.outputs.module_framework_sha256 }}',
    'CREATE_MODULE_SHA256: ${{ needs.npm-pack.outputs.create_module_sha256 }}',
  ])
  // Nothing but npm --version, npm view and npm publish: no pnpm, no node, no install. A command
  // is npm when it starts a line, a $( or a pipe, rather than sitting in a message.
  const shell = steps(publish)
    .flatMap(each => (each.run ? [each.run] : []))
    .join('\n')
  assert.doesNotMatch(shell, /\b(pnpm|node|npx|yarn|corepack)\b/)
  const npm = [...shell.matchAll(/(?:^|\$\(|[;&|])\s*npm +([^\s)]+)/gm)].map(match => match[1])
  assert.deepEqual([...new Set(npm)].sort(), ['--version', 'publish', 'view'])
  assert.match(shell, /npm publish "\$tarball" --access public --provenance --ignore-scripts$/m)

  // Only npm-publish can ask GitHub for an OIDC token.
  assert.equal(workflow.match(/id-token: write/g)?.length, 1)
})

// No release job restores a cache, the build of the app that gets signed included. CI's checks
// job writes its Swift package cache after running npm code it resolved that minute, so the build
// fetches its packages afresh at the revisions Package.resolved pins, and only CI keeps a cache.
// The build and sign jobs keep their roles: the build has no secret and a token that can only
// read, and the sign job alone has the release environment's secrets, also with a read-only token.
test('noReleaseJobRestoresACache', () => {
  for (const name of jobs.keys()) {
    const uses = steps(job(name)).flatMap(each => (each.uses ? [each.uses.split('@')[0]] : []))
    assert.deepEqual(
      uses.filter(each => each?.startsWith('actions/cache')),
      [],
      name,
    )
  }
  assert.doesNotMatch(workflow, /restore-keys:|spm-\$\{\{/)
  const ci = readFileSync(join(dirname(workflowPath), 'ci.yml'), 'utf8')
  assert.match(ci, /uses: actions\/cache@[0-9a-f]{40} /)

  const build = job('build')
  assert.equal(jobKeys(build).has('environment'), false)
  assert.deepEqual(under(build, 'permissions', 4), ['contents: read'])
  assert.equal(namesSecrets(build), false)
  const sign = job('sign')
  assert.equal(jobKeys(sign).get('environment'), 'release')
  assert.deepEqual(under(sign, 'permissions', 4), ['contents: read'])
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
  const script = step(job('npm-pack'), 'package-version').run ?? ''
  const root = tempFolder(t)
  for (const name of ['framework', 'create-module']) {
    mkdirSync(join(root, 'modules', name), { recursive: true })
    copyFileSync(join(workspace, name, 'package.json'), join(root, 'modules', name, 'package.json'))
  }
  // A stand-in for the generator, whose own tests cover the list it prints.
  const releases = [{ bifrost: '1.4.0', core: 1, capabilities: { slack: 1 } }]
  mkdirSync(join(root, 'modules', 'protocol'))
  writeFileSync(
    join(root, 'modules', 'protocol', 'generate.ts'),
    `if (process.argv.slice(2).join(' ') === '--releases-up-to 1.4.0')
      console.log(${JSON.stringify(JSON.stringify(releases))})\n`,
  )
  // The real npm, with a cache and a user config of its own, so its logs and settings stay in
  // the temp folder.
  writeFileSync(join(root, 'npmrc'), '')
  const done = runStep(script, {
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
    assert.deepEqual(written.bifrostReleases, name === 'framework' ? releases : undefined)
    delete written.bifrostReleases
    // Nothing else changes.
    assert.deepEqual(
      { ...written, version: '0.0.0', repository: undefined },
      {
        ...original,
        repository: undefined,
      },
    )
  }
  // And the SDK finds the releases where the step put them.
  const framework = join(root, 'modules', 'framework')
  cpSync(join(workspace, 'framework', 'src'), join(framework, 'src'), { recursive: true })
  const sdk = pathToFileURL(join(framework, 'src', 'build', 'compiler', 'sdk.ts')).href
  const asked = spawnSync(
    process.execPath,
    [
      '--input-type=module',
      '--eval',
      `const { frameworkCatalogue } = await import(${JSON.stringify(sdk)})
       console.log(JSON.stringify(frameworkCatalogue.releases))`,
    ],
    { cwd: root, encoding: 'utf8' },
  )
  assert.deepEqual([asked.stdout, asked.stderr], [`${JSON.stringify(releases)}\n`, ''])
})

// Runs one of npm-publish's steps with a fake npm, which logs what it's asked and answers
// --version with the version given. view answers with the version for a package listed before the
// step, or one the step published once npm has been asked about it lag more times (none when it's
// left out, and never for a lag of -1), as the registry can take a moment to list what it's just
// taken. Asked for a package's dist-tags.latest, it gives what latest says for it: a version or any
// other text, or E404 or an ECONN code, which it gives as npm's error and fails with. sleep is a
// stand-in that logs and returns at once.
function runPublishStep(
  t: TestContext,
  name: string,
  options: {
    npmVersion?: string
    listed?: string[]
    tarballs?: string[]
    lag?: number
    latest?: Readonly<Record<string, string>>
  },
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
      '    if [ "$3" = dist-tags.latest ]; then',
      '      answer=$(printf "%s\\n" $FAKE_NPM_LATEST | sed -n "s|^$2=||p")',
      '      case "$answer" in',
      '        E404 | ECONN*) echo "npm error code $answer" >&2; exit 1 ;;',
      '      esac',
      '      echo "$answer"; exit 0',
      '    fi',
      '    count="$NPM_STATE/$(echo "$2" | tr / _)"',
      '    version=$(echo "$2" | sed "s/.*@//")',
      '    case " $LISTED " in *" $2 "*) echo "$version"; exit 0 ;; esac',
      '    if [ -f "$count" ] && [ "$FAKE_NPM_LAG" -ge 0 ]; then',
      '      seen=$(cat "$count")',
      '      if [ "$seen" -ge "$FAKE_NPM_LAG" ]; then echo "$version"; exit 0; fi',
      '      echo $((seen + 1)) > "$count"',
      '    fi',
      '    echo "npm error code E404" >&2; exit 1 ;;',
      '  publish)',
      '    spec=$(basename "$2" .tgz | sed "s/^bifrost-modules-\\(.*\\)-\\([^-]*\\)$/\\1@\\2/")',
      '    echo 0 > "$NPM_STATE/@bifrost-modules_$spec" ;;',
      'esac',
      '',
    ].join('\n'),
  )
  chmodSync(npm, 0o755)
  const sleep = join(bin, 'sleep')
  writeFileSync(sleep, '#!/bin/sh\necho "sleep $*" >> "$NPM_LOG"\n')
  chmodSync(sleep, 0o755)
  const state = join(root, 'npm-state')
  mkdirSync(state)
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
  const done = runStep(script, {
    cwd: root,
    env: {
      PATH: [bin, process.env.PATH].join(delimiter),
      RUNNER_TEMP: join(root, 'temp'),
      APP_VERSION: '1.4.0',
      NPM_LOG: log,
      FAKE_NPM_VERSION: options.npmVersion ?? '11.6.2',
      LISTED: (options.listed ?? []).join(' '),
      NPM_STATE: state,
      FAKE_NPM_LAG: String(options.lag ?? 0),
      FAKE_NPM_LATEST: Object.entries(options.latest ?? {})
        .map(([name, answer]) => `${name}=${answer}`)
        .join(' '),
    },
  })
  const calls = readFileSync(log, 'utf8')
    .split('\n')
    .filter(line => line !== '')
  return { status: done.status, stdout: done.stdout, calls, packages }
}

test('anOldNpmStopsThePublishWithAClearLine', t => {
  const step = 'npm-version'
  for (const version of ['11.5.1', '11.6.2', '11.10.0', '12.0.0']) {
    assert.equal(runPublishStep(t, step, { npmVersion: version }).status, 0, version)
  }
  for (const version of ['10.9.2', '11.5.0', '11.4.10']) {
    const done = runPublishStep(t, step, { npmVersion: version })
    assert.equal(done.status, 1, version)
    assert.equal(
      done.stdout,
      `::error::Trusted publishing needs npm 11.5.1 or later, and this runner's Node 26 has npm ` +
        `${version}. Pin a newer Node 26 in this job.\n`,
    )
  }
})

test('aRerunPublishesOnlyWhatNpmHasntGot', t => {
  const step = 'publish'
  const framework = '@bifrost-modules/module-framework@1.4.0'
  const create = '@bifrost-modules/create-module@1.4.0'
  const view = (spec: string) => `view ${spec} version --userconfig /dev/null`
  const publishOf = (packages: string, file: string) =>
    `publish ${join(packages, file)} --access public --provenance --ignore-scripts`

  // The first run publishes the framework, then, once npm lists it, the scaffold.
  const first = runPublishStep(t, step, {})
  assert.equal(first.status, 0)
  assert.deepEqual(first.calls, [
    view(framework),
    publishOf(first.packages, 'bifrost-modules-module-framework-1.4.0.tgz'),
    view(create),
    view(framework),
    publishOf(first.packages, 'bifrost-modules-create-module-1.4.0.tgz'),
  ])

  // A rerun after the framework went up publishes only the scaffold.
  const rerun = runPublishStep(t, step, { listed: [framework] })
  assert.equal(rerun.status, 0)
  assert.deepEqual(rerun.calls, [
    view(framework),
    view(create),
    view(framework),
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

// npm moves latest to whatever it publishes without a tag, so before anything goes up each
// package's latest has to be the release's version or older, compared as versions, or npm has to
// say it hasn't got the package, for a first publish. A newer latest stops the job with nothing
// published, and so does anything npm says that isn't a version or "not found", an npm that can't
// be reached and a prerelease included.
test('aLatestNewerThanTheReleaseStopsThePublish', t => {
  const step = 'npm-latest'
  const framework = '@bifrost-modules/module-framework'
  const create = '@bifrost-modules/create-module'
  const asked = (name: string) => `view ${name} dist-tags.latest --userconfig /dev/null`
  const run = (frameworkLatest: string, createLatest: string) =>
    runPublishStep(t, step, { latest: { [framework]: frameworkLatest, [create]: createLatest } })

  for (const [older, other] of [
    ['1.3.0', '1.3.0'],
    ['1.3.10', '0.0.1'],
    ['1.4.0', '1.3.0'],
  ] as const) {
    const done = run(older, other)
    assert.equal(done.status, 0, done.stdout)
    assert.deepEqual(done.calls, [asked(framework), asked(create)])
    assert.equal(
      done.stdout,
      `npm's latest ${framework} is ${older}, so 1.4.0 can go up.\n` +
        `npm's latest ${create} is ${other}, so 1.4.0 can go up.\n`,
    )
  }

  const first = run('E404', 'E404')
  assert.equal(first.status, 0, first.stdout)
  assert.equal(
    first.stdout,
    `${framework} isn't on npm yet, so 1.4.0 is its first version.\n` +
      `${create} isn't on npm yet, so 1.4.0 is its first version.\n`,
  )

  const stopped = (done: ReturnType<typeof run>, line: string) => {
    assert.equal(done.status, 1, done.stdout)
    assert.equal(done.stdout.split('\n').at(-2), `::error::${line}`)
    assert.ok(!done.calls.some(call => call.startsWith('publish')), `${done.calls}`)
  }
  const newer = (name: string, latest: string) =>
    `npm's latest ${name} is ${latest}, which is newer than 1.4.0, so nothing was published.`
  stopped(run('1.10.0', '1.3.0'), newer(framework, '1.10.0'))
  assert.deepEqual(run('1.10.0', '1.3.0').calls, [asked(framework)])
  stopped(run('1.3.0', '1.4.1'), newer(create, '1.4.1'))
  stopped(run('E404', '2.0.0'), newer(create, '2.0.0'))

  const unknown = (name: string) =>
    `npm couldn't say which ${name} is latest, so nothing was published.`
  const unreachable = run('ECONNREFUSED', '1.3.0')
  stopped(unreachable, unknown(framework))
  assert.match(unreachable.stdout, /^npm error code ECONNREFUSED$/m)
  const notVersion = (name: string) =>
    `npm didn't give a version as ${name}'s latest, so nothing was published.`
  for (const answer of ['', '1.5.0-beta.1', 'latest']) {
    stopped(run(answer, '1.3.0'), notVersion(framework))
  }
})

// The scaffold pins the framework at its own version, the release's, so it only goes to npm once
// npm lists that framework. npm can take a moment to list a version it's just taken, so the step
// asks again every 10 seconds, and after two minutes it stops with the scaffold unpublished, which
// a re-run finishes. An npm that can't be reached counts as not listing it.
test('theScaffoldWaitsUntilNpmListsItsFramework', t => {
  const step = 'publish'
  const view = (spec: string) =>
    `view @bifrost-modules/${spec}@1.4.0 version --userconfig /dev/null`
  const framework = view('module-framework')
  const scaffold = /^publish .*bifrost-modules-create-module-1\.4\.0\.tgz /

  const late = runPublishStep(t, step, { lag: 3 })
  assert.equal(late.status, 0, late.stdout)
  const afterView = late.calls.slice(late.calls.indexOf(view('create-module')) + 1)
  assert.deepEqual(afterView.slice(0, -1), [
    framework,
    'sleep 10',
    framework,
    'sleep 10',
    framework,
    'sleep 10',
    framework,
  ])
  assert.match(afterView.at(-1) ?? '', scaffold)

  const never = runPublishStep(t, step, { lag: -1 })
  assert.equal(never.status, 1)
  assert.ok(!never.calls.some(call => scaffold.test(call)), `${never.calls}`)
  // The skip check, the first look and one after each of the 12 waits.
  assert.equal(never.calls.filter(call => call === framework).length, 14)
  assert.equal(never.calls.filter(call => call === 'sleep 10').length, 12)
  assert.equal(
    never.stdout.split('\n').at(-2),
    "::error::npm doesn't list @bifrost-modules/module-framework 1.4.0, which the scaffold pins, " +
      "so the scaffold wasn't published. Re-run this job once npm lists it.",
  )
})

// The npm-publish job runs for a release unless somebody clears publish_npm, and a dry run never
// publishes whatever the box says. npm-pack still builds and packs both packages either way.
function runsFor(condition: string, inputs: Readonly<Record<string, string | boolean>>): boolean {
  return condition.split(' || ').some(either =>
    either.split(' && ').every(term => {
      const found = /^inputs\.([a-z_]+)(?: == (?:'([^']*)'|(true|false)))?$/.exec(term.trim())
      if (found === null) throw new Error(`The test can't read the condition ${term}`)
      const [, name = '', text, flag] = found
      const value = inputs[name]
      if (text !== undefined) return value === text
      if (flag !== undefined) return value === (flag === 'true')
      return value === true
    }),
  )
}

test('thePublishNpmBoxIsTickedUnlessYouClearIt', () => {
  const dispatch = under(under(workflow.split('\n'), 'on', 0), 'workflow_dispatch', 0)
  assert.deepEqual(under(under(dispatch, 'inputs', 0), 'publish_npm', 0), [
    'description: Publish module packages to npm',
    'type: boolean',
    'default: true',
  ])
  const pack = jobKeys(job('npm-pack')).get('if') ?? ''
  assert.equal(pack, "needs.check.outputs.version != '' || inputs.mode == 'dry-run'")
})

test.for([
  { mode: 'release', publish_npm: true, publishes: true },
  { mode: 'release', publish_npm: false, publishes: false },
  { mode: 'dry-run', publish_npm: true, publishes: false },
  { mode: 'dry-run', publish_npm: false, publishes: false },
])(
  'npmPublishRunsOnlyForAReleaseWithTheBoxTicked (a $mode, publish_npm $publish_npm)',
  ({ mode, publish_npm, publishes }) => {
    const condition = jobKeys(job('npm-publish')).get('if') ?? ''
    assert.equal(runsFor(condition, { mode, publish_npm }), publishes)
  },
)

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
    runStep(script, { cwd: root, env: { ...env, ...more } })

  const packed = run(step(job('npm-pack'), 'checksums').run ?? '', {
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
  const checkStep = step(job('npm-publish'), 'verify')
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

// The summary job runs whatever became of the others, with a token that can do nothing and none of
// the repo's code, and it can't change the run's result.
test('theSummaryJobOnlyReads', () => {
  const summary = job('summary')
  const keys = jobKeys(summary)
  assert.equal(keys.get('needs'), `[${[...jobs.keys()].slice(0, -1).join(', ')}]`)
  assert.equal(keys.get('if'), "${{ !cancelled() && needs.check.result != 'skipped' }}")
  assert.equal(keys.get('permissions'), '{}')
  assert.equal(keys.has('environment'), false)
  assert.equal(namesSecrets(summary), false)
  assert.deepEqual(
    steps(summary).map(each => [each.id, each.uses]),
    [['summary', undefined]],
  )
  assert.match(summary, /^ {8}continue-on-error: true$/m)
})

// Runs the summary step on the results of a release that went well, changed as the case says.
function summaryOf(t: TestContext, change: Record<string, string>): string {
  const root = tempFolder(t)
  const file = join(root, 'summary.md')
  writeFileSync(file, '')
  const done = runStep(step(job('summary'), 'summary').run ?? '', {
    cwd: root,
    env: {
      PATH: process.env.PATH ?? '',
      GITHUB_STEP_SUMMARY: file,
      GITHUB_SERVER_URL: 'https://github.com',
      GITHUB_REPOSITORY: 'owner/repo',
      GITHUB_RUN_ID: '42',
      MODE: 'release',
      NPM_WANTED: 'true',
      NEXT: '1.4.0',
      VERSION: '1.4.0',
      PREVIOUS: '1.3.2',
      ...Object.fromEntries(
        ['PREPARE', 'BUILD', 'SIGN', 'VERIFY', 'PUBLISH', 'PACK', 'NPM'].map(e => [e, 'success']),
      ),
      ...change,
    },
  })
  assert.equal(done.status, 0, done.stderr)
  return readFileSync(file, 'utf8')
}

// test.for, as it hands each case the test's context, which the temp folder needs.
const released = '[v1.4.0](https://github.com/owner/repo/releases/tag/v1.4.0)'
test.for<{
  when: string
  change: Record<string, string>
  title: string
  rows: string[]
}>([
  {
    when: 'a release with npm',
    change: {},
    title: 'Bifrost 1.4.0 published',
    rows: [`| GitHub release | Published as ${released} |`, '| Previous version | 1.3.2 |'],
  },
  {
    when: 'a release without npm',
    change: { NPM_WANTED: 'false', NPM: 'skipped' },
    title: 'Bifrost 1.4.0 published',
    rows: ['| SDK packages | Packed |', '| npm | Not requested |'],
  },
  {
    when: 'npm failing after the release is out',
    change: { NPM: 'failure' },
    title: 'Bifrost 1.4.0 published, but a later job failed',
    rows: [`| GitHub release | Published as ${released} |`, '| npm | Failed |'],
  },
  {
    when: 'the publish job failing, maybe after the release is out',
    change: { PUBLISH: 'failure', NPM: 'skipped' },
    title: 'Publishing failed, check the releases page',
    rows: [
      '| GitHub release | Failed, check the ' +
        '[releases page](https://github.com/owner/repo/releases) |',
    ],
  },
  {
    when: 'signing failing',
    change: { SIGN: 'failure', VERIFY: 'skipped', PUBLISH: 'skipped', NPM: 'skipped' },
    title: 'Release failed',
    rows: [
      '| Signing and notarisation | Failed |',
      '| Signed application checks | Not run |',
      '| GitHub release | Not run |',
    ],
  },
  {
    when: 'a dry run with nothing new',
    change: { MODE: 'dry-run', NEXT: '', PUBLISH: 'skipped', NPM: 'skipped' },
    title: 'Dry run of 1.4.0 passed',
    rows: [
      '| Mode | Dry run |',
      '| npm | Not published, as this is a dry run |',
      'This build has the version number of the release, so a Mac that has it is never offered ' +
        "the release. Install the release's DMG over it.",
    ],
  },
  {
    when: 'a version that is not one',
    change: { VERSION: '<img src=x>' },
    title: 'Bifrost unknown published',
    rows: ['| Version | unknown |'],
  },
])('theReleaseSummarySaysWhatHappened ($when)', ({ change, title, rows }, t) => {
  const text = summaryOf(t, change)
  assert.equal(text.split('\n')[0], `### ${title}`)
  for (const row of rows) assert.ok(text.includes(`${row}\n`), text)
  assert.doesNotMatch(text, /<img/)
  assert.equal(/DMG over it/.test(text), change.MODE === 'dry-run')
})

test('theReleaseSummaryIsShortWithNothingToRelease', t => {
  const skipped = Object.fromEntries(
    ['BUILD', 'SIGN', 'VERIFY', 'PUBLISH', 'PACK', 'NPM'].map(each => [each, 'skipped']),
  )
  assert.equal(
    summaryOf(t, { NEXT: '', ...skipped }),
    '### Nothing to release\n\nNo commit since 1.3.2 needs a new version.\n',
  )
})
