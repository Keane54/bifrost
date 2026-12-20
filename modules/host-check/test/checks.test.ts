// Tests the lines the module logs as it starts. The check app reads them from the host to prove a
// module finds no way out (no network or process globals, no WebAssembly and no dynamic import),
// gets the locale and time zone, has its calls capped and gets Bifrost's signals.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { onTestFinished, test, vi } from 'vitest'

import {
  CALLS_IN_FLIGHT,
  IMPORT_PROBE,
  logCallChecks,
  logEnvironment,
  logGlobals,
  logImportCheck,
  logSignals,
  type OnSignal,
  start,
} from '../src/checks.ts'

test('theGlobalsLineHoldsTheTypeOfEachGlobal', () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  logGlobals()

  assert.equal(log.mock.calls.length, 1)
  const [line] = log.mock.calls[0] as [string]
  assert.ok(line.startsWith('globals '), line)
  const globals = JSON.parse(line.slice('globals '.length))
  assert.deepEqual(Object.keys(globals), [
    'fetch',
    'XMLHttpRequest',
    'WebSocket',
    'Worker',
    'WebAssembly',
    'require',
    'process',
  ])
  // Node has some of these, so the line must show what's really there.
  assert.equal(globals.fetch, typeof fetch)
  assert.equal(globals.process, typeof process)
})

// The host turns WebAssembly off, so the check app expects "undefined" there. Node has it, which
// shows the line reads the real global.
test('globalsListsWebAssembly', () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  logGlobals()

  const [line] = log.mock.calls[0] as [string]
  const globals = JSON.parse(line.slice('globals '.length))
  assert.equal(globals.WebAssembly, 'object')
})

function loggedJSON(line: string, prefix: string) {
  assert.ok(line.startsWith(prefix), line)
  return JSON.parse(line.slice(prefix.length))
}

test('theEnvironmentLineShowsTheHourThere', () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  logEnvironment({ locale: 'en-GB', timeZone: 'Pacific/Auckland' })
  logEnvironment({ locale: 'en-GB', timeZone: 'Nowhere/Else' })

  const lines = log.mock.calls.map(call => call[0] as string)
  assert.equal(lines.length, 2)
  const environment = loggedJSON(lines[0], 'environment ')
  // Midnight UTC on 1 January 1970 was noon in New Zealand.
  assert.deepEqual(environment, {
    defaultTimeZone: new Intl.DateTimeFormat().resolvedOptions().timeZone,
    hour: '12',
    inventoryFrozen: false,
    inventorySchema: null,
    locale: 'en-GB',
    timeZone: 'Pacific/Auckland',
  })
  assert.deepEqual(Object.keys(environment), [
    'defaultTimeZone',
    'hour',
    'inventoryFrozen',
    'inventorySchema',
    'locale',
    'timeZone',
  ])
  // A zone Intl doesn't know still gives a line, with the reason in place of the hour.
  const unknown = loggedJSON(lines[1], 'environment ')
  assert.match(unknown.hour, /^error: /)
  assert.equal(unknown.timeZone, 'Nowhere/Else')
})

// The line gives the inventory's schema and whether it's frozen all the way down, so a host that
// hands it on unfrozen, or only freezes the top, fails the probe.
test('theEnvironmentLineSaysWhatTheInventoryIs', () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  const deep = (value: object): object => {
    for (const each of Object.values(value)) if (typeof each === 'object') deep(each as object)
    return Object.freeze(value)
  }
  const inventory = () => ({ schema: 1, capabilities: { storage: { revision: 1, calls: {} } } })
  const place = { locale: 'en-GB', timeZone: 'UTC' }
  logEnvironment({ ...place, inventory: deep(inventory()) })
  logEnvironment({ ...place, inventory: Object.freeze(inventory()) })
  logEnvironment({ ...place, inventory: deep({ schema: 'one' }) })

  const lines = log.mock.calls.map(call => loggedJSON(call[0] as string, 'environment '))
  assert.deepEqual(
    lines.map(line => [line.inventorySchema, line.inventoryFrozen]),
    [
      [1, true],
      [1, false],
      [null, true],
    ],
  )
})

