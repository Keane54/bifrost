// Tests the client library a module author writes against: the typed calls over a stand-in for the
// host's __bifrostCall, the signal dispatcher on __bifrostOnSignal, and the hooks, each run inside
// a small component that the renderer draws, and the client built from the host inventory. Vitest
// runs this file as it is: pnpm exec vitest run framework/test/client.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'
import React from 'react'
import type { TestContext } from 'vitest'
import { describe, test, vi } from 'vitest'

import { call, member } from '../src/client/calls.ts'
import type { ClientLimits } from '../src/client/generated/baseline.ts'
import { baseline, baselineLimits, limitCapabilities } from '../src/client/generated/baseline.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { orAbsent } from '../src/client/hooks.ts'
import type { Json, SlackPage } from '../src/client/index.ts'
import {
  BifrostCallError,
  bifrost,
  limits,
  onSignal,
  slackText,
  useCall,
  useModuleJob,
  useRefresh,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} from '../src/client/index.ts'
import { hostFrom, readLimits, readSupport } from '../src/client/support.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { hostInventory } from '../src/testing/generated/index.ts'
import { hostLimits } from '../src/testing/host.ts'
import type { RunOptions } from '../src/testing/index.ts'
import { runModule } from '../src/testing/index.ts'
import { bundle } from './bundle.ts'
import { baseline as fixtureBaseline } from './fixtures/generated/baseline.ts'
import { boardCalls } from './fixtures/generated/board.ts'
import { notesCalls } from './fixtures/generated/notes.ts'
import { notesCalls as laterNotesCalls } from './fixtures/generated/notes-later.ts'
import type { SlackHistory, SlackMessage } from './fixtures/generated/slack.ts'
import { slackCalls } from './fixtures/generated/slack.ts'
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

// Slicing a text to a limit can leave half an emoji, which Bifrost's decoder refuses with the whole
// call, so it goes out as U+FFFD, in a key as well. A whole one stays, and so does a text that only
// spells an escape out.
test('aTextCutThroughAnEmojiGoesOutMended', async () => {
  const calls = stand(name => (name === 'llm.job' ? { text: 'Hi' } : null))
  const cut = 'Done 🎉'.slice(0, 6)
  assert.ok(!cut.isWellFormed())
  await bifrost.job({ prompt: 'Sum this up.', input: cut })
  const [emoji, spelt] = ['Whole 🎉', String.raw`\ud83c and \\ud83c`]
  await bifrost.storage.set('note', { [cut]: ['🎉'.slice(1), emoji, spelt, 3, null] })
  assert.deepEqual(calls, [
    ['llm.job', { prompt: 'Sum this up.', input: 'Done \u{FFFD}' }],
    [
      'storage.set',
      { key: 'note', value: { 'Done \u{FFFD}': ['\u{FFFD}', emoji, spelt, 3, null] } },
    ],
  ])
})

// Bifrost refuses a notification or a request with a tab or a hidden character where it doesn't
// take one, and a text from Slack can have either, so both are cleaned as a drawn text is.
test('notifyAndDiscussCleanTheirTexts', async () => {
  const calls = stand(() => null)
  await bifrost.notify('Build\tfinished\u{200B}', 'One\ttwo\nThree\u{202E}')
  await bifrost.discuss('Fix\nit\u{FEFF}', [{ label: 'The\tlog', text: 'One\n\tTwo\u{0007}' }])
  assert.deepEqual(calls, [
    ['notify', { title: 'Build finished', body: 'One two\nThree' }],
    ['discuss.request', { title: 'Fix it', cards: [{ label: 'The log', text: 'One\n\tTwo' }] }],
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
  const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
  const heard: string[] = []
  const hear = (who: string) => (value: unknown) => heard.push(`${who} ${JSON.stringify(value)}`)
  const first = onSignal('refresh', hear('first'))
  const broken = onSignal('refresh', () => {
    throw new Error('Broken listener')
  })
  const second = onSignal('refresh', hear('second'))
  const update = onSignal('update', hear('update'))
  t.onTestFinished(() =>
    [second, update, broken].forEach(unsubscribe => {
      unsubscribe()
    }),
  )
  assert.equal(typeof host.__bifrostOnSignal, 'function')

  // A listener that throws is reported and doesn't stop the ones after it.
  signal('refresh', null)
  assert.deepEqual(heard, ['first null', 'second null'])
  assert.equal(errors.mock.calls.length, 1)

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
  t.onTestFinished(() =>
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
  t.onTestFinished(() =>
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
    if (refuseSets) throw refusal('storage-full', 'Full.')
    return null
  })
  const counter = probe(() => useStorage<number>('count', 0))

  // The initial value shows while the stored one loads.
  assert.equal(counter()[0], 0)
  assert.deepEqual(counter()[2], { loading: true, error: null })
  await waitFor(() => !counter()[2].loading, 'the load')
  assert.equal(counter()[0], 3)

  assert.equal(await counter()[1](4), true)
  await waitFor(() => counter()[0] === 4, 'the set')
  assert.deepEqual(calls, [
    ['storage.get', { key: 'count' }],
    ['storage.set', { key: 'count', value: 4 }],
  ])

  // A refused set goes back to the value Bifrost holds and keeps the refusal.
  refuseSets = true
  assert.equal(await counter()[1](5), false)
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 4)
  assert.equal(counter()[2].error?.code, 'storage-full')
  assert.equal(counter()[2].loading, false)
})

test('useStorageKeepsTheStoredValueWhenASetBeatsTheLoad', async () => {
  const full = 'Full.'
  const calls = hold()
  const counter = probe(() => useStorage<number>('beaten', 0))
  await waitFor(() => calls.length === 1, 'the load')

  // A set made while the load waits shows at once, and the load's answer doesn't replace it.
  void counter()[1](5)
  await waitFor(() => calls.length === 2 && counter()[0] === 5, 'the set')
  calls[0].answer(3)
  await waitFor(() => !counter()[2].loading, 'the load answer')
  assert.equal(counter()[0], 5)
  // The set is refused, so the panel goes back to what the load said Bifrost holds.
  calls[1].refuse(refusal('storage-full', full))
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 3)

  // The other way round, the refusal comes first and the load then shows what's stored.
  const again = hold()
  const other = probe(() => useStorage<number>('other', 0))
  await waitFor(() => again.length === 1, 'the second load')
  void other()[1](7)
  await waitFor(() => again.length === 2, 'the second set')
  again[1].refuse(refusal('storage-full', full))
  await waitFor(() => other()[2].error !== null, 'the second refusal')
  again[0].answer(2)
  await waitFor(() => !other()[2].loading, 'the second load answer')
  assert.equal(other()[0], 2)
  assert.equal(other()[2].error?.code, 'storage-full')
})

test('useStorageGoesBackOnlyForTheNewestSet', async () => {
  const full = () => refusal('storage-full', 'Full.')
  const calls = hold()
  const counter = probe(() => useStorage<number>('newest', 0))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer(1)
  await waitFor(() => !counter()[2].loading, 'the load answer')

  // An older set's refusal comes while a newer set is on its way, so nothing goes back.
  void counter()[1](2)
  void counter()[1](3)
  await waitFor(() => calls.length === 3 && counter()[0] === 3, 'two sets')
  calls[1].refuse(full())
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
  calls[5].refuse(full())
  await waitFor(() => counter()[2].error !== null, 'the refusal')
  assert.equal(counter()[0], 5)
})

// Somebody holding Delete saves faster than Bifrost takes it. Going back to an older value would
// put the letters they've deleted in the field again, so the newest save stays and goes again.
test('useStorageSendsTheNewestSaveAgainWhenItCameTooFast', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  for (const code of ['too-fast', 'too-many-calls']) {
    const calls = hold()
    const read = mount(t, () => useStorage(code, 'load'))
    await drain()
    calls[0].answer('abcd')
    await drain()
    const older = read()[1]('abc')
    const newer = read()[1]('ab')
    calls[1].refuse(refusal(code, 'Slow down'))
    assert.equal(await older, false)
    calls[2].refuse(refusal(code, 'Slow down'))
    await drain()
    assert.deepEqual([read()[0], read()[2]], ['ab', { loading: false, error: null }], code)

    // A newer one takes its place, so it never goes in over it.
    const newest = read()[1]('a')
    vi.advanceTimersByTime(10_000)
    assert.equal(await newer, false)
    assert.equal(calls.length, 4)
    calls[3].refuse(refusal(code, 'Slow down'))
    await drain()
    vi.advanceTimersByTime(10_000)
    await drain()
    assert.deepEqual([calls.length, calls[4]?.args.value, read()[0]], [5, 'a', 'a'])
    calls[4].answer(null)
    assert.equal(await newest, true)
    assert.deepEqual([read()[0], read()[2]], ['a', { loading: false, error: null }], code)
  }
})

// Nothing Bifrost says while a save waits to go again is newer than it.
test('useStorageShowsASaveThatWaitsOverALoad', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const read = mount(t, () => useStorage('waits', ''))
  await drain()
  calls[0].refuse(refusal('call-failed', 'Refused.'))
  await drain()
  const saved = read()[1]('typed')
  calls[1].refuse(refusal('too-fast', 'Slow down'))
  await drain()
  signal('refresh', null)
  calls[2].answer('stored')
  await drain()
  assert.deepEqual([read()[0], read()[2].loading], ['typed', false])
  vi.advanceTimersByTime(10_000)
  await drain()
  calls[3].answer(null)
  assert.equal(await saved, true)
  await drain()
  assert.equal(read()[0], 'typed')
})

// Bifrost isn't going to take it any more, so the panel shows what's stored and says why.
test('useStorageGivesUpOnASaveThatKeepsBeingTurnedAway', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => 'stored')
  const read = mount(t, () => useStorage('gives-up', ''))
  await drain()
  state.code = 'too-fast'
  let answer: boolean | undefined
  void read()[1]('typed').then(took => {
    answer = took
  })
  await drain()
  for (let passed = 0; passed < 9_000; passed += 250) {
    assert.deepEqual([read()[0], read()[2].error, answer], ['typed', null, undefined])
    vi.advanceTimersByTime(250)
    await drain()
  }
  for (let passed = 0; passed < 10_000; passed += 250) {
    vi.advanceTimersByTime(250)
    await drain()
  }
  assert.deepEqual([read()[0], read()[2].error?.code, answer], ['stored', 'too-fast', false])
  const count = calls.length
  vi.advanceTimersByTime(60_000)
  await drain()
  assert.equal(calls.length, count)
})

// Two components on one key read the same value, so what either saves shows in both. Until the load
// lands each has its own initial, as it does for good when the key holds nothing.
test('useStorageSharesOneValueForEachKey', async t => {
  const calls = hold()
  const first = mount(t, () => useStorage('shared', 'one'))
  const second = mount(t, () => useStorage('shared', 'two'))
  const other = mount(t, () => useStorage('unshared', 'three'))
  const values = () => [first()[0], second()[0], other()[0]]
  await waitFor(() => calls.length === 2, 'a load for each key')
  assert.deepEqual(
    calls.map(({ name, args }) => [name, args.key]),
    [
      ['storage.get', 'shared'],
      ['storage.get', 'unshared'],
    ],
  )
  assert.deepEqual(values(), ['one', 'two', 'three'])
  calls[0].answer(null)
  calls[1].answer(null)
  await waitFor(() => !first()[2].loading && !second()[2].loading, 'the empty loads')
  assert.deepEqual(values(), ['one', 'two', 'three'])

  void first()[1]('saved')
  await waitFor(() => second()[0] === 'saved', 'the save in the other component')
  assert.deepEqual(values(), ['saved', 'saved', 'three'])
  calls[2].answer(null)
  await settle()

  // A refusal goes back for both, and both can say so.
  void second()[1]('refused')
  await waitFor(() => first()[0] === 'refused', 'the save that will be refused')
  calls[3].refuse(refusal('storage-full', 'Full.'))
  await waitFor(() => first()[0] === 'saved', 'going back')
  assert.deepEqual(values(), ['saved', 'saved', 'three'])
  assert.deepEqual(
    [first, second, other].map(each => each()[2].error?.code),
    ['storage-full', 'storage-full', undefined],
  )

  // One that comes later has the value at once, with no load of its own.
  const late = mount(t, () => useStorage('shared', 'four'))
  await waitFor(() => late()[0] === 'saved', 'the late component')
  assert.equal(late()[2].loading, false)
  assert.equal(calls.length, 4)
})

// Whichever way the answers to two saves come back, what shows is the newest one Bifrost may still
// take, and in the end the newest it took.
test('useStorageSettlesSavesInOrder', async t => {
  const refused = () => refusal('storage-full', 'Full.')
  const calls = hold()
  const first = mount(t, () => useStorage('order', 0))
  const second = mount(t, () => useStorage('order', 0))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer(1)
  await waitFor(() => !first()[2].loading, 'the load answer')
  const both = (value: number, what: string) =>
    waitFor(() => first()[0] === value && second()[0] === value, what)

  // The newer save is refused while the older one waits, so the older one shows, and stays.
  void first()[1](2)
  void second()[1](3)
  await both(3, 'the newer save')
  calls[2].refuse(refused())
  await both(2, 'back to the older save')
  calls[1].answer(null)
  await settle()
  assert.deepEqual([first()[0], second()[0]], [2, 2])

  // The newer save is taken first, and the older one's late refusal changes nothing.
  void second()[1](4)
  void first()[1](5)
  await both(5, 'the next two saves')
  calls[4].answer(null)
  await settle()
  calls[3].refuse(refused())
  await settle()
  assert.deepEqual([first()[0], first()[2].error], [5, null])

  // Both refused, the newer first, goes back to the last one taken.
  void first()[1](6)
  void second()[1](7)
  await both(7, 'the last two saves')
  calls[6].refuse(refused())
  calls[5].refuse(refused())
  await both(5, 'back to the last one taken')
  assert.equal(second()[2].error?.code, 'storage-full')
})

