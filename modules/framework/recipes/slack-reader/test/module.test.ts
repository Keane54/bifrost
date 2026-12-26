import { openModule, refuse } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

const page = {
  messages: [
    {
      ts: '1782123300.000200',
      user: null,
      text: 'Hello',
      threadTs: null,
      replies: 0,
      edited: false,
    },
  ],
  fetchedAt: null,
  pending: false,
}

test("shows the first channel's messages", async () => {
  const run = await openModule()
  expect(run.find('Select').props.value).toBe('C0GENERAL1')
  expect(run.find('Card', 'Release bot').children).toHaveLength(3)
  run.find('Text', 'The new build is out. Notes are at the usual place.')
  run.find('Text', 'the failing check & the slow one?')
  expect(run.refusals).toEqual([])
})

test('asks Slack for ten messages', async () => {
  const run = await openModule()
  expect(run.calls).toContainEqual({
    name: 'slack.history',
    args: { channel: 'C0GENERAL1', limit: 10 },
  })
})

test('opens on the channel picked last time', async () => {
  const first = await openModule()
  first.press(first.find('Select'), 'onChange', 'C0RELEASE1')
  await first.settle()
  first.find('EmptyState', 'No messages in this channel yet')

  const second = await openModule({ after: first })
  expect(second.find('Select').props.value).toBe('C0RELEASE1')
  expect(second.calls.filter(({ name }) => name === 'slack.history')).toHaveLength(1)
})

test('waits while Slack is still being read', async () => {
  let pending = true
  const run = await openModule({
    answers: { 'slack.history': () => (pending ? { ...page, messages: [], pending } : page) },
  })
  run.find('Loading', 'Waiting for Slack')

  pending = false
  run.signal('update', { slack: ['C0GENERAL1'] })
  await run.settle()
  run.find('Text', 'Hello')
})

test('shows the messages it has while Slack is still being read', async () => {
  const run = await openModule({ answers: { 'slack.history': () => ({ ...page, pending: true }) } })
  run.find('Text', 'Hello')
  run.find('Loading', 'Waiting for Slack')
})

test('says when no channel is chosen', async () => {
  const run = await openModule({ answers: { 'slack.channels': () => [] } })
  run.find('EmptyState', 'No channels chosen')
})

test("says when it can't list the channels", async () => {
  const run = await openModule({ answers: { 'slack.channels': () => refuse('call-failed') } })
  run.find('ErrorLine', "Couldn't list your channels.")
})

test("says when Slack isn't connected", async () => {
  const run = await openModule({
    answers: { 'slack.channels': () => refuse('slack-not-connected') },
  })
  run.find('EmptyState', "Slack isn't connected")
})

test("says when it isn't allowed to read Slack", async () => {
  const run = await openModule({ denied: ['slack-read'] })
  run.find('EmptyState', "isn't allowed to read Slack")
})

test('tries again after a failed read', async () => {
  let failing = true
  const run = await openModule({
    answers: { 'slack.history': () => (failing ? refuse('call-failed') : page) },
  })
  run.find('ErrorLine', "Couldn't read this channel.")

  failing = false
  run.press(run.find('Button', 'Try again'))
  await run.settle()
  run.find('Text', 'Hello')
  expect(() => run.find('ErrorLine')).toThrow()
})

// Asking again would only be refused again, and the select above still offers the others.
test.each([
  ['channel-not-readable', 'This channel is no longer accessible.'],
  ['channel-not-chosen', "You haven't chosen this channel for this module."],
] as const)('offers no retry after %s', async (code, text) => {
  const run = await openModule({ answers: { 'slack.history': () => refuse(code) } })
  run.find('ErrorLine', text)
  run.find('Select')
  expect(() => run.find('Button', 'Try again')).toThrow()
})

test('keeps the messages it has when a later read fails', async () => {
  let failing = false
  const run = await openModule({
    answers: { 'slack.history': () => (failing ? refuse('call-failed') : page) },
  })
  failing = true
  run.signal('refresh', null)
  await run.settle()
  run.find('ErrorLine', "Couldn't read this channel.")
  run.find('Text', 'Hello')
})
