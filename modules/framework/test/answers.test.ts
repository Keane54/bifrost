// The harness holds an answer to what Bifrost could give, as a test that makes up a field, a shape
// or a state proves nothing about the module. A wrong one stops the run, and the test hears which
// call it was for and what's wrong with it. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/answers.test.ts, from modules/.
import assert from 'node:assert/strict'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import type { Json } from '../src/client/calls.ts'
import { openValues } from '../src/testing/check-answer.ts'
import type { Answer, RunOptions } from '../src/testing/index.ts'
import { inventoryAt, runModule, sampleAnswers } from '../src/testing/index.ts'

const permissions = ['read-sessions', 'read-usage', 'read-service-status', 'llm-jobs', 'slack-read']
const manifest = {
  panels: [{ id: 'main' }],
  permissions: ['notify', 'discuss', ...permissions].map(id => ({ id, reason: 'To try it.' })),
}

const session = { name: 'Fix the build', state: 'idle', folder: '/tmp/site', branch: null }
const window = { usedPercent: 40, resetsAt: null }
const usage = { source: 'account', updatedAt: 1765101600000, fiveHour: window, sevenDay: null }
const incident = { name: 'Slow', impact: 'minor', status: 'Looking', startedAt: null }
const service = {
  id: 'claude',
  name: 'Claude',
  level: 'none',
  since: null,
  checkedAt: 1765101600000,
  incidents: [incident],
}
const message = {
  ts: '1765101600.000100',
  user: 'U0123ABCD',
  text: 'Hello',
  threadTs: null,
  replies: 0,
  edited: false,
}
const page = { fetchedAt: 1765101600000, messages: [message], pending: false }
const user = { id: 'U0123ABCD', name: 'user-a' }
const channel = { id: 'C0123ABCD', name: 'team-chat' }

// Args each call takes, for the ones that need some.
const args: Record<string, Record<string, Json>> = {
  'storage.get': { key: 'note' },
  'storage.set': { key: 'note', value: 'Hi' },
  notify: { title: 'Hello' },
  'discuss.request': { title: 'Ask' },
  'llm.job': { prompt: 'Say hi' },
  'slack.history': { channel: channel.id },
  'slack.thread': { channel: channel.id, ts: message.ts },
  'slack.user': { id: user.id },
}

// A module that makes the one call and logs what comes back, and the run once it's quiet.
async function ask(
  name: string,
  answer: Answer,
  options: Partial<RunOptions> = {},
  given = args[name],
) {
  const code = `__bifrostCall(${JSON.stringify(name)}, ${JSON.stringify(given ?? {})}).then(
    value => console.log(JSON.stringify(value)),
    error => console.log(error.code),
  )`
  const run = runModule(code, { manifest, answer, ...options })
  await run.settle()
  return run
}

const start = (name: string) => `The test's answer to ${name} isn't one Bifrost could give: `

