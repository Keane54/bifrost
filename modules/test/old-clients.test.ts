// scripts/module-host-check/old-clients.sh, which check.sh's old-clients step runs, and CI with
// it. It runs HeimdallTests' real-host suites with swift test outside the test sandbox, and passes
// only when every suite it lists says it passed, so a filter that misses one, or a suite that's
// skipped, fails the step rather than passing with nothing checked, and it says which suites
// failed and which didn't run. Its filter and its list have to name every suite that needs the
// real host, which the first test holds to the Swift. The others run the script itself in a folder
// of its own laid out like the repo, with a swift on the PATH that prints what the test gives it,
// so nothing is built and no host starts.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { after, test } from 'node:test'

const repo = join(import.meta.dirname, '..', '..')
const scriptPath = 'scripts/module-host-check/old-clients.sh'
const script = readFileSync(join(repo, scriptPath), 'utf8')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-old-clients-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

// The filter the script hands swift test, and the suites it lists, by the names swift test
// prints.
const filter = /--filter '([^']+)'/.exec(script)?.[1] ?? ''
const listed = [...(/for suite in ([^;]+); do/.exec(script)?.[1] ?? '').matchAll(/"([^"]+)"/g)]
  .map(match => match[1] ?? '')

// Each Swift Testing suite in HeimdallTests, by the name swift test prints and its type's name,
// and whether it only runs once a test names a built host, as every real-host suite does.
function heimdallSuites(): { name: string; type: string; realHost: boolean }[] {
  const folder = join(repo, 'Packages', 'Bifrost', 'Tests', 'HeimdallTests')
  const files = readdirSync(folder, { recursive: true, encoding: 'utf8' })
    .filter(path => path.endsWith('.swift'))
  return files.flatMap(path => {
    const text = readFileSync(join(folder, path), 'utf8')
    return [...text.matchAll(/@Suite\(\s*"([^"]+)"([^]*?)\)\s*\nstruct (\w+)/g)].map(match => ({
      name: match[1] ?? '',
      type: match[3] ?? '',
      realHost: (match[2] ?? '').includes('RealModuleHost.path != nil'),
    }))
  })
}

test('theScriptRunsEveryRealHostSuite', () => {
  const realHost = heimdallSuites().filter(suite => suite.realHost)
  assert.deepEqual(realHost.map(suite => suite.name).sort(), [...listed].sort())
  assert.deepEqual(listed, [
    'Old clients in the real host',
    'Module runtime in the real host',
    'Same bundle in the real host',
  ])
  // swift test matches the filter against each test's id, which starts with the target and type.
  const picks = new RegExp(filter)
  for (const suite of realHost) assert.match(`HeimdallTests.${suite.type}/test()`, picks)
})

// A folder laid out as the script expects the repo, with the script, the release scripts' lib.sh
// it reads, a host to name and a swift that prints output and ends with exit, and what the
// script printed, its exit and the args swift got once it's run there.
function runScript(output: string, exit = 0) {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const write = (path: string, text: string, mode = 0o644) => {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
    chmodSync(join(root, path), mode)
  }
  write('Bifrost.xcodeproj/project.pbxproj', '')
  for (const path of [scriptPath, 'scripts/release/lib.sh']) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    copyFileSync(join(repo, path), join(root, path))
  }
  write('.build/module-host/bifrost-module-host', '#!/bin/sh\nexit 0\n', 0o755)
  write('bin/swift', '#!/bin/sh\nprintf \'%s\\n\' "$@" > "$SWIFT_ARGS"\n' +
    'cat "$SWIFT_OUTPUT"\nexit "$SWIFT_EXIT"\n', 0o755)
  write('output.txt', `${output}\n`)
  const result = spawnSync('/bin/sh', [join(root, scriptPath)], {
    cwd: root,
    encoding: 'utf8',
    env: {
      PATH: `${join(root, 'bin')}:/usr/bin:/bin`,
      SWIFT_ARGS: join(root, 'args.txt'),
      SWIFT_OUTPUT: join(root, 'output.txt'),
      SWIFT_EXIT: String(exit),
    },
  })
  const args = readFileSync(join(root, 'args.txt'), 'utf8').trim().split('\n')
  return { status: result.status, stdout: result.stdout, stderr: result.stderr, args }
}

// What swift test prints for a suite that passed, less the mark it starts with.
const passed = (name: string) => `Suite "${name}" passed after 0.5 seconds.`

test('theStepPassesOnlyWhenEverySuitePassed', () => {
  const all = runScript(listed.map(passed).join('\n'))
  assert.equal(all.status, 0, all.stderr)
  assert.equal(all.stdout.trim().split('\n').at(-1),
    'The old clients, the module runtime and the same bundle passed in the real host.')
  assert.equal(all.args[all.args.indexOf('--filter') + 1], filter)
  // A suite with known issues, as the old clients' cut routes give, still passed.
  const known = listed.map(name => `${passed(name).slice(0, -1)} with 21 known issues.`)
  assert.equal(runScript(known.join('\n')).status, 0)

  // A suite that didn't run, whether the filter missed it or it was skipped, and one that ran and
  // failed each get their own line.
  for (const name of listed) {
    const others = listed.filter(other => other !== name).map(passed)
    const skipped = `Suite "${name}" skipped: "Needs a built host"`
    for (const lines of [others, [...others, skipped]]) {
      const run = runScript(lines.join('\n'))
      assert.equal(run.status, 1, name)
      assert.equal(run.stderr, `error: Suite ${name} didn't run.\n`, name)
    }
    const failedSuite = `Suite "${name}" failed after 0.4 seconds with 2 issues.`
    const run = runScript([...others, failedSuite].join('\n'), 1)
    assert.equal(run.status, 1, name)
    assert.equal(run.stderr, `error: Suite ${name} failed.\n`, name)
  }
  // A build that never got to the tests leaves every suite unrun, and each one says so.
  const unbuilt = runScript('error: compile command failed', 1)
  assert.equal(unbuilt.status, 1)
  assert.equal(unbuilt.stderr, listed.map(name => `error: Suite ${name} didn't run.\n`).join(''))
  // A test outside the listed suites, such as the old clients' fixture checks, fails it too.
  const outside = runScript(listed.map(passed).join('\n'), 1)
  assert.equal(outside.status, 1)
  assert.equal(outside.stderr, 'error: A test failed in the real host (swift test exited 1).\n')
})
