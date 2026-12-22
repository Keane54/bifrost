// An answer field that came after a call did, on the Bifrosts either side of it. No real answer has
// one yet, so the readers here are the ones the generator writes once a session has pinned, a Slack
// message pins and a channel topic (later-readers.ts). What each reader makes of a revision is
// protocol/test/later-fields.test.ts's to prove, and here it's that sampleAnswers and runModule
// hand each one the revision of the Bifrost a run plays. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-fields.test.ts, from modules/.
import assert from 'node:assert/strict'

import { test, vi } from 'vitest'

import { catalogue } from '../src/client/generated/catalogue.ts'
import type { RunOptions } from '../src/testing/index.ts'
import { inventoryAt, runModule, sampleAnswers } from '../src/testing/index.ts'

const { laterReader, since } = await vi.hoisted(() => import('./later-readers.ts'))

vi.mock('../src/testing/generated/bifrost-data.ts', () => laterReader('bifrost-data'))
vi.mock('../src/testing/generated/slack.ts', () => laterReader('slack'))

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

// A Bifrost with these two at the revisions given, which have the fields from since on.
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

const newest = bifrost(since.data, since.slack)
const older = bifrost(since.data - 1, since.slack - 1)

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
  assert.deepEqual(await seen(newer, newest), withLater(true, 3))
  assert.deepEqual(await seen(newer, older), without)
  // Each capability goes by its own revision.
  assert.deepEqual(await seen(newer, bifrost(since.data - 1, since.slack)), {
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
  assert.equal(await first(newest), true)
  assert.equal(await first(bifrost(since.data, since.slack - 1)), false)
  assert.equal(await first(newest), true)
})

// A file written before the field came still loads, and the module sees the spec's value for it.
test('aSampleWithoutALaterFieldStillLoads', async () => {
  assert.deepEqual(await seen(sample(), newest), withLater(false, 0))
  assert.deepEqual(await seen(sample(), older), without)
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
  assert.deepEqual(await first(newest), [{ id: channel, name: 'general', topic: '' }])
  assert.deepEqual(await first(bifrost(since.data, since.slack - 1)), [
    { id: channel, name: 'general' },
  ])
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
  assert.deepEqual(await seen(newer, { schema: 2 }), without)
  const answer = sampleAnswers(newer)
  assert.deepEqual(await answer('sessions.list', {}), [{ ...session, pinned: true }])
})
