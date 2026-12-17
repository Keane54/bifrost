// Tests the lines pnpm test:changed, test:coverage and test:types print around their Vitest run
// while some packages still run under node:test. Each run has to name what it leaves out and point
// at pnpm test, before and after, so a run that passes is never taken for the full check.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { test } from 'node:test'

import { scope } from '../scripts/vitest-partial.ts'

const workspace = join(import.meta.dirname, '..')
const left =
  "Not run here, as they're still on node:test: framework, create-module, protocol, capcheck and " +
  "the workspace's test/."
const everything = 'Run pnpm test to check everything.'

test('eachPartialRunSaysWhatItCoversAndWhatItLeavesOut', () => {
  assert.deepEqual(scope(['run', '--changed']), [
    'Partial run: Vitest runs only the tests of host-check that your changes reach.',
    left,
    everything,
  ])
  assert.deepEqual(scope(['run', '--changed', 'main']), scope(['run', '--changed']))
  assert.deepEqual(scope(['run', '--coverage']), [
    'Partial run: Vitest runs the tests of host-check only.',
    left,
    'Coverage covers host-check/src only.',
    everything,
  ])
  assert.deepEqual(scope(['run', '--project', '*:types']), [
    'Partial run: Vitest runs the type tests of host-check only.',
    left,
    everything,
  ])
})

// A project that doesn't exist makes Vitest fail straight away, which shows the lines come before
// and after its own output, only on stderr, and that its exit code comes through.
test('theLinesComeBeforeAndAfterTheRunAndItsExitCodeComesThrough', () => {
  const done = spawnSync(
    process.execPath,
    [join(workspace, 'scripts', 'vitest-partial.ts'), 'run', '--project', 'no-such-project'],
    { cwd: workspace, encoding: 'utf8', env: { ...process.env, NO_COLOR: '1' } },
  )
  const lines = scope(['run']).join('\n')
  assert.equal(done.status, 1, done.stderr)
  assert.ok(done.stderr.startsWith(`${lines}\n`), done.stderr)
  assert.ok(done.stderr.trimEnd().endsWith(`\n${lines}`), done.stderr)
  assert.match(done.stderr, /no-such-project/)
  assert.doesNotMatch(done.stdout, /Partial run/)
})
