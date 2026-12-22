// An answer field that came after a call did, on the Bifrosts either side of it. No real answer has
// one yet, and the generator doesn't write the readers for one yet either, so these stand in for
// them, in the shape the design gives: a reader takes the revision of its capability that the run
// plays, or none for the newest, leaves out a field that revision hadn't got, and gives the spec's
// own sample value for one the file leaves out. What's under test is that sampleAnswers and
// runModule hand each reader the right revision. Once the generated readers take one, the fixture
// protocol's can go in here instead. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-fields.test.ts, from modules/.
import assert from 'node:assert/strict'

import { test, vi } from 'vitest'

import { catalogue } from '../src/client/generated/catalogue.ts'
import type { RunOptions } from '../src/testing/index.ts'
import { inventoryAt, runModule, sampleAnswers } from '../src/testing/index.ts'

// The field each made-up reader adds to every object it reads, the revision that brought it, and
// the value the spec would give for a file that leaves it out.
const later = vi.hoisted(() => {
  type Fields = Record<string, unknown>
  type Read = { readonly value: unknown } | null
  type Check = (key: string, value: unknown) => Read
  // Goes over each object an answer holds, however the call nests them.
  const each = (
    value: unknown,
    isOne: (value: Fields) => boolean,
    change: (one: Fields) => Fields,
  ) => {
    const walk = (at: unknown): unknown => {
      if (Array.isArray(at)) return at.map(walk)
      if (typeof at !== 'object' || at === null) return at
      const fields = at as Fields
      if (isOne(fields)) return change(fields)
      return Object.fromEntries(Object.entries(fields).map(([key, item]) => [key, walk(item)]))
    }
    return walk(value)
  }
  const reader =
    (check: Check, name: string, since: number, sample: unknown, beside: string) =>
    (key: string, value: unknown, revision = since): Read => {
      const isOne = (fields: Fields) => Object.hasOwn(fields, beside)
      const given: unknown[] = []
      const plain = each(value, isOne, ({ [name]: own = sample, ...rest }) => {
        given.push(own)
        return rest
      })
      const read = check(key, plain)
      if (read === null || given.some(own => typeof own !== typeof sample)) return null
      if (revision < since) return read
      return { value: each(read.value, isOne, one => ({ ...one, [name]: given.shift() })) }
    }
  return { reader }
})

// Session has pinned from bifrost-data 2.
vi.mock('../src/testing/generated/bifrost-data.ts', async importOriginal => {
  const real = await importOriginal<typeof import('../src/testing/generated/bifrost-data.ts')>()
  const read = later.reader(real.checkBifrostDataSample, 'pinned', 2, false, 'folder')
  return {
    ...real,
    checkBifrostDataSample: read,
    bifrostDataSampleAnswers:
      (calls: Record<string, unknown>) => (call: { name: string }, revision?: number) =>
        read(call.name, calls[call.name], revision)?.value,
  }
})

// SlackMessage has pins from slack 2, and SlackChannel has topic.
vi.mock('../src/testing/generated/slack.ts', async importOriginal => {
  const real = await importOriginal<typeof import('../src/testing/generated/slack.ts')>()
  const pins = later.reader(real.checkSlackSample, 'pins', 2, 0, 'replies')
  const topic = later.reader(real.checkSlackSample, 'topic', 2, '', 'name')
  return {
    ...real,
    checkSlackSample: (key: string, value: unknown, revision?: number) =>
      (key === 'slack.channels' ? topic : pins)(key, value, revision),
  }
})

const channel = 'C0123ABCD'
const ts = '1700000000.000001'
const session = { name: 'Notes', state: 'idle', folder: 'notes', branch: null }
const message = { ts, user: null, text: 'Hello', threadTs: null, replies: 0, edited: false }

const sample = (extra: { session?: object; message?: object } = {}) => ({
  version: 1,
  calls: {
    'sessions.list': [{ ...session, ...extra.session }],
    'slack.channels': [{ id: channel, name: 'general' }],
    'slack.history': { [channel]: [{ ...message, ...extra.message }] },
    'slack.thread': { [`${channel}/${ts}`]: [{ ...message, ...extra.message }] },
  },
})
const newer = sample({ session: { pinned: true }, message: { pins: 3 } })

const manifest = {
  panels: [{ id: 'main' }],
  permissions: ['read-sessions', 'slack-read'].map(id => ({
    id,
    reason: 'Reads it.',
    optional: true,
  })),
}
const code = `
  for (const [name, args] of [
    ['sessions.list', {}],
    ['slack.history', { channel: '${channel}' }],
    ['slack.thread', { channel: '${channel}', ts: '${ts}' }],
  ]) {
    __bifrostCall(name, args).then(
      value => console.log(name + ' ' + JSON.stringify((value.messages ?? value)[0])),
      error => console.log(name + ' ' + error.code),
    )
  }`

