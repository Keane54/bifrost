// How CI runs scripts/check.sh, and how check.sh runs its steps and its tests. Each phase of
// check.sh is an Actions step, and each test target is in one share of the tests, which is a phase
// too, so the first tests hold the lists together: one that's missing would never run in CI. The
// rest run scripts/check-steps.sh and scripts/check-tests.sh, which check.sh is made of, on a few
// fake steps and a fake swift, so nothing here builds anything.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type { Step } from './workflow.ts'
import { jobKeys, readJobs, step, steps, under } from './workflow.ts'

const repo = join(import.meta.dirname, '..', '..')
const ci = readFileSync(join(repo, '.github', 'workflows', 'ci.yml'), 'utf8')
const checkSh = readFileSync(join(repo, 'scripts', 'check.sh'), 'utf8')
const shares = [1, 2, 3]

// What check.sh names after phase, in its order.
function phases() {
  const lines = checkSh.split('\n').filter(line => /^(phase|run_step) /.test(line))
  assert.match(lines[0] ?? '', /^phase /, 'a step comes before the first phase')
  return lines.flatMap(line => {
    if (!line.startsWith('phase ')) return []
    const [, id, title] = /^phase ([\w-]+) "([^"]+)"$/.exec(line) ?? []
    assert.ok(id !== undefined && title !== undefined, line)
    return [{ id, title }]
  })
}

// The jobs that run phases of check.sh, all of them held to the same.
const runners = [...readJobs(ci)].flatMap(([name, body]) =>
  body.includes('scripts/check.sh') ? [{ name, body }] : [],
)

test('ciRunsEveryPhaseOfCheckSh', () => {
  const all = phases()
  assert.equal(new Set(all.map(each => each.id)).size, all.length)
  const given = new Map<string, string[]>()
  for (const { name, body } of runners) {
    // CHECK_PHASES is what the gate goes by, so a phase in it with no step fails the job.
    const env = under(body, 'env', 4)
    const at = env.indexOf('CHECK_PHASES: >-')
    const end = env.findIndex((line, index) => index > at && !line.startsWith('  '))
    const own = env
      .slice(at + 1, end)
      .join(' ')
      .trim()
      .split(/\s+/)
    given.set(name, own)
    const found = steps(body)
    // The last of the set-up, which the phases come right after.
    const readyAt = found.findIndex(each => each.run?.includes('--phase')) - 1
    const ready = found[readyAt]?.id ?? 'a step with an id'
    const ran = found.filter(each => each.run?.includes('--phase'))
    // Each goes on after a failure, but not after a cancel or a set-up that failed.
    assert.deepEqual(
      ran.map(each => ({ name: each.name, if: each.if, run: each.run })),
      own.map(id => ({
        name: all.find(each => each.id === id)?.title,
        if: `\${{ !cancelled() && steps.${ready}.outcome == 'success' }}`,
        run: `scripts/check.sh --keep-going --phase ${id}`,
      })),
      name,
    )
    // They come right after the last of the set-up, and what they need comes before them. Only the
    // save of the tests' build comes between them, and theBuildsOfAnEndedRunAreKept has its place.
    const confirmAt = found.findIndex(each => each.id === 'confirm')
    const between = found
      .slice(readyAt + 1, confirmAt)
      .filter(each => !['save-tests-times', 'save-tests'].includes(each.id ?? ''))
    assert.ok(readyAt >= 0 && between.every(each => each.run?.includes('--phase')), name)
    const needs = checkSh.matchAll(/^run_step ([\w-]+) --after ([\w,-]+)/gm)
    for (const [, id = '', after = ''] of needs) {
      const phaseOf = (check: string) => {
        const before = checkSh.slice(0, checkSh.indexOf(`\nrun_step ${check} `))
        return [...before.matchAll(/^phase ([\w-]+)/gm)].at(-1)?.[1] ?? ''
      }
      if (!own.includes(phaseOf(id))) continue
      for (const need of after.split(',')) {
        const place = own.indexOf(phaseOf(need))
        assert.ok(place >= 0 && place <= own.indexOf(phaseOf(id)), `${name}: ${id} needs ${need}`)
      }
    }
    // The check of all the results comes next and stops the job, as it has no if of its own.
    const confirm = step(body, 'confirm')
    assert.deepEqual([confirm.if, confirm.run], [undefined, 'scripts/check.sh --summary'], name)
    assert.match(step(body, 'summary').run ?? '', /^scripts\/check\.sh --summary >> /)
    assert.equal(step(body, 'logs').if, 'failure()')
    // Only the summary can fail without failing the job, which nothing else can say either.
    const lenient = body.split(/^(?= {6}- )/m).filter(each => /\bcontinue-on-error\b/.test(each))
    assert.deepEqual(
      lenient.map(each => /^ {8}id: (.*)$/m.exec(each)?.[1]),
      ['summary'],
      name,
    )
    assert.equal(jobKeys(body).has('if'), false, name)
  }
  // Each phase runs once, apart from the installs, which each job that needs them does.
  assert.ok(given.size > 0)
  for (const { id } of all) {
    const has = [...given].flatMap(([name, own]) => (own.includes(id) ? [name] : []))
    if (['resolve', 'modules-install'].includes(id)) assert.ok(has.length > 0, id)
    else assert.equal(has.length, 1, `${id} runs in ${has.join(', ') || 'no job'}`)
  }
})

