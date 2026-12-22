// run.advance moves the module's timers and its Date together, so a test can ask what an hour does,
// and a test runner's fake timers, which can't do that, say so rather than hang. Vitest runs this
// file as it is: pnpm exec vitest run framework/test/advance.test.ts, from modules/.
import assert from 'node:assert/strict'

import { afterEach, test, vi } from 'vitest'

import type { Answer, RunOptions } from '../src/testing/index.ts'
import { runModule, sampleAnswers } from '../src/testing/index.ts'
import { bundle } from './bundle.ts'

afterEach(() => {
  vi.useRealTimers()
})

const reading = [{ id: 'read-sessions', reason: 'To count them.' }]
const manifest = { panels: [{ id: 'main' }], permissions: reading }
const run = (code: string, options: Partial<RunOptions> = {}) =>
  runModule(code, { manifest, ...options })

const minute = 60_000
const hour = 60 * minute

// The finding's own case: after an hour of faked timers the module's clock had moved 1 ms.
test('theTimersAndTheDateMoveTogether', async () => {
  const module = run(`
    const from = Date.now()
    const say = what => () => console.log(what, Date.now() - from, new Date().getTime() - from)
    setTimeout(say('late'), 90 * 60_000)
    setTimeout(say('second'), 60_000)
    setTimeout(say('first'), 1_000)
    setTimeout(say('beside second'), 60_000)
  `)
  await module.settle()
  assert.deepEqual(module.logs, [])
  const near = (line: string | undefined, what: string, wanted: number) => {
    const [, said, now, made] = /^(.*) (\d+) (\d+)$/.exec(line ?? '') ?? []
    assert.equal(said, what)
    // A timer can go a little after it's due, as from is read just before it starts.
    for (const time of [now, made]) {
      assert.ok(Number(time) >= wanted && Number(time) < wanted + 200, line)
    }
  }
  await module.advance(hour)
  assert.equal(module.logs.length, 3)
  near(module.logs[0], 'first', 1_000)
  near(module.logs[1], 'second', minute)
  near(module.logs[2], 'beside second', minute)
  await module.advance(hour)
  assert.equal(module.logs.length, 4)
  near(module.logs[3], 'late', 90 * minute)
  // From there on the clock goes on from where it was.
  const before = module.logs.length
  await module.settle()
  assert.equal(module.logs.length, before)
})

// What a timer sets off, answers and renders with it, is done before the next one goes.
test('aPollRunsAtEachOfItsTimes', async () => {
  const code = await bundle(`
    import { bifrost, Panels, render, Text, useCall } from '../src/index.ts'
    function Count() {
      const { value } = useCall(bifrost.sessions, { every: 60_000 })
      return <Text>{value === null ? 'Loading' : value.length + ' at ' + Date.now()}</Text>
    }
    render(<Panels panels={{ main: () => <Count /> }} />)
  `)
  let asked = 0
  const session = { name: 'A', state: 'idle', folder: '/', branch: null }
  const answer: Answer = async () => {
    asked += 1
    await Promise.resolve()
    return Array.from({ length: asked }, () => session)
  }
  const module = run(code, { answer })
  const shown = () => module.find('Text').children.join('')
  await module.settle()
  assert.match(shown(), /^1 at /)
  await module.advance(59_000)
  assert.match(shown(), /^1 at /)
  await module.advance(1_000)
  assert.match(shown(), /^2 at /)
  // Sixty more, with nothing lost to the time each answer and render took.
  await module.advance(hour)
  assert.equal(asked, 62)
  assert.match(shown(), /^62 at /)
  assert.deepEqual(module.refusals, [])
}, 20_000)