test('anAnswerBifrostCouldNeverGiveStopsTheRun', async () => {
  const cases: [string, unknown, string][] = [
    // The finding's own example: two made-up fields, which rendered as if they were real.
    [
      'sessions.list',
      [{ title: 'made up', status: 'busy' }],
      "[0].title isn't a field. The fields are name, state, folder and branch.",
    ],
    ['sessions.list', [session, { ...session, name: 3 }], "[1].name can't be 3."],
    ['sessions.list', [{ name: 'A', state: 'idle', folder: '/' }], '[0].branch is missing.'],
    [
      'sessions.list',
      { sessions: [session] },
      'it has to be a list, not {"sessions":[{"name":"Fix the build","state":"idl….',
    ],
    ['sessions.list', null, 'it has to be a list, not null.'],
    ['sessions.list', ['A'], '[0] has to be an object, not "A".'],
    [
      'usage.get',
      { ...usage, fiveHour: { ...window, usedPercent: 140 } },
      "fiveHour.usedPercent can't be 140.",
    ],
    [
      'usage.get',
      { ...usage, sevenDay: { percent: 4 } },
      "sevenDay.percent isn't a field. The fields are usedPercent and resetsAt.",
    ],
    ['usage.get', { ...usage, updatedAt: '2026-01-01' }, 'updatedAt can\'t be "2026-01-01".'],
    ['serviceStatus.get', [{ ...service, level: 'down' }], '[0].level can\'t be "down".'],
    [
      'serviceStatus.get',
      [{ ...service, incidents: [{ ...incident, id: 1 }] }],
      "[0].incidents[0].id isn't a field. The fields are name, impact, status and startedAt.",
    ],
    ['slack.channels', [channel, channel], 'it has too many items, or two that are the same.'],
    ['slack.channels', [{ ...channel, id: 'general' }], '[0].id can\'t be "general".'],
    [
      'slack.history',
      [message],
      'it has to be an object, not [{"ts":"1765101600.000100","user":"U0123ABCD","te….',
    ],
    [
      'slack.history',
      { ...page, cursor: null },
      "cursor isn't a field. The fields are fetchedAt, messages and pending.",
    ],
    [
      'slack.history',
      { ...page, messages: [{ ...message, author: 'A' }] },
      "messages[0].author isn't a field. The fields are ts, user, text, threadTs, replies and " +
        'edited.',
    ],
    ['slack.thread', { messages: [message], pending: false }, 'fetchedAt is missing.'],
    ['slack.thread', { ...page, fetchedAt: '2026' }, 'fetchedAt can\'t be "2026".'],
    ['slack.thread', { ...page, pending: null }, "pending can't be null."],
    [
      'slack.user',
      { ...user, email: 'a@example.com' },
      "email isn't a field. The fields are id and name.",
    ],
    ['slack.user', { id: 'someone', name: 'A' }, 'id can\'t be "someone".'],
    ['llm.job', 'Hi', 'it has to be an object, not "Hi".'],
    ['llm.job', { answer: 'Hi' }, "answer isn't a field. The only field is text."],
    ['llm.job', { json: [1] }, "json isn't a field. The only field is text."],
  ]
  for (const [name, value, why] of cases) {
    await assert.rejects(
      ask(name, () => value as Json),
      { message: `${start(name)}${why}` },
      name,
    )
  }
  await assert.rejects(
    ask('llm.job', () => ({ text: '[1]' }), {}, { prompt: 'A', json: true }),
    {
      message: `${start('llm.job')}text isn't a field. The only field is json.`,
    },
  )
})

// Nothing after the wrong answer can pass for a real result, and the module never hears it.
test('aRunWithAWrongAnswerThrowsFromThenOn', async () => {
  const run = runModule(
    "__bifrostCall('sessions.list').finally(() => console.log('heard')); setTimeout(() => {}, 5)",
    { manifest, answer: () => [{ title: 'made up' }] },
  )
  const wrong = /answer to sessions\.list .* \[0\]\.title/
  await assert.rejects(run.settle(), wrong)
  await assert.rejects(run.settle(), wrong)
  assert.throws(() => run.tree(), wrong)
  assert.throws(() => run.find('Text'), wrong)
  assert.throws(() => run.signal('refresh', null), wrong)
  assert.deepEqual(run.logs, [])
})

test('everyAnswerBifrostCouldGiveGoesThrough', async () => {
  const cases: [string, unknown, unknown?][] = [
    ['sessions.list', []],
    ['sessions.list', [session, { ...session, branch: 'main' }]],
    ['usage.get', null],
    ['usage.get', usage],
    ['serviceStatus.get', [service]],
    ['slack.channels', [channel]],
    ['slack.history', page],
    ['slack.history', { fetchedAt: null, messages: [], pending: true }],
    ['slack.thread', page],
    ['slack.user', null],
    ['slack.user', user],
    ['llm.job', { text: '' }],
    ['storage.get', { anything: [1, 'two', null] }],
    // These say nothing back, so whatever the answer gives, the module gets null as in Bifrost.
    ['storage.set', undefined, null],
    ['notify', 'sent', null],
    ['discuss.request', [], null],
    // A name or a text comes cleaned and cut, as Bifrost's do.
    ['slack.user', { ...user, name: ` user\u{200B}-a ` }, user],
    [
      'slack.history',
      { ...page, messages: [{ ...message, text: 'a'.repeat(5_000) }] },
      { ...page, messages: [{ ...message, text: `${'a'.repeat(3_999)}\u{2026}` }] },
    ],
  ]
  for (const [name, value, heard = value] of cases) {
    const run = await ask(name, () => value as Json)
    assert.deepEqual(run.logs, [JSON.stringify(heard)], name)
  }
  const json = await ask('llm.job', () => ({ json: null }), {}, { prompt: 'A', json: true })
  assert.deepEqual(json.logs, ['{"json":null}'])
})

