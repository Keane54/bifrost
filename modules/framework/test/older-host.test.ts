// A run on the Bifrost the test names keeps that Bifrost's limits as well as its calls, so a module
// that sends more than an older one takes hears about it here first. Every limit a call's args are
// held to is tried one below the value this SDK has, which no real host goes below yet, so the
// inventories are made by hand. later-fields.test.ts has the answers' side. Vitest runs this file
// as it is: pnpm exec vitest run framework/test/older-host.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import { permissionIds } from '../src/build/manifest.ts'
import { baselineLimits, limitCapabilities } from '../src/client/generated/baseline.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { limits } from '../src/client/generated/index.ts'
import type { Answer, Json, Op, RunOptions } from '../src/testing/index.ts'
import { BatchChecker, runModule, sampleAnswers } from '../src/testing/index.ts'
import { plainAnswer } from './plain-answer.ts'

type Limit = keyof typeof limitCapabilities

const channel = 'C0123ABCD'
const manifest = {
  panels: [{ id: 'main' }],
  permissions: permissionIds.map(id => ({ id, reason: 'Needs it.' })),
}

// This SDK's own Bifrost, with one of its limits changed.
function inventoryWith(name: Limit, value: number): NonNullable<RunOptions['inventory']> {
  const owner = limitCapabilities[name]
  const { capabilities } = catalogue.inventory
  const entry = capabilities[owner]
  return {
    schema: 1,
    capabilities: {
      ...capabilities,
      [owner]: { ...entry, limits: { ...entry.limits, [name]: value } },
    },
  }
}

// What the module hears back from one call: answered, or the refusal's code.
async function heard(
  [name, args]: readonly [string, Json],
  options: Pick<RunOptions, 'inventory' | 'answer'>,
): Promise<string> {
  const code = `
    __bifrostCall(${JSON.stringify(name)}, ${JSON.stringify(args)}).then(
      value => console.log('answered', JSON.stringify(value)),
      error => console.log(error.code),
    )`
  const run = runModule(code, { manifest, answer: plainAnswer, ...options })
  await run.settle()
  return run.logs.at(-1) ?? ''
}

const long = (name: Limit) => 'a'.repeat(limits[name])
const card = { label: 'Notes', text: 'Plan' }

// A call that's exactly at each limit an arg is held to.
const atLimit: Partial<Record<Limit, readonly [string, Json]>> = {
  storageKey: ['storage.get', { key: long('storageKey') }],
  notifyTitle: ['notify', { title: long('notifyTitle') }],
  notifyBody: ['notify', { title: 'Hi', body: long('notifyBody') }],
  jobPrompt: ['llm.job', { prompt: long('jobPrompt') }],
  jobInput: ['llm.job', { prompt: 'Sum it up.', input: long('jobInput') }],
  discussTitle: ['discuss.request', { title: long('discussTitle') }],
  discussCards: [
    'discuss.request',
    { title: 'Plan', cards: Array.from({ length: limits.discussCards }, () => card) },
  ],
  discussLabel: [
    'discuss.request',
    { title: 'Plan', cards: [{ ...card, label: long('discussLabel') }] },
  ],
  discussText: [
    'discuss.request',
    { title: 'Plan', cards: [{ ...card, text: long('discussText') }] },
  ],
  slackHistory: ['slack.history', { channel, limit: limits.slackHistory }],
}