// Whoever waits for a save does the next thing by its answer, so it's about that save alone: one
// that Bifrost took is true though a newer one has replaced it, and one it refused is false though
// a newer one has gone in, with nothing in error to say so.
test('useStorageAnswersEachSaveForItself', async t => {
  const refused = () => refusal('storage-full', 'Full.')
  const calls = hold()
  const read = mount(t, () => useStorage('answers', 0))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer(1)
  await waitFor(() => !read()[2].loading, 'the load answer')
  const both = async (from: number) => {
    const saves = [read()[1](from), read()[1](from + 1)]
    await waitFor(() => calls.length === from + 1, 'two saves')
    return saves
  }

  let saves = await both(2)
  calls[1].refuse(refused())
  calls[2].answer(null)
  assert.deepEqual(await Promise.all(saves), [false, true])
  assert.deepEqual([read()[0], read()[2].error], [3, null])

  // The newer one's answer comes first.
  saves = await both(4)
  calls[4].answer(null)
  calls[3].answer(null)
  assert.deepEqual(await Promise.all(saves), [true, true])

  saves = await both(6)
  calls[5].answer(null)
  calls[6].refuse(refused())
  assert.deepEqual(await Promise.all(saves), [true, false])
  await waitFor(() => read()[2].error !== null, 'the refusal')
  assert.equal(read()[0], 6)
})

// A refresh asks again on its way past, and it's no newer save, so error still says why.
test('useStorageSaysWhyASaveWasRefusedWithARefreshOnItsWay', async t => {
  const calls = hold()
  const read = mount(t, () => useStorage('refreshed', 0))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].refuse(refusal('storage-full', 'The load.'))
  await waitFor(() => read()[2].error !== null, 'the load to fail')
  const saved = read()[1](1)
  signal('refresh', null)
  await waitFor(() => calls.length === 3, 'the save and the second load')
  calls[1].refuse(refusal('storage-full', 'The save.'))
  assert.equal(await saved, false)
  await waitFor(() => read()[2].error?.message === 'The save.', 'the refusal')
  calls[2].answer(2)
  await waitFor(() => read()[0] === 2, 'the second load answer')
  assert.equal(read()[2].error?.message, 'The save.')
})

// The value belongs to the key, so a component that changes key shows the new key's own at once,
// and a save for the old one still lands there.
test('useStorageFollowsItsKey', async t => {
  const calls = hold()
  const read = mount(t, () => {
    const [key, setKey] = React.useState('day-1')
    return { key, setKey, stored: useStorage(key, key) }
  })
  await waitFor(() => calls.length === 1, 'the first load')
  const saveFirst = read().stored[1]
  read().setKey('day-2')
  await waitFor(() => calls.length === 2, 'the second load')
  assert.equal(read().stored[0], 'day-2')
  calls[0].answer('old')
  await settle()
  assert.deepEqual([read().stored[0], read().stored[2].loading], ['day-2', true])
  void saveFirst('late')
  await settle()
  assert.deepEqual(calls[2].args, { key: 'day-1', value: 'late' })
  assert.equal(read().stored[0], 'day-2')
})

// Once nothing shows a key its value goes, so the next component loads it afresh and hears about a
// set the module made on its own. A save still on its way keeps it until Bifrost has answered.
test('useStorageLoadsAgainOnceNothingHasShownIt', async () => {
  const calls = hold()
  const root = () => {
    let latest = null as [string, (value: string) => Promise<void>, { loading: boolean }] | null
    // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
    function Note() {
      latest = useStorage('gone', '')
      return null
    }
    record()
    const made = createRoot()
    made.render(h(Note))
    return {
      unmount: () => made.render(null),
      stored: () => {
        assert.ok(latest)
        return latest
      },
    }
  }
  const first = root()
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer('stored')
  await waitFor(() => first.stored()[0] === 'stored', 'the stored value')
  first.unmount()
  await settle()

  const second = root()
  await waitFor(() => calls.length === 2, 'the next load')
  assert.deepEqual([second.stored()[0], second.stored()[2].loading], ['', true])
  calls[1].answer('changed')
  await waitFor(() => second.stored()[0] === 'changed', 'what the module set itself')
  void second.stored()[1]('leaving')
  second.unmount()
  await settle()
  const third = root()
  await waitFor(() => third.stored()[0] === 'leaving', 'the save still on its way')
  assert.equal(calls.length, 3)
  third.unmount()
  await settle()
  calls[2].answer(null)
  await settle()

  // A load that was refused is asked again by the next component to show the key.
  const fourth = root()
  await waitFor(() => calls.length === 4, 'the load after the save')
  calls[3].refuse(refusal('call-failed', 'Refused.'))
  await waitFor(() => !fourth.stored()[2].loading, 'the refused load')
  const fifth = root()
  await waitFor(() => calls.length === 5, 'the load again')
  calls[4].answer('leaving')
  await waitFor(() => fourth.stored()[0] === 'leaving', 'the value in both')
  assert.deepEqual(fifth.stored()[2], { loading: false, error: null })
  fourth.unmount()
  fifth.unmount()
})

// Bifrost turns a load away when a module asks for a lot at once, and nothing has said what's
// stored yet, so the key is still loading until an ask is answered. A panel that waits for loading
// can't save over what it hasn't seen.
test('useStorageAsksAgainAfterALoadThatWasTurnedAway', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => 50)
  for (const code of ['too-fast', 'too-many-calls']) {
    calls.length = 0
    state.code = code
    const read = mount(t, () => useStorage(code, 0))
    const asked = async (wait: number, count: number, what: string) => {
      vi.advanceTimersByTime(wait)
      await drain()
      assert.equal(calls.length, count, `${what} ${code}`)
    }
    for (const count of [1, 2]) {
      await asked(count === 1 ? 0 : 1, count, 'the ask')
      assert.deepEqual([read()[0], read()[2]], [0, { loading: true, error: null }])
      await asked(9_999, count, 'just before the wait ends after')
    }
    // Refresh doesn't wait, and takes the place of the ask that was coming.
    signal('refresh', null)
    await asked(0, 3, 'the Refresh after')
    state.code = null
    await asked(10_000, 4, 'the wait after the Refresh and')
    assert.deepEqual([read()[0], read()[2]], [50, { loading: false, error: null }])
    signal('refresh', null)
    await asked(60_000, 4, 'once the value is known after')
  }
})

// Asking again by itself wouldn't change any other refusal, so the panel can say so, and the user's
// Refresh is what tries again.
test('useStorageLoadsAgainOnRefreshAfterALoadThatFailed', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const read = mount(t, () => useStorage('failed', 'initial'))
  const asked = async (count: number) => {
    await drain()
    assert.equal(calls.length, count)
  }
  await asked(1)
  for (const count of [1, 2]) {
    calls[count - 1].refuse(refusal('call-failed', 'Refused.'))
    await asked(count)
    const [value, , { loading, error }] = read()
    assert.deepEqual([value, loading, error?.code], ['initial', false, 'call-failed'])
    vi.advanceTimersByTime(600_000)
    await asked(count)
    signal('refresh', null)
    await asked(count + 1)
    assert.deepEqual(read()[2], { loading: true, error: null })
  }
  calls[2].answer('stored')
  await drain()
  assert.deepEqual([read()[0], read()[2]], ['stored', { loading: false, error: null }])
  signal('refresh', null)
  await asked(3)
})

// A save Bifrost took says what's stored, so there's nothing left to load, whatever becomes of the
// load. One it refused says nothing, so the load goes on.
test('useStorageNeedsNoLoadAfterASave', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const known = { loading: false, error: null }
  const quiet = async (count: number) => {
    vi.advanceTimersByTime(60_000)
    signal('refresh', null)
    await drain()
    assert.equal(calls.length, count)
  }

  const waiting = mount(t, () => useStorage('waiting', 0))
  await drain()
  calls[0].refuse(refusal('too-fast', 'Slow down'))
  await drain()
  void waiting()[1](5)
  await drain()
  calls[1].refuse(refusal('storage-full', 'Full.'))
  await drain()
  assert.deepEqual([waiting()[0], waiting()[2].loading], [0, true])
  assert.equal(waiting()[2].error?.code, 'storage-full')
  void waiting()[1](6)
  await drain()
  calls[2].answer(null)
  await drain()
  assert.deepEqual([waiting()[0], waiting()[2]], [6, known])
  await quiet(3)

  const failed = mount(t, () => useStorage('failed-first', 0))
  await drain()
  calls[3].refuse(refusal('call-failed', 'Refused.'))
  await drain()
  void failed()[1](7)
  await drain()
  calls[4].answer(null)
  await drain()
  assert.deepEqual([failed()[0], failed()[2]], [7, known])
  await quiet(5)

  // The save is taken while the load is still on its way, and the load is then refused.
  for (const code of ['too-fast', 'call-failed']) {
    const beaten = mount(t, () => useStorage(`beaten-${code}`, 0))
    await drain()
    void beaten()[1](8)
    await drain()
    const [load, save] = calls.slice(-2)
    save.answer(null)
    await drain()
    load.refuse(refusal(code, 'Refused.'))
    await drain()
    assert.deepEqual([beaten()[0], beaten()[2]], [8, known], code)
    await quiet(calls.length)
  }
})

// Nothing asks again for a key once the last component that showed it has gone.
test('useStorageStopsAskingOnceNothingShowsTheKey', async () => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => null)
  for (const code of ['too-fast', 'call-failed']) {
    calls.length = 0
    state.code = code
    record()
    const root = createRoot()
    root.render(h(() => h('Text', null, useStorage(`gone-${code}`, 'nothing')[0])))
    await drain()
    root.render(null)
    await drain()
    vi.advanceTimersByTime(60_000)
    signal('refresh', null)
    await drain()
    assert.equal(calls.length, 1, code)
  }
})

// A save still on its way keeps the key after its component has gone, but a load refused meanwhile
// is asked for again by the next one.
test('useStorageLoadsForTheNextComponentAfterARefusalNothingHeard', async t => {
  const calls = hold()
  let save = (_value: string) => Promise.resolve()
  const root = createRoot()
  record()
  root.render(
    h(() => {
      save = useStorage('unheard', '')[1]
      return null
    }),
  )
  await settle()
  void save('new')
  root.render(null)
  await settle()
  calls[0].refuse(refusal('call-failed', 'Refused.'))
  await settle()
  const next = mount(t, () => useStorage('unheard', ''))
  await settle()
  assert.deepEqual([calls.length, calls[2]?.name], [3, 'storage.get'])
  calls[1].refuse(refusal('storage-full', 'Full.'))
  calls[2].answer('old')
  await settle()
  assert.deepEqual([next()[0], next()[2].loading], ['old', false])
})

// Bifrost takes 32 calls at a time, so a panel with a key for each day loads 16 at a time, which
// leaves room for the module's other calls and has none turned away.
test('useStorageLoadsMoreKeysThanBifrostTakesAtOnce', async () => {
  const code = await bundle(`
    import { Panels, render, Text, useStorage } from '../src/index.ts'
    function Day({ day }) {
      const [value, , { loading }] = useStorage('day.' + day, 'none')
      return <Text>{loading ? 'Loading' : value}</Text>
    }
    const days = Array.from({ length: 40 }, (_, day) => day)
    render(<Panels panels={{ main: () => days.map(day => <Day key={day} day={day} />) }} />)
  `)
  let answerAll = () => {}
  const answered = new Promise<void>(resolve => {
    answerAll = resolve
  })
  const run = runModule(code, {
    manifest: { panels: [{ id: 'main' }] },
    answer: async (_name, args) => {
      await answered
      return `Stored ${(args as { key: string }).key}`
    },
  })
  await run.settle()
  assert.equal(run.calls.length, 16)
  answerAll()
  await run.settle()
  const texts = () => run.tree().flatMap(panel => (typeof panel === 'string' ? [] : panel.children))
  const shown = () => texts().map(text => (typeof text === 'string' ? text : text.children[0]))
  assert.deepEqual(
    shown(),
    Array.from({ length: 40 }, (_, day) => `Stored day.${day}`),
  )
})

// A null removes the key, so it shows the initial at once, as it will the next time, rather than a
// null that's gone once the panel has closed.
test('useStorageShowsTheInitialOnceANullIsSaved', async t => {
  const calls = hold()
  const read = mount(t, () => useStorage<string | null>('cleared', 'everything'))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer('one')
  await waitFor(() => read()[0] === 'one', 'the stored value')
  const saved = read()[1](null)
  await waitFor(() => read()[0] === 'everything', 'the initial while the save is out')
  assert.deepEqual(calls[1].args, { key: 'cleared', value: null })
  calls[1].answer(null)
  assert.equal(await saved, true)
  await settle()
  assert.equal(read()[0], 'everything')
})