// Two of Bifrost's lists can gain a value later, so a module should cope with one it doesn't know.
// A test says which it means, or a made-up state would pass for a real one.
test('aLaterValueIsOnlyGivenOnPurpose', async () => {
  const paused = () => [{ ...session, state: 'paused' }]
  await assert.rejects(ask('sessions.list', paused), {
    message:
      `${start('sessions.list')}[0].state can't be "paused". The values are working, needs-you, ` +
      'error, idle and parked. To try one a later Bifrost may add, name it in laterValues.',
  })
  const usageOf = () => ({ ...usage, source: 'team' })
  await assert.rejects(
    ask('usage.get', usageOf),
    /source can't be "team"\. The values are account /,
  )
  const run = await ask('sessions.list', paused, { laterValues: ['paused'] })
  assert.deepEqual(run.logs, [JSON.stringify(paused())])
  assert.equal((await ask('usage.get', usageOf, { laterValues: ['team'] })).logs.length, 1)
  // Only an open list takes one, and only what the list could hold.
  await assert.rejects(
    ask('serviceStatus.get', () => [{ ...service, level: 'down' }], { laterValues: ['down'] }),
    /level can't be "down"/,
  )
  // Sample data has the same made-up states in it, so it's held to the same.
  const sample = () => sampleAnswers({ version: 1, calls: { 'sessions.list': paused() } })
  await assert.rejects(ask('sessions.list', sample()), /state can't be "paused"/)
  assert.equal((await ask('sessions.list', sample(), { laterValues: ['paused'] })).logs.length, 1)
})

test('aRefusalHasACodeBifrostGives', async () => {
  const refuse = (code: string) => () => {
    throw { code, message: 'No.' }
  }
  await assert.rejects(ask('sessions.list', refuse('rate-limited')), {
    message:
      'The test\'s answer to sessions.list refused it with "rate-limited", which isn\'t a code ' +
      'Bifrost gives. refusalTexts has the ones it does. To try one a later Bifrost may add, ' +
      'name it in laterValues.',
  })
  assert.deepEqual((await ask('sessions.list', refuse('too-fast'))).logs, ['too-fast'])
  const later = await ask('sessions.list', refuse('asleep'), { laterValues: ['asleep'] })
  assert.deepEqual(later.logs, ['asleep'])
  // One that throws anything else is still Bifrost failing to finish the call.
  const failed = await ask('sessions.list', () => {
    throw new Error('Broken')
  })
  assert.deepEqual(failed.logs, ['call-failed'])
})

// The answer is read as the played Bifrost's own, and a call only that Bifrost knows has no reader.
test('anOlderOrLaterBifrostsAnswersAreHeldToWhatsKnown', async () => {
  const inventory = inventoryAt({ 'bifrost-data': 1 })
  const older = {
    inventory,
    manifest: { ...manifest, permissions: [{ id: 'read-sessions', reason: 'A' }] },
  }
  assert.equal((await ask('sessions.list', () => [session], older)).logs.length, 1)
  await assert.rejects(
    ask('sessions.list', () => [{}], older),
    /\[0\]\.name is missing/,
  )
  const later = {
    schema: 1,
    capabilities: { later: { revision: 1, calls: { 'later.list': [] } } },
  }
  const run = await ask('later.list', () => ['anything'], {
    inventory: later,
    manifest: { panels: manifest.panels },
  })
  assert.deepEqual(run.logs, ['["anything"]'])
})

// The values are written out in the harness, as only their types are generated, so this holds them
// to the specs, and finds an open list that's new to an answer.
test('theOpenListsAreTheSpecs', () => {
  const { specs } = loadSpecs(join(import.meta.dirname, '..', '..', 'protocol'))
  const open = specs.flatMap(spec => spec.openEnums.map(name => spec.enums[name]))
  const written = Object.values(openValues).map(([, values]) => values)
  assert.deepEqual(new Set(written.map(String)), new Set(open.map(String)))
})