describe('anOlderHostsLimitsApplyInTheHarness', () => {
  // The rest have tests of their own below, apart from the caps on what a module draws, which
  // can't change until the compiler knows the blocks' revisions.
  test('everyLimitOfACallIsTried', () => {
    const others: Limit[] = ['storageBytes', 'slackHistoryDefault']
    const calls = Object.entries(limitCapabilities).filter(([, owner]) => owner !== 'ui')
    assert.deepEqual(
      [...Object.keys(atLimit), ...others].sort(),
      calls.map(([name]) => name).sort(),
    )
  })

  test.each(Object.entries(atLimit) as [Limit, readonly [string, Json]][])(
    '%s',
    async (name, call) => {
      const at = (value: number) => heard(call, { inventory: inventoryWith(name, value) })
      assert.equal(await at(limits[name]), `answered ${JSON.stringify(plainAnswer(...call))}`)
      assert.equal(await at(limits[name] - 1), 'bad-input')
    },
  )

  // The prompt is measured once its hidden characters are out, as Bifrost measures it.
  test('aJobIsMeasuredOnceItsClean', async () => {
    const call = ['llm.job', { prompt: 'a\u200Bb\u200B' }] as const
    assert.equal(
      await heard(call, { inventory: inventoryWith('jobPrompt', 2) }),
      'answered {"text":""}',
    )
    assert.equal(await heard(call, { inventory: inventoryWith('jobPrompt', 1) }), 'bad-input')
  })

  test('storageBytes', async () => {
    const call = ['storage.set', { key: 'note', value: 'abc' }] as const
    // {"note":"abc"} is 14 bytes.
    const at = (value: number) =>
      heard(call, {
        inventory: inventoryWith('storageBytes', value),
        answer: sampleAnswers({ version: 1 }),
      })
    assert.equal(await at(14), 'answered null')
    assert.equal(await at(13), 'storage-full')
  })

  // A read that leaves limit out gets as many as that Bifrost gives, not as many as this SDK's.
  test('slackHistoryDefault', async () => {
    const message = (index: number) => ({
      ts: `1700000000.${String(index).padStart(6, '0')}`,
      user: null,
      text: 'Hello',
      threadTs: null,
      replies: 0,
      edited: false,
    })
    const sample = {
      version: 1,
      calls: {
        'slack.channels': [{ id: channel, name: 'general' }],
        'slack.history': { [channel]: Array.from({ length: 40 }, (_, index) => message(index)) },
      },
    }
    const count = async (args: Json) => {
      const said = await heard(['slack.history', args], {
        inventory: inventoryWith('slackHistoryDefault', 5),
        answer: sampleAnswers(sample),
      })
      return JSON.parse(said.replace('answered ', '')).messages.length
    }
    assert.equal(await count({ channel }), 5)
    assert.equal(await count({ channel, limit: 20 }), 20)
  })

  // A DiscussButton's title and cards are a Discuss request's, so a batch over them is refused, and
  // in Bifrost that pauses the module.
  test.each([
    ['discussTitle', { title: 'Plan' }, 4, 'title is 4 UTF-16 units long, over its cap of 3'],
    ['discussLabel', { title: 'Go', cards: [card] }, 5, 'a label of 1 to 4 UTF-16 units'],
    ['discussText', { title: 'Go', cards: [card] }, 4, 'a text of 1 to 3'],
    ['discussCards', { title: 'Go', cards: [card, card] }, 2, 'takes: up to 1, each'],
  ] as const)('aButtonsCardsTakeItsLimits %s', (name, props, most, line) => {
    const ops = [
      ['create', 1, 'Panel', { id: 'main' }],
      ['create', 2, 'DiscussButton', props],
      ['append', 1, 2],
      ['append', 0, 1],
    ] as Op[]
    const code = `__bifrostSend(${JSON.stringify(ops)})`
    const refusals = (value: number) =>
      runModule(code, { manifest, inventory: inventoryWith(name, value) }).refusals
    assert.deepEqual(refusals(most), [])
    assert.equal(refusals(most - 1).length, 1)
    assert.ok(refusals(most - 1)[0]?.includes(line), refusals(most - 1)[0])
    assert.deepEqual(new BatchChecker(['main']).check(ops), [])
  })

  // A panel, a Text in it and the words in that. The text is 7 units, as Bifrost counts the panel's
  // id too.
  test.each([
    ['nodes', 3, "over Heimdall's cap of 2 nodes"],
    ['depth', 3, "deeper than Heimdall's cap of 2 levels"],
    ['opsPerBatch', 6, "over Heimdall's cap of 5"],
    ['textBudget', 7, "over Heimdall's budget of 6"],
  ] as const)('aTreeTakesItsCaps %s', (name, most, line) => {
    const ops = [
      ['create', 1, 'Panel', { id: 'main' }],
      ['create', 2, 'Text', {}],
      ['text', 3, 'one'],
      ['append', 2, 3],
      ['append', 1, 2],
      ['append', 0, 1],
    ] as Op[]
    const code = `__bifrostSend(${JSON.stringify(ops)})`
    const refusals = (value: number) =>
      runModule(code, { manifest, inventory: inventoryWith(name, value) }).refusals
    assert.deepEqual(refusals(most), [])
    assert.equal(refusals(most - 1).length, 1)
    assert.ok(refusals(most - 1)[0]?.includes(line), refusals(most - 1)[0])
  })

  // An answer of the test's own hears what that Bifrost has, so it can answer as it would.
  test('anAnswerIsToldWhatThatBifrostHas', async () => {
    const seen: unknown[] = []
    const answer: Answer = (_name, _args, context) => {
      const { host } = context ?? {}
      seen.push([host?.limits.notifyBody, host?.revision('notify'), host?.revision('calendar')])
      return null
    }
    const call = ['notify', { title: 'Hi' }] as const
    await heard(call, { answer, inventory: inventoryWith('notifyBody', 200) })
    await heard(call, { answer, inventory: 'none' })
    assert.deepEqual(seen, [
      [200, 1, undefined],
      [baselineLimits.notifyBody, 1, undefined],
    ])
  })
})
