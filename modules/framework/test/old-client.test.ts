// A module built with SDK 1.7.0 carries that SDK's caps and calls in its own code, and nothing can
// tell it about a change: it never reads the host inventory, so it can't hear about a lower limit.
// So no cap it holds can go below its value, and every call it makes, with every arg key it sends,
// has to stay as good as it was. 1.7.0 is from before the protocol's lock, which holds the same for
// every release since, so this recording stands in for its snapshot (fixtures/record-sdk-1.7.0.ts
// made it from the tag). Its manifest has a recording of its own, in old-host-manifest.test.ts,
// and OldClientTests.swift runs a module that SDK really built. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/old-client.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { moduleLimits } from '../src/blocks/schema.ts'
import type { Json } from '../src/client/calls.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { parseCall } from '../src/testing/call-args.ts'
import { callLimits } from '../src/testing/generated/index.ts'
import { refusalTexts, runModule, sampleAnswers } from '../src/testing/index.ts'

interface OldClient {
  readonly limits: Readonly<Record<string, number>>
  readonly moduleLimits: Readonly<Record<string, number>>
  readonly calls: Readonly<Record<string, readonly string[]>>
}

const old = JSON.parse(
  readFileSync(join(import.meta.dirname, 'fixtures', 'bifrost-1.7.0-client.json'), 'utf8'),
) as OldClient

type Caps = Readonly<Record<string, number | { readonly max: number }>>
type Calls = Readonly<Record<string, readonly string[]>>
interface Today {
  readonly limits: Caps
  readonly moduleLimits: Caps
  readonly calls: Calls
}

const today: Today = {
  limits: callLimits,
  moduleLimits,
  calls: Object.assign(
    {},
    ...Object.values(catalogue.inventory.capabilities).map(({ calls }) => calls),
  ) as Calls,
}

// What a module built with 1.7.0 would lose, a line for each cap that's lower or gone and each
// call or arg key that is.
function lost(now: Today): string[] {
  const caps = (name: 'limits' | 'moduleLimits') =>
    Object.entries(old[name]).flatMap(([key, was]) => {
      const cap = now[name][key]
      const most = typeof cap === 'object' ? cap.max : cap
      return most !== undefined && most >= was ? [] : [`${name}.${key} was ${was}, now ${most}`]
    })
  const calls = Object.entries(old.calls).flatMap(([name, keys]) => {
    const takes = now.calls[name]
    if (takes === undefined) return [`${name} is gone`]
    return keys.filter(key => !takes.includes(key)).map(key => `${name} no longer takes ${key}`)
  })
  return [...caps('limits'), ...caps('moduleLimits'), ...calls]
}

test('nothingDropsBelowSDK170', () => {
  assert.equal(Object.keys(old.limits).length, 10)
  assert.equal(Object.keys(old.moduleLimits).length, 8)
  assert.equal(Object.keys(old.calls).length, 8)
  assert.deepEqual(lost(today), [])
})

// The comparison says so when something does drop, so an empty list above means what it says.
test('aDropIsNamed', () => {
  const { 'usage.get': _, ...calls } = today.calls
  const lower: Today = {
    limits: { ...today.limits, notifyBody: 299, storageKey: { max: 63 } },
    moduleLimits: { ...today.moduleLimits, depth: 23 },
    calls: { ...calls, notify: ['title'] },
  }
  assert.deepEqual(lost(lower), [
    'limits.storageKey was 64, now 63',
    'limits.notifyBody was 300, now 299',
    'moduleLimits.depth was 24, now 23',
    'notify no longer takes body',
    'usage.get is gone',
  ])
})

// What 1.7.0's client sends for each call: the least its types ask for, and every key it has, each
// at the cap it holds. A call that has only one way to be made has one of them.
const { limits } = old
const long = (cap: string) => 'a'.repeat(limits[cap] ?? 0)
const card = { label: long('discussLabel'), text: long('discussText') }
const sent: Readonly<Record<string, readonly { readonly [key: string]: Json }[]>> = {
  'storage.get': [{ key: long('storageKey') }],
  'storage.set': [{ key: long('storageKey'), value: null }],
  notify: [{ title: 'Hi' }, { title: long('notifyTitle'), body: long('notifyBody') }],
  'sessions.list': [{}],
  'usage.get': [{}],
  'serviceStatus.get': [{}],
  'llm.job': [
    { prompt: 'Sum it up.' },
    { prompt: long('jobPrompt'), input: long('jobInput'), json: true },
  ],
  'discuss.request': [
    { title: 'Plan it' },
    {
      title: long('discussTitle'),
      cards: Array.from({ length: limits.discussCards ?? 0 }, () => card),
    },
  ],
}

