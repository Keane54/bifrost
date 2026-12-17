// Tests the client library a module author writes against: the typed calls over a stand-in for the
// host's __bifrostCall, the signal dispatcher on __bifrostOnSignal, and the hooks, each run inside
// a small component that the renderer draws. Node runs this file as it is:
// node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { TestContext } from 'node:test'

import React from 'react'

import {
  BifrostCallError,
  bifrost,
  onSignal,
  slackText,
  useModuleJob,
  useRefresh,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} from '../src/client/index.ts'
import type { SlackPage } from '../src/client/index.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { record, settle, waitFor } from './harness.ts'

const h = React.createElement

type Call = (name: string, args: Record<string, unknown>) => Promise<unknown>

const host = globalThis as typeof globalThis & {
  __bifrostCall?: Call
  __bifrostOnSignal?: (name: string, value: unknown) => void
}

// Sends one of Bifrost's signals the way the host does, through the dispatcher onSignal sets.
function signal(name: string, value: unknown) {
  assert.ok(host.__bifrostOnSignal, 'onSignal sets __bifrostOnSignal')
  host.__bifrostOnSignal(name, value)
}

// The error the host rejects a call with, for a refusal of its own or one from Bifrost.
const refusal = (code: string, message: string) => Object.assign(new Error(message), { code })

// Stands in for the host's __bifrostCall. Each call is kept as its name and args, as the module
// passed them, and answered a moment later with what answer gives, or refused when it throws.
function stand(answer: (name: string, args: Record<string, unknown>) => unknown) {
  const calls: [string, Record<string, unknown>][] = []
  host.__bifrostCall = (name, args) => {
    calls.push([name, { ...args }])
    return Promise.resolve().then(() => answer(name, args))
  }
  return calls
}

interface Held {
  readonly name: string
  readonly args: Record<string, unknown>
  answer(value: unknown): void
  refuse(error: unknown): void
}

// Like stand, but each call waits until the test answers or refuses it, in any order.
function hold(): Held[] {
  const calls: Held[] = []
  host.__bifrostCall = (name, args) =>
    new Promise((answer, refuse) => calls.push({ name, args: { ...args }, answer, refuse }))
  return calls
}

// Renders a component that only runs the hook and gives back a getter for what the hook returned
// in its latest render.
function probe<T>(hook: () => T): () => T {
  let latest: { value: T } | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe() {
    latest = { value: hook() }
    return null
  }
  record()
  createRoot().render(h(Probe))
  return () => {
    assert.ok(latest, 'the probe rendered')
    return latest.value
  }
}

test('aCallResolvesWithItsValue', async () => {
  const sessions = [{ branch: null, folder: '/tmp/site', name: 'Fix the build', state: 'idle' }]
  const answers: Record<string, unknown> = {
    'storage.get': 3,
    'storage.set': null,
    notify: null,
    'sessions.list': sessions,
    'usage.get': null,
    'serviceStatus.get': [],
    'llm.job': { text: 'Hi' },
    'discuss.request': null,
    'slack.channels': [{ id: 'C0123ABCD', name: 'team-chat' }],
    'slack.history': { fetchedAt: null, messages: [], pending: true },
    'slack.thread': { fetchedAt: 1765101600000, messages: [], pending: false },
    'slack.user': { id: 'U0123ABCD', name: 'user-a' },
  }
  const calls = stand(name => answers[name])

  assert.equal(await bifrost.storage.get('count'), 3)
  assert.deepEqual(await bifrost.sessions(), sessions)
  assert.deepEqual(await bifrost.job({ prompt: 'Say hi' }), { text: 'Hi' })
  assert.equal(await bifrost.storage.set('count', 4), undefined)
  assert.equal(await bifrost.notify('Hello'), undefined)
  await bifrost.notify('Hello', 'Line one\nLine two')
  assert.equal(await bifrost.usage(), null)
  assert.deepEqual(await bifrost.serviceStatus(), [])
  await bifrost.job({ prompt: 'List three', input: 'a b c', json: true })
  assert.equal(await bifrost.discuss('Tidy up'), undefined)
  await bifrost.discuss('Tidy up', [{ label: 'Notes', text: 'One\tTwo' }])
  assert.deepEqual(await bifrost.slack.channels(), answers['slack.channels'])
  assert.deepEqual(await bifrost.slack.history('C0123ABCD'), answers['slack.history'])
  await bifrost.slack.history('C0123ABCD', { limit: 5 })
  const thread = await bifrost.slack.thread('C0123ABCD', '1765101600.000100')
  assert.deepEqual(thread, answers['slack.thread'])
  assert.deepEqual(await bifrost.slack.user('U0123ABCD'), answers['slack.user'])

  // Each call goes out under its wire name with only the keys Bifrost takes, and a key that was
  // left out isn't sent at all, as Bifrost refuses any key it doesn't know.
  assert.deepEqual(calls, [
    ['storage.get', { key: 'count' }],
    ['sessions.list', {}],
    ['llm.job', { prompt: 'Say hi' }],
    ['storage.set', { key: 'count', value: 4 }],
    ['notify', { title: 'Hello' }],
    ['notify', { title: 'Hello', body: 'Line one\nLine two' }],
    ['usage.get', {}],
    ['serviceStatus.get', {}],
    ['llm.job', { prompt: 'List three', input: 'a b c', json: true }],
    ['discuss.request', { title: 'Tidy up' }],
    ['discuss.request', { title: 'Tidy up', cards: [{ label: 'Notes', text: 'One\tTwo' }] }],
    ['slack.channels', {}],
    ['slack.history', { channel: 'C0123ABCD' }],
    ['slack.history', { channel: 'C0123ABCD', limit: 5 }],
    ['slack.thread', { channel: 'C0123ABCD', ts: '1765101600.000100' }],
    ['slack.user', { id: 'U0123ABCD' }],
  ])
})