// A component that takes over from another in one render, as one with a new React key does, carries
// on with the value rather than going back to its initial for a moment.
test('useStorageCarriesOnThroughATakeover', async t => {
  const calls = hold()
  const seen: string[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Note() {
    seen.push(useStorage('takeover', 'initial')[0])
    return null
  }
  record()
  const root = createRoot()
  root.render(h(Note, { key: 'a' }))
  t.onTestFinished(() => root.render(null))
  await waitFor(() => calls.length === 1, 'the load')
  calls[0].answer('stored')
  await waitFor(() => seen.includes('stored'), 'the stored value')
  seen.length = 0
  root.render(h(Note, { key: 'b' }))
  await waitFor(() => seen.length > 0, 'the takeover')
  await settle()
  assert.deepEqual([...new Set(seen)], ['stored'])
  assert.equal(calls.length, 1)
})

// An object written in the component is a new one each render, but the hook keeps handing back the
// first until there's a stored one, so an effect that depends on the value doesn't run every time.
test('useStorageKeepsTheSameInitialObject', async t => {
  const calls = stand(() => null)
  const read = mount(t, () => {
    const [, draw] = React.useState(0)
    return { draw, prefs: useStorage('prefs', { size: 1 })[0] }
  })
  await waitFor(() => calls.length === 1, 'the load')
  await settle()
  const before = read().prefs
  read().draw(1)
  await settle()
  assert.equal(read().prefs, before)
})

// Each step waits for the component's own effects, which React runs in the order they're declared,
// so once they've run for a render, useRefresh's have too: its listener is on after the first
// render, the latest render's listener is the one it calls after a new label, and it's off once
// the component has gone.
test('useRefreshRunsOnTheSignal', async () => {
  const heard: string[] = []
  const committed: string[] = []
  let removed = false
  let setLabel = (_label: string) => {}
  let setShown = (_shown: boolean) => {}
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Listener({ label }: { label: string }) {
    useRefresh(() => heard.push(label))
    React.useEffect(() => {
      committed.push(label)
    }, [label])
    React.useEffect(
      () => () => {
        removed = true
      },
      [],
    )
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
  await waitFor(() => committed.includes('first'), 'the listener going on')

  signal('refresh', null)
  signal('update', null)
  assert.deepEqual(heard, ['first'])

  // The listener from the latest render is the one that runs.
  setLabel('second')
  await waitFor(() => committed.includes('second'), 'the new listener')
  signal('refresh', null)
  assert.deepEqual(heard, ['first', 'second'])

  // Once the component has gone it hears nothing.
  setShown(false)
  await waitFor(() => removed, 'the listener going')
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
  t.onTestFinished(() => root.render(null))
  return () => {
    assert.ok(latest, 'the probe rendered')
    return latest.value
  }
}

// The three reads of Bifrost's data go straight in. A refusal shows in error with the last value
// still there, and the next answer clears it, whether Refresh or reload asked for it.
test('useCallShowsAnAnswerAndClearsAPassedRefusal', async t => {
  const { calls, state } = standOrRefuse(() => [{ name: `Session ${calls.length}` }])
  state.code = 'too-fast'
  const read = mount(t, () => useCall(bifrost.sessions))
  assert.deepEqual([read().value, read().loading, read().error], [null, true, null])
  await waitFor(() => read().error?.code === 'too-fast', 'the first refusal')
  assert.deepEqual([read().value, read().loading], [null, false])

  state.code = null
  signal('refresh', null)
  await waitFor(() => read().value !== null, 'the answer to Refresh')
  assert.deepEqual(
    [read().value?.[0]?.name, read().loading, read().error],
    ['Session 2', false, null],
  )
  for (const code of passing) {
    state.code = code
    const before = read().value
    read().reload()
    await waitFor(() => read().error?.code === code, code)
    assert.equal(read().value, before, code)
  }
  state.code = null
  read().reload()
  await waitFor(() => read().error === null, 'the answer to reload')
  assert.equal(read().value?.[0]?.name, `Session ${calls.length}`)
  assert.ok(calls.every(([name]) => name === 'sessions.list'))

  // A module that can't read it any more doesn't go on showing it.
  for (const code of access) {
    state.code = null
    read().reload()
    await waitFor(() => read().error === null && read().value !== null, `before ${code}`)
    state.code = code
    read().reload()
    await waitFor(() => read().error?.code === code, code)
    assert.equal(read().value, null, code)
  }
})

// Storage takes 1 MiB in all, but a set goes to Bifrost as a call, which takes far less, so limits
// says how much. A list that grew past it used to stop saving with nothing in the guide to say why.
test('limitsSaysHowMuchOneSetTakes', async () => {
  const code = await bundle(`
    import { bifrost, limits } from '../src/client/index.ts'
    const room = limits.callArgsBytes - JSON.stringify({ key: 'log', value: '' }).length
    const save = value => bifrost.storage.set('log', value).then(
      () => console.log('saved'),
      error => console.log(error.code),
    )
    save('a'.repeat(room)).then(() => save('a'.repeat(room + 1)))
    console.log(limits.callArgsBytes < limits.storageBytes, Object.isFrozen(limits))
  `)
  const run = runModule(code, { manifest: { panels: [{ id: 'main' }] } })
  await run.settle()
  assert.deepEqual(run.logs, ['true true', 'saved', 'call-too-large'])
  assert.equal(limits.callArgsBytes, hostLimits.callArgsBytes)
})

// The guide's thread, word for word, against what Bifrost does: a thread waits its turn, an update
// says its read has ended, and nothing's asked again once it's there. Bifrost can drop that update
// and never sends it again, so the thread has to fill in without one too.
test('theGuidesThreadFillsInWithItsUpdateOrWithoutIt', async () => {
  const path = join(import.meta.dirname, '..', 'guides', 'slack.md')
  const sample = /```tsx\n(function Thread\b[\s\S]*?)\n```/.exec(readFileSync(path, 'utf8'))?.[1]
  assert.ok(sample)
  assert.doesNotMatch(sample, /every/)
  const code = await bundle(`
    import { useEffect } from 'react'
    import {
      bifrost, ErrorLine, Loading, onSignal, Panels, render, slackText, Stack, Text, useCall,
    } from '../src/index.ts'
    ${sample}
    const thread = { channel: 'C0123ABCD', ts: '1765101600.000100' }
    render(<Panels panels={{ main: () => <Thread {...thread} /> }} />)
  `)
  let pending = true
  let failing = false
  const start = async () => {
    const run = runModule(code, {
      manifest: {
        panels: [{ id: 'main' }],
        permissions: [{ id: 'slack-read', reason: 'Reads it.' }],
      },
      answer: () => {
        if (failing) throw refusal('call-failed', 'Slack said no')
        return pageOf(pending ? 'Before' : 'The reply', pending) as unknown as Json
      },
    })
    await run.settle()
    // The replies Bifrost has so far show above the spinner.
    run.find('Text', 'Before')
    run.find('Loading', 'Waiting for Slack')
    assert.equal(run.calls.length, 1)
    return run
  }
  const updated = async (run: Awaited<ReturnType<typeof start>>) => {
    run.signal('update', { slack: ['C0123ABCD'] })
    await run.settle()
  }
  const run = await start()
  await updated(run)
  run.find('Loading')
  pending = false
  await updated(run)
  run.find('Text', 'The reply')
  await updated(run)
  await run.advance(600_000)
  assert.equal(run.calls.length, 3)

  // With every update lost it asks once a minute, and stops once the thread's there.
  pending = true
  const unheard = await start()
  await unheard.advance(59_000)
  assert.equal(unheard.calls.length, 1)
  await unheard.advance(121_000)
  assert.equal(unheard.calls.length, 4)
  unheard.find('Loading', 'Waiting for Slack')
  pending = false
  await unheard.advance(60_000)
  unheard.find('Text', 'The reply')
  await unheard.advance(600_000)
  assert.equal(unheard.calls.length, 5)

  // A read that failed ends in an update as well, and the next ask says why. After that it's the
  // user's Refresh, as asking again would keep a failing Slack busy.
  pending = true
  const failed = await start()
  failing = true
  await updated(failed)
  failed.find('ErrorLine', "Couldn't read this thread (call-failed).")
  failed.find('Text', 'Before')
  await failed.advance(600_000)
  assert.equal(failed.calls.length, 2)
})

// The guide's own sample, word for word, as the last one kept showing a refusal that had passed.
test('theGuidesSampleRecoversFromARefusal', async () => {
  const path = join(import.meta.dirname, '..', 'guides', 'data.md')
  const sample = /```tsx\n([^`]*\bfunction SessionCount\b[\s\S]*?)\n```/.exec(
    readFileSync(path, 'utf8'),
  )?.[1]
  assert.ok(sample)
  const code = await bundle(`
    ${sample.replace('@bifrost-modules/module-framework', '../src/index.ts')}
    import { Panels, render } from '../src/index.ts'
    render(<Panels panels={{ main: () => <SessionCount /> }} />)
  `)
  let refusing = true
  let refuseNow = () => {}
  const waiting = new Promise<void>(resolve => {
    refuseNow = resolve
  })
  const run = runModule(code, {
    manifest: {
      panels: [{ id: 'main' }],
      permissions: [{ id: 'read-sessions', reason: 'Counts your sessions.' }],
    },
    answer: async () => {
      await waiting
      if (refusing) throw refusal('too-fast', 'Slow down')
      return []
    },
  })
  const shown = () => run.find('Text').children.join('')
  await run.settle()
  assert.equal(shown(), 'Loading...')
  refuseNow()
  await run.settle()
  assert.equal(shown(), "Couldn't read the sessions (too-fast).")
  refusing = false
  run.signal('refresh', null)
  await run.settle()
  assert.equal(shown(), '0 sessions')
})

// Only the newest ask's answer counts, whichever way the older ones come back.
test('useCallDropsALateAnswer', async t => {
  const calls = hold()
  const read = mount(t, () => useCall(bifrost.usage))
  await waitFor(() => calls.length === 1, 'the first ask')
  read().reload()
  read().reload()
  await waitFor(() => calls.length === 3, 'two more')
  calls[2].answer('newest')
  await waitFor(() => !read().loading, 'the newest answer')
  calls[0].answer('oldest')
  calls[1].refuse(refusal('call-failed', 'Refused.'))
  await settle()
  assert.deepEqual([read().value, read().loading, read().error], ['newest', false, null])

  // The last value stays while it reads again, and loading says it is.
  read().reload()
  await waitFor(() => read().loading, 'loading again')
  assert.equal(read().value, 'newest')
  calls[3].answer('later')
  await waitFor(() => !read().loading, 'the later answer')
  assert.equal(read().value, 'later')
})

// The wait counts from the answer, so a slow one never has another ask behind it, and a refusal of
// any kind doesn't end it. A poll says nothing in loading, or a panel would blink each time.
test('useCallAsksAgainEveryWhile', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const renders: boolean[] = []
  const read = mount(t, () => {
    const found = useCall(bifrost.serviceStatus, { every: 30_000 })
    renders.push(found.loading)
    return found
  })
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  vi.advanceTimersByTime(90_000)
  await asked(1, 'while the first is waiting')
  calls[0].answer([])
  await asked(1, 'at the first answer')
  renders.length = 0
  for (const [index, code] of [...passing, ...access, null].entries()) {
    // too-fast and too-many-calls are a wait of their own, which the 30 seconds already covers.
    vi.advanceTimersByTime(29_999)
    await asked(index + 1, `just before poll ${index + 1}`)
    vi.advanceTimersByTime(1)
    await asked(index + 2, `poll ${index + 1}`)
    if (code === null) calls[index + 1].answer([])
    else calls[index + 1].refuse(refusal(code, 'Refused.'))
    await drain()
    assert.equal(read().error?.code ?? null, code)
  }
  assert.ok(renders.length > 0 && !renders.includes(true), 'a poll never shows as loading')

  // Refresh asks at once and the wait starts again from its answer.
  const before = calls.length
  vi.advanceTimersByTime(20_000)
  signal('refresh', null)
  await asked(before + 1, 'the Refresh')
  vi.advanceTimersByTime(20_000)
  calls[before].answer([])
  await asked(before + 1, 'the old wait, which has gone')
  vi.advanceTimersByTime(30_000)
  await asked(before + 2, 'the wait after the Refresh')
})

// A read that was turned away before it was made goes again by itself without an every too, six
// times at most, and Refresh starts the count again. One that was read and refused doesn't.
test('useCallAsksAgainAfterAReadThatWasTurnedAway', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => [])
  const counted = async (wait: number, count: number, what: string) => {
    vi.advanceTimersByTime(wait)
    await drain()
    assert.equal(calls.length, count, what)
  }
  state.code = 'too-many-calls'
  const read = mount(t, () => useCall(bifrost.sessions))
  await counted(0, 1, 'the first ask')
  assert.equal(read().error?.code, 'too-many-calls')
  await counted(9_999, 1, 'just before the wait ends')
  await counted(1, 2, 'the first retry')
  for (let retry = 2; retry <= 6; retry++) await counted(10_000, retry + 1, `retry ${retry}`)
  await counted(600_000, 7, 'after six')
  signal('refresh', null)
  await counted(0, 8, 'the Refresh')
  state.code = null
  await counted(10_000, 9, 'the retry after the Refresh')
  assert.deepEqual([read().value, read().error], [[], null])
  await counted(600_000, 9, 'once it has an answer')
  state.code = 'call-failed'
  signal('refresh', null)
  await counted(600_000, 10, 'a read that failed')
})

// Bifrost says too-fast without saying for how long, so a quick poll backs off to the 10 seconds
// the Slack hooks wait.
test('useCallWaitsLongerAfterTooFast', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => [])
  const counted = async (wait: number, count: number, what: string) => {
    vi.advanceTimersByTime(wait)
    await drain()
    assert.equal(calls.length, count, what)
  }
  const shown = mount(t, () => {
    const [every, setEvery] = React.useState<number | undefined>(2_000)
    return { ...useCall(bifrost.sessions, every === undefined ? {} : { every }), setEvery }
  })
  await counted(0, 1, 'the first ask')
  for (const code of ['too-fast', 'too-many-calls']) {
    const before = calls.length
    state.code = code
    await counted(2_000, before + 1, `the poll ${code} answers`)
    state.code = null
    await counted(9_999, before + 1, `just before the wait after ${code} ends`)
    await counted(1, before + 2, `the wait after ${code}`)
  }

  // A new every counts from now without asking at once, a second is the shortest there is, and
  // nothing, or something that isn't a wait, stops the polling.
  let count = calls.length
  shown().setEvery(5_000)
  await counted(0, count, 'at the change')
  await counted(4_999, count, 'just before the new wait ends')
  await counted(1, ++count, 'the new wait')
  shown().setEvery(1)
  await counted(0, count, 'at the change to 1')
  await counted(999, count, 'just before the shortest wait ends')
  await counted(1, ++count, 'the shortest wait')
  for (const none of [undefined, 0, -1, Number.NaN]) {
    shown().setEvery(none)
    await counted(0, count, `at the change to ${none}`)
    await counted(600_000, count, `with every ${none}`)
  }
  shown().setEvery(Number.POSITIVE_INFINITY)
  await counted(0, count, 'at the change to Infinity')
  await counted(600_000, count, 'with every Infinity')
})

// Nothing goes on once the component has gone: no poll, no Refresh, and nothing from a reload a
// button still holds.
test('useCallStopsWithItsComponent', async () => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = stand(() => [])
  let reload = () => {}
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Read() {
    reload = useCall(bifrost.sessions, { every: 5_000 }).reload
    return null
  }
  record()
  const root = createRoot()
  root.render(h(Read))
  await drain()
  vi.advanceTimersByTime(5_000)
  await drain()
  assert.equal(calls.length, 2)
  root.render(null)
  await drain()
  vi.advanceTimersByTime(60_000)
  signal('refresh', null)
  reload()
  await drain()
  assert.equal(calls.length, 2)
})

// With deps, what the function reads can change: the old value is never drawn beside the new input,
// not even in the render that changes it, and an answer to the earlier question changes nothing.
test('useCallAsksAgainWhenItsDepsChange', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const drawn: [string, string | undefined, boolean, string | undefined][] = []
  const read = mount(t, () => {
    const [id, setId] = React.useState('A')
    const [, draw] = React.useState(0)
    const found = useCall(() => bifrost.slack.thread(id, '1'), {
      every: 30_000,
      deps: [id, Number.NaN],
    })
    drawn.push([id, textOf(found.value), found.loading, found.error?.code])
    return { ...found, setId, draw }
  })
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  calls[0].answer(pageOf('In A'))
  await asked(1, 'the first answer')
  // A render with the same deps asks nothing, and NaN counts as the same, as it does for React.
  read().draw(1)
  await asked(1, 'another render')
  assert.equal(textOf(read().value), 'In A')

  // The poll for A is on its way when the input changes.
  vi.advanceTimersByTime(30_000)
  await asked(2, 'the poll')
  drawn.length = 0
  read().setId('B')
  await asked(3, 'the new input')
  assert.equal(calls[2].args.channel, 'B')
  calls[1].answer(pageOf('Late, in A'))
  await drain()
  vi.advanceTimersByTime(60_000)
  await asked(3, 'with B on its way, as the wait for A has gone')
  assert.deepEqual(
    new Set(drawn.map(each => JSON.stringify(each))),
    new Set(['["B",null,true,null]']),
  )
  calls[2].refuse(refusal('call-failed', 'Refused.'))
  await drain()
  assert.deepEqual([read().value, read().error?.code], [null, 'call-failed'])

  // Nor does a refusal stay for the next input, and going back asks again rather than remembering.
  drawn.length = 0
  read().setId('A')
  await asked(4, 'going back')
  assert.deepEqual(
    new Set(drawn.map(each => JSON.stringify(each))),
    new Set(['["A",null,true,null]']),
  )
  calls[3].answer(pageOf('In A again'))
  await drain()
  assert.equal(textOf(read().value), 'In A again')
  vi.advanceTimersByTime(30_000)
  await asked(5, 'the polling goes on')
})

// A function written in the component is a new one each render, which doesn't ask again on its own,
// and the newest one is what the next ask makes. A call this Bifrost hasn't got is never made, and
// polling for it would change nothing.
test('useCallTakesAFunctionOrAnAbsentCall', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = stand(() => pageOf('First'))
  const read = mount(t, () => {
    const [ts, setTs] = React.useState('1')
    return { ...useCall(() => bifrost.slack.thread(channel, ts)), setTs }
  })
  await drain()
  assert.equal(textOf(read().value), 'First')
  read().setTs('2')
  await drain()
  assert.equal(calls.length, 1)
  read().reload()
  await drain()
  assert.deepEqual(
    calls.map(([, args]) => args.ts),
    ['1', '2'],
  )

  const none = stand(() => [])
  const { list } = fixtureClient(environment(withoutList())).notes
  const absent = mount(t, () => useCall(list, { every: 1_000 }))
  await drain()
  assert.deepEqual([absent().loading, absent().error?.code], [false, 'not-available-yet'])
  vi.advanceTimersByTime(60_000)
  await drain()
  assert.deepEqual(none, [])
})

// A slip in the function an author hands over is one more way for a read to fail, so it shows as a
// refusal rather than taking the whole panel with it, and the next ask goes ahead.
test('useCallShowsAnyErrorAsARefusal', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  stand(() => [])
  let problem: unknown = null
  const chosen = null as { id: string } | null
  const throwing = mount(t, () =>
    useCall<unknown>(
      () => {
        if (problem === null) return bifrost.sessions()
        if (problem !== 'no channel') throw problem
        // biome-ignore lint/style/noNonNullAssertion: the slip the test is for
        return bifrost.slack.thread(chosen!.id, '1')
      },
      { every: 5_000 },
    ),
  )
  const rejecting = mount(t, () =>
    useCall(async () => {
      await bifrost.sessions()
      if (problem !== null) throw problem
      return 'read'
    }),
  )
  await drain()
  const cases: [unknown, string, RegExp][] = [
    ['no channel', 'call-failed', /null/],
    [new TypeError('Not a function'), 'call-failed', /^Not a function$/],
    [refusal('not-allowed', 'Not from Bifrost'), 'call-failed', /^Not from Bifrost$/],
    ['a string', 'call-failed', /^a string$/],
    [undefined, 'call-failed', /^undefined$/],
    [new BifrostCallError('channel-not-chosen', 'Own'), 'channel-not-chosen', /^Own$/],
  ]
  for (const [thrown, code, message] of cases) {
    problem = thrown
    for (const read of [throwing, rejecting]) {
      read().reload()
      await drain()
      const { error, loading } = read()
      assert.ok(error instanceof BifrostCallError, String(thrown))
      assert.deepEqual([error.code, loading], [code, false])
      if (read === throwing || thrown !== 'no channel') assert.match(error.message, message)
    }
  }
  problem = null
  vi.advanceTimersByTime(5_000)
  await drain()
  assert.deepEqual([throwing().value, throwing().error], [[], null])
})

// null is for a question there's nothing to put in yet, as a null channel is for useSlack, so
// nothing's asked and nothing's wrong. undefined is a call this Bifrost hasn't got.
test('useCallAsksNothingUntilThereIsSomethingToAsk', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = hold()
  const idle = { value: null, loading: false, error: null }
  const drawn: unknown[] = []
  const read = mount(t, () => {
    const [id, setId] = React.useState<string | null>(null)
    const { reload, ...found } = useCall(id && (() => bifrost.slack.thread(id, '1')), {
      every: 30_000,
      deps: [id],
    })
    drawn.push(found)
    return { found, reload, setId }
  })
  const quiet = async (count: number) => {
    read().reload()
    signal('refresh', null)
    vi.advanceTimersByTime(600_000)
    await drain()
    assert.deepEqual([calls.length, read().found], [count, idle])
  }
  await quiet(0)
  drawn.length = 0
  read().setId('')
  await quiet(0)
  read().setId('A')
  await drain()
  assert.deepEqual([calls.length, read().found], [1, { ...idle, loading: true }])
  assert.ok(drawn.every(each => (each as typeof idle).error === null))
  calls[0].answer(pageOf('In A'))
  await drain()
  assert.equal(textOf(read().found.value), 'In A')

  // Going back to nothing drops the answer it had and the one on its way, and the polling.
  read().reload()
  await drain()
  drawn.length = 0
  read().setId(null)
  await drain()
  calls[1].answer(pageOf('Late, in A'))
  await quiet(2)
  assert.deepEqual(new Set(drawn.map(each => JSON.stringify(each))).size, 1)

  // It's the call that says so, whatever the deps are, and what came before never shows again.
  const other = mount(t, () => {
    const [ready, setReady] = React.useState(true)
    const { reload: _, ...found } = useCall(ready && bifrost.usage)
    return { found, setReady }
  })
  await drain()
  calls[2].answer('first')
  await drain()
  assert.equal(other().found.value, 'first')
  other().setReady(false)
  await drain()
  assert.deepEqual(other().found, idle)
  other().setReady(true)
  await drain()
  assert.deepEqual([calls.length, other().found], [4, { ...idle, loading: true }])
})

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
  t.onTestFinished(() => root.render(null))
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
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  let pending = true
  const calls = stand(() => pageOf('Waiting', pending))
  const slack = mount(t, () => useSlack(channel))
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  for (let retry = 1; retry <= 6; retry++) {
    vi.advanceTimersByTime(9_999)
    await asked(retry, `before retry ${retry}`)
    vi.advanceTimersByTime(1)
    await asked(retry + 1, `retry ${retry}`)
  }
  vi.advanceTimersByTime(60_000)
  await asked(7, 'after the sixth retry')

  signal('refresh', null)
  await asked(8, 'the refresh')
  vi.advanceTimersByTime(10_000)
  await asked(9, 'a retry after the refresh')
  // A page that isn't pending stops it.
  pending = false
  vi.advanceTimersByTime(10_000)
  await asked(10, 'the next retry')
  assert.equal(slack().page?.pending, false)
  vi.advanceTimersByTime(60_000)
  await asked(10, 'once the page has come')
})

// The refusals that pass, which keep what a Slack hook holds, and the ones that say the module
// can't read the channel any more, which clear it.
// a-later-code stands for one a later Bifrost has added, which a hook takes as it does call-failed.
const passing = ['too-fast', 'too-many-calls', 'call-failed', 'bad-answer', 'a-later-code']
const access = [
  'not-allowed',
  'module-off',
  'channel-not-chosen',
  'slack-not-connected',
  'channel-not-readable',
]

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

// Bifrost connects to the workspace the module's channels are in, or to another, and either way
// each hook asks once and shows what it's told: an update for a connection names only the channels
// that workspace has, which can be none of the module's. The updates and answers after that bring
// no more asks than they would have, so nothing goes round in a loop.
for (const [what, named, code] of [
  ['another workspace', [], 'channel-not-chosen'],
  ['the same workspace', [channel, otherChannel], null],
  ['a workspace with one of them', [otherChannel], null],
] as [string, string[], string | null][]) {
  test(`useSlackAsksOnceWhenBifrostConnectsTo ${what}`, async t => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const { calls, state } = standOrRefuse(() => pageOf('First'))
    const hooks = [mount(t, () => useSlack(channel)), mount(t, () => useSlack(otherChannel))]
    const none = mount(t, () => useSlack(null))
    const asked = async (count: number, when: string) => {
      await drain()
      const each = [channel, otherChannel].map(
        id => calls.filter(([, args]) => (args as { channel: string }).channel === id).length,
      )
      assert.deepEqual([...each, calls.length], [count, count, count * 2], when)
    }
    await asked(1, 'the first asks')
    state.code = 'slack-not-connected'
    signal('update', { slack: [channel, otherChannel], connection: true })
    await asked(2, 'the Disconnect')
    for (const hook of hooks) {
      assert.deepEqual([hook().page, hook().error?.code], [null, 'slack-not-connected'])
    }

    state.code = code
    signal('update', { slack: named, connection: true })
    await asked(3, 'the connect')
    for (const hook of hooks) {
      assert.deepEqual(
        [textOf(hook().page), hook().error?.code],
        [code === null ? 'First' : undefined, code ?? undefined],
      )
    }
    vi.advanceTimersByTime(600_000)
    signal('update', { slack: [] })
    await asked(3, 'ten minutes later')
    assert.deepEqual([none().page, none().error, none().loading], [null, null, false])
  })
}

// too-fast and too-many-calls never reached Bifrost's reader, so they don't stop the asking
// again while the page is pending, as Bifrost's update may still be lost. call-failed says the
// read has ended, so the next ask is a minute off, and an access refusal stops it.
test('aPassingRefusalDoesntStopAskingAgain', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => pageOf('Waiting', true))
  const slack = mount(t, () => useSlack(channel))
  const asked = async (count: number, what: string) => {
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(1, 'the first ask')
  state.code = 'too-fast'
  vi.advanceTimersByTime(10_000)
  await asked(2, 'the first retry')
  assert.deepEqual([textOf(slack().page), slack().error?.code], ['Waiting', 'too-fast'])
  state.code = 'too-many-calls'
  vi.advanceTimersByTime(10_000)
  await asked(3, 'a retry after too-fast')
  vi.advanceTimersByTime(10_000)
  await asked(4, 'a retry after too-many-calls')
  state.code = 'call-failed'
  vi.advanceTimersByTime(10_000)
  await asked(5, 'the retry Slack fails')
  assert.deepEqual([textOf(slack().page), slack().error?.code], ['Waiting', 'call-failed'])
  vi.advanceTimersByTime(59_999)
  await asked(5, 'nearly a minute after call-failed')

  state.code = null
  signal('refresh', null)
  await asked(6, 'the Refresh')
  state.code = 'channel-not-chosen'
  vi.advanceTimersByTime(10_000)
  await asked(7, 'the retry the access refusal answers')
  assert.equal(slack().page, null)
  vi.advanceTimersByTime(60_000)
  await asked(7, 'after the access refusal')
})

// The first read asks again too when it's turned away, though there's no page yet to be pending.
test('useSlackAsksAgainAfterAFirstReadThatWasTurnedAway', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => pageOf('First'))
  state.code = 'too-many-calls'
  const slack = mount(t, () => useSlack(channel))
  await drain()
  assert.deepEqual([calls.length, slack().error?.code], [1, 'too-many-calls'])
  vi.advanceTimersByTime(10_000)
  await drain()
  state.code = null
  vi.advanceTimersByTime(10_000)
  await drain()
  assert.deepEqual([calls.length, textOf(slack().page), slack().error], [3, 'First', null])
  vi.advanceTimersByTime(600_000)
  await drain()
  assert.equal(calls.length, 3)
})

// A panel left open gets over a Slack that was down without anybody pressing Refresh. Each wait is
// twice the last, up to 16 minutes, also when each ask first gets a pending page and hears of the
// failure from the update for it, as it does in Bifrost. A page that's been read, or a Refresh,
// starts the waits again from a minute.
test('useSlackTriesAgainAfterLongerAndLongerWaits', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  let page = pageOf('Waiting', true)
  const { calls, state } = standOrRefuse(() => page)
  const slack = mount(t, () => useSlack(channel))
  // The update for the read that's just failed, which finds call-failed and starts the next wait.
  const fails = async () => {
    await drain()
    state.code = 'call-failed'
    signal('update', { slack: [channel] })
    await drain()
    assert.deepEqual([textOf(slack().page), slack().error?.code], ['Waiting', 'call-failed'])
    state.code = null
  }
  const waits = async (minutes: number) => {
    const before = calls.length
    vi.advanceTimersByTime(minutes * 60_000 - 1)
    await drain()
    assert.equal(calls.length, before, `just before ${minutes} minutes`)
    vi.advanceTimersByTime(1)
    await drain()
    assert.equal(calls.length, before + 1, `after ${minutes} minutes`)
  }
  await fails()
  for (const minutes of [1, 2, 4, 8, 16, 16]) {
    await waits(minutes)
    await fails()
  }
  signal('refresh', null)
  await fails()
  await waits(1)
  await fails()

  page = pageOf('Read')
  await waits(2)
  assert.deepEqual([textOf(slack().page), slack().error], ['Read', null])
  vi.advanceTimersByTime(3_600_000)
  await drain()
  page = pageOf('Waiting', true)
  signal('update', { slack: [channel] })
  await fails()
  await waits(1)
})

// F1: a Slack that keeps failing can't keep a read loop going. Hooks on two channels whose reads
// Slack fails get call-failed when the update for the failed read wakes them, keep their pages
// with the error, and don't ask any sooner however many updates come, until Refresh, reload or
// another channel. A hook whose page is pending is still woken by its update (I1).
test('aFailedReadTakesNoNoticeOfUpdates', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const { calls, state } = standOrRefuse(() => pageOf('Waiting', true))
  let latest: ReturnType<typeof useSlack> | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Moving({ id }: { id: string }) {
    latest = useSlack(id)
    return null
  }
  record()
  const root = createRoot()
  t.onTestFinished(() => root.render(null))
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
  for (let round = 0; round < 10; round++) {
    signal('update', both)
    signal('update', { slack: [otherChannel] })
    vi.advanceTimersByTime(5_000)
  }
  await asked(9, 'updates for most of a minute')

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
  vi.advanceTimersByTime(50_000)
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

// What this client makes of a signal from a later Bifrost. Once it's built into somebody's module
// it can't be changed, so anything it doesn't know has to do no more than what's here.
describe('aLaterBifrostsSignalsDoNoHarm', () => {
  test('oneItHasNeverHeardOfReachesNobody', t => {
    const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
    const heard: string[] = []
    for (const name of ['refresh', 'panels', 'focus', 'update'] as const) {
      t.onTestFinished(onSignal(name, () => heard.push(name)))
    }
    for (const name of ['closing', 'slackPosted', '__proto__', 'constructor', '']) {
      for (const value of [null, 'main', ['main'], { slack: [channel] }]) signal(name, value)
    }
    assert.deepEqual([heard, errors.mock.calls], [[], []])
  })

  // One that trips over a key it doesn't know is only heard of in the log.
  test('aListenerGetsTheValueWholeAndOneThatThrowsStopsNobody', t => {
    const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
    const heard: Json[] = []
    const strict = onSignal('update', value => {
      for (const key of Object.keys(value as object)) {
        if (!['slack', 'connection', 'chosen'].includes(key)) throw new Error(`What's ${key}?`)
      }
    })
    const other = onSignal('update', value => heard.push(value))
    t.onTestFinished(() => {
      strict()
      other()
    })
    const later = { slack: [channel], users: ['U0USERE01'] }
    signal('update', later)
    assert.deepEqual(heard, [later])
    assert.equal(errors.mock.calls.length, 1)
  })

  // The calls each one costs, as slack.history, slack.channels and slack.user, whose name is still
  // to come, as one that's known is never asked for again. Today's Bifrost always names a channel,
  // so an update that names none and doesn't say what the module can read has changed is about a
  // key these hooks don't know, and costs nothing.
  const cases: [string, string, Json, [number, number, number]][] = [
    ['a signal it has never heard of', 'slackPosted', { channel }, [0, 0, 0]],
    ["today's update", 'update', { slack: [channel] }, [1, 1, 1]],
    ["today's update for another channel", 'update', { slack: [otherChannel] }, [0, 1, 1]],
    ['a change of channels', 'update', { slack: [], chosen: true }, [0, 1, 1]],
    ['a change of connection', 'update', { slack: [], connection: true }, [1, 1, 1]],
    ['an update with a key more', 'update', { slack: [channel], users: [] }, [1, 1, 1]],
    ['an update with another chosen', 'update', { slack: [], chosen: 'later' }, [0, 0, 0]],
    ['an update about something else', 'update', { slack: [], github: ['a/b'] }, [0, 0, 0]],
    ['an update with no slack', 'update', { github: ['a/b'] }, [0, 0, 0]],
    ['a refresh with a value', 'refresh', { why: 'later' }, [1, 1, 1]],
    ['panels of another type', 'panels', { open: ['main'] }, [0, 0, 0]],
    ['a focus of another type', 'focus', { panel: 'main' }, [0, 0, 0]],
  ]
  for (const [what, name, value, extra] of cases) {
    test(`theHooksGoOnAfter ${what}`, async t => {
      const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
      const { calls } = standOrRefuse(args => {
        if (args.channel !== undefined) return pageOf('First')
        if (args.id === undefined) return [{ id: channel, name: 'team-chat' }]
        throw refusal('too-fast', 'Slow down')
      })
      const slack = mount(t, () => useSlack(channel))
      const list = mount(t, () => useSlackChannels())
      mount(t, () => useSlackUser('U0USERF01'))
      const read = () => !slack().loading && !list().loading
      await waitFor(read, 'the first reads')
      await settle()
      const asked = () =>
        ['slack.history', 'slack.channels', 'slack.user'].map(
          each => calls.filter(([called]) => called === each).length,
        )
      const before = asked()
      signal(name, value)
      await settle()
      await waitFor(read, 'the reads after it')
      assert.deepEqual(
        asked().map((count, index) => count - before[index]),
        extra,
      )
      assert.equal(textOf(slack().page), 'First')
      assert.deepEqual([slack().error, list().error, errors.mock.calls], [null, null, []])
    })
  }
})