// The tests' build saves right after it's made and before any test runs, so a run that's cancelled
// or fails later keeps it, and the apps' saves at the end, from a failed run too.
test('theBuildsOfAnEndedRunAreKept', () => {
  const mac = runners.find(({ body }) => body.includes('ci_build_times.py'))
  assert.ok(mac !== undefined)
  const found = steps(mac.body)
  const at = (id: string) => found.findIndex(each => each.id === id)
  const built = found.findIndex(each => each.run?.endsWith(' --phase build-tests'))
  assert.ok(built >= 0)
  assert.deepEqual([at('save-tests-times'), at('save-tests')], [built + 1, built + 2])
  assert.match(found[built + 3]?.run ?? '', / --phase tests-1$/)
  assert.ok(at('save-apps-times') > at('confirm'))
  assert.equal(at('save-apps'), at('save-apps-times') + 1)

  const timesAt = found.findIndex(each => each.run?.endsWith('ci_build_times.py restore'))
  // "path: |" as "path:", the way under() looks for a key.
  const list = (each: Step, key: string) =>
    under(
      each.with.map(line => line.replace(/: \|$/, ':')),
      key,
      0,
    )
  const value = (each: Step, key: string) =>
    each.with.find(line => line.startsWith(`${key}: `))?.slice(key.length + 2)
  const folders: string[] = []
  for (const build of ['tests', 'apps']) {
    const times = step(mac.body, `save-${build}-times`)
    assert.equal(times.run, `python3 -I scripts/ci_build_times.py save ${build}`)
    assert.equal(times.if, `\${{ !cancelled() && steps.node.outcome == 'success' }}`)
    const save = step(mac.body, `save-${build}`)
    assert.equal(save.if, `\${{ !cancelled() && steps.save-${build}-times.outcome == 'success' }}`)
    assert.match(save.uses ?? '', /^actions\/cache\/save@/)
    // The cache only finds an entry again under the same list of paths, so the two have to agree,
    // and each build has a name of its own or one could be taken for the other.
    const restoreAt = found.findIndex(
      each =>
        each.uses?.startsWith('actions/cache/restore@') &&
        value(each, 'key') === value(save, 'key'),
    )
    const restore = found[restoreAt]
    assert.ok(restore !== undefined && restoreAt < timesAt, build)
    const paths = list(save, 'path')
    assert.deepEqual(list(restore, 'path'), paths)
    assert.equal(paths.pop(), `.build/ci-build-times-${build}.json`)
    folders.push(...paths)
    const prefix = `build-${build}-\${{ steps.build-cache.outputs.prefix }}`
    assert.equal(value(save, 'key'), `${prefix}\${{ github.sha }}`)
    assert.deepEqual(list(restore, 'restore-keys'), [
      prefix,
      `build-${build}-\${{ steps.build-cache.outputs.base }}`,
    ])
  }
  // Nothing is in both, as GitHub has 10 GB for all of the repo's caches.
  assert.equal(new Set(folders).size, folders.length)
})