test('aRefusalRejectsWithItsCode', async () => {
  const message = "This module doesn't have the permission this call needs."
  stand(() => {
    throw refusal('not-allowed', message)
  })
  await assert.rejects(bifrost.usage(), error => {
    assert.ok(error instanceof BifrostCallError)
    assert.equal(error.code, 'not-allowed')
    assert.equal(error.message, message)
    assert.equal(error.name, 'BifrostCallError')
    return true
  })

  // The host refuses some calls itself, before Bifrost sees them, with codes of its own.
  host.__bifrostCall = () =>
    Promise.reject(refusal('call-too-large', "A call's args can't be over 32 KB as JSON"))
  await assert.rejects(bifrost.job({ prompt: 'Long' }), { code: 'call-too-large' })

  // With no host to take it, a call still rejects rather than throwing, and as call-failed.
  delete host.__bifrostCall
  const lost = bifrost.sessions()
  await assert.rejects(lost, error => {
    assert.ok(error instanceof BifrostCallError)
    assert.equal(error.code, 'call-failed')
    assert.equal(error.message, "Can't send sessions.list. The module host is unavailable.")
    return true
  })
})

test('signalsReachEveryListenerAndUnsubscribeWorks', t => {
  const errors = t.mock.method(console, 'error', () => {})
  const heard: string[] = []
  const hear = (who: string) => (value: unknown) => heard.push(`${who} ${JSON.stringify(value)}`)
  const first = onSignal('refresh', hear('first'))
  const broken = onSignal('refresh', () => {
    throw new Error('Broken listener')
  })
  const second = onSignal('refresh', hear('second'))
  const update = onSignal('update', hear('update'))
  t.after(() =>
    [second, update, broken].forEach(unsubscribe => {
      unsubscribe()
    }),
  )
  assert.equal(typeof host.__bifrostOnSignal, 'function')

  // A listener that throws is reported and doesn't stop the ones after it.
  signal('refresh', null)
  assert.deepEqual(heard, ['first null', 'second null'])
  assert.equal(errors.mock.callCount(), 1)

  // Unsubscribing twice is harmless, and a signal nobody listens for is dropped.
  first()
  first()
  signal('refresh', null)
  signal('update', { channel: 'general' })
  signal('later', null)
  assert.deepEqual(heard, [
    'first null',
    'second null',
    'second null',
    'update {"channel":"general"}',
  ])
})

// Bifrost sends panels with the open panels' ids and focus with the focused panel's id.
test('panelsAndFocusReachTheirListeners', t => {
  const heard: string[] = []
  const panels = onSignal('panels', value => heard.push(`panels ${JSON.stringify(value)}`))
  const focus = onSignal('focus', value => heard.push(`focus ${JSON.stringify(value)}`))
  t.after(() =>
    [panels, focus].forEach(unsubscribe => {
      unsubscribe()
    }),
  )

  signal('panels', ['main', 'detail'])
  signal('focus', 'detail')
  assert.deepEqual(heard, ['panels ["main","detail"]', 'focus "detail"'])
})

// Something else can take __bifrostOnSignal, and the next onSignal puts the dispatcher back with
// every listener it had.
test('onSignalPutsTheDispatcherBackAfterAReplace', t => {
  const heard: string[] = []
  const first = onSignal('refresh', () => heard.push('first'))
  host.__bifrostOnSignal = () => heard.push('replaced')
  const second = onSignal('refresh', () => heard.push('second'))
  t.after(() =>
    [first, second].forEach(unsubscribe => {
      unsubscribe()
    }),
  )

  signal('refresh', null)
  assert.deepEqual(heard, ['first', 'second'])
})

test('useStorageLoadsThenSets', async () => {
  let refuseSets = false
  const calls = stand(name => {
    if (name === 'storage.get') return 3
    if (refuseSets) throw refusal('too-fast', 'Slow down')
    return null
  })
  const counter = probe(() => useStorage<number>('count', 0))

  // The initial value shows while the stored one loads.
  assert.equal(counter()[0], 0)
  assert.deepEqual(counter()[2], { loading: true, error: null })
  await waitFor(() => !counter()[2].loading, 'the load')
  assert.equal(counter()[0], 3)

  await counter()[1](4)
  await waitFor(() => counter()[0] === 4, 'the set')
  assert.deepEqual(calls, [
    ['storage.get', { key: 'count' }],
    ['storage.set', { key: 'count', value: 4 }],
  ])

  // A refused set goes back to the value Bifrost holds and keeps the refusal.
  refuseSets = true
  await counter()[1](5)
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 4)
  assert.equal(counter()[2].error?.code, 'too-fast')
  assert.equal(counter()[2].loading, false)
})

test('useStorageKeepsTheStoredValueWhenASetBeatsTheLoad', async () => {
  const slow = 'Slow down'
  const calls = hold()
  const counter = probe(() => useStorage<number>('count', 0))
  await waitFor(() => calls.length === 1, 'the load')

  // A set made while the load waits shows at once, and the load's answer doesn't replace it.
  void counter()[1](5)
  await waitFor(() => calls.length === 2 && counter()[0] === 5, 'the set')
  calls[0].answer(3)
  await waitFor(() => !counter()[2].loading, 'the load answer')
  assert.equal(counter()[0], 5)
  // The set is refused, so the panel goes back to what the load said Bifrost holds.
  calls[1].refuse(refusal('too-fast', slow))
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 3)

  // The other way round, the refusal comes first and the load then shows what's stored.
  const again = hold()
  const other = probe(() => useStorage<number>('other', 0))
  await waitFor(() => again.length === 1, 'the second load')
  void other()[1](7)
  await waitFor(() => again.length === 2, 'the second set')
  again[1].refuse(refusal('too-fast', slow))
  await waitFor(() => other()[2].error !== null, 'the second refusal')
  again[0].answer(2)
  await waitFor(() => !other()[2].loading, 'the second load answer')
  assert.equal(other()[0], 2)
  assert.equal(other()[2].error?.code, 'too-fast')
})