// Unmounting, or moving to another channel, stops the retry that was waiting, so the old channel
// is never asked for again.
test('theRetryStopsOnUnmountAndOnANewChannel', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const calls = stand((_, args) => pageOf('Waiting', args.channel === channel))
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe({ id }: { id: string }) {
    useSlack(id)
    return null
  }
  record()
  const root = createRoot()
  t.onTestFinished(() => root.render(null))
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
  vi.advanceTimersByTime(60_000)
  await asked([channel, otherChannel], 'a minute after the new channel')

  root.render(h(Probe, { id: channel }))
  await asked([channel, otherChannel, channel], 'back to the first channel')
  root.render(null)
  vi.advanceTimersByTime(60_000)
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

// reload asks as Refresh does, so a button beside the error can start a failed list again.
test('useSlackChannelsReloadsWhenItsAsked', async t => {
  const channels = [{ id: channel, name: 'team-chat' }]
  const { calls, state } = standOrRefuse(() => channels)
  state.code = 'call-failed'
  const list = mount(t, () => useSlackChannels())
  await waitFor(() => list().error?.code === 'call-failed', 'the failed read')
  state.code = null
  const { reload } = list()
  reload()
  await waitFor(() => list().error === null, 'the channels after reload')
  assert.deepEqual(list().channels, channels)
  assert.equal(calls.length, 2)
  assert.equal(list().reload, reload)
})

// Bifrost answers slack.channels with too-fast while it waits its turn for the channels' names,
// and that wait sends no update, so the list asks again by itself every 10 s, six times at most,
// as useSlack does for a pending page. too-many-calls does the same, a refresh starts the count
// again, and the asking stops once the channels come or Slack fails the read.
test('useSlackChannelsAsksAgainAfterTooFast', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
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
    vi.advanceTimersByTime(9_999)
    await asked(retry, `before retry ${retry}`)
    vi.advanceTimersByTime(1)
    await asked(retry + 1, `retry ${retry}`)
  }
  vi.advanceTimersByTime(60_000)
  await asked(7, 'after the sixth retry')
  assert.equal(list().error?.code, 'too-fast')

  signal('refresh', null)
  await asked(8, 'the refresh')
  state.code = 'too-many-calls'
  vi.advanceTimersByTime(10_000)
  await asked(9, 'a retry after the refresh')
  state.code = null
  vi.advanceTimersByTime(10_000)
  await asked(10, 'a retry after too-many-calls')
  assert.deepEqual([list().channels, list().error], [channels, null])
  vi.advanceTimersByTime(60_000)
  await asked(10, 'once the channels have come')

  state.code = 'call-failed'
  signal('refresh', null)
  await asked(11, 'the refresh Slack fails')
  vi.advanceTimersByTime(60_000)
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
  // The name that was known is asked for again too, as whoever it's of may be nobody the module can
  // ask about now.
  assert.deepEqual(asked(), [4, 4, 3])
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
// while the card that shows it stays. One that's found is only asked for again on Refresh, as
// people change theirs, and the old one shows until the answer.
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
  signal('update', { slack: [channel] })
  await settle()
  assert.equal(calls.length, 3)
  signal('refresh', null)
  await waitFor(() => calls.length === 4, 'the lookup of a name it knows')
  assert.equal(name(), 'user-c')
  calls[3].answer({ id: userC, name: 'new-c' })
  await waitFor(() => name() === 'new-c', 'the new name')
  signal('refresh', null)
  await waitFor(() => calls.length === 5, 'the next lookup')
  calls[4].answer(null)
  await settle()
  assert.equal(name(), 'new-c')
  assert.deepEqual(
    calls.map(call => [call.name, call.args]),
    Array.from({ length: 5 }, () => ['slack.user', { id: userC }]),
  )
})