const checkTests = join(repo, 'scripts', 'check-tests.sh')
const sh = (script: string, ...args: string[]) => {
  const done = spawnSync('/bin/sh', ['-c', `. "$0"\n${script}`, checkTests, ...args], {
    encoding: 'utf8',
  })
  return { status: done.status, lines: (done.stdout + done.stderr).trim().split('\n') }
}

test('everyTestTargetIsInOneShareAndEachShareIsAPhase', t => {
  assert.deepEqual(
    checkSh.match(/^run_step tests-.*$/gm),
    shares.map(share => `run_step tests-${share} --after resolve package_tests ${share}`),
  )
  const targets = join(repo, 'Packages', 'Bifrost', 'Tests')
  const shared = shares.flatMap(share => sh(`test_share ${share}`).lines.join(' ').split(' '))
  assert.deepEqual(shared.sort(), readdirSync(targets).sort())
  // A share with no phase would never run.
  assert.deepEqual(sh(`test_share ${shares.length + 1}`).lines, [''])
  assert.match(checkSh, /^run_step test-shares check_shares Packages\/Bifrost\/Tests$/m)
  assert.equal(sh('check_shares "$1"', targets).status, 0)

  // A target in no share, one in two, and a share with a target that's gone.
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-shares-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  for (const name of ['ATests', 'BTests', 'NewTests']) mkdirSync(join(folder, name))
  const two =
    'test_share() { case $1 in 1) echo ATests BTests ;; 2) echo ATests GoneTests ;; esac; }'
  const wrong = sh(`${two}\ncheck_shares "$1"`, folder)
  assert.equal(wrong.status, 1)
  const said = wrong.lines.map(line =>
    /^error: (\w+) .* it's in (\d)/.exec(line)?.slice(1).join(' '),
  )
  assert.deepEqual([...new Set(said)], ['ATests 2', 'NewTests 0', 'GoneTests 1'])
})

// The TypeScript tests that need a Mac run in a phase of their own there, and Linux has the rest.
// Vitest lists the files each phase would run, so one that's in neither or in both fails.
test('everyTypeScriptTestRunsOnLinuxOrOnTheMac', () => {
  const modules = join(repo, 'modules')
  const listed = (args: string[] = [], leftOut = '') => {
    const vitest = join(modules, 'node_modules', 'vitest', 'vitest.mjs')
    // --json takes a path to write to, so it's given none, before another flag.
    const list = [vitest, 'list', ...args, '--json', '--filesOnly']
    const env = { ...process.env, BIFROST_LEFT_OUT_TESTS: leftOut }
    const done = spawnSync(process.execPath, list, { cwd: modules, env, encoding: 'utf8' })
    assert.equal(done.status, 0, done.stderr)
    const files = JSON.parse(done.stdout) as { file: string; projectName: string }[]
    return files.map(each => `${each.projectName} ${relative(modules, each.file)}`).sort()
  }
  const mac = sh('mac_module_tests').lines.join(' ').split(' ')
  const onMac = listed(mac)
  const onLinux = listed([], mac.join(' '))
  assert.deepEqual(onMac.map(each => each.split(' ')[1]).sort(), [...mac].sort())
  assert.deepEqual([...onMac, ...onLinux].sort(), listed())
  // check.sh makes the same two lists from those names, and the second runs on a Mac.
  assert.match(checkSh, /^ {4}left_out=\$\(mac_module_tests\)$/m)
  assert.equal(checkSh.match(/ BIFROST_LEFT_OUT_TESTS="?\$left_out"? pnpm /g)?.length, 2)
  assert.match(checkSh, /exec vitest run \$\(mac_module_tests\)$/m)
  const runsOn = runners.flatMap(({ body }) =>
    under(body, 'env', 4).join(' ').includes(' modules-mac ') ? [jobKeys(body).get('runs-on')] : [],
  )
  assert.deepEqual(runsOn, ['xcode-27'])
})