test('useStorageGoesBackOnlyForTheNewestSet', async () => {
  const slow = () => refusal('too-fast', 'Slow down')
  const calls = hold()
  const counter = probe(() => useStorage<number>('count', 0))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer(1)
  await waitFor(() => !counter()[2].loading, 'the load answer')

  // An older set's refusal comes while a newer set is on its way, so nothing goes back.
  void counter()[1](2)
  void counter()[1](3)
  await waitFor(() => calls.length === 3 && counter()[0] === 3, 'two sets')
  calls[1].refuse(slow())
  calls[2].answer(null)
  await settle()
  assert.equal(counter()[0], 3)
  assert.equal(counter()[2].error, null)

  // The newer set's answer comes first, so the older one's late answer doesn't count as stored.
  void counter()[1](4)
  void counter()[1](5)
  await waitFor(() => calls.length === 5, 'two more sets')
  calls[4].answer(null)
  await settle()
  calls[3].answer(null)
  await settle()

  // A refused set goes back to 5, the newest value Bifrost took.
  void counter()[1](6)
  await waitFor(() => calls.length === 6, 'the last set')
  calls[5].refuse(slow())
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 5)
})

test('useRefreshRunsOnTheSignal', async () => {
  const heard: string[] = []
  let setLabel = (_label: string) => {}
  let setShown = (_shown: boolean) => {}
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Listener({ label }: { label: string }) {
    useRefresh(() => heard.push(label))
    return null
  }
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Shelf() {
    const [label, changeLabel] = React.useState('first')
    const [shown, changeShown] = React.useState(true)
    setLabel = changeLabel
    setShown = changeShown
    return shown ? h(Listener, { label }) : null
  }
  record()
  createRoot().render(h(Shelf))
  await settle()

  signal('refresh', null)
  signal('update', null)
  assert.deepEqual(heard, ['first'])

  // The listener from the latest render is the one that runs.
  setLabel('second')
  await settle()
  signal('refresh', null)
  assert.deepEqual(heard, ['first', 'second'])

  // Once the component has gone it hears nothing.
  setShown(false)
  await settle()
  signal('refresh', null)
  assert.deepEqual(heard, ['first', 'second'])
})

test('useModuleJobTracksLoadingAndError', async () => {
  let answer = (_value: unknown) => {}
  let refuse = (_error: unknown) => {}
  const calls = stand(
    () =>
      new Promise((resolve, reject) => {
        answer = resolve
        refuse = reject
      }),
  )
  const job = probe(() => useModuleJob())
  assert.equal(job().loading, false)
  assert.equal(job().result, null)
  assert.equal(job().error, null)

  const first = job().run({ prompt: 'Say hi' })
  await waitFor(() => job().loading, 'the first run to start')
  answer({ text: 'Hi' })
  // run never rejects, so a button can call it and leave the outcome to the hook's state.
  await first
  await waitFor(() => !job().loading, 'the first answer')
  assert.deepEqual(job().result, { text: 'Hi' })
  assert.equal(job().error, null)

  const second = job().run({ prompt: 'List three', json: true })
  await waitFor(() => job().loading, 'the second run to start')
  refuse(refusal('job-cap-reached', 'This module has used all its module jobs for today.'))
  await second
  await waitFor(() => !job().loading, 'the refusal')
  assert.equal(job().error?.code, 'job-cap-reached')
  // The last answer stays until a run gives a new one.
  assert.deepEqual(job().result, { text: 'Hi' })
  assert.deepEqual(calls, [
    ['llm.job', { prompt: 'Say hi' }],
    ['llm.job', { prompt: 'List three', json: true }],
  ])
})

test('useModuleJobKeepsOnlyTheNewestRun', async () => {
  const calls = hold()
  const job = probe(() => useModuleJob())

  void job().run({ prompt: 'One' })
  void job().run({ prompt: 'Two' })
  await waitFor(() => calls.length === 2, 'two runs')
  // The older run answers while the newer one still runs, so nothing changes.
  calls[0].answer({ text: 'One' })
  await settle()
  assert.equal(job().loading, true)
  assert.equal(job().result, null)
  calls[1].answer({ text: 'Two' })
  await waitFor(() => !job().loading, 'the newer answer')
  assert.deepEqual(job().result, { text: 'Two' })

  // Nor does an older run's refusal.
  void job().run({ prompt: 'Three' })
  void job().run({ prompt: 'Four' })
  await waitFor(() => calls.length === 4, 'two more runs')
  calls[2].refuse(refusal('job-failed', "This module job didn't give an answer."))
  await settle()
  assert.equal(job().loading, true)
  assert.equal(job().error, null)
  calls[3].answer({ text: 'Four' })
  await waitFor(() => !job().loading, 'the last answer')
  assert.deepEqual(job().result, { text: 'Four' })
  assert.equal(job().error, null)
})

// Like probe, but the component goes when the test ends, so the signals a later test sends don't
// reach its listeners.
function mount<T>(t: TestContext, hook: () => T): () => T {
  let latest: { value: T } | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe() {
    latest = { value: hook() }
    return null
  }
  record()
  const root = createRoot()
  root.render(h(Probe))
  t.after(() => root.render(null))
  return () => {
    assert.ok(latest, 'the probe rendered')
    return latest.value
  }
}