// Bifrost gives null when it's still waiting its turn to read Slack, and no update tells of the
// name once it's there, so the hook asks again by itself, six times at most and once a person.
test('useSlackUserAsksAgainByItselfAfterANull', async t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  const [found, lost] = ['U0LATE001', 'U0LOST001']
  let known = false
  const calls = stand((_, { id }) => (known && id === found ? { id, name: 'user-late' } : null))
  const names = [found, found, lost].map(id => mount(t, () => useSlackUser(id)))
  const asked = async (wait: number, count: number, what: string) => {
    vi.advanceTimersByTime(wait)
    await drain()
    assert.equal(calls.length, count, what)
  }
  await asked(0, 2, 'the first lookups')
  await asked(9_999, 2, 'just before the wait ends')
  known = true
  await asked(1, 4, 'the first retry')
  assert.deepEqual(
    names.map(name => name()),
    ['user-late', 'user-late', null],
  )
  for (let retry = 2; retry <= 6; retry++) await asked(10_000, retry + 3, `retry ${retry}`)
  await asked(600_000, 9, 'after six')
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

// What changes what the module can read: Slack disconnecting, another workspace connecting, and the
// user taking a channel away or turning slack-read off, which come as the same update.
const accessChanges: [string, Json][] = [
  ['a Disconnect', { slack: [channel], connection: true }],
  ['another workspace', { slack: [], connection: true }],
  ['an untick or slack-read off', { slack: [channel], chosen: true }],
]
for (const [index, [what, value]] of accessChanges.entries()) {
  const user = (letter: string) => `U0ACC${letter}00${index}`

  // A name that's known goes at once, for the component that looked it up and for one that found
  // it there, and it's asked for again, once however many show it. A refusal leaves it empty, and
  // the next workspace's name for the same id is the one that shows.
  test(`useSlackUserForgetsItsNamesAfter ${what}`, async t => {
    const calls = hold()
    const id = user('A')
    const first = mount(t, () => useSlackUser(id))
    await waitFor(() => calls.length === 1, 'the lookup')
    calls[0].answer({ id, name: 'user-a' })
    await waitFor(() => first() === 'user-a', 'the name')
    const second = mount(t, () => useSlackUser(id))
    assert.equal(second(), 'user-a')

    signal('update', value)
    await waitFor(() => calls.length === 2, 'the lookup after the change')
    await settle()
    assert.deepEqual([first(), second(), calls.length], [null, null, 2])
    calls[1].refuse(refusal('slack-not-connected', 'Not connected.'))
    await settle()
    assert.deepEqual([first(), second()], [null, null])
    // One that comes later finds nothing kept either.
    const third = mount(t, () => useSlackUser(id))
    await waitFor(() => calls.length === 3, 'the lookup of a new component')
    assert.equal(third(), null)
    calls[2].answer(null)
    await settle()

    signal('update', { slack: [], connection: true })
    await waitFor(() => calls.length === 4, 'the lookup in the next workspace')
    calls[3].answer({ id, name: 'user-b' })
    await waitFor(() => first() === 'user-b' && third() === 'user-b', 'its name there')
  })

  // A lookup from before the change that's answered after it fills nothing in, whether the new one
  // is still out or has been answered, and its failure doesn't stop the asking either.
  test(`anOldLookupFillsNothingInAfter ${what}`, async t => {
    const calls = hold()
    const [a, b, c] = [user('B'), user('C'), user('D')]
    const names = [a, b, c].map(id => mount(t, () => useSlackUser(id)))
    await waitFor(() => calls.length === 3, 'the lookups')
    signal('update', value)
    await waitFor(() => calls.length === 4, 'the first lookup after the change')
    calls[0].answer({ id: a, name: 'old-a' })
    await waitFor(() => calls.length === 5, 'the second')
    calls[1].refuse(refusal('call-failed', 'Failed.'))
    await waitFor(() => calls.length === 6, 'the third')
    await settle()
    assert.deepEqual(
      names.map(name => name()),
      [null, null, null],
    )
    calls[5].answer({ id: c, name: 'new-c' })
    await waitFor(() => names[2]?.() === 'new-c', 'the new name')
    calls[2].answer({ id: c, name: 'old-c' })
    calls[3].answer(null)
    calls[4].answer(null)
    await settle()
    assert.deepEqual(
      names.map(name => name()),
      [null, null, 'new-c'],
    )
    // b's old failure said nothing about now, so an update still has it asked for.
    signal('update', { slack: [channel] })
    await waitFor(() => calls.length === 8, 'the lookups on an update')
    assert.deepEqual(
      calls.slice(3).map(call => call.args.id),
      [a, b, c, a, b],
    )
    for (const call of calls.slice(6)) call.answer(null)
    await settle()
  })

  // A lookup from before that fails once the new one has been answered with no name doesn't count
  // as the new one's failure, so an update still has the name asked for.
  test(`anOldFailureStopsNoAskingAfter ${what}`, async t => {
    const calls = hold()
    const id = user('F')
    const name = mount(t, () => useSlackUser(id))
    await waitFor(() => calls.length === 1, 'the lookup')
    signal('update', value)
    await waitFor(() => calls.length === 2, 'the lookup after the change')
    calls[1].answer(null)
    await settle()
    calls[0].refuse(refusal('call-failed', 'Failed.'))
    await settle()
    signal('update', { slack: [channel] })
    await waitFor(() => calls.length === 3, 'the lookup on an update')
    calls[2].answer({ id, name: 'user-a' })
    await waitFor(() => name() === 'user-a', 'the name')
  })

  // A lookup from before that ends leaves the new one in its place, so a component that comes
  // meanwhile shares it rather than make a call of its own.
  test(`anOldLookupLeavesTheNewOneSharedAfter ${what}`, async t => {
    const calls = hold()
    const id = user('G')
    const first = mount(t, () => useSlackUser(id))
    await waitFor(() => calls.length === 1, 'the lookup')
    signal('update', value)
    await waitFor(() => calls.length === 2, 'the lookup after the change')
    calls[0].answer(null)
    await settle()
    const second = mount(t, () => useSlackUser(id))
    await settle()
    const asked = calls.length
    for (const call of calls.slice(1)) call.answer({ id, name: 'user-a' })
    await waitFor(() => first() === 'user-a' && second() === 'user-a', 'the name')
    assert.equal(asked, 2)
  })

  // Lookups still waiting their turn when it changes never go out, as the hooks have asked again
  // since. The new ones keep to four at a time with the old ones that are still out.
  test(`aQueuedLookupDoesntGoOutAfter ${what}`, async t => {
    const calls = hold()
    const ids = Array.from({ length: 6 }, (_, each) => `${user('E')}${each}`)
    const names = ids.map(id => mount(t, () => useSlackUser(id)))
    await waitFor(() => calls.length === 4, 'four lookups')
    signal('update', value)
    await settle()
    assert.equal(calls.length, 4)
    for (const call of calls.slice(0, 4)) call.answer({ id: call.args.id, name: 'old' })
    await waitFor(() => calls.length === 8, 'four new lookups')
    await settle()
    assert.equal(calls.length, 8)
    for (const call of calls.slice(4, 8)) call.answer({ id: call.args.id, name: 'new' })
    await waitFor(() => calls.length === 10, 'the last two')
    for (const call of calls.slice(8)) call.answer({ id: call.args.id, name: 'new' })
    await waitFor(() => names.every(name => name() === 'new'), 'every name')
    assert.deepEqual(
      calls.slice(4).map(call => call.args.id),
      ids,
    )
  })

  // What a page and the list held goes at once, while the next ask is still out, and a refusal
  // that never got to a read, or one Slack failed, doesn't bring it back. The first is asked again
  // by itself, as nothing else would come to fill the panel in.
  test(`thePageAndTheListGoAtOnceAfter ${what}`, async t => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const calls = hold()
    const slack = mount(t, () => useSlack(channel))
    const list = mount(t, () => useSlackChannels())
    await drain()
    const answer = (from: number, text: string) => {
      for (const call of calls.slice(from)) {
        call.answer(call.name === 'slack.history' ? pageOf(text) : [{ id: channel, name: text }])
      }
    }
    const shown = () => [textOf(slack().page), list().channels[0]?.name]
    const refuse = (from: number, code: string) => {
      for (const call of calls.slice(from)) call.refuse(refusal(code, 'Refused.'))
    }
    answer(0, 'First')
    await drain()
    assert.deepEqual(shown(), ['First', 'First'])

    signal('update', { ...(value as object), slack: [channel] })
    await drain()
    assert.equal(calls.length, 4)
    assert.deepEqual(shown(), [undefined, undefined])
    assert.deepEqual([slack().loading, list().loading], [true, true])
    refuse(2, 'too-fast')
    await drain()
    assert.deepEqual(shown(), [undefined, undefined])
    vi.advanceTimersByTime(10_000)
    await drain()
    assert.equal(calls.length, 6)
    answer(4, 'Second')
    await drain()
    assert.deepEqual(shown(), ['Second', 'Second'])

    signal('update', { ...(value as object), slack: [channel] })
    await drain()
    refuse(6, 'call-failed')
    await drain()
    assert.deepEqual(shown(), [undefined, undefined])
    assert.deepEqual([slack().error?.code, list().error?.code], ['call-failed', 'call-failed'])
    vi.advanceTimersByTime(59_999)
    await drain()
    assert.equal(calls.length, 8)
  })
}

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