test('theCallsTriedAreEveryOneItMakesWithEveryKey', () => {
  const keys = Object.entries(sent).map(([name, tries]) => [
    name,
    Object.keys(tries.at(-1) ?? {}).sort(),
  ])
  assert.deepEqual(Object.fromEntries(keys), old.calls)
})

test.each(Object.entries(sent))('%s is still taken as 1.7.0 sends it', (name, tries) => {
  for (const args of tries) {
    const parsed = parseCall(name, args)
    assert.ok(typeof parsed === 'object', `${name} ${Object.keys(args).join(', ')}: ${parsed}`)
  }
})

const fixtures = join(
  import.meta.dirname,
  '../../../Packages/Bifrost/Tests/HeimdallTests/Fixtures/OldClients',
)

// The two compiled modules OldClientTests.swift runs, each sent what a later Bifrost could send it.
// They can't be built again with a client that knows better, so nothing here may throw, draw or
// make a call. The signals go straight to the module's own hook, as runModule only sends what the
// Bifrost it plays would.
describe('aCompiledModuleHearsALaterBifrostsSignals', () => {
  const later: [string, Json][] = [
    ['closing', null],
    ['slackPosted', { channel: 'C0123ABCD' }],
    ['__proto__', { slack: [] }],
    ['update', { slack: ['C0123ABCD'], users: ['U0123ABCD'] }],
    ['update', { slack: [], github: ['a/b'] }],
    ['update', { github: ['a/b'] }],
    ['update', { slack: [], chosen: 'later' }],
    ['update', null],
    ['focus', 'later'],
    ['focus', { panel: 'main' }],
    ['panels', { open: ['main'] }],
    ['refresh', { why: 'later' }],
  ]
  test.each(['v1.7.0', 'eb0222a9'])('%s', async version => {
    const read = (name: string) => readFileSync(join(fixtures, version, 'built', name), 'utf8')
    const send = `for (const [name, value] of ${JSON.stringify(later)}) {
      globalThis.__bifrostOnSignal(name, value)
    }
    console.log('sent')`
    const run = runModule(`${read('module.js')}\n;setTimeout(() => {${send}}, 600_000)`, {
      manifest: JSON.parse(read('bifrost-module.json')),
      answer: sampleAnswers(JSON.parse(read('sample-data.json'))),
    })
    await run.settle()
    assert.match(run.logs.at(-1) ?? '', /"step":"done"/)
    const before = [run.logs.length, run.batches.length, run.calls.length]
    const shown = run.tree()
    await run.advance(600_000)
    assert.equal(run.logs.at(-1), 'sent')
    assert.deepEqual([run.logs.length - 1, run.batches.length, run.calls.length], before)
    assert.deepEqual([run.tree(), run.errors], [shown, []])
  })
})

// The Slack client is from before Bifrost had a code for a channel that's gone or isn't public any
// more. It can't know that one, so it hears it as it hears any refusal: its own error, with the
// code and Bifrost's words, and it goes on to its next call.
test('aCompiledModuleTakesACodeFromAfterItWasBuilt', async () => {
  const read = (name: string) => readFileSync(join(fixtures, 'eb0222a9', 'built', name), 'utf8')
  const sample = sampleAnswers(JSON.parse(read('sample-data.json')))
  const run = runModule(read('module.js'), {
    manifest: JSON.parse(read('bifrost-module.json')),
    answer(name, args) {
      if (name === 'slack.history' && (args as { limit?: number }).limit === 2) {
        const code = 'channel-not-readable'
        throw Object.assign(new Error(refusalTexts[code]), { code })
      }
      return sample(name, args)
    },
  })
  await run.settle()
  const said = run.logs.map(line => JSON.parse(line.replace('old-client ', '')))
  assert.deepEqual(
    said.find(({ step }) => step === 'history-explicit'),
    {
      step: 'history-explicit',
      ok: false,
      code: 'channel-not-readable',
      callError: true,
      name: 'BifrostCallError',
      message: "Bifrost can't read this channel, as it's gone or Slack doesn't say it's public.",
    },
  )
  assert.equal(said.at(-1).step, 'done')
  assert.deepEqual(run.errors, [])
})