const channel = 'C0123ABCD'
const otherChannel = 'C0456EFGH'

// A page with one message holding the text.
function pageOf(text: string, pending = false): SlackPage {
  const message = { ts: '1765101600.000100', user: 'U0123ABCD', text, threadTs: null }
  return {
    fetchedAt: pending ? null : 1765101600000,
    messages: [{ ...message, replies: 0, edited: false }],
    pending,
  }
}

const textOf = (page: SlackPage | null) => page?.messages[0]?.text

test('useSlackLoadsThenReloadsOnItsUpdate', async t => {
  let text = 'First'
  const calls = stand(() => pageOf(text))
  const slack = mount(t, () => useSlack(channel, { limit: 10 }))
  assert.deepEqual([slack().page, slack().loading], [null, true])
  await waitFor(() => !slack().loading, 'the first page')
  assert.equal(textOf(slack().page), 'First')
  assert.deepEqual(calls, [['slack.history', { channel, limit: 10 }]])

  // An update for another channel, or one that names none, asks nothing.
  signal('update', { slack: [otherChannel] })
  signal('update', null)
  await settle()
  assert.equal(calls.length, 1)

  text = 'Second'
  signal('update', { slack: [otherChannel, channel] })
  await waitFor(() => textOf(slack().page) === 'Second', 'the update')
  assert.equal(calls.length, 2)
  assert.equal(slack().error, null)
})

test('useSlackReloadsOnRefresh', async t => {
  const calls = stand(() => pageOf('Hello'))
  const slack = mount(t, () => useSlack(channel))
  await waitFor(() => !slack().loading, 'the first page')
  signal('refresh', null)
  await waitFor(() => calls.length === 2, 'the refresh')
  // reload asks again too.
  slack().reload()
  await waitFor(() => calls.length === 3, 'the reload')
  assert.deepEqual(
    calls.map(([, args]) => args),
    [{ channel }, { channel }, { channel }],
  )
})

test('useSlackKeepsTheLastPageWhileItReloads', async t => {
  const calls = hold()
  const slack = mount(t, () => useSlack(channel))
  await waitFor(() => calls.length === 1, 'the first ask')
  calls[0].answer(pageOf('First'))
  await waitFor(() => !slack().loading, 'the first page')

  signal('refresh', null)
  await waitFor(() => calls.length === 2 && slack().loading, 'the reload')
  assert.equal(textOf(slack().page), 'First')
  calls[1].answer(pageOf('Second'))
  await waitFor(() => !slack().loading, 'the second page')
  assert.equal(textOf(slack().page), 'Second')

  // A refusal clears the page, as the module can't read the channel any more.
  signal('update', { slack: [channel] })
  await waitFor(() => calls.length === 3, 'the update')
  const message = "The user hasn't chosen this channel for this module."
  calls[2].refuse(refusal('channel-not-chosen', message))
  await waitFor(() => slack().error !== null, 'the refusal')
  assert.equal(slack().page, null)
  assert.equal(slack().error?.code, 'channel-not-chosen')
})

// A new channel never shows the last one's page, even in the render before its load starts, and
// a null channel reads nothing and hears no signal.
test('useSlackStartsANewChannelFromNothing', async t => {
  const calls = hold()
  let latest: ReturnType<typeof useSlack> | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe({ id }: { id: string | null }) {
    latest = useSlack(id)
    return null
  }
  record()
  const root = createRoot()
  t.after(() => root.render(null))
  const slack = () => {
    assert.ok(latest, 'the probe rendered')
    return latest
  }
  root.render(h(Probe, { id: channel }))
  await waitFor(() => calls.length === 1, 'the first ask')
  calls[0].answer(pageOf('First'))
  await waitFor(() => !slack().loading, 'the first page')

  root.render(h(Probe, { id: otherChannel }))
  assert.deepEqual([slack().page, slack().loading], [null, true])
  await waitFor(() => calls.length === 2, 'the new channel')
  root.render(h(Probe, { id: null }))
  assert.deepEqual([slack().page, slack().loading, slack().error], [null, false, null])
  // The answer for the channel it had left comes too late to show.
  calls[1].answer(pageOf('Late'))
  signal('refresh', null)
  signal('update', { slack: [channel, otherChannel] })
  await settle()
  assert.equal(slack().page, null)
  assert.equal(calls.length, 2)
})

// Lets the module's promises and React's work run, without a timer, as the test's timers are
// mocked.
async function drain() {
  for (let round = 0; round < 5; round++) await new Promise(resolve => setImmediate(resolve))
}

// Bifrost's update can be lost when the module's queue to the host is full, so a pending page is
// asked for again every 10 s, six times at most, and a refresh starts the count again.
test('useSlackAsksAgainWhileThePageIsPending', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let pending = true
  const calls = stand(() => pageOf('Waiting', pending))
  const slack = mount(t, () => useSlack(channel))
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  for (let retry = 1; retry <= 6; retry++) {
    t.mock.timers.tick(9_999)
    await asked(retry, `before retry ${retry}`)
    t.mock.timers.tick(1)
    await asked(retry + 1, `retry ${retry}`)
  }
  t.mock.timers.tick(60_000)
  await asked(7, 'after the sixth retry')

  signal('refresh', null)
  await asked(8, 'the refresh')
  t.mock.timers.tick(10_000)
  await asked(9, 'a retry after the refresh')
  // A page that isn't pending stops it.
  pending = false
  t.mock.timers.tick(10_000)
  await asked(10, 'the next retry')
  assert.equal(slack().page?.pending, false)
  t.mock.timers.tick(60_000)
  await asked(10, 'once the page has come')
})

