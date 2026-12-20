// B3's runtime evidence for each candidate: one bundle of the author examples, made by the
// framework's own build, run against hosts that send no __bifrostEnvironment, no inventory, and
// inventories with neither later option, only cursor (Slack 2) and both (Slack 3). Each lookup
// makes no wire call, a call that goes ahead sends exactly the args asked for, once, a missing
// option takes the example's own fallback, and a denied permission or a disconnected Slack comes
// back as the call's own refusal without changing what a lookup says.
import assert from 'node:assert/strict'

import { afterAll, beforeAll, test } from 'vitest'

import { bundle } from '../../framework/src/build/index.ts'
import { parseCall } from '../../framework/src/testing/generated/index.ts'
import type { Candidate, Model } from '../src/b3/emit.ts'
import { candidates, model } from '../src/b3/emit.ts'
import type { HostOptions, Running } from '../src/b3/harness.ts'
import { inventoryAt, runModule } from '../src/b3/harness.ts'
import { exampleFiles, moduleProject, removeWorkspace, workspace } from '../src/b3/workspace.ts'

const channel = 'C0123ABCD'
const cursor = '1765101600.000200'
const since = 1765101500000

let root = ''
const bundles = new Map<Candidate, string>()

beforeAll(async () => {
  root = workspace()
  for (const candidate of candidates) {
    const folder = moduleProject(root, candidate, `runtime-${candidate}`, {
      files: exampleFiles(candidate),
    })
    bundles.set(candidate, await bundle({ root: folder }))
  }
})

afterAll(() => removeWorkspace(root))

// The hosts each bundle runs against, with the Slack revision the SDK should see.
function hosts(made: Model): { name: string; slack: number; options: HostOptions }[] {
  const baseline = inventoryAt(made, {})
  return [
    { name: 'no environment', slack: 1, options: { inventory: 'no-environment', takes: baseline } },
    { name: 'no inventory', slack: 1, options: { inventory: 'none', takes: baseline } },
    ...[1, 2, 3].map(slack => {
      const inventory = inventoryAt(made, { slack })
      return { name: `Slack ${slack}`, slack, options: { inventory, takes: inventory } }
    }),
  ]
}

type Sdk = {
  slack: Record<string, unknown> & {
    history: ((...args: unknown[]) => Promise<unknown>) & {
      withOptions?: (...names: unknown[]) => unknown
    }
    thread: unknown
    atRevision?: (revision: unknown) => unknown
  }
  host: { revision(name: string): unknown; supports?: (call: unknown, option: unknown) => boolean }
}

const sdkOf = (running: Running) => running.module.bifrost as unknown as Sdk

// What each candidate's lookups say on a host, which has to be the same whatever the user allowed
// and however Slack is, made without a single wire call.
function lookups(candidate: Candidate, sdk: Sdk): Record<string, unknown> {
  const { slack, host } = sdk
  const common = { revision: host.revision('slack'), search: 'search' in slack }
  switch (candidate) {
    case 'supports': {
      const supports = host.supports ?? (() => assert.fail('no supports'))
      const wrapper = (...args: unknown[]) => slack.history(...args)
      const unrelated = { history: () => undefined }
      return {
        ...common,
        cursor: supports(slack.history, 'cursor'),
        since: supports(slack.history, 'since'),
        throughAnAlias: supports(((alias: unknown) => alias)(slack.history), 'cursor'),
        wrapper: supports(wrapper, 'cursor'),
        unrelated: supports(unrelated.history, 'cursor'),
        otherCall: supports(slack.thread, 'cursor'),
        misspelt: supports(slack.history, 'cursr'),
      }
    }
    case 'with-options': {
      const ask = slack.history.withOptions ?? (() => assert.fail('no withOptions'))
      const both = ask('cursor', 'since')
      return {
        ...common,
        cursor: ask('cursor') !== undefined,
        since: ask('since') !== undefined,
        both: both !== undefined,
        sameFunction: both === undefined || both === slack.history,
        misspelt: ask('cursr') !== undefined,
      }
    }
    case 'revision': {
      const at = slack.atRevision ?? (() => assert.fail('no atRevision'))
      return {
        ...common,
        cursor: at(2) !== undefined,
        since: at(3) !== undefined,
        sameObject: at(2) === undefined || at(2) === slack,
      }
    }
    case 'separate':
      return { ...common, cursor: 'historyPage' in slack, since: 'historySince' in slack }
  }
}

