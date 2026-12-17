// The same-bundle fixture the Swift tests run in the real module host (same-bundle.ts says how
// it's made). Swift can't run Node, so the build is committed, and it has to be what
// same-bundle.ts makes from this tree, or the Swift tests would hold an old client to the host.
// When it isn't, the failure gives the one command that rebuilds it. Node runs this file as it
// is: node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { basename, join, relative } from 'node:path'
import { test } from 'node:test'

import { bundle } from '../src/build/index.ts'
import { inventoryAt, runModule, sampleAnswers } from '../src/testing/index.ts'
import {
  builtFiles,
  clientFiles,
  fixture,
  repo,
  sameBundle,
  source,
  testBaseline,
} from './same-bundle.ts'

const rebuild = 'node modules/framework/test/same-bundle.ts'

test('theSameBundleFixtureIsUpToDate', async () => {
  const made = await sameBundle(testBaseline)
  for (const name of builtFiles) {
    const path = join(fixture, name)
    const stale = `${relative(repo, path)} is stale, so rebuild the fixture with ${rebuild} ` +
      'from the repo\'s root and commit what it writes'
    assert.ok(existsSync(path), stale)
    // Compared as a whole rather than diffed, as module.js is one long line.
    assert.ok(readFileSync(path, 'utf8') === made[name], stale)
  }
})

// The fixture's client differs from the committed one only where its baseline does: the baseline
// itself, which has no Slack, and the Slack calls, each of which is only there when the host
// lists it. The committed files are the ones on disk, so the build below that leaves the baseline
// alone bundles exactly what's committed.
test('theFixturesClientDiffersOnlyInItsBaseline', () => {
  const committed = clientFiles()
  const fixtures = clientFiles(testBaseline)
  assert.deepEqual([...fixtures.keys()].sort(), [...committed.keys()].sort())
  const differ = [...fixtures]
    .filter(([path, text]) => committed.get(path) !== text)
    .map(([path]) => basename(path))
    .sort()
  assert.deepEqual(differ, ['baseline.ts', 'slack.ts'])
  const slack = [...fixtures].find(([path]) => basename(path) === 'slack.ts')?.[1] ?? ''
  for (const wire of ['slack.channels', 'slack.history', 'slack.thread', 'slack.user']) {
    assert.ok(slack.includes(`support.has('${wire}')`), wire)
  }
  for (const [path, text] of committed) {
    assert.equal(readFileSync(path, 'utf8'), text, `${relative(repo, path)} isn't generated`)
  }
})

// Against the release table's baseline, the same build is the framework's own bundle of the
// module, byte for byte, so the fixture is the framework's build with only the generated files
// changed.
test('theFixtureIsTheFrameworksOwnBuildApartFromItsBaseline', async () => {
  const own = await bundle({ root: source })
  assert.ok((await sameBundle())['module.js'] === own,
    'same-bundle.ts no longer bundles the module as the framework\'s bundle() does')
  assert.ok((await sameBundle(testBaseline))['module.js'] !== own)
})

// The committed bundle in the test harness, on the three Bifrosts the Swift tests play: without
// Slack it falls back to the messages it kept and makes no Slack call, with Slack it reads the
// channel once and keeps what it read, and without slack-read the read is refused and nothing
// falls back. This is quick to run where the Swift suite isn't, and the Swift suite is the proof.
test('theFixtureFallsBackOnlyWhereSlackIsMissing', async () => {
  const read = (name: string) => readFileSync(join(fixture, name), 'utf8')
  const code = read('module.js')
  const manifest = JSON.parse(read('bifrost-module.json')) as { permissions: unknown[] }
  const answer = sampleAnswers(JSON.parse(read('sample-data.json')))
  const withoutSlack = inventoryAt({
    storage: 1, notify: 1, 'bifrost-data': 1, jobs: 2, discuss: 1, links: 1,
  })
  const cases = [
    { inventory: withoutSlack, asks: manifest, calls: ['storage.get'], step: 'fallback' },
    { inventory: undefined, asks: manifest, calls: ['slack.history', 'storage.set'], step: 'read' },
    { inventory: undefined, asks: { ...manifest, permissions: [] }, calls: ['slack.history'],
      step: 'read' },
  ]
  for (const { inventory, asks, calls, step } of cases) {
    const run = runModule(code, inventory === undefined
      ? { manifest: asks, answer }
      : { manifest: asks, answer, inventory })
    await run.settle()
    assert.deepEqual(run.calls.map(made => made.name), calls)
    const steps = run.logs.map(line => JSON.parse(line.replace(/^same-bundle /, '')).step)
    assert.deepEqual(steps, ['client', step, 'done'])
  }
})