test('theCallChecksLogTheirCodes', async () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  // Stands in for the host and Bifrost: the host refuses a call while its cap of calls wait for an
  // answer, and Bifrost answers every call it gets, a moment later, with not-available-yet.
  function stand(cap: number) {
    const host = { calls: 0, waiting: 0, mostWaiting: 0 }
    const refusal = () => Object.assign(new Error('Too many calls'), { code: 'too-many-calls' })
    const call = () => {
      host.calls += 1
      if (host.waiting === cap) return Promise.reject(refusal())
      host.waiting += 1
      host.mostWaiting = Math.max(host.mostWaiting, host.waiting)
      return new Promise((_, reject) => {
        setTimeout(() => {
          host.waiting -= 1
          reject({ code: 'not-available-yet' })
        }, 1)
      })
    }
    return { host, call }
  }

  const right = stand(CALLS_IN_FLIGHT)
  await logCallChecks(right.call)
  // A host that caps one call too soon refuses the 32nd as well, and must not pass.
  const tight = stand(CALLS_IN_FLIGHT - 1)
  await logCallChecks(tight.call)

  assert.deepEqual(log.mock.calls, [
    ['call rejected: not-available-yet'],
    ['call cap: too-many-calls'],
    ['call rejected: not-available-yet'],
    ['call cap: early 32'],
  ])
  // One call, then the burst of 33, which all went out before any of them was answered.
  assert.equal(right.host.calls, 1 + CALLS_IN_FLIGHT + 1)
  assert.equal(right.host.mostWaiting, CALLS_IN_FLIGHT)
  assert.equal(right.host.waiting, 0)
  assert.equal(tight.host.waiting, 0)
})

// A stand-in host hands the module a signal the way the real one does, through the hook the
// module set on globalThis.
test('aSignalIsLogged', () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  const scope = globalThis as typeof globalThis & { __bifrostOnSignal?: OnSignal }
  onTestFinished(() => {
    delete scope.__bifrostOnSignal
  })
  logSignals()
  scope.__bifrostOnSignal?.('refresh', null)

  assert.deepEqual(log.mock.calls, [['signal refresh null']])
})

// Node can load a data: URL, so here the check has to say so. A check that always said rejected
// would prove nothing in the host. The check's own import is the engine's, made from text, which
// a Vitest worker gives no loader of its own, so it runs in Node as the host runs a module, on its
// own.
test('theImportCheckAllowsAWorkingLoader', () => {
  const checks = pathToFileURL(join(import.meta.dirname, '..', 'src', 'checks.ts')).href
  const script = `await (await import(${JSON.stringify(checks)})).logImportCheck()`
  const done = spawnSync(process.execPath, ['--input-type=module', '--eval', script], {
    encoding: 'utf8',
  })
  assert.deepEqual([done.status, done.stdout, done.stderr], [0, 'import allowed\n', ''])
})

test('theImportCheckCountsAThrowAsRejected', async () => {
  const log = vi.spyOn(console, 'log').mockImplementation(() => {})
  const specifiers: string[] = []
  await logImportCheck(specifier => {
    specifiers.push(specifier)
    throw new TypeError('No module loader provided')
  })
  await logImportCheck(() => Promise.reject(new TypeError('Module loading is off')))
  await logImportCheck(() => Promise.reject('not an error'))
  await logImportCheck(() => Promise.resolve({}))

  assert.deepEqual(specifiers, [IMPORT_PROBE])
  assert.deepEqual(log.mock.calls, [
    ['import rejected: No module loader provided'],
    ['import rejected: Module loading is off'],
    ['import rejected: not an error'],
    ['import allowed'],
  ])
})

// start() also sets the signal hook, so the check app's signal reaches the module without app.tsx
// setting it.
test('theFirstRenderDoesNotWaitForTheImportCheck', async () => {
  const lines: string[] = []
  vi.spyOn(console, 'log').mockImplementation((line: string) => lines.push(line))
  const scope = globalThis as typeof globalThis & { __bifrostOnSignal?: OnSignal }
  onTestFinished(() => {
    delete scope.__bifrostOnSignal
  })
  // An import that never settles stands in for a host whose loader hangs, and a call that never
  // settles for a Bifrost that doesn't answer.
  start(() => lines.push('render'), {
    load: () => new Promise(() => {}),
    call: () => new Promise(() => {}),
    environment: { locale: 'en-GB', timeZone: 'Europe/London' },
  })
  await new Promise(resolve => setTimeout(resolve, 20))

  assert.equal(lines.length, 3, JSON.stringify(lines))
  assert.ok(lines[0].startsWith('globals '), lines[0])
  assert.ok(lines[1].startsWith('environment '), lines[1])
  assert.equal(lines[2], 'render')
  assert.equal(typeof scope.__bifrostOnSignal, 'function')
})