test('dateIsOtherwiseTheDateItWas', async () => {
  const module = run(`
    class Later extends Date { hours() { return this.getHours() } }
    const made = new Date(2026, 0, 2, 3)
    console.log([
      made instanceof Date, made.constructor === Date, new Later(0) instanceof Later,
      new Later(5).getTime(), new Date('2026-01-02T00:00:00Z').toISOString(), Date.UTC(1970, 0, 1),
      Date.parse('1970-01-01T00:00:01Z'), typeof Date(), Date.name, Date.length, Date.now.name,
      new Date(NaN).getTime() !== new Date(NaN).getTime(), Object.keys(Date).length,
    ])
    console.log(Date.now() - ${Date.now()} < 5_000)
  `)
  await module.settle()
  assert.deepEqual(JSON.parse(module.logs[0] ?? ''), [
    true,
    true,
    true,
    5,
    '2026-01-02T00:00:00.000Z',
    0,
    1_000,
    'string',
    'Date',
    7,
    'now',
    true,
    0,
  ])
  assert.equal(module.logs[1], 'true')
})

test('advanceStopsAtWhatWouldNeverEnd', async () => {
  const busy = run('const again = () => setTimeout(again, 0); again()')
  await assert.rejects(busy.advance(1), /still busy after 5 seconds, so advance stopped waiting/)
  const waiting = run(
    "__bifrostCall('sessions.list'); setTimeout(() => console.log('done'), 9e6)",
    {
      answer: () => new Promise(() => {}),
    },
  )
  for (const wrong of [-1, Number.NaN, Number.POSITIVE_INFINITY]) {
    await assert.rejects(waiting.advance(wrong), /advance takes a number of milliseconds/)
  }
  // An answer that never comes doesn't hold the clock up, and one advance at a time has it.
  const first = waiting.advance(9e6)
  await assert.rejects(waiting.advance(1), /advance is still running, so await it first/)
  await first
  assert.deepEqual(waiting.logs, ['done'])
}, 20_000)

// The module's timers stop with it, and advance says so like everything else.
test('aStoppedModuleDoesntAdvance', async () => {
  const module = run("setTimeout(() => console.log('late'), 1_000)")
  module.signal('panels', [])
  await assert.rejects(module.advance(hour), /The module has stopped/)
  assert.deepEqual(module.logs, [])
  const refused = run('__bifrostSend([["nope"]])')
  await assert.rejects(refused.advance(hour), /The module is paused/)
})

// Bifrost's own waits go by the same clock, and an answer can read it.
test('theAnswersShareTheClock', async () => {
  const permissions = [{ id: 'discuss', reason: 'To ask.' }]
  const code = `
    const ask = () => __bifrostCall('discuss.request', { title: 'Ask' }).then(
      () => console.log('taken'), error => console.log(error.code))
    ask().then(ask)
    setTimeout(ask, 60_000)
  `
  const sample = sampleAnswers({ version: 1 })
  const times: (number | undefined)[] = []
  const module = run(code, {
    manifest: { ...manifest, permissions },
    answer: (name, args, context) => {
      times.push(context?.now?.())
      return sample(name, args, context)
    },
  })
  await module.settle()
  await module.advance(2 * minute)
  assert.deepEqual(
    module.logs.filter(line => !line.startsWith('Sample data')),
    ['taken', 'discuss-too-soon', 'taken'],
  )
  const [first = 0, , last = 0] = times
  assert.ok(Math.abs(last - first - minute) < 1_000)
})

// Vitest's fake timers hung settle until the test timed out, with nothing to say why, and stayed on
// for the next test.
test('fakeTimersSayWhatToUseInstead', async () => {
  const module = run("setTimeout(() => console.log('late'), 1_000)")
  vi.useFakeTimers()
  const wrong = /Fake timers don't reach a module's clock.*run\.advance\(ms\)/
  await assert.rejects(module.settle(), wrong)
  await assert.rejects(module.advance(1), wrong)
  assert.throws(() => run(''), wrong)
  vi.useRealTimers()
  vi.useFakeTimers({ toFake: ['setTimeout'] })
  await assert.rejects(module.settle(), wrong)
  vi.useRealTimers()
  await module.advance(1_000)
  assert.deepEqual(module.logs, ['late'])
  // Faking the date alone leaves the timers be.
  vi.useFakeTimers({ toFake: ['Date'], now: 0 })
  await module.settle()
})
