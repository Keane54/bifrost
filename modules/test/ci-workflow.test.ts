// CI's checks job and how scripts/check.sh runs its steps. The job gives each phase of check.sh an
// Actions step of its own, so the first test holds the two lists together: a phase with no step in
// ci.yml would never run there. The rest run scripts/check-steps.sh, which check.sh runs its steps
// with, on a few fake ones, so nothing here builds anything.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import { job, step, steps } from './workflow.ts'

const repo = join(import.meta.dirname, '..', '..')
const checks = job(readFileSync(join(repo, '.github', 'workflows', 'ci.yml'), 'utf8'), 'checks')
const checkSh = readFileSync(join(repo, 'scripts', 'check.sh'), 'utf8')

test('ciRunsEveryPhaseOfCheckSh', () => {
  const lines = checkSh.split('\n').filter(line => /^(phase|run_step) /.test(line))
  assert.match(lines[0] ?? '', /^phase /, 'a step comes before the first phase')
  const phases = lines.flatMap(line => {
    if (!line.startsWith('phase ')) return []
    const [, id, title] = /^phase ([\w-]+) "([^"]+)"$/.exec(line) ?? []
    assert.ok(id !== undefined && title !== undefined, line)
    return [{ id, title }]
  })
  assert.equal(new Set(phases.map(each => each.id)).size, phases.length)
  const found = steps(checks)
  const baseline = found.findIndex(each => each.id === 'baseline')
  // Right after the last of the set-up, in check.sh's order, each going on after a failure but not
  // after a cancel or a set-up that failed.
  assert.deepEqual(
    found
      .slice(baseline + 1, baseline + 1 + phases.length)
      .map(each => ({ name: each.name, if: each.if, run: each.run })),
    phases.map(({ id, title }) => ({
      name: title,
      if: "${{ !cancelled() && steps.baseline.outcome == 'success' }}",
      run: `scripts/check.sh --keep-going --phase ${id}`,
    })),
  )
  assert.equal(found.filter(each => each.run?.includes('--phase')).length, phases.length)
  // Only the summary can fail without failing the job, which nothing else can say either.
  const lenient = checks.split(/^(?= {6}- )/m).filter(each => /\bcontinue-on-error\b/.test(each))
  assert.deepEqual(
    lenient.map(each => /^ {8}id: (.*)$/m.exec(each)?.[1]),
    ['summary'],
  )
  // The check of all the results comes right after the phases and stops the job, as it has no if of
  // its own. The build is kept from a failed run too.
  const confirm = step(checks, 'confirm')
  assert.deepEqual([confirm.if, confirm.run], [undefined, 'scripts/check.sh --summary'])
  assert.equal(found[baseline + 1 + phases.length]?.id, 'confirm')
  assert.match(step(checks, 'summary').run ?? '', /^scripts\/check\.sh --summary >> /)
  assert.match(step(checks, 'save-times').if ?? '', /^\$\{\{ !cancelled\(\) && /)
  assert.equal(step(checks, 'logs').if, 'failure()')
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
begin_steps
phase first "First things"
run_step a sh -c "\${A:-true}"
phase second "Second things"
run_step b counted
run_step c --after a sh -c "\${C:-true}"
phase third "Third things"
run_step d --after b,c sh -c "\${D:-true}"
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
    // How long a fake step takes is a second at most, so any time reads as 0s.
    return {
      status: done.status,
      lines: (done.stdout + done.stderr)
        .replaceAll(`${logs}/`, '')
        .replace(/\b\d+s\b/g, '0s')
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
  assert.deepEqual(phase('third').lines, ['skip d (needs b, c)', 'failed or skipped: d'])
  assert.deepEqual(phase('first', { A: 'false' }), {
    status: 1,
    lines: ['start a', 'FAIL a in 0s (log: a.log)', 'failed or skipped: a'],
  })
  assert.deepEqual(phase('second'), {
    status: 1,
    lines: ['start b', 'ok b in 0s', 'skip c (needs a)', 'failed or skipped: c'],
  })
  assert.deepEqual(phase('third'), {
    status: 1,
    lines: ['skip d (needs c)', 'failed or skipped: d'],
  })
  // A phase that runs again replaces what it found before.
  for (const id of ['first', 'second', 'third']) assert.equal(phase(id).status, 0, id)
  assert.deepEqual(phase('third').lines, ['start d', 'ok d in 0s', 'all checks of third passed'])
})

test('aPhaseCheckShDoesntHaveFails', t => {
  assert.deepEqual(checker(t).phase('fourth'), {
    status: 1,
    lines: ['error: check.sh has no phase fourth, only these: first second third'],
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
    '::error title=First things::The a check failed. Its whole log is in check-logs.',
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
  ]
  assert.deepEqual(summary({ JOB_STATUS: 'success' }), {
    status: 0,
    lines: ['### Checks passed', ...passed],
  })
  // Another step of the job can fail when every check passed.
  assert.deepEqual(summary({ JOB_STATUS: 'failure' }).lines, [
    '### Checks failed',
    '',
    'Every check below passed, but another step of the job failed.',
    ...passed,
  ])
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
  ])
})