// The refusals that pass, which keep what a Slack hook holds, and the ones that say the module
// can't read the channel any more, which clear it.
const passing = ['too-fast', 'too-many-calls', 'call-failed', 'bad-answer']
const access = ['not-allowed', 'module-off', 'channel-not-chosen', 'slack-not-connected']

// Answers each call with the value, or refuses it with the code while one is set.
function standOrRefuse(value: (args: Record<string, unknown>) => unknown) {
  const state = { code: null as string | null }
  const calls = stand((_, args) => {
    if (state.code !== null) throw refusal(state.code, 'Refused.')
    return value(args)
  })
  return { calls, state }
}

// A passing refusal, such as too-fast or a read Slack failed, shows with the last page still
// there, and the next page clears it.
test('useSlackKeepsItsPageThroughAPassingRefusal', async t => {
  const { state } = standOrRefuse(() => pageOf('First'))
  const slack = mount(t, () => useSlack(channel))
  await waitFor(() => !slack().loading, 'the first page')
  for (const code of passing) {
    state.code = code
    signal('refresh', null)
    await waitFor(() => slack().error?.code === code, code)
    assert.equal(textOf(slack().page), 'First', code)
  }
  state.code = null
  signal('refresh', null)
  await waitFor(() => slack().error === null, 'the next page')
  assert.equal(textOf(slack().page), 'First')
})

// An access refusal clears the page, as the module can't read the channel any more.
test('useSlackClearsItsPageOnAnAccessRefusal', async t => {
  const { state } = standOrRefuse(() => pageOf('First'))
  const slack = mount(t, () => useSlack(channel))
  for (const code of access) {
    state.code = null
    signal('refresh', null)
    await waitFor(() => slack().page !== null && slack().error === null, `the page before ${code}`)
    state.code = code
    signal('refresh', null)
    await waitFor(() => slack().error?.code === code, code)
    assert.equal(slack().page, null, code)
  }
})

// too-fast and too-many-calls never reached Bifrost's reader, so they don't stop the asking
// again while the page is pending, as Bifrost's update may still be lost. call-failed says the
// read has ended, so it stops it, as does an access refusal.
test('aPassingRefusalDoesntStopAskingAgain', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const { calls, state } = standOrRefuse(() => pageOf('Waiting', true))
  const slack = mount(t, () => useSlack(channel))
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  state.code = 'too-fast'
  t.mock.timers.tick(10_000)
  await asked(2, 'the first retry')
  assert.deepEqual([textOf(slack().page), slack().error?.code], ['Waiting', 'too-fast'])
  state.code = 'too-many-calls'
  t.mock.timers.tick(10_000)
  await asked(3, 'a retry after too-fast')
  t.mock.timers.tick(10_000)
  await asked(4, 'a retry after too-many-calls')
  state.code = 'call-failed'
  t.mock.timers.tick(10_000)
  await asked(5, 'the retry Slack fails')
  assert.deepEqual([textOf(slack().page), slack().error?.code], ['Waiting', 'call-failed'])
  t.mock.timers.tick(60_000)
  await asked(5, 'a minute after call-failed')

  state.code = null
  signal('refresh', null)
  await asked(6, 'the Refresh')
  state.code = 'channel-not-chosen'
  t.mock.timers.tick(10_000)
  await asked(7, 'the retry the access refusal answers')
  assert.equal(slack().page, null)
  t.mock.timers.tick(60_000)
  await asked(7, 'after the access refusal')
})

// F1: a Slack that keeps failing can't keep a read loop going. Hooks on two channels whose reads
// Slack fails get call-failed when the update for the failed read wakes them, keep their pages
// with the error, and ask nothing more however many updates come, until Refresh, reload or
// another channel. A hook whose page is pending is still woken by its update (I1).
test('aFailedReadWaitsForRefresh', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const { calls, state } = standOrRefuse(() => pageOf('Waiting', true))
  let latest: ReturnType<typeof useSlack> | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Moving({ id }: { id: string }) {
    latest = useSlack(id)
    return null
  }
  record()
  const root = createRoot()
  t.after(() => root.render(null))
  root.render(h(Moving, { id: channel }))
  const moving = () => {
    assert.ok(latest, 'Moving rendered')
    return latest
  }
  const onChannel = mount(t, () => useSlack(channel))
  const hooks = [moving, onChannel, mount(t, () => useSlack(otherChannel))]
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(3, 'the first asks')
  const both = { slack: [channel, otherChannel] }
  signal('update', both)
  await asked(6, 'the asks the update woke while the pages were pending')

  state.code = 'call-failed'
  signal('update', both)
  await asked(9, 'the asks that find the failed reads')
  for (const hook of hooks) {
    assert.deepEqual([textOf(hook().page), hook().error?.code], ['Waiting', 'call-failed'])
  }
  for (let minute = 0; minute < 10; minute++) {
    signal('update', both)
    signal('update', { slack: [otherChannel] })
    t.mock.timers.tick(60_000)
  }
  await asked(9, 'ten minutes of updates')

  state.code = null
  signal('refresh', null)
  await asked(12, 'the Refresh')
  assert.ok(hooks.every(hook => hook().error === null))
  state.code = 'call-failed'
  signal('update', both)
  await asked(15, 'the updates that find the next failed reads')
  onChannel().reload()
  await asked(16, 'the reload')
  root.render(h(Moving, { id: otherChannel }))
  await asked(17, 'another channel')
  signal('update', both)
  t.mock.timers.tick(60_000)
  await asked(17, 'more updates')
})

