import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { bundle } from '@bifrost-modules/module-framework/build'
import {
  type Answer,
  type RunOptions,
  refusalTexts,
  runModule,
  sampleAnswers,
} from '@bifrost-modules/module-framework/testing'
import { beforeAll, expect, test } from 'vitest'

const root = join(import.meta.dirname, '..')
const read = (file: string) => JSON.parse(readFileSync(join(root, file), 'utf8'))
const manifest = read('bifrost-module.json')
const sample = read('sample-data.json')

let code: string
beforeAll(async () => {
  code = await bundle({ root })
})

const open = async (options: Partial<RunOptions> = {}) => {
  const run = runModule(code, { manifest, answer: sampleAnswers(sample), ...options })
  await run.settle()
  expect(run.errors).toEqual([])
  return run
}

const refuse = (code: keyof typeof refusalTexts): never => {
  throw { code, message: refusalTexts[code] }
}

// The sample's answers, with some of the calls answered another way.
const answering = (others: Record<string, Answer>): Answer => {
  const answer = sampleAnswers(sample)
  return (name, args, context) => (others[name] ?? answer)(name, args, context)
}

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
  const run = await open()
  expect(run.find('Select').props.value).toBe('C0GENERAL1')
  expect(run.find('Card', 'Release bot').children).toHaveLength(3)
  run.find('Text', 'The new build is out. Notes are at the usual place.')
  run.find('Text', 'the failing check & the slow one?')
  expect(run.refusals).toEqual([])
})

test('asks Slack for ten messages', async () => {
  const run = await open()
  expect(run.calls).toContainEqual({
    name: 'slack.history',
    args: { channel: 'C0GENERAL1', limit: 10 },
  })
})

test('opens on the channel picked last time', async () => {
  const answer = sampleAnswers(sample)
  const first = await open({ answer })
  first.press(first.find('Select'), 'onChange', 'C0RELEASE1')
  await first.settle()
  first.find('EmptyState', 'No messages in this channel yet')

  const second = await open({ answer })
  expect(second.find('Select').props.value).toBe('C0RELEASE1')
  expect(second.calls.filter(({ name }) => name === 'slack.history')).toHaveLength(1)
})

test('waits while Slack is still being read', async () => {
  let pending = true
  const run = await open({
    answer: answering({
      'slack.history': () => (pending ? { ...page, messages: [], pending } : page),
    }),
  })
  run.find('Loading', 'Waiting for Slack')

  pending = false
  run.signal('update', { slack: ['C0GENERAL1'] })
  await run.settle()
  run.find('Text', 'Hello')
})

test('says when no channel is chosen', async () => {
  const run = await open({ answer: answering({ 'slack.channels': () => [] }) })
  run.find('EmptyState', 'No channels chosen')
})

test("says when it can't list the channels", async () => {
  const run = await open({ answer: answering({ 'slack.channels': () => refuse('call-failed') }) })
  run.find('ErrorLine', "Couldn't list your channels.")
})

test("says when Slack isn't connected", async () => {
  const run = await open({
    answer: answering({ 'slack.channels': () => refuse('slack-not-connected') }),
  })
  run.find('EmptyState', "Slack isn't connected")
})

test("says when it isn't allowed to read Slack", async () => {
  const run = await open({ denied: ['slack-read'] })
  run.find('EmptyState', "isn't allowed to read Slack")
})

test('tries again after a failed read', async () => {
  let failing = true
  const run = await open({
    answer: answering({
      'slack.history': () => (failing ? refuse('call-failed') : page),
    }),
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
  const run = await open({ answer: answering({ 'slack.history': () => refuse(code) }) })
  run.find('ErrorLine', text)
  run.find('Select')
  expect(() => run.find('Button', 'Try again')).toThrow()
})

test('keeps the messages it has when a later read fails', async () => {
  let failing = false
  const run = await open({
    answer: answering({
      'slack.history': () => (failing ? refuse('call-failed') : page),
    }),
  })
  failing = true
  run.signal('refresh', null)
  await run.settle()
  run.find('ErrorLine', "Couldn't read this channel.")
  run.find('Text', 'Hello')
})