// A share with two bundles and a fake swift, which leaves what it was asked in calls. A bundle's
// answer is what its tests print and the exit they end with.
test('aShareBuildsAndRunsOnlyItsOwnBundles', t => {
  const logs = mkdtempSync(join(tmpdir(), 'bifrost-share-'))
  t.onTestFinished(() => rmSync(logs, { recursive: true, force: true }))
  const started = 'echo "Test run started."'
  const good = `${started}; echo "Test run with 7 tests in 2 suites passed after 0.1 seconds."`
  const share = (env: Record<string, string> = {}) => {
    const script = `
      logs=$1; keep_going=\${KEEP_GOING:-yes}; step_tests=""; step_built=""
      test_share() { [ "$1" != 1 ] || echo ATests BTests; }
      package_swift() {
        echo "swift $*" >>"$logs/calls"
        case "$*" in
          "build --build-tests") [ "$NO_BUILD" = none ] ;;
          "build --product $NO_BUILD") echo "error: no product named $NO_BUILD"; return 1 ;;
          *ATests) [ "$1" = build ] || sh -c "$A" ;;
          *BTests) [ "$1" = build ] || sh -c "$B" ;;
        esac
      }
      : >"$logs/calls"
      package_tests "\${SHARE:-1}" >"$logs/out"
      echo "$? $step_tests \${step_built:+built}"`
    const done = spawnSync('/bin/sh', ['-c', `. "$0"\n${script}`, checkTests, logs], {
      encoding: 'utf8',
      env: { PATH: process.env.PATH ?? '', NO_BUILD: 'none', A: good, B: good, ...env },
    })
    assert.equal(done.stderr, '')
    const read = (name: string) => readFileSync(join(logs, name), 'utf8').trim().split('\n')
    return { result: done.stdout.trim(), calls: read('calls'), last: read('out').at(-1) }
  }
  const all = 'swift build --build-tests'
  const builds = [all, 'swift build --product ATests', 'swift build --product BTests']
  const runs = ['ATests', 'BTests'].map(name => `swift test --skip-build --test-product ${name}`)
  const passed = share()
  assert.deepEqual([passed.result, passed.calls], ['0 14 built', [all, ...runs]])
  // A bundle that doesn't build, or isn't there, stops the share before it runs an older one.
  const unbuilt = share({ NO_BUILD: 'BTests' })
  assert.deepEqual([unbuilt.result, unbuilt.calls], ['1  built', builds])
  assert.equal(unbuilt.last, 'error: no product named BTests')
  // One of another share's that doesn't build leaves this share's to run.
  const other = share({ NO_BUILD: 'CTests' })
  assert.deepEqual([other.result, other.calls], ['0 14 built', [...builds, ...runs]])
  // One that fails doesn't keep the other from running, unless the run stops at a failure.
  const failed = share({ A: `${started}; exit 1` })
  assert.deepEqual([failed.result, failed.calls], ['1  built', [all, ...runs]])
  assert.equal(failed.last, 'failed test groups: ATests')
  assert.deepEqual(share({ A: 'exit 1', KEEP_GOING: 'no' }).calls, [all, runs[0]])
  // One that leaves part way with exit 0, and one that never started.
  for (const B of [started, 'true']) {
    const left = share({ B })
    assert.deepEqual([left.result, left.last], ['1  built', 'failed test groups: BTests'])
  }
  const none = share({ SHARE: '4' })
  assert.deepEqual([none.result, none.calls], ['1', ['']])
})

// Four steps in three phases, where c needs a, and d needs c. A, B, C and D are what they run.
const fake = `
set -u
logs=$LOGS
keep_going=\${KEEP_GOING:-yes}
only_phase=\${PHASE:-}
summarise=\${SUMMARISE:-no}
trap 'exit 1' HUP INT TERM
. "$STEPS"
counted() { sh -c "\${B:-true}" && step_tests=12; }
built() { step_built=\${BUILT:-}; sh -c "\${D:-true}"; }
begin_steps
test_share() { echo "ATests BTests"; }
phase first "First things"
run_step a sh -c "\${A:-true}"
phase second "Second things"
run_step b counted
run_step c --after a sh -c "\${C:-true}"
phase tests-1 "Third things"
run_step d --after b,c built
finish_steps
`