// I2: Slack connecting or going changes what a module can read, so the update Bifrost sends for
// it, which says connection: true, wakes a hook that stopped on call-failed. After a Disconnect
// each hook asks, gets slack-not-connected and lets go of what it held, and after the connect it
// reads again, while a read's own update still leaves a stopped hook alone.
test('slackConnectingOrGoingWakesAStoppedHook', async t => {
  const channels = [{ id: channel, name: 'team-chat' }]
  const userE = 'U0USERE01'
  const { calls, state } = standOrRefuse(args => {
    if (args.channel !== undefined) return pageOf('First')
    if (args.id !== undefined) return { id: userE, name: 'user-e' }
    return channels
  })
  const asked = () =>
    ['slack.history', 'slack.channels', 'slack.user'].map(
      name => calls.filter(([called]) => called === name).length,
    )
  const slack = mount(t, () => useSlack(channel))
  const list = mount(t, () => useSlackChannels())
  await waitFor(() => !slack().loading && !list().loading, 'the first reads')
  state.code = 'call-failed'
  const name = mount(t, () => useSlackUser(userE))
  signal('update', { slack: [channel] })
  await waitFor(
    () => slack().error?.code === 'call-failed' && list().error?.code === 'call-failed',
    'the failed reads',
  )
  for (let round = 0; round < 3; round++) signal('update', { slack: [channel] })
  await settle()
  assert.deepEqual(asked(), [2, 2, 1])
  assert.equal(textOf(slack().page), 'First')

  state.code = 'slack-not-connected'
  signal('update', { slack: [channel], connection: true })
  await waitFor(
    () => slack().page === null && list().channels.length === 0,
    'the asks after the Disconnect',
  )
  await settle()
  assert.deepEqual(asked(), [3, 3, 2])
  assert.deepEqual([slack().error?.code, list().error?.code], Array(2).fill('slack-not-connected'))
  assert.equal(name(), null)

  state.code = null
  signal('update', { slack: [channel], connection: true })
  await waitFor(
    () => textOf(slack().page) === 'First' && list().channels.length === 1 && name() === 'user-e',
    'the reads after the connect',
  )
  assert.deepEqual(asked(), [4, 4, 3])
  assert.deepEqual([slack().error, list().error], [null, null])
})

// Unmounting, or moving to another channel, stops the retry that was waiting, so the old channel
// is never asked for again.
test('theRetryStopsOnUnmountAndOnANewChannel', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const calls = stand((_, args) => pageOf('Waiting', args.channel === channel))
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe({ id }: { id: string }) {
    useSlack(id)
    return null
  }
  record()
  const root = createRoot()
  t.after(() => root.render(null))
  const asked = async (expected: string[], what: string) => {
    await drain()
    assert.deepEqual(
      calls.map(([, args]) => args.channel),
      expected,
      what,
    )
  }
  root.render(h(Probe, { id: channel }))
  await asked([channel], 'the first ask')
  root.render(h(Probe, { id: otherChannel }))
  await asked([channel, otherChannel], 'the new channel')
  t.mock.timers.tick(60_000)
  await asked([channel, otherChannel], 'a minute after the new channel')

  root.render(h(Probe, { id: channel }))
  await asked([channel, otherChannel, channel], 'back to the first channel')
  root.render(null)
  t.mock.timers.tick(60_000)
  await asked([channel, otherChannel, channel], 'a minute after unmounting')
})

test('useSlackChannelsReloadsOnEveryUpdate', async t => {
  let channels = [{ id: channel, name: 'team-chat' }]
  const calls = stand(() => channels)
  const list = mount(t, () => useSlackChannels())
  assert.equal(list().loading, true)
  await waitFor(() => !list().loading, 'the channels')
  assert.deepEqual(list().channels, channels)

  // Bifrost sends an update when the user changes the module's channels, as well as when it reads
  // one of them again.
  channels = [...channels, { id: otherChannel, name: 'releases' }]
  signal('update', { slack: [otherChannel] })
  await waitFor(() => list().channels.length === 2, 'the new channel')
  signal('refresh', null)
  await waitFor(() => calls.length === 3, 'the refresh')
  for (const [name, args] of calls) assert.deepEqual([name, args], ['slack.channels', {}])

  // An access refusal clears them.
  const message = "Slack isn't connected, so ask the user to connect it in Settings > Modules."
  host.__bifrostCall = () => Promise.reject(refusal('slack-not-connected', message))
  signal('update', { slack: [channel] })
  await waitFor(() => list().error !== null, 'the refusal')
  assert.deepEqual(list().channels, [])
  assert.equal(list().error?.code, 'slack-not-connected')
})

// A passing refusal shows with the channels still there, and an access refusal clears them.
test('useSlackChannelsKeepsThemThroughAPassingRefusal', async t => {
  const channels = [{ id: channel, name: 'team-chat' }]
  const { state } = standOrRefuse(() => channels)
  const list = mount(t, () => useSlackChannels())
  await waitFor(() => !list().loading, 'the channels')
  for (const code of passing) {
    state.code = code
    signal('refresh', null)
    await waitFor(() => list().error?.code === code, code)
    assert.deepEqual(list().channels, channels, code)
  }
  for (const code of access) {
    state.code = null
    signal('refresh', null)
    await waitFor(() => list().error === null && list().channels.length === 1, `before ${code}`)
    state.code = code
    signal('refresh', null)
    await waitFor(() => list().error?.code === code, code)
    assert.deepEqual(list().channels, [], code)
  }
})