// The fields the module sees of the first session and message, by call, or the refusal's code.
async function seen(data: unknown, inventory?: RunOptions['inventory']) {
  const given = inventory === undefined ? {} : { inventory }
  const run = runModule(code, { manifest, answer: sampleAnswers(data), ...given })
  await run.settle()
  return Object.fromEntries(
    run.logs.map(line => {
      const [name = '', ...rest] = line.split(' ')
      const said = rest.join(' ')
      return [name, said.startsWith('{') ? JSON.parse(said) : said]
    }),
  )
}

// A Bifrost with these two at the revisions given, where slack 2 is past what this SDK has.
function bifrost(data: number, slack: number): NonNullable<RunOptions['inventory']> {
  const { capabilities } = catalogue.inventory
  return {
    schema: 1,
    capabilities: {
      'bifrost-data': { ...capabilities['bifrost-data'], revision: data },
      slack: { ...capabilities.slack, revision: slack },
    },
  }
}

const withLater = (pinned: boolean, pins: number) => ({
  'sessions.list': { ...session, pinned },
  'slack.history': { ...message, pins },
  'slack.thread': { ...message, pins },
})
const without = {
  'sessions.list': session,
  'slack.history': message,
  'slack.thread': message,
}

test('aLaterFieldIsLeftOutOnAnOlderHost', async () => {
  assert.deepEqual(await seen(newer, bifrost(2, 2)), withLater(true, 3))
  assert.deepEqual(await seen(newer, bifrost(1, 1)), without)
  // Each capability goes by its own revision.
  assert.deepEqual(await seen(newer, bifrost(1, 2)), {
    ...withLater(true, 3),
    'sessions.list': session,
  })
})

// The same answers can serve one run after another, each on its own Bifrost.
test('oneSampleServesEachRunsOwnBifrost', async () => {
  const answer = sampleAnswers(newer)
  const first = async (inventory: RunOptions['inventory'] & {}) => {
    const run = runModule(code, { manifest, answer, inventory })
    await run.settle()
    return run.logs.find(line => line.startsWith('slack.history'))?.includes('"pins":3')
  }
  assert.equal(await first(bifrost(2, 2)), true)
  assert.equal(await first(bifrost(2, 1)), false)
  assert.equal(await first(bifrost(2, 2)), true)
})

// A file written before the field came still loads, and the module sees the spec's value for it.
test('aSampleWithoutALaterFieldStillLoads', async () => {
  assert.deepEqual(await seen(sample(), bifrost(2, 2)), withLater(false, 0))
  assert.deepEqual(await seen(sample(), bifrost(1, 1)), without)
  assert.throws(() => sampleAnswers(sample({ session: { pinned: 'yes' } })), {
    message: /sessions\.list/,
  })
})

// The chosen channels are picked out of the file's, and each keeps all that Bifrost gives of one.
test('aLaterFieldOfAChannelIsKept', async () => {
  const answer = sampleAnswers(sample())
  const first = async (inventory: RunOptions['inventory'] & {}) => {
    const list = `__bifrostCall('slack.channels', {}).then(all => console.log(JSON.stringify(all)))`
    const run = runModule(list, { manifest, answer, inventory })
    await run.settle()
    return JSON.parse(run.logs[0] ?? 'null')
  }
  assert.deepEqual(await first(bifrost(2, 2)), [{ id: channel, name: 'general', topic: '' }])
  assert.deepEqual(await first(bifrost(2, 1)), [{ id: channel, name: 'general' }])
})

// A file with answers for calls the played Bifrost hasn't got loads there, and those calls are
// unknown-call as they'd be in Bifrost.
test('aNewerSampleLoadsOnAnOlderHost', async () => {
  assert.deepEqual(await seen(newer, inventoryAt({ 'bifrost-data': 1 })), {
    'sessions.list': session,
    'slack.history': 'unknown-call',
    'slack.thread': 'unknown-call',
  })
})

// A Bifrost with no inventory to go by has the baseline's revisions, as the module's client
// assumes, and an answer called outside a run gives everything the file has.
test('withNoInventoryTheFieldsAreTheBaselines', async () => {
  assert.deepEqual(await seen(newer, { schema: 2 }), {
    ...without,
    ...{ 'sessions.list': { ...session, pinned: true } },
  })
  const answer = sampleAnswers(newer)
  assert.deepEqual(await answer('sessions.list', {}), [{ ...session, pinned: true }])
})