// The client from the host inventory. A call above the framework baseline is only on bifrost when
// the host lists it, so a guarded fallback makes no call. Every real call is in the baseline
// today, so these tests use the protocol fixture's notes, whose notes.list came at notes 2, made
// against a baseline with notes at 1. fixtures/generated holds the generator's own files for it.
const protocolTests = join(import.meta.dirname, '..', '..', 'protocol', 'test')
const golden = (name: string) => readFileSync(join(protocolTests, 'golden', name), 'utf8')

// The fixture's inventory as a host on notes 2 sends it, which the generator wrote for it.
const fullInventory = JSON.parse(golden('client-catalogue.json.golden')).inventory as {
  schema: number
  capabilities: Record<string, { revision: number; calls: Record<string, string[]> }>
}

// The inventory with the changes given, made from a fresh copy each time.
function inventoryWith(
  change: (capabilities: typeof fullInventory.capabilities) => void,
  schema = fullInventory.schema,
) {
  const copy = structuredClone(fullInventory)
  change(copy.capabilities)
  return { schema, capabilities: copy.capabilities }
}

const withoutList = () =>
  inventoryWith(capabilities => {
    delete capabilities.notes.calls['notes.list']
  })

// What __bifrostEnvironment holds, with the inventory given when there is one.
const environment = (inventory?: unknown) =>
  inventory === undefined
    ? { locale: 'en-GB', timeZone: 'UTC' }
    : { locale: 'en-GB', timeZone: 'UTC', inventory }

// The fixture's notes calls and bifrost.host for a host with the environment given, as calls.ts
// makes the real ones. host is typed with the real capability names, which the fixture's aren't,
// so here it takes any name.
function fixtureClient(given: unknown) {
  const support = readSupport(given, fixtureBaseline)
  const about = hostFrom(support) as { readonly revision: (name: string) => number | undefined }
  return { notes: notesCalls(call, support), host: about, support }
}

test('theFixtureClientIsTheGeneratorsOwn', () => {
  for (const name of ['notes.ts', 'baseline.ts']) {
    const copy = readFileSync(join(import.meta.dirname, 'fixtures', 'generated', name), 'utf8')
    assert.equal(copy, golden(`client-${name}.golden`), name)
  }
  // slack.ts, board.ts and notes-later.ts are from the fixture's next step, whose slack.history,
  // board.cards and notes.list have later options and whose baseline is the same, and the -at2 and
  // -at3 files are that step made against framework baselines with slack at 2 and at 3.
  const copies = [
    ['slack.ts', 'later-client-slack.ts.golden'],
    ['board.ts', 'later-client-board.ts.golden'],
    ['notes-later.ts', 'later-client-notes.ts.golden'],
    ['slack-at2.ts', 'later-at2-client-slack.ts.golden'],
    ['baseline-at2.ts', 'later-at2-client-baseline.ts.golden'],
    ['slack-at3.ts', 'later-at3-client-slack.ts.golden'],
    ['baseline-at3.ts', 'later-at3-client-baseline.ts.golden'],
  ]
  for (const [name, from] of copies) {
    const copy = readFileSync(join(import.meta.dirname, 'fixtures', 'generated', name), 'utf8')
    assert.equal(copy, golden(from), name)
  }
})

// With the whole inventory every call is there and goes out under its wire name, and the host's
// revision is the inventory's.
test('withAFullInventoryEveryCallIsThere', async () => {
  const calls = stand(() => [])
  const { notes, host: fixtureHost, support } = fixtureClient(environment(fullInventory))
  assert.deepEqual(Object.keys(notes).sort(), ['list', 'tidy', 'write'])
  assert.ok(Object.isFrozen(notes))
  await notes.list?.({ limit: 5 })
  assert.deepEqual(calls, [['notes.list', { limit: 5 }]])
  assert.equal(fixtureHost.revision('notes'), 2)
  assert.equal(fixtureHost.revision('slack'), 1)
  assert.equal(support.hasArg('notes.list', 'limit'), true)
  assert.equal(support.hasArg('notes.list', 'cursor'), false)
  assert.equal(support.hasArg('notes.lost', 'limit'), false)
})

// A call the host lists and the SDK doesn't know isn't put on bifrost, as only the SDK's own
// calls are.
test('aCallTheHostHasAndTheSdkDoesntKnowIsNeverExposed', () => {
  const inventory = inventoryWith(capabilities => {
    capabilities.notes.calls['notes.search'] = ['query']
    capabilities.extra = { revision: 1, calls: { 'extra.go': [] } }
  })
  const { notes, support } = fixtureClient(environment(inventory))
  assert.deepEqual(Object.keys(notes).sort(), ['list', 'tidy', 'write'])
  assert.equal('search' in notes, false)
  assert.equal(support.has('notes.search'), true)
})

// A call the host doesn't list isn't on the object at all, not even as undefined, so a module's
// guarded fallback runs without a call. The host still has notes 2, which revision says.
test('aCallTheInventoryLeavesOutIsntThere', async () => {
  const calls = stand(() => [])
  const { notes, host: fixtureHost } = fixtureClient(environment(withoutList()))
  assert.equal('list' in notes, false)
  assert.deepEqual(Object.keys(notes).sort(), ['tidy', 'write'])
  const list = notes.list
  const shown = list ? await list() : 'only the notes it already has'
  assert.equal(shown, 'only the notes it already has')
  assert.deepEqual(calls, [])
  assert.equal(fixtureHost.revision('notes'), 2)
})

// With no inventory, from a Bifrost that sends none or a runner of the author's own, or with one
// this SDK can't read, the SDK assumes the baseline: notes 1, so notes.list isn't there, and each
// revision is the baseline's.
test('withNoInventoryOrAnUnknownOneOnlyTheBaselineIsThere', () => {
  const unknown = inventoryWith(() => {}, fullInventory.schema + 1)
  const cases: [string, unknown][] = [
    ['no environment', undefined],
    ['no inventory', environment()],
    ['a newer schema', environment(unknown)],
    ['no schema', environment({ capabilities: fullInventory.capabilities })],
    ['no capabilities', environment({ schema: fullInventory.schema })],
    ['null', environment(null)],
    ['text', environment('inventory')],
    ["an environment that isn't one", 'en-GB'],
  ]
  for (const [what, given] of cases) {
    const { notes, host: fixtureHost, support } = fixtureClient(given)
    assert.deepEqual(Object.keys(notes).sort(), ['tidy', 'write'], what)
    assert.equal(fixtureHost.revision('notes'), 1, what)
    assert.equal(fixtureHost.revision('board'), 1, what)
    assert.equal(fixtureHost.revision('github'), undefined, what)
    assert.equal(support.has('notes.list'), false, what)
    assert.equal(support.hasArg('notes.write', 'topic'), true, what)
  }
})

// The real client's limits, on a host whose notify entry is the one given.
const limitsWith = (notify: unknown) =>
  readLimits(environment({ schema: 1, capabilities: { notify } }))

// Each limit is the host's own when its inventory gives one that makes sense, higher or lower than
// the SDK knew, and the baseline's when it doesn't, one at a time, so a module is never left with
// no number to size what it sends by, or with one that amounts to no limit.
describe('limitsComeFromTheHostElseTheBaseline', () => {
  test('theHostsValueIsUsedAndEveryOtherStaysTheBaselines', () => {
    const given = limitsWith({ revision: 2, calls: {}, limits: { notifyBody: 500 } })
    assert.deepEqual(given, { ...baselineLimits, notifyBody: 500 })
    assert.ok(Object.isFrozen(given))
    const whole = readLimits(environment(catalogue.inventory))
    const named = Object.values(catalogue.inventory.capabilities).map(each => each.limits)
    assert.deepEqual(whole, Object.assign({}, ...named))
  })

  // No Bifrost has a limit below the baseline. If one ever did, it'd be the cap it keeps, so
  // sending less is what gets the call taken.
  test('aLowerValueIsUsedToo', () => {
    assert.equal(
      limitsWith({ revision: 1, calls: {}, limits: { notifyBody: 100 } }).notifyBody,
      100,
    )
  })

  test.each([
    ['nothing', undefined],
    ['null', null],
    ['text', '500'],
    ['true', true],
    ['a list', [500]],
    ['a range', { max: 500 }],
    ['a fraction', 299.5],
    ['a negative number', -1],
    ['zero, which a module could never split its text by', 0],
    ['a number too big to count by', 1e300],
    ['a number JSON reads as infinite', Number.POSITIVE_INFINITY],
  ])('%s falls back for that one alone', (_, value) => {
    const given = limitsWith({
      revision: 1,
      calls: {},
      limits: { notifyTitle: 90, notifyBody: value },
    })
    assert.deepEqual(given, { ...baselineLimits, notifyTitle: 90 })
  })

  test('aLimitItDoesntKnowOrInAnotherCapabilitysEntryIsLeftOut', () => {
    const limits = JSON.parse('{"notifySound":9,"jobPrompt":9,"__proto__":{"notifyBody":9}}')
    assert.deepEqual(limitsWith({ revision: 1, calls: {}, limits }), baselineLimits)
  })

  test.each([
    ['no environment', undefined],
    ['no inventory', environment()],
    ['a newer schema', environment({ ...catalogue.inventory, schema: 2 })],
    ['no capabilities', environment({ schema: 1 })],
    ['an entry with no limits', environment({ schema: 1, capabilities: { notify: {} } })],
    ['limits as null', environment({ schema: 1, capabilities: { notify: { limits: null } } })],
    ['limits as text', environment({ schema: 1, capabilities: { notify: { limits: 'x' } } })],
    ['a capability as null', environment({ schema: 1, capabilities: { notify: null } })],
  ])('with %s they are all the baseline', (_, given) => {
    assert.deepEqual(readLimits(given), baselineLimits)
  })

  // A limit from after the baseline has no value to fall back on, so it's only there when the host
  // gives it.
  test('aLaterLimitIsOnlyThereWhenTheHostGivesIt', () => {
    const { notifyBody: _, ...assumed } = baselineLimits
    const read = (limits: object) =>
      readLimits(
        environment({ schema: 1, capabilities: { notify: { limits } } }),
        assumed as ClientLimits,
      )
    assert.equal('notifyBody' in read({}), false)
    assert.equal('notifyBody' in read({ notifyBody: 'long' }), false)
    assert.equal(read({ notifyBody: 300 }).notifyBody, 300)
    assert.deepEqual(Object.keys(baselineLimits).sort(), Object.keys(limitCapabilities).sort())
  })
})