// A refusal that ends the read, such as call-failed, keeps the channels with the error and stops
// the updates asking again until Refresh, while too-fast doesn't.
test('useSlackChannelsWaitsForRefreshAfterAFailedRead', async t => {
  const channels = [{ id: channel, name: 'team-chat' }]
  const { calls, state } = standOrRefuse(() => channels)
  const list = mount(t, () => useSlackChannels())
  await waitFor(() => !list().loading, 'the channels')
  state.code = 'call-failed'
  signal('update', { slack: [channel] })
  await waitFor(() => list().error?.code === 'call-failed', 'the failed read')
  assert.deepEqual(list().channels, channels)
  for (let round = 0; round < 5; round++) signal('update', { slack: [channel] })
  await settle()
  assert.equal(calls.length, 2)

  state.code = 'too-fast'
  signal('refresh', null)
  await waitFor(() => list().error?.code === 'too-fast', 'too-fast')
  state.code = null
  signal('update', { slack: [channel] })
  await waitFor(() => list().error === null, 'the update after too-fast')
  assert.equal(calls.length, 4)
})

// Bifrost answers slack.channels with too-fast while it waits its turn for the channels' names,
// and that wait sends no update, so the list asks again by itself every 10 s, six times at most,
// as useSlack does for a pending page. too-many-calls does the same, a refresh starts the count
// again, and the asking stops once the channels come or Slack fails the read.
test('useSlackChannelsAsksAgainAfterTooFast', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const channels = [{ id: channel, name: 'team-chat' }]
  const { calls, state } = standOrRefuse(() => channels)
  state.code = 'too-fast'
  const list = mount(t, () => useSlackChannels())
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  for (let retry = 1; retry <= 6; retry++) {
    t.mock.timers.tick(9_999)
    await asked(retry, `before retry ${retry}`)
    t.mock.timers.tick(1)
    await asked(retry + 1, `retry ${retry}`)
  }
  t.mock.timers.tick(60_000)
  await asked(7, 'after the sixth retry')
  assert.equal(list().error?.code, 'too-fast')

  signal('refresh', null)
  await asked(8, 'the refresh')
  state.code = 'too-many-calls'
  t.mock.timers.tick(10_000)
  await asked(9, 'a retry after the refresh')
  state.code = null
  t.mock.timers.tick(10_000)
  await asked(10, 'a retry after too-many-calls')
  assert.deepEqual([list().channels, list().error], [channels, null])
  t.mock.timers.tick(60_000)
  await asked(10, 'once the channels have come')

  state.code = 'call-failed'
  signal('refresh', null)
  await asked(11, 'the refresh Slack fails')
  t.mock.timers.tick(60_000)
  await asked(11, 'a minute after call-failed')
  assert.deepEqual([list().channels, list().error?.code], [channels, 'call-failed'])
})

// M6: the user unticking a channel or turning slack-read off changes what the module can read, so
// Bifrost's update for it, which says chosen: true, wakes a hook that stopped on call-failed, as
// does the one for a channel chosen again. After the untick the page's ask gets
// channel-not-chosen, which clears it, and the list comes back without the channel, while a
// read's own update still leaves a stopped hook alone.
test('aChangeOfChannelsWakesAStoppedHook', async t => {
  const channels = [{ id: channel, name: 'team-chat' }]
  const userF = 'U0USERF01'
  let phase: 'reading' | 'failing' | 'unticked' = 'reading'
  const calls = stand(name => {
    if (phase === 'failing') throw refusal('call-failed', "Bifrost couldn't finish this call.")
    if (name === 'slack.user') return { id: userF, name: 'user-f' }
    if (name === 'slack.channels') return phase === 'unticked' ? [] : channels
    if (phase === 'unticked') throw refusal('channel-not-chosen', 'Not chosen.')
    return pageOf('First')
  })
  const asked = () =>
    ['slack.history', 'slack.channels', 'slack.user'].map(
      name => calls.filter(([called]) => called === name).length,
    )
  const slack = mount(t, () => useSlack(channel))
  const list = mount(t, () => useSlackChannels())
  await waitFor(() => !slack().loading && !list().loading, 'the first reads')
  phase = 'failing'
  const name = mount(t, () => useSlackUser(userF))
  signal('update', { slack: [channel] })
  await waitFor(
    () => slack().error?.code === 'call-failed' && list().error?.code === 'call-failed',
    'the failed reads',
  )
  for (let round = 0; round < 3; round++) signal('update', { slack: [channel] })
  await settle()
  assert.deepEqual(asked(), [2, 2, 1])
  assert.equal(name(), null)

  phase = 'unticked'
  signal('update', { slack: [channel], chosen: true })
  await waitFor(
    () => slack().page === null && list().error === null && name() === 'user-f',
    'the asks after the untick',
  )
  assert.deepEqual(asked(), [3, 3, 2])
  assert.equal(slack().error?.code, 'channel-not-chosen')
  assert.deepEqual(list().channels, [])

  phase = 'reading'
  signal('update', { slack: [channel], chosen: true })
  await waitFor(
    () => textOf(slack().page) === 'First' && list().channels.length === 1,
    'the reads after the channel is chosen again',
  )
  assert.deepEqual(asked(), [4, 4, 2])
  assert.deepEqual([slack().error, list().error], [null, null])
})

