// Tests the client library a module author writes against: the typed calls over a stand-in for the
// host's __bifrostCall, the signal dispatcher on __bifrostOnSignal, and the hooks, each run inside
// a small component that the renderer draws. It also reads the demo module's manifest, but never
// the demo itself. Node runs this file as it is: node --test test/
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import React from 'react'

import {
  BifrostCallError,
  bifrost,
  onSignal,
  useModuleJob,
  useRefresh,
  useStorage,
} from '../src/client/index.ts'
import { render } from '../src/renderer.ts'
import { record, settle, waitFor } from './harness.ts'

const h = React.createElement

type Call = (name: string, args: Record<string, unknown>) => Promise<unknown>

const host = globalThis as typeof globalThis & {
  __bifrostCall?: Call
  __bifrostOnSignal?: (name: string, value: unknown) => void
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
  function Probe() {
    latest = { value: hook() }
    return null
  }
  record()
  render(h(Probe))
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
  t.after(() => [second, update, broken].forEach(unsubscribe => unsubscribe()))
  assert.equal(typeof host.__bifrostOnSignal, 'function')

  // A listener that throws is reported and doesn't stop the ones after it.
  host.__bifrostOnSignal!('refresh', null)
  assert.deepEqual(heard, ['first null', 'second null'])
  assert.equal(errors.mock.callCount(), 1)

  // Unsubscribing twice is harmless, and a signal nobody listens for is dropped.
  first()
  first()
  host.__bifrostOnSignal!('refresh', null)
  host.__bifrostOnSignal!('update', { channel: 'general' })
  host.__bifrostOnSignal!('later', null)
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
  t.after(() => [panels, focus].forEach(unsubscribe => unsubscribe()))

  host.__bifrostOnSignal!('panels', ['main', 'detail'])
  host.__bifrostOnSignal!('focus', 'detail')
  assert.deepEqual(heard, ['panels ["main","detail"]', 'focus "detail"'])
})

// Something else can take __bifrostOnSignal, and the next onSignal puts the dispatcher back with
// every listener it had.
test('onSignalPutsTheDispatcherBackAfterAReplace', t => {
  const heard: string[] = []
  const first = onSignal('refresh', () => heard.push('first'))
  host.__bifrostOnSignal = () => heard.push('replaced')
  const second = onSignal('refresh', () => heard.push('second'))
  t.after(() => [first, second].forEach(unsubscribe => unsubscribe()))

  host.__bifrostOnSignal!('refresh', null)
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
  function Listener({ label }: { label: string }) {
    useRefresh(() => heard.push(label))
    return null
  }
  function Shelf() {
    const [label, changeLabel] = React.useState('first')
    const [shown, changeShown] = React.useState(true)
    setLabel = changeLabel
    setShown = changeShown
    return shown ? h(Listener, { label }) : null
  }
  record()
  render(h(Shelf))
  await settle()

  host.__bifrostOnSignal!('refresh', null)
  host.__bifrostOnSignal!('update', null)
  assert.deepEqual(heard, ['first'])

  // The listener from the latest render is the one that runs.
  setLabel('second')
  await settle()
  host.__bifrostOnSignal!('refresh', null)
  assert.deepEqual(heard, ['first', 'second'])

  // Once the component has gone it hears nothing.
  setShown(false)
  await settle()
  host.__bifrostOnSignal!('refresh', null)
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

// ModulePermission's raw values, in the order Bifrost lists them.
const PERMISSIONS = [
  'notify',
  'read-sessions',
  'read-usage',
  'read-service-status',
  'llm-jobs',
  'llm-jobs-auto',
  'discuss',
]

test('theDemoManifestAsksForEveryPermission', () => {
  const text = readFileSync(join(import.meta.dirname, '..', 'demo-module.json'), 'utf8')
  const manifest = JSON.parse(text)
  assert.equal(manifest.framework, 1)
  assert.equal(manifest.id, 'heimdall-demo')
  assert.equal(manifest.name, 'Heimdall demo')
  assert.deepEqual(
    manifest.panels.map((panel: { id: string }) => panel.id),
    ['main'],
  )

  const permissions = manifest.permissions as Record<string, unknown>[]
  assert.deepEqual(
    permissions.map(permission => permission.id),
    PERMISSIONS,
  )
  // Each reason is what Load takes: 1 to 200 units on one line with no hidden character, and in
  // plain text that names no provider and has no em dash.
  for (const permission of permissions) {
    assert.deepEqual(Object.keys(permission).sort(), ['id', 'reason'])
    const reason = permission.reason
    assert.ok(typeof reason === 'string' && reason.trim().length > 0, String(permission.id))
    assert.ok(reason.length <= 200, reason)
    assert.doesNotMatch(reason, /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u2014]/u)
    assert.doesNotMatch(reason, /claude|anthropic/i)
  }

  // suggests holds only the keys Load reads, each a value it takes.
  const suggests = manifest.suggests as Record<string, unknown>
  assert.ok(Object.keys(suggests).every(key => key === 'model' || key === 'dailyCap'))
  if ('model' in suggests) assert.ok(['opus', 'sonnet', 'haiku'].includes(String(suggests.model)))
  if ('dailyCap' in suggests) {
    const cap = suggests.dailyCap
    assert.ok(Number.isInteger(cap) && (cap as number) >= 1 && (cap as number) <= 500)
  }
})