function expectedLookups(candidate: Candidate, slack: number): Record<string, unknown> {
  const common = { revision: slack, search: slack >= 2, cursor: slack >= 2, since: slack >= 3 }
  switch (candidate) {
    case 'supports':
      return {
        ...common,
        throughAnAlias: slack >= 2,
        wrapper: false,
        unrelated: false,
        otherCall: false,
        misspelt: false,
      }
    case 'with-options':
      return { ...common, both: slack >= 3, sameFunction: true, misspelt: false }
    case 'revision':
      return { ...common, sameObject: true }
    case 'separate':
      return common
  }
}

const pageCall = (candidate: Candidate) =>
  candidate === 'separate' ? 'slack.historyPage' : 'slack.history'
const bothCall = (candidate: Candidate) =>
  candidate === 'separate' ? 'slack.historySince' : 'slack.history'

for (const candidate of candidates) {
  test(`${candidate}: one bundle per host looks up for free and sends what it asks`, async () => {
    const code = bundles.get(candidate) ?? ''
    for (const host of hosts(model(candidate))) {
      const at = `${candidate} on ${host.name}`
      const running = runModule(code, host.options)
      const { module, calls } = running
      const expected = expectedLookups(candidate, host.slack)
      assert.deepEqual(lookups(candidate, sdkOf(running)), expected, at)
      assert.deepEqual(calls, [], `${at}: the lookups made a wire call`)

      // Example 1: the guaranteed call goes as it is.
      await module.latest?.(channel as never)
      assert.deepEqual(calls.splice(0), [{ name: 'slack.history', args: { channel, limit: 20 } }])
      // Example 2: search where it's there, and the loaded messages otherwise.
      const found = (await module.find?.(channel as never, 'Hello' as never)) as { scope: string }
      assert.equal(found.scope, host.slack >= 2 ? 'all' : 'loaded', at)
      assert.deepEqual(
        calls.splice(0),
        host.slack >= 2
          ? [{ name: 'slack.search', args: { query: 'Hello' } }]
          : [{ name: 'slack.history', args: { channel } }],
        at,
      )
      // Examples 3 and 6: cursor where the host takes it, and no call at all otherwise.
      for (const example of ['olderThan', 'olderThanRetrying']) {
        const page = await module[example]?.(channel as never, cursor as never)
        if (host.slack >= 2) {
          assert.notEqual(page, undefined, `${at}: ${example}`)
          const sent = [{ name: pageCall(candidate), args: { channel, cursor } }]
          assert.deepEqual(calls.splice(0), sent)
        } else {
          assert.equal(page, undefined, `${at}: ${example}`)
          assert.deepEqual(calls.splice(0), [], `${at}: ${example}`)
        }
      }
      // Example 4: both only where the host takes both, so Slack 2 takes the fallback too.
      const between = await module.between?.(channel as never, cursor as never, since as never)
      if (host.slack >= 3) {
        assert.notEqual(between, undefined, at)
        assert.deepEqual(calls.splice(0), [
          { name: bothCall(candidate), args: { channel, cursor, since } },
        ])
      } else {
        assert.equal(between, undefined, at)
        assert.deepEqual(calls.splice(0), [], at)
      }
    }
  })

  test(`${candidate}: the hook offers older messages only where the host pages`, async () => {
    const code = bundles.get(candidate) ?? ''
    for (const host of hosts(model(candidate))) {
      const running = runModule(code, host.options)
      running.module.mount?.(channel as never)
      const drawn = await settle(running)
      assert.ok(drawn.includes('"Hello"'), `${candidate} on ${host.name}: ${drawn}`)
      assert.equal(drawn.includes('"Older"'), host.slack >= 2, `${candidate} on ${host.name}`)
      assert.deepEqual(running.calls, [{ name: 'slack.history', args: { channel } }])
    }
  })

  test(`${candidate}: a denied permission comes back from the call alone`, async () => {
    const made = model(candidate)
    const inventory = inventoryAt(made, { slack: 3 })
    const running = runModule(bundles.get(candidate) ?? '', {
      inventory,
      takes: inventory,
      slackRead: false,
    })
    assert.deepEqual(lookups(candidate, sdkOf(running)), expectedLookups(candidate, 3))
    assert.deepEqual(running.calls, [])
    const older = running.module.olderThan?.(channel as never, cursor as never)
    const refused = { name: 'BifrostCallError', code: 'not-allowed' }
    await assert.rejects(older as Promise<unknown>, refused)
    assert.deepEqual(running.calls, [{ name: pageCall(candidate), args: { channel, cursor } }])
  })

  test(`${candidate}: a disconnected Slack comes back from the call alone`, async () => {
    const made = model(candidate)
    const inventory = inventoryAt(made, { slack: 3 })
    const running = runModule(bundles.get(candidate) ?? '', {
      inventory,
      takes: inventory,
      slackConnected: false,
    })
    assert.deepEqual(lookups(candidate, sdkOf(running)), expectedLookups(candidate, 3))
    const between = running.module.between?.(channel as never, cursor as never, since as never)
    await assert.rejects(between as Promise<unknown>, {
      name: 'BifrostCallError',
      code: 'slack-not-connected',
    })
    assert.deepEqual(running.calls, [
      { name: bothCall(candidate), args: { channel, cursor, since } },
    ])
  })
}