function checker(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-check-steps-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const logs = join(root, 'logs')
  mkdirSync(logs)
  const script = join(root, 'check.sh')
  writeFileSync(script, fake)
  const run = (env: Record<string, string> = {}) => {
    const done = spawnSync('/bin/sh', [script], {
      cwd: root,
      encoding: 'utf8',
      env: {
        PATH: process.env.PATH ?? '',
        LOGS: logs,
        STEPS: join(repo, 'scripts', 'check-steps.sh'),
        ...env,
      },
    })
    // How long a fake step takes is a second at most, so any time reads as 0s. A phase that never
    // finished only shows its time from a second on, so that reads as none.
    return {
      status: done.status,
      lines: (done.stdout + done.stderr)
        .replaceAll(`${logs}/`, '')
        .replace(/\b\d+s\b/g, '0s')
        .replace(/ (Not run|Skipped) \| 0s \| /g, ' $1 |  | ')
        .trimEnd()
        .split('\n'),
    }
  }
  return { run, phase: (id: string, env = {}) => run({ PHASE: id, ...env }) }
}

test('aWholeRunPrintsWhatItAlwaysHas', t => {
  const { run } = checker(t)
  assert.deepEqual(run(), {
    status: 0,
    lines: ['ok a', 'ok b', 'ok c', 'ok d', 'all checks passed'],
  })
  assert.deepEqual(run({ A: 'exit 3' }), {
    status: 1,
    lines: [
      'FAIL a (log: a.log)',
      'ok b',
      'skip c (needs a)',
      'skip d (needs c)',
      'failed or skipped: a c d',
    ],
  })
  assert.deepEqual(run({ B: 'false', KEEP_GOING: 'no' }), {
    status: 1,
    lines: ['ok a', 'FAIL b (log: b.log)'],
  })
  // The next whole run starts afresh, whatever the last one found.
  assert.equal(run().status, 0)
})

test('aPhaseOnItsOwnGoesByWhatTheOthersFound', t => {
  const { phase } = checker(t)
  // Nothing has passed yet, so what the phase needs isn't there.
  assert.deepEqual(phase('tests-1').lines, ['skip d (needs b, c)', 'failed or skipped: d'])
  assert.deepEqual(phase('first', { A: 'false' }), {
    status: 1,
    lines: ['start a', 'FAIL a in 0s (log: a.log)', 'failed or skipped: a'],
  })
  assert.deepEqual(phase('second'), {
    status: 1,
    lines: ['start b', 'ok b in 0s', 'skip c (needs a)', 'failed or skipped: c'],
  })
  assert.deepEqual(phase('tests-1'), {
    status: 1,
    lines: ['skip d (needs c)', 'failed or skipped: d'],
  })
  // A phase that runs again replaces what it found before.
  for (const id of ['first', 'second', 'tests-1']) assert.equal(phase(id).status, 0, id)
  assert.deepEqual(phase('tests-1').lines, [
    'start d',
    'ok d in 0s',
    'all checks of tests-1 passed',
  ])
})

test('aPhaseCheckShDoesntHaveFails', t => {
  assert.deepEqual(checker(t).phase('fourth'), {
    status: 1,
    lines: ['error: check.sh has no phase fourth, only these: first second tests-1'],
  })
})

