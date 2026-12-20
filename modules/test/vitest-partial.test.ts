// Tests the lines pnpm test:changed, test:coverage and test:types print around their Vitest run
// while some packages still run under node:test. Each names what it covers, what it skips and the
// command for the full suite, before and after the run, so a run that passes is never taken for
// the full check, and the run ends with Vitest's own exit status.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'

import { test } from 'vitest'

import { scope } from '../scripts/vitest-partial.ts'

const workspace = join(import.meta.dirname, '..')
const onNodeTest = 'framework, which run on node:test'
const fullSuite = 'Run pnpm test for the full suite.'

// The test's own environment less Vitest's variables, such as VITEST and VITEST_WORKER_ID, so the
// Vitest it starts runs as it would from a shell rather than as one of this run's workers.
const outsideVitest = Object.fromEntries(
  Object.entries(process.env).filter(([key]) => !key.startsWith('VITEST')),
)

test('eachPartialRunNamesItsScopeWhatItSkipsAndTheFullSuite', () => {
  assert.deepEqual(scope(['run', '--project', '*:types']), [
    "Host-check, capcheck, protocol, the workspace's test/ and create-module type tests only.",
    "Skipped: the other tests of host-check, capcheck, protocol, the workspace's test/ and " +
      `create-module, and ${onNodeTest}.`,
    fullSuite,
  ])
  assert.deepEqual(scope(['run', '--changed']), [
    "Host-check, capcheck, protocol, the workspace's test/ and create-module tests affected by " +
      'your changes only.',
    "Skipped: the other tests of host-check, capcheck, protocol, the workspace's test/ and " +
      `create-module, and ${onNodeTest}.`,
    fullSuite,
  ])
  assert.deepEqual(scope(['run', '--changed', 'main']), scope(['run', '--changed']))
  assert.deepEqual(scope(['run', '--coverage']), [
    "Host-check, capcheck, protocol, the workspace's test/ and create-module tests only, with " +
      'coverage of host-check/src, capcheck/src, protocol/src, scripts and create-module/src.',
    "Code that only runs bundled in a vm or in a child process reads 0%, as V8 can't see it there.",
    `Skipped: ${onNodeTest}.`,
    fullSuite,
  ])
})

// A project that doesn't exist makes Vitest fail straight away, which shows the lines come before
// and after its own output, only on stderr, and that its exit status comes through.
test('theLinesComeBeforeAndAfterTheRunAndItsExitStatusComesThrough', () => {
  const done = spawnSync(
    process.execPath,
    [join(workspace, 'scripts', 'vitest-partial.ts'), 'run', '--project', 'no-such-project'],
    { cwd: workspace, encoding: 'utf8', env: { ...outsideVitest, NO_COLOR: '1' } },
  )
  const lines = scope(['run']).join('\n')
  assert.equal(done.status, 1, done.stderr)
  assert.ok(done.stderr.startsWith(`${lines}\n`), done.stderr)
  assert.ok(done.stderr.trimEnd().endsWith(`\n${lines}`), done.stderr)
  assert.match(done.stderr, /no-such-project/)
  assert.doesNotMatch(done.stdout, /full suite/)
})
