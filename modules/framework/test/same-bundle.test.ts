// The same-bundle fixture the Swift tests run in the real module host (same-bundle.ts says how it's
// made). Swift can't run Node, so the build is committed, and it has to be what same-bundle.ts
// makes from this tree, or the Swift tests would hold an old client to the host. When it isn't, the
// failure gives the one command that rebuilds it. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/same-bundle.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { basename, dirname, join, relative } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import { lockText, readLock } from '../../protocol/src/lock.ts'
import type { Baseline } from '../../protocol/src/model.ts'
import { planLock } from '../../protocol/src/plan.ts'
import { loadReleased, snapshotsOf } from '../../protocol/src/released.ts'
import { releasesText } from '../../protocol/src/releases.ts'
import { bundleFixture } from '../src/build/module-build.ts'
import { checkSyntax } from '../src/build/syntax.ts'
import { parser } from '../src/build/vite.ts'
import type { Shown } from '../src/testing/index.ts'
import { inventoryAt, runModule, sampleAnswers } from '../src/testing/index.ts'
import { fixtureOnly } from './bundle.ts'
import {
  builtFiles,
  bundleTextAgainst,
  clientFiles,
  fixture,
  protocol,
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
    const stale =
      `${relative(repo, path)} is stale, so rebuild the fixture with ${rebuild} ` +
      "from the repo's root and commit what it writes"
    assert.ok(existsSync(path), stale)
    // Compared as a whole rather than diffed, as module.js is one long line.
    assert.ok(readFileSync(path, 'utf8') === made[name], stale)
  }
})