// One bundle, built once with this SDK, sizes what it sends by the Bifrost it's running on, so a
// limit raised after it was built is one it can use, with no rebuild.
test('aRaisedLimitWorksInAModuleBuiltEarlier', async () => {
  const code = await bundle(`
    import { bifrost, limits } from '../src/client/index.ts'
    bifrost.notify('Hi', 'a'.repeat(limits.notifyBody)).catch(() => {})
    console.log(Object.keys(limits).length, Object.isFrozen(limits))
  `)
  const { notify, ...others } = catalogue.inventory.capabilities
  const sent = async (inventory: RunOptions['inventory']) => {
    const given = inventory === undefined ? {} : { inventory }
    const run = runModule(code, { manifest: { panels: [{ id: 'main' }] }, ...given })
    await run.settle()
    // The baseline's and callArgsBytes, which the module host gives rather than an inventory.
    assert.deepEqual(run.logs, [`${Object.keys(baselineLimits).length + 1} true`])
    const [made] = run.calls
    assert.ok(made)
    return (made.args as { body: string }).body.length
  }
  const withBody = (notifyBody: number) => ({
    schema: 1,
    capabilities: { ...others, notify: { ...notify, limits: { ...notify.limits, notifyBody } } },
  })
  assert.equal(await sent(withBody(500)), 500)
  assert.equal(await sent(withBody(100)), 100)
  assert.equal(await sent(undefined), notify.limits.notifyBody)
  assert.equal(await sent('none'), baselineLimits.notifyBody)
})

// A call's entry is a list of text, which can be empty. Anything else is a call the host doesn't
// have, and a revision that isn't a whole number from 1 isn't one the SDK believes, while the
// valid entries beside them stay.
test('aMalformedEntryIsIgnoredAndItsValidSiblingsStay', async () => {
  const calls = stand(() => [])
  const valid = inventoryWith(capabilities => {
    capabilities.notes.calls['notes.list'] = []
  })
  const empty = fixtureClient(environment(valid))
  assert.deepEqual(Object.keys(empty.notes).sort(), ['list', 'tidy', 'write'])
  assert.equal(empty.support.hasArg('notes.list', 'limit'), false)
  await empty.notes.list?.()
  assert.deepEqual(calls, [['notes.list', {}]])

  const malformed: [string, unknown][] = [
    ['null', null],
    ['false', false],
    ['true', true],
    ['0', 0],
    ['text', 'limit'],
    ['an object', { limit: true }],
    ['a number in the list', ['limit', 3]],
    ['null in the list', ['limit', null]],
    ['a nested list', [['limit']]],
  ]
  for (const [what, entry] of malformed) {
    const inventory = inventoryWith(capabilities => {
      capabilities.notes.calls = {
        ...capabilities.notes.calls,
        'notes.list': entry as string[],
        'notes.tidy': ['state'],
      }
    })
    const { notes, host: fixtureHost, support } = fixtureClient(environment(inventory))
    assert.equal('list' in notes, false, what)
    assert.deepEqual(Object.keys(notes).sort(), ['tidy', 'write'], what)
    assert.equal(support.has('notes.list'), false, what)
    assert.equal(support.has('notes.tidy'), true, what)
    assert.equal(support.hasArg('notes.tidy', 'state'), true, what)
    assert.equal(fixtureHost.revision('notes'), 2, what)
    const list = notes.list
    assert.equal(list ? await list() : 'the notes it already has', 'the notes it already has', what)
  }
  assert.deepEqual(calls, [['notes.list', {}]])
})

// Both entries the review found, which the SDK took as notes.list being there.
test('theEntriesTheReviewFoundDontMakeNotesListThere', () => {
  const entries: [string, unknown][] = [
    [
      'a null entry',
      {
        schema: fullInventory.schema,
        capabilities: { notes: { revision: 2, calls: { 'notes.list': null } } },
      },
    ],
    [
      'a negative revision and a false entry',
      {
        schema: fullInventory.schema,
        capabilities: { notes: { revision: -2, calls: { 'notes.list': false } } },
      },
    ],
  ]
  for (const [what, inventory] of entries) {
    const { notes, host: fixtureHost, support } = fixtureClient(environment(inventory))
    assert.equal(support.has('notes.list'), false, what)
    assert.equal('list' in notes, false, what)
    assert.notEqual(fixtureHost.revision('notes'), -2, what)
  }
  const { host: negative } = fixtureClient(environment(entries[1][1]))
  assert.equal(negative.revision('notes'), undefined)
  // The same entries under a schema this SDK doesn't read leave the baseline as it is.
  const unknown = { ...(entries[0][1] as object), schema: fullInventory.schema + 1 }
  assert.equal(fixtureClient(environment(unknown)).host.revision('notes'), 1)
})

// A revision is a whole number from 1: anything else is left out, and the capability's valid calls
// stay.
test('aRevisionThatIsNotAWholeNumberFromOneIsIgnored', () => {
  for (const revision of [0, -1, 1.5, NaN, Infinity, '2', null, true, [2], {}]) {
    const inventory = inventoryWith(capabilities => {
      capabilities.notes.revision = revision as number
    })
    const { notes, host: fixtureHost } = fixtureClient(environment(inventory))
    assert.equal(fixtureHost.revision('notes'), undefined, String(revision))
    assert.equal(fixtureHost.revision('slack'), 1, String(revision))
    assert.deepEqual(Object.keys(notes).sort(), ['list', 'tidy', 'write'], String(revision))
  }
  const { host: fixtureHost } = fixtureClient(
    environment(
      inventoryWith(capabilities => {
        capabilities.notes.revision = 7
      }),
    ),
  )
  assert.equal(fixtureHost.revision('notes'), 7)
})

// A call in the baseline is typed as direct, so it stays there whatever the inventory says, and a
// host that lacks it gives its own refusal rather than the module a TypeError. revision still says
// what the host has.
test('aBaselineCallStaysWhenTheInventoryLeavesItOut', async () => {
  const calls = stand(name => {
    throw refusal('unknown-call', `Bifrost doesn't know ${name}.`)
  })
  const inventory = inventoryWith(capabilities => {
    capabilities.notes.calls = { 'notes.list': ['limit'] }
    delete capabilities.storage
  })
  const { notes, host: fixtureHost } = fixtureClient(environment(inventory))
  assert.deepEqual(Object.keys(notes).sort(), ['list', 'tidy', 'write'])
  await assert.rejects(notes.write('A title'), { name: 'BifrostCallError', code: 'unknown-call' })
  assert.deepEqual(calls, [['notes.write', { title: 'A title' }]])
  assert.equal(fixtureHost.revision('notes'), 2)
  assert.equal(fixtureHost.revision('storage'), undefined)
})

// Availability isn't permission: a call the host has is there whatever the user allowed, and
// Bifrost's not-allowed comes back as it is.
test('aCallWithoutItsPermissionIsThereAndItsRefusalComesBack', async () => {
  const message = "This module doesn't have the permission this call needs."
  const calls = stand(() => {
    throw refusal('not-allowed', message)
  })
  const { notes } = fixtureClient(environment(fullInventory))
  assert.equal(typeof notes.list, 'function')
  await assert.rejects(notes.list?.() ?? Promise.resolve(), error => {
    assert.ok(error instanceof BifrostCallError)
    assert.equal(error.code, 'not-allowed')
    assert.equal(error.message, message)
    return true
  })
  assert.deepEqual(calls, [['notes.list', {}]])
})

// The real bifrost reads __bifrostEnvironment once, as its module is evaluated, and host holds
// revision and nothing else, so neither the inventory nor an arg check is public yet.
test('theRealClientReadsTheInventoryWhenItStarts', async () => {
  assert.deepEqual(Object.keys(bifrost.host), ['revision'])
  assert.ok(Object.isFrozen(bifrost.host))
  // This process has no __bifrostEnvironment, so it's the baseline, which has slack.
  const assumed = { slack: baseline.slack?.revision, storage: baseline.storage?.revision }
  assert.ok(assumed.slack !== undefined && assumed.storage !== undefined)
  assert.equal(bifrost.host.revision('slack'), assumed.slack)
  const code = await bundle(`
    import { bifrost } from '../src/index.ts'
    const revision = name => bifrost.host.revision(name) ?? null
    console.log(JSON.stringify({
      slack: revision('slack'), storage: revision('storage'), calls: Object.keys(bifrost.slack),
    }))
  `)
  const storageOnly = { storage: { revision: 3, calls: { 'storage.get': ['key'] } } }
  // A Slack call is there when the baseline has it or the inventory lists it.
  const slackNames = (listed: object = {}) =>
    Object.entries(catalogue.calls)
      .filter(([, { capability }]) => capability === 'slack')
      .filter(([, { wire }]) => wire in listed || wire in (baseline.slack?.calls ?? {}))
      .map(([path]) => path.slice('bifrost.slack.'.length))
  const { slack, storage } = hostInventory.capabilities
  const current = { slack: slack.revision, storage: storage.revision }
  const cases: [RunOptions['inventory'], object, string[]][] = [
    ['none', assumed, slackNames()],
    [hostInventory, current, slackNames(slack.calls)],
    [{ schema: 1, capabilities: storageOnly }, { slack: null, storage: 3 }, slackNames()],
    [{ schema: 2, capabilities: storageOnly }, assumed, slackNames()],
  ]
  for (const [inventory, revisions, calls] of cases) {
    const run = runModule(code, { manifest: { panels: [{ id: 'main' }] }, inventory })
    await run.settle()
    assert.deepEqual(
      run.logs.map(line => JSON.parse(line) as unknown),
      [{ ...revisions, calls }],
      JSON.stringify(inventory),
    )
  }
})

// A hook over a call the host doesn't have makes no call and reports not-available-yet in its
// error, with Bifrost's own text for it, rather than throwing while it renders. Every real hook's
// call is in the baseline, so this one is written the way a later hook would be, over the
// fixture's notes.list.
type Notes = ReturnType<typeof fixtureClient>['notes']
function useNotes(notes: Notes) {
  const [state, setState] = React.useState<{
    readonly found: unknown
    readonly error: BifrostCallError | null
  }>({ found: null, error: null })
  React.useEffect(() => {
    orAbsent(notes.list)({ limit: 5 }).then(
      found => setState({ found, error: null }),
      (error: BifrostCallError) => setState({ found: null, error }),
    )
  }, [notes])
  return state
}

test('aHookMakesNoCallForAnAbsentCallAndReportsNotAvailableYet', async () => {
  const calls = stand(() => [])
  const without = fixtureClient(environment(withoutList())).notes
  const absent = probe(() => useNotes(without))
  await waitFor(() => absent().error !== null, 'the refusal')
  const error = absent().error
  assert.ok(error instanceof BifrostCallError)
  assert.equal(error.code, 'not-available-yet')
  const core = JSON.parse(readFileSync(join(protocolTests, '..', 'core.json'), 'utf8'))
  assert.equal(error.message, core.refusals['not-available-yet'].message)
  assert.deepEqual(calls, [])

  // The same hook over a host that has the call makes it.
  const full = fixtureClient(environment(fullInventory)).notes
  const present = probe(() => useNotes(full))
  await waitFor(() => present().found !== null, 'the notes')
  assert.deepEqual(calls, [['notes.list', { limit: 5 }]])
})