// Every useSlackUser in the module shares one lookup a person, so a page of messages from the same
// few people makes a few calls. A name that's found is kept, and one that isn't is asked for again.
test('useSlackUserLooksUpEachPersonOnce', async t => {
  const calls = hold()
  const [userA, userB] = ['U0USERA01', 'U0USERB01']
  const first = mount(t, () => useSlackUser(userA))
  const second = mount(t, () => useSlackUser(userA))
  const other = mount(t, () => useSlackUser(userB))
  const none = mount(t, () => useSlackUser(null))
  await waitFor(() => calls.length === 2, 'two lookups')
  assert.deepEqual(
    calls.map(call => [call.name, call.args]),
    [
      ['slack.user', { id: userA }],
      ['slack.user', { id: userB }],
    ],
  )
  calls[0].answer({ id: userA, name: 'user-a' })
  calls[1].answer(null)
  await waitFor(() => first() === 'user-a' && second() === 'user-a', 'the name')
  assert.equal(other(), null)
  assert.equal(none(), null)

  assert.equal(mount(t, () => useSlackUser(userA))(), 'user-a')
  const again = mount(t, () => useSlackUser(userB))
  await waitFor(() => calls.length === 3, 'the second lookup')
  calls[2].refuse(refusal('too-fast', 'Slow down'))
  await settle()
  assert.equal(again(), null)
})

// A name that came back null or refused is asked for again on Refresh and on Bifrost's update,
// while the card that shows it stays, and one that's found isn't.
test('useSlackUserAsksAgainForANameThatHasntCome', async t => {
  const calls = hold()
  const userC = 'U0USERC01'
  const name = mount(t, () => useSlackUser(userC))
  await waitFor(() => calls.length === 1, 'the lookup')
  calls[0].answer(null)
  await settle()
  signal('refresh', null)
  await waitFor(() => calls.length === 2, 'the lookup on Refresh')
  calls[1].refuse(refusal('too-fast', 'Slow down'))
  await settle()
  assert.equal(name(), null)
  signal('update', { slack: [channel] })
  await waitFor(() => calls.length === 3, 'the lookup on an update')
  calls[2].answer({ id: userC, name: 'user-c' })
  await waitFor(() => name() === 'user-c', 'the name')
  signal('refresh', null)
  signal('update', { slack: [channel] })
  await settle()
  assert.equal(calls.length, 3)
  assert.deepEqual(
    calls.map(call => [call.name, call.args]),
    Array.from({ length: 3 }, () => ['slack.user', { id: userC }]),
  )
})

// A lookup Slack failed ends it, so the name is asked for again on Refresh but not on an update,
// while a too-fast one is asked for again on the next update.
test('useSlackUserWaitsForRefreshAfterAFailedLookup', async t => {
  const calls = hold()
  const userD = 'U0USERD01'
  const name = mount(t, () => useSlackUser(userD))
  await waitFor(() => calls.length === 1, 'the lookup')
  calls[0].refuse(refusal('call-failed', "Bifrost couldn't finish this call."))
  await settle()
  for (let round = 0; round < 5; round++) signal('update', { slack: [channel] })
  await settle()
  assert.equal(calls.length, 1)
  signal('refresh', null)
  await waitFor(() => calls.length === 2, 'the lookup on Refresh')
  calls[1].refuse(refusal('too-fast', 'Slow down'))
  await settle()
  signal('update', { slack: [channel] })
  await waitFor(() => calls.length === 3, 'the lookup on an update')
  calls[2].answer({ id: userD, name: 'user-d' })
  await waitFor(() => name() === 'user-d', 'the name')
})

// A lookup can wait while Bifrost reads Slack, so four go at a time and the rest wait their turn,
// leaving room under the host's cap of calls in flight.
test('atMostFourLookupsGoAtOnce', async t => {
  const calls = hold()
  const ids = Array.from({ length: 6 }, (_, index) => `U0CAP000${index}`)
  const names = ids.map(id => mount(t, () => useSlackUser(id)))
  await waitFor(() => calls.length === 4, 'four lookups')
  await settle()
  assert.equal(calls.length, 4)
  calls[0].answer({ id: ids[0], name: 'One' })
  await waitFor(() => calls.length === 5, 'the fifth lookup')
  calls[1].refuse(refusal('call-failed', "Bifrost couldn't finish this call."))
  await waitFor(() => calls.length === 6, 'the sixth lookup')
  assert.deepEqual(
    calls.map(call => call.args.id),
    ids,
  )
  for (const call of calls.slice(2)) call.answer(null)
  await waitFor(() => names[0]?.() === 'One', 'the first name')
  assert.ok(names.slice(1).every(name => name() === null))
})

test('slackTextReadsSlacksMarkup', () => {
  const names = { U0123ABCD: 'user-a', C0123ABCD: 'team-chat' }
  assert.equal(slackText('Hi <@U0123ABCD>', names), 'Hi @user-a')
  assert.equal(slackText('Hi <@U0123ABCD>'), 'Hi @someone')
  assert.equal(slackText('Hi <@U0123ABCD|user-b>'), 'Hi @user-b')
  assert.equal(slackText('In <#C0123ABCD|team-chat>'), 'In #team-chat')
  assert.equal(slackText('In <#C0123ABCD|>', names), 'In #team-chat')
  assert.equal(slackText('In <#C0456EFGH>'), 'In #C0456EFGH')
  assert.equal(slackText('Read <https://example.com|the docs>'), 'Read the docs')
  assert.equal(slackText('Read <https://example.com>'), 'Read https://example.com')
  assert.equal(slackText('<https://example.com/?a=1&amp;b=2>'), 'https://example.com/?a=1&b=2')
  const mentions = '<!here>, <!channel> and <!subteam^S0123|@design>'
  assert.equal(slackText(mentions), '@here, @channel and @design')
  // Each escape is undone once, so &amp;lt; stays as the &lt; someone typed.
  assert.equal(slackText('a &amp; b &lt;c&gt; &amp;lt;'), 'a & b <c> &lt;')
  // A name goes in as it is, and only names' own keys count.
  assert.equal(slackText('<@U0999ZZZZ>', { U0999ZZZZ: '&amp; <b>' }), '@&amp; <b>')
  assert.equal(slackText('<@constructor>'), '@someone')
})