// GitHub takes a line such as ::error:: from any output as a command, so the end of a failed
// step's log sits between a stop and its token, which has to be on a line of its own.
test('aFailedStepsLogCantRunAWorkflowCommand', t => {
  const { phase } = checker(t)
  // What failed comes first, even when it's a long way before the end.
  const { lines } = phase('first', {
    A: "echo '✘ it broke'; echo '::error::error: not ours'; seq 60; printf 'no line end'; exit 1",
    GITHUB_ACTIONS: 'true',
  })
  const stop = lines.findIndex(line => line.startsWith('::stop-commands::'))
  const token = (lines[stop] ?? '').replace('::stop-commands::', '')
  assert.match(token, /^resume-[0-9a-f]{32}$/)
  assert.deepEqual(lines.slice(stop + 1), [
    'What failed in a.log, up to 40 lines:',
    '✘ it broke',
    '::error::error: not ours',
    'The last 40 lines of a.log:',
    ...Array.from({ length: 39 }, (_, index) => String(index + 22)),
    'no line end',
    `::${token}::`,
    "::error title=First things::The a check failed. Its log is in this job's check-logs.",
    'failed or skipped: a',
  ])
})

// A cancelled run stops in the step it's in, which counts as never run, and nothing after it runs.
test('aCancelledRunStopsWhereItIs', t => {
  const { run } = checker(t)
  assert.deepEqual(run({ C: 'kill -TERM $PPID' }), { status: 1, lines: ['ok a', 'ok b'] })
  // A summary fails unless everything passed, which is how CI's confirm step finds a gap.
  assert.equal(run({ SUMMARISE: 'yes' }).status, 1)
  assert.deepEqual(run({ SUMMARISE: 'yes', JOB_STATUS: 'failure' }).lines, [
    '### Checks failed',
    '',
    'The job stopped before it had run every check.',
    '',
    '| Check | Result | Duration | Tests |',
    '| --- | --- | ---: | ---: |',
    '| First things | Passed | 0s |  |',
    '| Second things | Not run |  | 12 |',
    '| Third things | Not run |  |  |',
    '',
    'The test targets of each Swift step:',
    '',
    '- Third things: `ATests`, `BTests`',
  ])
})

test('theSummaryShowsEveryPhase', t => {
  const { run } = checker(t)
  const summary = (env = {}) => run({ SUMMARISE: 'yes', ...env })
  const table = ['', '| Check | Result | Duration | Tests |', '| --- | --- | ---: | ---: |']
  run()
  const passed = [
    ...table,
    '| First things | Passed | 0s |  |',
    '| Second things | Passed | 0s | 12 |',
    '| Third things | Passed | 0s |  |',
    '',
    'The test targets of each Swift step:',
    '',
    '- Third things: `ATests`, `BTests`',
  ]
  assert.deepEqual(summary({ JOB_STATUS: 'success' }), {
    status: 0,
    lines: ['### Checks passed', ...passed],
  })
  // A job that only has some of the phases goes by those, and one check.sh doesn't have fails it.
  const some = summary({ CHECK_PHASES: 'first tests-1' })
  assert.deepEqual([some.status, some.lines.length], [0, 10])
  assert.equal(summary({ CHECK_PHASES: 'first fourth' }).status, 1)
  // Another job's phases don't count either way.
  const { phase } = checker(t)
  phase('first')
  const mine = { PHASE: '', SUMMARISE: 'yes' }
  assert.equal(phase('', { ...mine, CHECK_PHASES: 'first' }).status, 0)
  assert.equal(phase('', { ...mine, CHECK_PHASES: 'first second' }).status, 1)
  // A Swift step that says how long it built for has that next to its targets, failed or not.
  for (const D of ['true', 'false']) {
    run({ BUILT: '0', D })
    const last = summary().lines.at(-1)
    assert.equal(last, '- Third things: `ATests`, `BTests` (0s to build, 0s to run)')
  }
  run({ A: 'echo "<b>from a test</b>"; sleep 1; false' })
  assert.deepEqual(summary({ JOB_STATUS: 'failure', LOGS_URL: 'https://example.com/logs' }).lines, [
    '### Checks failed',
    '',
    '- First things: `a` failed (`a.log`)',
    '',
    'A skipped check needs one that failed.',
    '',
    '[Download the logs](https://example.com/logs)',
    ...table,
    '| First things | Failed | 0s |  |',
    '| Second things | Skipped |  | 12 |',
    '| Third things | Skipped |  |  |',
    '',
    'The test targets of each Swift step:',
    '',
    '- Third things: `ATests`, `BTests`',
  ])
})
