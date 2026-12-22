// Signals that came after the first release, on the Bifrosts either side of them. No real one has
// yet, so the catalogue here has two made up a revision of Slack later: a slackPosted signal, and a
// users key on update. runModule only sends what the Bifrost it plays would, as a test that hears a
// signal no user's Bifrost sends shows nothing. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-signals.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, test, vi } from 'vitest'

import { catalogue } from '../src/client/generated/catalogue.ts'
import type { SignalName } from '../src/client/signals.ts'
import type { Json, RunOptions } from '../src/testing/index.ts'
import { inventoryAt, runModule } from '../src/testing/index.ts'

vi.mock('../src/client/generated/catalogue.ts', async importOriginal => {
  const real = (await importOriginal()) as typeof import('../src/client/generated/catalogue.ts')
  const { capabilities, inventory } = real.catalogue
  const revision = capabilities.slack.revision + 1
  const { update } = capabilities.slack.signals
  const signals = {
    update: { ...update, keys: { ...update.keys, users: revision } },
    slackPosted: { since: revision, keys: { channel: revision } },
  }
  return {
    catalogue: {
      ...real.catalogue,
      capabilities: { ...capabilities, slack: { ...capabilities.slack, revision, signals } },
      inventory: {
        ...inventory,
        capabilities: {
          ...inventory.capabilities,
          slack: { ...inventory.capabilities.slack, revision },
        },
      },
    },
  }
})

const later = catalogue.capabilities.slack.revision
const channel = 'C0123ABCD'
const code = `
  globalThis.__bifrostOnSignal = (name, value) => {
    if (name !== 'panels') console.log(name + ' ' + JSON.stringify(value))
  }`

// What the module hears of one signal, or why runModule wouldn't send it.
async function heard(name: string, value: Json, inventory: RunOptions['inventory']) {
  const run = runModule(code, { manifest: { panels: [{ id: 'main' }] }, inventory })
  await run.settle()
  try {
    run.signal(name as SignalName, value)
  } catch (error) {
    return (error as Error).message
  }
  await run.settle()
  return run.logs.at(-1)
}

describe('runModuleSendsWhatItsBifrostWould', () => {
  const users = { slack: [channel], users: ['U0123ABCD'] }
  const before = later - 1

  test('theOneThatBroughtThemSendsBoth', async () => {
    const at = inventoryAt({ slack: later })
    assert.equal(
      await heard('slackPosted', { channel }, at),
      `slackPosted {"channel":"${channel}"}`,
    )
    assert.equal(await heard('update', users, at), `update ${JSON.stringify(users)}`)
  })

  test('anOlderOneSendsNeither', async () => {
    const at = inventoryAt({ slack: before })
    assert.equal(
      await heard('slackPosted', { channel }, at),
      `This Bifrost never sends "slackPosted". It came in Slack ${later}, and this one has ` +
        `${before}.`,
    )
    assert.equal(
      await heard('update', users, at),
      `This Bifrost never sends users in "update". It came in Slack ${later}, and this one has ` +
        `${before}.`,
    )
    assert.equal(await heard('update', { slack: [channel] }, at), `update {"slack":["${channel}"]}`)
    // A key with nothing in it never reaches a module, as JSON leaves it out.
    const unsaid = { slack: [channel], users: undefined } as unknown as Json
    assert.equal(await heard('update', unsaid, at), `update {"slack":["${channel}"]}`)
  })

  test('oneWithoutSlackSaysSo', async () => {
    assert.equal(
      await heard('slackPosted', { channel }, inventoryAt({ storage: 1 })),
      `This Bifrost never sends "slackPosted". It came in Slack ${later}, and this one has ` +
        'no Slack.',
    )
  })

  // An inventory a test makes often names only what the module calls, and every Bifrost that runs
  // modules sends what was there from the start.
  test('whatWasThereFromTheStartIsAlwaysSent', async () => {
    const at = inventoryAt({ storage: 1 })
    assert.equal(await heard('refresh', null, at), 'refresh null')
    assert.equal(await heard('focus', 'main', at), 'focus "main"')
    assert.equal(await heard('update', { slack: [] }, at), 'update {"slack":[]}')
  })

  test('aNameNoBifrostHasIsRefused', async () => {
    for (const name of ['refreshed', 'constructor', '__proto__']) {
      assert.equal(
        await heard(name, null, inventoryAt({ slack: later })),
        `Bifrost has no signal called "${name}".`,
      )
    }
  })
})