// The client goes into every module's bundle, so it never reaches for the build tools, the harness,
// the release tools, Eir's remedies, the formatter, the protocol package or TypeScript, and only
// tooling reads the catalogue. Every import in client/, however it's written, stays among the
// module-facing sources or is React.
test('theClientImportsNothingAModuleShouldntCarry', () => {
  const src = join(import.meta.dirname, '..', 'src')
  const client = join(src, 'client')
  const files = readdirSync(client, { recursive: true })
    .map(String)
    .filter(path => /\.(ts|tsx|mts|js)$/.test(path))
    .map(path => join(client, path))
  assert.ok(files.length >= 17, `only ${files.length} files`)
  const imports = /(?:\bfrom\s*|\bimport\s*\(\s*|\bimport\s+|\brequire\s*\(\s*)['"]([^'"]+)['"]/g
  const tools = ['build', 'testing', 'reference', 'release', 'eir', 'dev', 'cli.ts', 'format.ts']
  const catalogue = join('client', 'generated', 'catalogue.ts')
  let seen = 0
  for (const file of files) {
    const name = relative(src, file)
    for (const [, specifier] of readFileSync(file, 'utf8').matchAll(imports)) {
      seen += 1
      if (!specifier.startsWith('.')) {
        assert.equal(specifier, 'react', `${name} imports ${specifier}`)
        continue
      }
      const target = relative(src, resolve(dirname(file), specifier))
      assert.ok(!target.startsWith('..'), `${name} imports ${specifier}, outside the framework`)
      assert.ok(!tools.includes(target.split(sep)[0]), `${name} imports ${specifier}`)
      assert.notEqual(target, catalogue, `${name} imports the catalogue`)
    }
  }
  assert.ok(seen > 20, `only ${seen} imports`)
})

// And a module's bundle shows it: it carries the calls and the baseline, but nothing from the
// catalogue, the protocol tooling, TypeScript or Eir.
test('aBundleHoldsNoCompilerOrCatalogueCode', async () => {
  const code = await bundle(`
    import { bifrost, render, Text, useStorage } from '../src/index.ts'
    function Main() {
      const [note] = useStorage('note', '')
      return <Text>{note} {String(bifrost.host.revision('slack'))}</Text>
    }
    render(<Main />)
  `)
  for (const kept of ['storage.get', 'slack.history', 'llm.job']) {
    assert.ok(code.includes(kept), kept)
  }
  const tooling = [
    'catalogueVersion',
    'bifrost.slack.history',
    'lockVersion',
    'typescript',
    'useCaseSensitiveFileNames',
    'extend-module-config',
    'stale-plan',
  ]
  for (const marker of tooling) assert.ok(!code.includes(marker), marker)
})

// A member bifrost puts together by hand, such as job with its overloads, is spread on only when
// the generated call is there, as the generated members are, so it can't hand out a call the host
// lacks. Every real one is in the baseline, so this tries it on the fixture's notes.list.
test('aHandWrittenMemberIsThereExactlyWhenItsCallIs', async () => {
  const calls = stand(() => [])
  const wrap = (made: (options?: { readonly limit?: number }) => Promise<unknown>) => () =>
    made({ limit: 5 })
  const without = member(fixtureClient(environment(withoutList())).notes, 'list', wrap)
  assert.equal('list' in without, false)
  assert.deepEqual(Object.keys(without), [])
  const withList = member(fixtureClient(environment(fullInventory)).notes, 'list', wrap)
  assert.deepEqual(Object.keys(withList), ['list'])
  await withList.list?.()
  assert.deepEqual(calls, [['notes.list', { limit: 5 }]])
  // One the baseline has is always there, and without wrap it's the generated call itself.
  const { notes } = fixtureClient(environment(withoutList()))
  assert.equal(member(notes, 'write').write, notes.write)
  // bifrost's own hand-written members are each a function, with job's overloads over llm.job.
  for (const key of ['notify', 'sessions', 'usage', 'serviceStatus', 'job', 'discuss'] as const) {
    assert.equal(typeof bifrost[key], 'function', key)
  }
})

// withOptions, on the protocol fixture's next step, whose slack.history takes cursor from slack 2
// and since from slack 3 while the baseline has slack at 1 (fixtures/generated/slack.ts), as no
// real call has a later option yet.
const laterInventory = JSON.parse(golden('later-client-catalogue.json.golden'))
  .inventory as typeof fullInventory

// The step's inventory with slack at the revision given and slack.history taking the args given.
function slackAt(revision: number, args: string[]) {
  const copy = structuredClone(laterInventory)
  copy.capabilities.slack.revision = revision
  copy.capabilities.slack.calls['slack.history'] = args
  return copy
}

// Hosts with neither option, only the first and both, as slack 1, 2 and 3 have them, and a host
// that sends no inventory, which the SDK takes for the baseline. Each test below runs on each.
const hosts: { host: string; given: unknown; takes: { cursor: boolean; since: boolean } }[] = [
  {
    host: 'neither option',
    given: environment(slackAt(1, ['channel', 'limit'])),
    takes: { cursor: false, since: false },
  },
  {
    host: 'only cursor',
    given: environment(slackAt(2, ['channel', 'cursor', 'limit'])),
    takes: { cursor: true, since: false },
  },
  {
    host: 'both options',
    given: environment(laterInventory),
    takes: { cursor: true, since: true },
  },
  { host: 'no inventory', given: environment(), takes: { cursor: false, since: false } },
]

const slackFor = (given: unknown) => slackCalls(call, readSupport(given, fixtureBaseline))

describe.each(hosts)('on a host with $host', ({ given, takes }) => {
  // Asking makes no call, whatever the host has: withOptions hands back the call itself when the
  // host takes every option named, and undefined otherwise. A call with no later options has no
  // withOptions at all.
  test('withOptionsMakesNoCallAndAnswersFromTheInventory', () => {
    const calls = stand(() => pageOf('Hello'))
    const slack = slackFor(given)
    const { history } = slack
    const expect = (has: boolean) => (has ? history : undefined)
    assert.equal(history.withOptions('cursor'), expect(takes.cursor))
    assert.equal(history.withOptions('since'), expect(takes.since))
    assert.equal(history.withOptions('cursor', 'since'), expect(takes.cursor && takes.since))
    assert.equal(history.withOptions('since', 'cursor'), expect(takes.cursor && takes.since))
    assert.equal(
      history.withOptions('cursor')?.withOptions('since'),
      expect(takes.cursor && takes.since),
    )
    // A name it doesn't know is never there, whatever a caller that gets past the types sends.
    assert.equal(history.withOptions('cursr' as 'cursor'), undefined)
    assert.equal(history.withOptions(5 as unknown as 'cursor'), undefined)
    assert.ok(Object.isFrozen(history))
    for (const other of [slack.channels, slack.thread, slack.user]) {
      assert.equal('withOptions' in other, false)
    }
    assert.deepEqual(calls, [])
  })

  // Where the host doesn't take an option, the module's explicit fallback runs and nothing is
  // sent, so a module that pages never asks for the first page again in place of an older one.
  test('aMissingOptionTakesTheFallback', async () => {
    const calls = stand(() => pageOf('Older'))
    const oldest = '1765101600.000100'
    const { history } = slackFor(given)
    const page = history.withOptions('cursor')
    const older = page ? await page(channel, { cursor: oldest }) : 'nothing older'
    const recent = history.withOptions('cursor', 'since')
    const since = recent ? await recent(channel, { cursor: oldest, since: 1 }) : 'nothing since'
    assert.equal(older === 'nothing older', !takes.cursor)
    assert.equal(since === 'nothing since', !(takes.cursor && takes.since))
    const sent = [
      ...(takes.cursor ? [['slack.history', { channel, cursor: oldest }]] : []),
      ...(takes.cursor && takes.since
        ? [['slack.history', { channel, cursor: oldest, since: 1 }]]
        : []),
    ]
    assert.deepEqual(calls, sent)
  })
})

// Every option the fixture's next step brought after its call, on a host at each revision of the
// option's capability, with every other capability at the baseline. The cases come from the step's
// catalogue, and each host's inventory is built here from the revision each call and arg came at,
// so what a case expects, the call where the host's revision has the option and undefined below
// it, comes from comparing two revisions rather than from the support code under test.
const laterCatalogue = JSON.parse(golden('later-client-catalogue.json.golden')) as {
  capabilities: Record<string, { revision: number }>
  calls: Record<
    string,
    {
      wire: string
      capability: string
      since: number
      args: { name: string; since: number; options: boolean }[]
    }
  >
  baselines: Record<string, Record<string, number>>
}

function hostWith(capability: string, revision: number) {
  const revisions = { ...laterCatalogue.baselines['1'], [capability]: revision }
  const capabilities: Record<string, { revision: number; calls: Record<string, string[]> }> = {}
  for (const [name, at] of Object.entries(revisions))
    capabilities[name] = { revision: at, calls: {} }
  for (const each of Object.values(laterCatalogue.calls)) {
    const at = revisions[each.capability] ?? 0
    const entry = capabilities[each.capability]
    if (entry === undefined || each.since > at) continue
    entry.calls[each.wire] = each.args.flatMap(arg => (arg.since <= at ? [arg.name] : [])).sort()
  }
  return { schema: 1, capabilities }
}

const laterOptions = Object.entries(laterCatalogue.calls).flatMap(([path, each]) =>
  each.args
    .filter(arg => arg.since > each.since)
    .flatMap(arg => {
      const newest = laterCatalogue.capabilities[each.capability]?.revision ?? 0
      return Array.from({ length: newest }, (_, index) => ({
        path,
        wire: each.wire,
        option: arg.name,
        capability: each.capability,
        callSince: each.since,
        since: arg.since,
        revision: index + 1,
      }))
    }),
)

// A value for each later option, and the fixture's own generated call for each path, with the args
// to call it with and the args it should send, the option included.
const optionValues: Record<string, unknown> = {
  cursor: '1765101600.000100',
  since: 1,
  limit: 5,
  after: 'N000001',
}
const laterCall = {
  'bifrost.slack.history': (given: unknown, option: string) => ({
    made: slackFor(given).history,
    args: [channel, { [option]: optionValues[option] }],
    sent: { channel, [option]: optionValues[option] },
  }),
  'bifrost.cards': (given: unknown, option: string) => ({
    made: boardCalls(call, readSupport(given, fixtureBaseline)).cards,
    args: [{ [option]: optionValues[option] }],
    sent: { [option]: optionValues[option] },
  }),
  // A call the baseline hasn't got either, so it's only there on a host that lists it.
  'bifrost.notes.list': (given: unknown, option: string) => ({
    made: laterNotesCalls(call, readSupport(given, fixtureBaseline)).list,
    args: [{ [option]: optionValues[option] }],
    sent: { [option]: optionValues[option] },
  }),
} as const

test('theFixturesNextStepHasLaterOptionsOnMoreThanOneCall', () => {
  assert.deepEqual([...new Set(laterOptions.map(each => each.path))].sort(), [
    'bifrost.cards',
    'bifrost.notes.list',
    'bifrost.slack.history',
  ])
})

test.each(laterOptions)(
  "$path's $option from $capability $since, on a host with $capability $revision",
  async ({ path, wire, option, callSince, since, capability, revision }) => {
    const calls = stand(() => null)
    const given = environment(hostWith(capability, revision))
    const { made, args, sent } = laterCall[path as keyof typeof laterCall](given, option)
    // A host without the call itself has nothing to ask withOptions of.
    assert.equal(made === undefined, callSince > revision)
    type Asked = ((...given: unknown[]) => Promise<unknown>) | undefined
    const asked = (
      made as unknown as { withOptions(name: string): Asked } | undefined
    )?.withOptions(option)
    // The same function back where the host takes the option, and nothing where it doesn't.
    assert.equal(asked, (since <= revision ? made : undefined) as unknown)
    await asked?.(...args)
    assert.deepEqual(calls, since <= revision ? [[wire, sent]] : [])
  },
)

// The call withOptions hands back sends exactly the args it's given, once, under its wire name,
// with any left out dropped rather than sent.
test('aCallWithOptionsSendsExactlyItsArgsOnce', async () => {
  const calls = stand(() => pageOf('Hello'))
  const { history } = slackFor(environment(laterInventory))
  const both = history.withOptions('cursor', 'since')
  assert.ok(both)
  const page = await both(channel, { limit: 5, cursor: '1765101600.000100', since: 1765101600000 })
  assert.equal(textOf(page), 'Hello')
  assert.deepEqual(calls, [
    ['slack.history', { channel, limit: 5, cursor: '1765101600.000100', since: 1765101600000 }],
  ])
  calls.length = 0
  await both(channel, { cursor: '1765101600.000100' })
  assert.deepEqual(calls, [['slack.history', { channel, cursor: '1765101600.000100' }]])
})

// Whether the host takes an option says nothing about what the user allowed or whether Slack is
// connected, so a call withOptions handed back is refused as any other call would be, with
// Bifrost's own code and message, once.
test('aCallWithOptionsComesBackWithItsOwnRefusal', async () => {
  const refusals = [
    ['not-allowed', "This module doesn't have the permission this call needs."],
    [
      'slack-not-connected',
      "Slack isn't connected, so ask the user to connect it in Settings > Modules.",
    ],
    ['channel-not-chosen', "The user hasn't chosen this channel for this module."],
    ['channel-not-readable', 'This channel is no longer accessible.'],
  ]
  for (const [code, message] of refusals) {
    const calls = stand(() => {
      throw refusal(code, message)
    })
    const page = slackFor(environment(laterInventory)).history.withOptions('cursor')
    assert.ok(page, code)
    await assert.rejects(page(channel, { cursor: '1765101600.000100' }), error => {
      assert.ok(error instanceof BifrostCallError)
      assert.equal(error.code, code)
      assert.equal(error.message, message)
      return true
    })
    assert.deepEqual(calls, [['slack.history', { channel, cursor: '1765101600.000100' }]], code)
  }
})

// A hook written the way the framework's own hooks over a call with later options are: it takes
// the call it's given, typed as bifrost has it, and asks withOptions on that for the option it can
// use. It loads the newest page and offers older, the page before the oldest message, only when
// the host takes cursor, so it never reads the newest page again in its place.
function useHistory(read: SlackHistory, inChannel: string) {
  const [messages, setMessages] = React.useState<readonly SlackMessage[]>([])
  React.useEffect(() => {
    void read(inChannel).then(page => setMessages(page.messages))
  }, [read, inChannel])
  const paging = read.withOptions('cursor')
  const oldest = messages.at(-1)?.ts
  const older =
    paging === undefined || oldest === undefined
      ? undefined
      : () => {
          void paging(inChannel, { cursor: oldest }).then(page =>
            setMessages(now => [...now, ...page.messages]),
          )
        }
  return { messages, older }
}

// A module hands the hook page ?? slack.history on every render, so every hook runs whatever the
// host has, and only a host that takes cursor gets the older page asked for.
test.each(hosts.slice(0, 2))(
  'aHookTakesTheCallItsGivenAndOffersOlderOnlyWithCursor, on a host with $host',
  async ({ host: what, given, takes }) => {
    const calls = stand((_, args) => pageOf(args.cursor === undefined ? 'Newest' : 'Older'))
    const slack = slackFor(given)
    const shown = probe(() => {
      const page = slack.history.withOptions('cursor')
      return useHistory(page ?? slack.history, channel)
    })
    await waitFor(() => shown().messages.length === 1, `${what}: the newest page`)
    assert.equal(shown().older === undefined, !takes.cursor, what)
    shown().older?.()
    if (takes.cursor) await waitFor(() => shown().messages.length === 2, `${what}: older`)
    assert.deepEqual(
      shown().messages.map(message => message.text),
      takes.cursor ? ['Newest', 'Older'] : ['Newest'],
      what,
    )
    assert.deepEqual(
      calls,
      [
        ['slack.history', { channel }],
        ...(takes.cursor ? [['slack.history', { channel, cursor: '1765101600.000100' }]] : []),
      ],
      what,
    )
  },
)