// module.js keeps the licence notices of what it bundles, React's, the reconciler's and the
// scheduler's, as their MIT licence asks of every copy, and JavaScriptCore 26.0 still parses it.
test('theFixtureKeepsItsDependenciesLicenceNotices', async () => {
  const code = readFileSync(join(fixture, 'module.js'), 'utf8')
  const notices = [...code.matchAll(/\* @license React\n\* (\S+)\n/g)].map(([, file]) => file)
  assert.deepEqual(notices.sort(), [
    'react-jsx-runtime.production.js',
    'react-reconciler-constants.production.js',
    'react-reconciler.production.js',
    'react.production.js',
    'scheduler.production.js',
  ])
  assert.deepEqual(checkSyntax(code, await parser()), [])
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

// The protocol folder as it would be on a branch that raises slackHistory once this tree has been
// released: today's lock recorded as a release's, with its row and what it shipped, and the lock
// planned on from there with the limit 50 higher.
function afterARelease(): { root: string; shipped: number } {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-after-a-release-'))
  onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  for (const name of ['core.json', 'capabilities']) {
    cpSync(join(protocol, name), join(root, name), { recursive: true })
  }
  const text = readFileSync(join(protocol, 'wire.lock.json'), 'utf8')
  const lock = readLock(text)
  for (const [path, snapshot] of snapshotsOf(text)) {
    mkdirSync(dirname(join(root, 'released', path)), { recursive: true })
    writeFileSync(join(root, 'released', path), snapshot)
  }
  const capabilities = Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, { revision }]) => [name, revision]),
  )
  const table = {
    baselines: { 1: capabilities },
    releases: [{ bifrost: '2.0.0', core: lock.core.revision, capabilities }],
  }
  writeFileSync(join(root, 'releases.json'), releasesText(table))

  const file = join(root, 'capabilities', 'slack.json')
  const spec = readFileSync(file, 'utf8')
  const limit = /("slackHistory": \{ "range": \[1, )(\d+)/
  const shipped = Number(limit.exec(spec)?.[2])
  writeFileSync(
    file,
    spec.replace(limit, (_, start: string) => `${start}${shipped + 50}`),
  )
  const plan = planLock(lock, loadSpecs(root), loadReleased(root, table))
  assert.deepEqual(plan.breaches, [])
  writeFileSync(join(root, 'wire.lock.json'), lockText(plan.lock))
  return { root, shipped }
}

// Once a release is out, the client falls back to the limit that release shipped however high it
// goes afterwards, so the fixture has to be made from what's been released as well as the specs.
test.each([
  { which: "the release table's", baseline: undefined },
  { which: "the test's, which has no Slack,", baseline: testBaseline },
])('a limit raised after a release keeps what shipped in $which baseline', ({ baseline }) => {
  const { root, shipped } = afterARelease()
  const made = [...clientFiles(baseline, root)]
  const text = (name: string) => made.find(([path]) => basename(path) === name)?.[1] ?? ''
  const [, first] =
    /slackHistory: \[\{ since: \d+, value: (\d+) \}, /.exec(text('catalogue.ts')) ?? []
  assert.equal(first, String(shipped))
  const fallback = /slackHistory: (\d+),/.exec(text('baseline.ts'))?.[1]
  assert.equal(fallback, baseline === undefined ? String(shipped) : undefined)
})

// Against the release table's baseline, the same build is the framework's own bundle of the
// module, byte for byte, with nothing but the fixture's declarations, so the fixture is the
// framework's build with only the generated files changed.
test('theFixtureIsTheFrameworksOwnBuildApartFromItsBaseline', async () => {
  const { code: own } = await bundleFixture({ root: source }, fixtureOnly)
  assert.ok(
    (await sameBundle())['module.js'] === own,
    "same-bundle.ts no longer bundles the module as the framework's bundle() does",
  )
  assert.ok((await sameBundle(testBaseline))['module.js'] !== own)
})

// The text of every Text block on screen, in the order a reader goes down the tree.
function textsIn(shown: readonly Shown[]): string[] {
  return shown.flatMap(each => {
    if (typeof each === 'string') return []
    const own = each.type === 'Text' ? each.children.filter(child => typeof child === 'string') : []
    return [...own, ...textsIn(each.children)]
  })
}

// The committed bundle in the test harness, on the three Bifrosts the Swift tests play: without
// Slack it falls back to the messages it kept and makes no Slack call, with Slack it reads the
// channel once and keeps what it read, and without slack-read the read is refused and nothing
// falls back. This is quick to run where the Swift suite isn't, and the Swift suite is the proof.
test('theFixtureFallsBackOnlyWhereSlackIsMissing', async () => {
  const read = (name: string) => readFileSync(join(fixture, name), 'utf8')
  const code = read('module.js')
  // The module falls back, so it can do without Slack, and a Bifrost without Slack would never
  // start it otherwise. The build is committed for the Swift tests, which read its manifest too,
  // so it's marked here.
  const saved = JSON.parse(read('bifrost-module.json')) as { permissions: object[] }
  const permissions = saved.permissions.map(each => ({ ...each, optional: true }))
  const manifest = { ...saved, permissions }
  const answer = sampleAnswers(JSON.parse(read('sample-data.json')))
  const withoutSlack = inventoryAt({
    storage: 1,
    notify: 1,
    'bifrost-data': 1,
    jobs: 2,
    discuss: 1,
    links: 1,
  })
  const cases = [
    { inventory: withoutSlack, asks: manifest, calls: ['storage.get'], step: 'fallback' },
    { inventory: undefined, asks: manifest, calls: ['slack.history', 'storage.set'], step: 'read' },
    {
      inventory: undefined,
      asks: { ...manifest, permissions: [] },
      calls: ['slack.history'],
      step: 'read',
    },
  ]
  for (const { inventory, asks, calls, step } of cases) {
    const run = runModule(
      code,
      inventory === undefined ? { manifest: asks, answer } : { manifest: asks, answer, inventory },
    )
    await run.settle()
    assert.deepEqual(
      run.calls.map(made => made.name),
      calls,
    )
    const steps = run.logs.map(line => JSON.parse(line.replace(/^same-bundle /, '')).step)
    assert.deepEqual(steps, ['client', step, 'done'])
  }

  // Without Slack the panel says how many saved messages it searched, one in the singular, and
  // with none it says there's nothing to search and shows no matches line.
  const sample = JSON.parse(read('sample-data.json'))
  const kept = sample.storage['read-messages'] as unknown[]
  const scopes: [unknown[], string[]][] = [
    [
      kept,
      [
        'Slack unavailable. Searched 2 saved messages.',
        'One of them mentions release.',
        'Release notes are in the doc.',
      ],
    ],
    [
      kept.slice(0, 1),
      [
        'Slack unavailable. Searched 1 saved message.',
        'One of them mentions release.',
        'Release notes are in the doc.',
      ],
    ],
    [[], ['Slack unavailable. No saved messages to search.']],
  ]
  for (const [messages, texts] of scopes) {
    const storage = { ...sample.storage, 'read-messages': messages }
    const run = runModule(code, {
      manifest,
      inventory: withoutSlack,
      answer: sampleAnswers({ ...sample, storage }),
    })
    await run.settle()
    assert.deepEqual(textsIn(run.tree()), texts, `${messages.length} saved`)
  }
})

const modules = join(repo, 'modules')
const framework = join(modules, 'framework')
const tsc = join(
  dirname(createRequire(import.meta.url).resolve('typescript/package.json')),
  'bin',
  'tsc',
)

// Type-checks the framework's client as its own tsconfig.json does, and the fixture's module, with
// the client's generated files as the generator makes them against the baseline given, in a copy
// of the framework with those files laid over it. Gives how tsc ended and what it printed, with
// paths from the copy's framework folder.
function typeCheck(baseline?: Baseline): { status: number | null; output: string } {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-client-types-'))
  try {
    const copy = join(root, 'framework')
    cpSync(join(modules, 'tsconfig.base.json'), join(root, 'tsconfig.base.json'))
    cpSync(join(framework, 'package.json'), join(copy, 'package.json'))
    cpSync(join(framework, 'src'), join(copy, 'src'), { recursive: true })
    cpSync(source, join(copy, relative(framework, source)), { recursive: true })
    for (const [path, text] of clientFiles(baseline)) {
      writeFileSync(join(copy, relative(framework, path)), text)
    }
    symlinkSync(join(modules, 'node_modules'), join(root, 'node_modules'))
    symlinkSync(join(framework, 'node_modules'), join(copy, 'node_modules'))
    // The framework's own settings as they are, with the module config they extend, and the
    // fixture's module beside the client's src.
    for (const name of ['tsconfig.json', 'tsconfig.module.json']) {
      cpSync(join(framework, name), join(copy, name))
    }
    const config = {
      extends: './tsconfig.json',
      include: ['src', `${relative(framework, source)}/src`],
    }
    writeFileSync(join(copy, 'tsconfig.check.json'), JSON.stringify(config))
    const result = spawnSync(process.execPath, [tsc, '-p', 'tsconfig.check.json'], {
      cwd: copy,
      encoding: 'utf8',
    })
    return { status: result.status, output: `${result.stdout}${result.stderr}`.trim() }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

// The client and the fixture's module type-check against the generated files for the release
// table's baseline, which are the committed ones, and against the test baseline's, where every
// Slack call is optional, so neither side can come to rely on a call the other baseline lacks.
test('theClientAndTheFixtureTypeCheckAgainstEitherBaseline', () => {
  for (const [label, baseline] of [
    ['the release table', undefined],
    ['the test', testBaseline],
  ] as const) {
    const checked = typeCheck(baseline)
    assert.deepEqual(checked, { status: 0, output: '' }, `against ${label}'s baseline`)
  }
})

// A module over the three Slack hooks, which shows what each one holds: the page's size or its
// error's code, the channels' ids or their error's code, and the user's name.
const slackHooks = `
  import { BifrostCallError, Panels, Text, render, useSlack, useSlackChannels, useSlackUser }
    from '../src/index.ts'
  const shown = (error, value) => error === null ? value
    : error instanceof BifrostCallError ? error.code : 'not a BifrostCallError'
  function Main() {
    const history = useSlack('C0123ABCD', { limit: 2 })
    const { channels, error } = useSlackChannels()
    const user = useSlackUser('U0123ABCD')
    return <Text>{JSON.stringify({
      history: shown(history.error, history.page?.messages.length ?? null),
      channels: shown(error, channels.map(channel => channel.id)),
      user,
    })}</Text>
  }
  render(<Panels panels={{ main: () => <Main /> }} />)
`

// The Slack hooks in a client made against the test baseline, where Slack is above it. On a
// Bifrost without Slack each hook sends nothing and reports not-available-yet, and useSlackUser
// gives null, as it does for any lookup that finds no name, rather than the id. Where slack-read
// isn't allowed each call goes out once and not-allowed comes back as it is, and where it's
// allowed each one reads as it always has.
test('theSlackHooksReportAMissingSlackWithoutACall', async () => {
  const code = await bundleTextAgainst(testBaseline, slackHooks)
  const sample = JSON.parse(readFileSync(join(source, 'sample-data.json'), 'utf8'))
  const answer = sampleAnswers({
    ...sample,
    calls: { ...sample.calls, 'slack.user': { U0123ABCD: 'user-a' } },
  })
  const reading = [{ id: 'slack-read', reason: 'Reads the channel.', optional: true }]
  const manifest = (permissions: typeof reading) => ({
    framework: 1,
    id: 'slack-hooks',
    name: 'Slack hooks',
    version: '1.0.0',
    panels: [{ id: 'main', title: 'Main' }],
    permissions,
  })
  const withoutSlack = inventoryAt({
    storage: 1,
    notify: 1,
    'bifrost-data': 1,
    jobs: 2,
    discuss: 1,
    links: 1,
  })
  const slackCalls = ['slack.channels', 'slack.history', 'slack.user']
  const cases = [
    {
      asks: reading,
      inventory: withoutSlack,
      calls: [],
      seen: { history: 'not-available-yet', channels: 'not-available-yet', user: null },
    },
    {
      asks: [],
      inventory: undefined,
      calls: slackCalls,
      seen: { history: 'not-allowed', channels: 'not-allowed', user: null },
    },
    {
      asks: reading,
      inventory: undefined,
      calls: slackCalls,
      seen: { history: 2, channels: ['C0123ABCD'], user: 'user-a' },
    },
  ]
  for (const { asks, inventory, calls, seen } of cases) {
    const run = runModule(
      code,
      inventory === undefined
        ? { manifest: manifest(asks), answer }
        : { manifest: manifest(asks), answer, inventory },
    )
    await run.settle()
    assert.deepEqual(run.logs, [])
    assert.deepEqual(run.calls.map(made => made.name).sort(), calls)
    const [text] = run.find('Text').children
    assert.deepEqual(JSON.parse(String(text)), seen)
  }
})