// What the renderer has drawn once the hook's load has landed, as the JSON of every batch.
async function settle(running: Running): Promise<string> {
  for (let tries = 0; tries < 100; tries += 1) {
    await new Promise(resolve => setTimeout(resolve, 20))
    const drawn = JSON.stringify(running.sent)
    if (drawn.includes('"Hello"')) {
      await new Promise(resolve => setTimeout(resolve, 50))
      return JSON.stringify(running.sent)
    }
  }
  return JSON.stringify(running.sent)
}

// The narrower annotation the type cases can't catch, at run time. Where history takes cursor in
// the spec, the generated call sends it, and a host without cursor refuses it with bad-input, as
// Heimdall does, whatever the types said. In the separate variant, history doesn't know cursor,
// so the generated call drops it without a word, as it drops since from a union of historyPage
// and historySince.
test('aHiddenOptionIsRefusedByTheHostOrDroppedByTheSdk', async () => {
  for (const candidate of candidates) {
    const made = model(candidate)
    const slack1 = inventoryAt(made, { slack: 1 })
    const running = runModule(bundles.get(candidate) ?? '', { inventory: slack1, takes: slack1 })
    const history = sdkOf(running).slack.history
    const call = history(channel, { limit: 5, cursor })
    if (candidate === 'separate') {
      await call
      assert.deepEqual(running.calls, [{ name: 'slack.history', args: { channel, limit: 5 } }])
    } else {
      await assert.rejects(call, { name: 'BifrostCallError', code: 'bad-input' })
      assert.deepEqual(running.calls, [
        { name: 'slack.history', args: { channel, limit: 5, cursor } },
      ])
    }
  }
  const made = model('separate')
  const slack3 = inventoryAt(made, { slack: 3 })
  const running = runModule(bundles.get('separate') ?? '', { inventory: slack3, takes: slack3 })
  const historyPage = sdkOf(running).slack.historyPage as (...args: unknown[]) => Promise<unknown>
  await historyPage(channel, { cursor, since })
  assert.deepEqual(running.calls, [{ name: 'slack.historyPage', args: { channel, cursor } }])
})

// Heimdall's own parse refuses an arg its revision doesn't have. The framework's generated parse
// is the TypeScript twin of the Swift one, and the real Slack 1 has no cursor.
test('theRealSlack1ParseRefusesCursorWithBadInput', () => {
  assert.equal(parseCall('slack.history', { channel, limit: 5 }) === 'bad-input', false)
  assert.equal(parseCall('slack.history', { channel, cursor }), 'bad-input')
})
