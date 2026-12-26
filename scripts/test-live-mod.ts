// Tests the lines of the Live details mod and the one tool that it has
// (App/Bifrost/Resources/live-mod/hooks/register.ts) against a fake engine, so it needs no
// Claude Code and opens no socket. Node strips the types and runs it as it is:
// node --test scripts/test-live-mod.ts
//
// The origin kinds are the ones Claude Code 2.1.332 hands a prompt.submit hook, and the person
// ones are the list its own sec-default mod uses to decide that a person prompted.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

// The events known to be in the oldest Claude Code that gets the mod, which is liveMinimum in
// ClaudeVersion.swift. Claude Code refuses the whole mod for one name it doesn't know, so before
// you add a name here, find the first version that has it and raise liveMinimum if that's later.
const KNOWN = {
  version: '2.1.329',
  events: [
    'agent.report',
    'agent.spawn',
    'classic.PermissionRequest',
    'classic.Stop',
    'classic.StopFailure',
    'prompt.submit',
    'session.end',
    'session.measure',
    'session.start',
    'session.state',
    'tool.call',
    'tool.check',
    'tool.run',
    'turn.complete',
    'turn.start',
  ],
}

test('the oldest Claude Code that gets the mod has every event it hooks', () => {
  const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
  const swift = read('Packages/Bifrost/Sources/BifrostFoundation/Services/ClaudeVersion.swift')
  assert.equal(/liveMinimum: ClaudeCodeVersion = "([^"]+)"/.exec(swift)?.[1], KNOWN.version)
  // Claude Code goes by the text of the file too, so a hook inside an if counts as well.
  const mod = read('App/Bifrost/Resources/live-mod/hooks/register.ts')
  const used = [...mod.matchAll(/\bon\(\s*['"`]([^'"`]+)/g)].map(match => match[1])
  assert.ok(used.includes('session.state'), 'no hook was found in the mod')
  assert.deepEqual(used.filter(event => !KNOWN.events.includes(event)), [])
})

type Hook = ($: unknown, e: unknown, next: (e: unknown) => unknown) => unknown

// The mod as one more session loads it, with what it remembers of its own.
let loads = 0
async function load(): Promise<Map<string, Hook>> {
  const { register } = await import(
    `../App/Bifrost/Resources/live-mod/hooks/register.ts?load=${++loads}`
  )
  const hooks = new Map<string, Hook>()
  register((event: string, hook: Hook) => {
    hooks.set(event, hook)
    return { catch: () => undefined }
  })
  return hooks
}

const hooks = await load()

// Every line the mod sent, parsed back from the body of its POST.
const sent: Record<string, unknown>[] = []
const engine = {
  env: { get: async () => '/nonexistent-bifrost-test-home' },
  session: { id: async () => '00000000-0000-4000-8000-000000000001' },
  http: {
    fetch: async (_url: string, init: { body: string }) => {
      sent.push(JSON.parse(init.body))
    },
  },
}

const TEXT = 'words the person typed'

// Run one prompt through the mod's prompt.submit hook and return the prompt lines it sent. The
// hook must hand the event on unchanged, and no line may carry the prompt's text.
async function submit(fields: Record<string, unknown>) {
  sent.length = 0
  const event = { text: TEXT, wait: false, ...fields }
  const passedOn = Symbol('next')
  const result = await hooks.get('prompt.submit')!(engine, event, e => {
    assert.equal(e, event)
    return passedOn
  })
  assert.equal(result, passedOn)
  // The send never blocks the hook, so let it finish before reading what went out.
  await new Promise(resolve => setImmediate(resolve))
  assert.ok(!JSON.stringify(sent).includes(TEXT), 'a line carried the text of the prompt')
  return sent.filter(line => line.kind === 'prompt')
}

// The person flags of the prompt lines for each origin kind.
async function flags(kinds: string[], fields: Record<string, unknown> = {}) {
  const found: Record<string, unknown[]> = {}
  for (const kind of kinds) {
    found[kind] = (await submit({ origin: { kind }, ...fields })).map(line => line.person)
  }
  return found
}

const each = (kinds: string[], value: unknown[]) =>
  Object.fromEntries(kinds.map(kind => [kind, value]))

const PERSON = ['composer', 'bridge', 'sdk', 'slack-ping', 'human']

test('a prompt that a person starts sends person true', async () => {
  assert.deepEqual(await flags(PERSON), each(PERSON, [true]))
  assert.deepEqual(await flags(PERSON, { isMeta: false }), each(PERSON, [true]))
})

test('a prompt that the machine starts sends person false', async () => {
  const machine = [
    'auto-continuation',
    'unclassified',
    'task-notification',
    'scheduled-trigger',
    'peer',
    'peer-send-message',
    'projects-relay',
    'channel',
    'coordinator',
    'observer',
    'observer-activity',
    'plugin',
    'a-kind-from-a-later-claude-code',
  ]
  assert.deepEqual(await flags(machine), each(machine, [false]))
  // A plugin can say asUser from any hook, a timer included, so it doesn't prove a person.
  const plugin = await submit({ origin: { kind: 'plugin', name: 'some-mod', asUser: true } })
  assert.deepEqual(plugin.map(line => line.person), [false])
})

test('a hidden prompt never counts, even from the composer', async () => {
  assert.deepEqual(await flags(PERSON, { isMeta: true }), each(PERSON, [false]))
})

// Run one tool call through the mod's tool.call hook and return the kinds of the lines it sent.
// The hook must hand the event on unchanged and return what the engine answered.
async function toolCall(fields: Record<string, unknown>) {
  sent.length = 0
  const event = { tool: 'Bash', input: {}, ...fields }
  const passedOn = Symbol('next')
  const result = await hooks.get('tool.call')!(engine, event, e => {
    assert.equal(e, event)
    return passedOn
  })
  assert.equal(result, passedOn)
  await new Promise(resolve => setImmediate(resolve))
  return sent.map(line => line.kind).filter(kind => kind !== 'doing')
}

test("a subagent's tool call never puts its session back to work", async () => {
  assert.deepEqual(await toolCall({ agentId: 'agent-1' }), [])
  assert.deepEqual(await toolCall({ agentId: 'agent-1', tool: 'AskUserQuestion' }), [])
  assert.deepEqual(await toolCall({}), ['tool.done'])
  assert.deepEqual(await toolCall({ tool: 'AskUserQuestion' }), ['ask', 'tool.done'])
})

test('a prompt with no origin sends no line', async () => {
  for (const fields of [{}, { origin: undefined }, { origin: {} }, { origin: { kind: 7 } }]) {
    assert.deepEqual(await submit(fields), [], JSON.stringify(fields))
  }
})

// The day that the alert rule is tested with (AlertDayTests in BifrostLiveTests) has what Claude
// Code tells the mod and what the mod tells Bifrost. This holds the two together: what the mod
// sends for each event of the day is what the Swift test plays on.
const DAY = '../Packages/Bifrost/Tests/BifrostLiveTests/Fixtures/alert-day.jsonl'

test('the mod sends the lines of the alert day', async () => {
  const day = readFileSync(new URL(DAY, import.meta.url), 'utf8')
    .split('\n')
    .filter(line => line !== '')
    .map(line => JSON.parse(line))
    .filter(moment => moment.hook !== undefined)
  assert.ok(day.length > 40)
  // The usage lines and the timers aren't part of the day, and neither are the lines that only say
  // what a session does now. Of those that say it as well, the day has the agents that run.
  const never = { after: () => undefined, every: () => undefined, sleep: async () => undefined }
  const quiet = { ...engine, clock: never }
  const sessions = new Map<string, Map<string, Hook>>()
  for (const { at, say: _, from, hook, event, sends } of day) {
    sent.length = 0
    const mod = sessions.get(from) ?? (await load())
    sessions.set(from, mod)
    await mod.get(hook)!(quiet, event, e => (event.answers === undefined ? e : event.answers))
    await new Promise(resolve => setImmediate(resolve))
    const lines = sent
      .filter(line => line.kind !== 'doing')
      .map(({ at: _at, seq: _seq, sid: _sid, v: _v, now, ...line }) => {
        const agents = ((now as Now | undefined)?.agents ?? [])
          .filter(agent => agent.state === 'running')
          .map(({ id, state }) => ({ id, state }))
        return agents.length === 0 ? line : { ...line, now: { agents } }
      })
    const wanted = sends.map(({ at: _later, ...line }: Record<string, unknown>) => line)
    assert.deepEqual(lines, wanted, `${hook} at ${at}`)
  }
})

// MARK: What a session does now

interface Agent {
  id: string
  state: string
  start: number
  [key: string]: unknown
}
interface Now {
  agents: Agent[]
  ask?: Record<string, unknown>
  asks: number
  shells: string[]
  [key: string]: unknown
}

// A session of its own: its mod, an engine whose clock only moves when a test says so, and the
// list of agents that Claude Code would give.
async function session(engineFields: Record<string, unknown> = {}) {
  const mod = await load()
  const lines: Record<string, unknown>[] = []
  const timers: { at: number; work: () => void }[] = []
  const state = { clock: 0, list: [] as unknown[] | undefined, longest: 0 }
  const $ = {
    env: { get: async () => '/nonexistent-bifrost-test-home' },
    session: { id: async () => 'a session' },
    http: {
      fetch: async (_url: string, init: { body: string }) => {
        state.longest = Math.max(state.longest, Buffer.byteLength(init.body))
        lines.push(JSON.parse(init.body))
      },
    },
    clock: {
      after: (ms: number, work: () => void) => void timers.push({ at: state.clock + ms, work }),
      every: () => undefined,
      sleep: () => new Promise(() => undefined),
    },
    agent: {
      list: async () => {
        if (state.list === undefined) throw new Error('no list')
        return state.list
      },
    },
    ...engineFields,
  }
  const settle = async () => {
    for (let turn = 0; turn < 5; turn++) await new Promise(resolve => setImmediate(resolve))
  }
  return {
    state,
    lines,
    $,
    // Hand an event to the mod. answers is what the session itself makes of it.
    async tell(hook: string, event: Record<string, unknown>, answers: unknown = {}) {
      const result = await mod.get(hook)!($, event, async e => {
        assert.equal(e, event, `${hook} changed its event`)
        return answers
      })
      assert.equal(result, answers, `${hook} changed what the session answered`)
      await settle()
    },
    // Hand it one that stays open until the test ends it, such as a tool that runs.
    open(hook: string, event: Record<string, unknown>, answers: unknown = {}) {
      let finish = () => {}
      const held = new Promise<void>(resolve => (finish = resolve))
      const done = Promise.resolve(mod.get(hook)!($, event, async () => (await held, answers)))
      return async () => {
        finish()
        await done
        await settle()
      }
    },
    async pass(ms: number) {
      state.clock += ms
      for (const timer of timers.filter(({ at }) => at <= state.clock)) {
        timers.splice(timers.indexOf(timer), 1)
        timer.work()
      }
      await settle()
    },
    settle,
    now(): Now {
      const line = lines.findLast(({ now }) => now !== undefined)
      assert.ok(line, 'no line said what the session does')
      return line.now as Now
    },
  }
}

const bash = (id: string, command: string, agentId?: string) => ({
  tool: 'Bash',
  tool_use_id: id,
  command,
  agentId,
})
const check = (id: string, command: string, agentId?: string) => ({
  tool: 'Bash',
  tool_use_id: id,
  input: { command },
  agentId,
})
const ask = { decision: 'ask' }
const WAITS = { status: 'waiting', waitingFor: 'permission prompt' }

test('a prompt names its command only while exactly one is undecided', async () => {
  const s = await session()
  await s.tell('turn.start', { turnId: 't' })
  const first = s.open('tool.call', bash('1', 'npm publish'))
  await s.tell('tool.check', check('1', 'npm publish'), ask)
  // Auto mode may still settle it by itself.
  await s.tell('session.state', { status: 'busy' })
  assert.equal(s.now().ask, undefined)
  await s.tell('session.state', WAITS)
  assert.equal(s.now().ask?.arg, 'npm publish')

  const second = s.open('tool.call', bash('2', 'git push', 'agent-1'))
  await s.tell('tool.check', check('2', 'git push', 'agent-1'), ask)
  assert.deepEqual(s.now().ask, { several: true })

  // The first one runs, so the prompt that stays open is about the second.
  await s.tell('tool.run', bash('1', 'npm publish'))
  assert.equal(s.now().ask?.arg, 'git push')
  assert.equal(s.now().ask?.agent, 'agent-1')
  // A no ends the call without a run.
  await second()
  assert.equal(s.now().ask, undefined)
  assert.equal(s.now().asks, 0)
  await first()
})

test('a turn that ends leaves no prompt behind, except one of an agent', async () => {
  const s = await session()
  await s.tell('turn.start', { turnId: 't' })
  // None of these ever ends.
  s.open('tool.call', bash('1', 'npm publish'))
  s.open('tool.call', { tool: 'AskUserQuestion', tool_use_id: 'q', questions: [] })
  s.open('tool.call', bash('2', 'git push', 'a'))
  await s.tell('tool.check', check('1', 'npm publish'), ask)
  await s.tell('tool.check', check('2', 'git push', 'a'), ask)
  await s.tell('session.state', WAITS)
  assert.equal(s.now().asks, 3)
  await s.tell('turn.complete', { reason: 'aborted', answer: '' })
  assert.equal(s.now().asks, 1)
  assert.equal(s.now().ask?.arg, 'git push')
})

test('a call that nobody is asked about is never named', async () => {
  const s = await session()
  const done = s.open('tool.call', bash('1', 'ls'))
  await s.tell('tool.check', check('1', 'ls'), { decision: 'allow' })
  await s.tell('session.state', WAITS)
  assert.equal(s.now().ask, undefined)
  await done()
})

test('a question comes with its choices, and goes with its answer', async () => {
  const s = await session()
  const event = {
    tool: 'AskUserQuestion',
    tool_use_id: 'q',
    questions: [{ question: 'Which one?', options: [{ label: 'A' }, { label: 'B' }, {}] }],
  }
  const answer = s.open('tool.call', event)
  await s.settle()
  assert.deepEqual(s.now().ask, { questions: [{ text: 'Which one?', choices: ['A', 'B'] }] })
  await answer()
  assert.equal(s.now().ask, undefined)
})

const spawn = (more: Record<string, unknown> = {}) => ({
  description: 'Look at the tests',
  subagentType: 'Explore',
  ...more,
})

test('agents: nested, finished, failed, stopped and woken again', async () => {
  const s = await session()
  s.state.list = undefined
  await s.tell('agent.spawn', spawn(), { model: 'm', agentId: 'a' })
  await s.tell('agent.spawn', spawn({ parentAgentId: 'a' }), { model: 'm', agentId: 'b' })
  await s.tell('agent.spawn', spawn(), { model: 'm', agentId: 'c' })
  await s.tell('agent.spawn', spawn(), { deny: 'no' })
  const of = (id: string) => s.now().agents.find(agent => agent.id === id)
  assert.equal(s.now().agents.length, 3)
  assert.equal(of('a')?.task, 'Look at the tests')
  assert.equal(of('a')?.parent, undefined)
  assert.equal(of('b')?.parent, 'a')

  const done = s.open('tool.call', bash('1', 'npm test', 'b'))
  await s.tell('session.state', { status: 'busy' })
  assert.equal((of('b')?.tool as { arg: string }).arg, 'npm test')
  await done()

  // Its turn is over, but it may wait for agents of its own until its report comes.
  await s.tell('turn.complete', { agentId: 'b', reason: 'answer', answer: 'x' })
  assert.equal(of('b')?.state, 'running')
  await s.tell('agent.report', { agentId: 'b', status: 'failed', text: 'It broke.' })
  assert.equal(of('b')?.state, 'failed')
  assert.equal(of('b')?.result, 'It broke.')
  await s.tell('agent.report', { agentId: 'c', status: 'stopped', text: '' })
  assert.equal(of('c')?.state, 'stopped')
  await s.tell('agent.report', { agentId: 'a', status: 'completed', text: 'Done.' })
  assert.equal(of('a')?.state, 'finished')

  // A late tool of an agent that has ended doesn't bring it back, and a new turn does.
  await s.tell('tool.call', bash('9', 'ls', 'a'))
  await s.tell('session.state', { status: 'idle' })
  assert.equal(of('a')?.state, 'finished')
  await s.tell('agent.spawn', spawn({ resume: { agentId: 'a' } }), { model: 'm', agentId: 'a' })
  assert.equal(of('a')?.state, 'running')
  assert.equal(of('a')?.end, undefined)
  assert.equal(s.now().agents.length, 3)
})

test("the session's own list puts the agents right", async () => {
  const s = await session()
  const info = (id: string, status: string, more = {}) => ({
    id,
    status,
    description: 'From the list',
    type: 'Explore',
    kind: 'local_agent',
    startTime: Date.now() - 60_000,
    cwd: '/work',
    ...more,
  })
  const of = (id: string) => s.now().agents.find(agent => agent.id === id)
  // One that started before the mod loaded, and one that had ended by then.
  s.state.list = [info('late', 'running', { parentId: 'p' }), info('old', 'completed')]
  await s.tell('session.start', {})
  await s.pass(0)
  assert.equal(of('late')?.parent, 'p')
  assert.ok(Date.now() - (of('late')?.start ?? 0) >= 60_000)
  assert.equal(of('old'), undefined)

  // An end that never came.
  s.state.list = [info('late', 'failed')]
  await s.tell('turn.complete', { agentId: 'late', reason: 'answer', answer: 'Bye.' })
  await s.pass(2000)
  assert.equal(of('late')?.state, 'failed')

  // One that the list no longer has is lost only once it's old enough to be in it.
  await s.tell('agent.spawn', spawn(), { model: 'm', agentId: 'new' })
  s.state.list = []
  await s.pass(2000)
  assert.equal(of('new')?.state, 'running')
  const real = Date.now
  try {
    Date.now = () => real() + 60_000
    await s.tell('session.state', { status: 'idle' })
    await s.pass(2000)
  } finally {
    Date.now = real
  }
  assert.equal(of('new')?.state, 'lost')
})

test('a background command is named until it ends', async () => {
  const s = await session()
  const end = { reason: 'answer', answer: 'Ready.' }
  await s.tell('turn.start', { turnId: '1' })
  await s.tell('tool.call', bash('1', 'npm run dev'), { result: { backgroundTaskId: 'b1' } })
  await s.tell('turn.complete', end)
  assert.deepEqual(s.now().shells, ['npm run dev'])
  await s.tell('prompt.submit', {
    origin: { kind: 'task-notification' },
    text: '<task-notification><task-id>b1</task-id></task-notification>',
  })
  await s.tell('turn.start', { turnId: '2' })
  await s.tell('turn.complete', end)
  assert.deepEqual(s.now().shells, [])
})

test('many agents and long texts still fit in a line', async () => {
  const s = await session()
  const long = 'Ein längerer Satz über die Prüfung. '.repeat(400)
  for (let n = 0; n < 150; n++) {
    await s.tell('agent.spawn', spawn({ description: long }), { model: 'm', agentId: `a${n}` })
    if (n % 2 === 0) {
      await s.tell('agent.report', { agentId: `a${n}`, status: 'completed', text: long })
    }
  }
  await s.tell('turn.complete', { reason: 'answer', answer: long })
  assert.ok(s.now().agents.length > 50)
  // Every agent that still works runs a long command as well.
  for (let n = 1; n < 150; n += 2) s.open('tool.call', bash(`${n}`, long, `a${n}`))
  await s.tell('turn.start', { turnId: 't' })
  await s.tell('turn.complete', { reason: 'answer', answer: long })
  assert.ok(s.now().agents.length > 10)
  assert.ok(s.state.longest < 65_536, `Bifrost refuses a body of ${s.state.longest} bytes`)
})

// The end of a turn gets through, also when not even a few of the agents fit in the line.
test('a line with no room for its agents goes without them', async () => {
  const s = await session()
  const wide = 'すべての検査をもう一度行う '.repeat(400)
  for (let n = 0; n < 60; n++) {
    await s.tell('agent.spawn', spawn({ description: wide }), { model: 'm', agentId: `a${n}` })
    s.open('tool.call', bash(`${n}`, wide, `a${n}`))
  }
  await s.tell('turn.start', { turnId: 't' })
  await s.tell('turn.complete', { reason: 'answer', answer: 'Done.' })
  assert.deepEqual(s.now().agents, [])
  assert.ok(s.state.longest < 65_536, `Bifrost refuses a body of ${s.state.longest} bytes`)
})

test('many quick tools share a line', async () => {
  const s = await session()
  await s.tell('turn.start', { turnId: 't' })
  for (let n = 0; n < 200; n++) await s.tell('tool.call', bash(`${n}`, 'ls', `a${n % 15}`))
  assert.ok(s.lines.filter(line => line.kind === 'doing').length < 5)
})

// Whatever is missing or broken, the session goes on as if the mod weren't there.
const broken = {
  'nothing at all': {
    agent: undefined,
    clock: undefined,
    env: undefined,
    http: undefined,
    session: undefined,
  },
  'no agents': { agent: undefined },
  'no clock': { clock: undefined },
  'a socket that fails': { http: { fetch: async () => Promise.reject(new Error('gone')) } },
  'a socket that never answers': { http: { fetch: () => new Promise(() => undefined) } },
}

for (const [what, fields] of Object.entries(broken)) {
  test(`the session goes on with ${what}`, async () => {
    const lost: unknown[] = []
    const onLost = (reason: unknown) => lost.push(reason)
    process.on('unhandledRejection', onLost)
    const s = await session(fields)
    const started = performance.now()
    for (const event of [{}, { agentId: 'a' }]) {
      await s.tell('turn.start', { turnId: 't', ...event })
      await s.tell('tool.call', { ...bash('1', 'ls'), ...event })
      await s.tell('tool.call', { tool: 'AskUserQuestion', tool_use_id: 'q', ...event })
      await s.tell('tool.check', { ...check('1', 'ls'), ...event }, ask)
      await s.tell('tool.run', { ...bash('1', 'ls'), ...event })
      await s.tell('turn.complete', { reason: 'answer', answer: 'x', ...event })
    }
    // Fields of the wrong kind, as from a Claude Code to come.
    await s.tell('tool.call', { tool: 7, questions: 'x' })
    await s.tell('session.state', { status: 7, waitingFor: {} })
    await s.tell('agent.spawn', {}, { agentId: 7 })
    await s.tell('agent.report', {})
    await s.tell('prompt.submit', { origin: { kind: 'task-notification' } })
    await s.tell('classic.Stop', { session_id: 'x', background_tasks: [null, 7, {}] })
    await s.pass(60_000)
    assert.ok(performance.now() - started < 1000, 'the mod held the session up')
    process.off('unhandledRejection', onLost)
    assert.deepEqual(lost, [])
  })
}

// MARK: How much of the limits is left

const LIMITS = 'mcp__bifrost-live__limits_left'

// What the tool says for what Claude Code knows. The call never goes on, and Bifrost hears nothing.
async function limitsLeft(usage: () => Promise<unknown>) {
  const mod = await load()
  sent.length = 0
  const $ = { ...engine, session: { ...engine.session, usage } }
  const event = { tool: LIMITS, tool_use_id: 'l' }
  const { result } = (await mod.get('tool.call')!($, event, () =>
    assert.fail('the call went on'),
  )) as { result: string }
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(sent, [])
  return result.split('\n')
}

const inMinutes = (minutes: number) => new Date(Date.now() + minutes * 60_000).toISOString()

test('the limits come as percentages and times, and never as money', async () => {
  const five = inMinutes(130)
  const seven = inMinutes(3 * 1440 + 61)
  const lines = await limitsLeft(async () => ({
    context: { percent: 12, tokens: 24_000, window: 200_000 },
    cost: { usd: 41.7 },
    rateLimits: [
      { kind: 'spend_limit', percentUsed: 88, resetsAt: five },
      { kind: 'seven_day', percentUsed: 41, resetsAt: seven },
      { kind: 'five_hour', percentUsed: 23.5, resetsAt: five },
    ],
  }))
  assert.deepEqual(lines, [
    `5-hour limit: 23.5% used, resets in 2 h 10 min (${five})`,
    `7-day limit: 41% used, resets in 3 d 1 h 1 min (${seven})`,
  ])
})

test('a limit that Claude Code does not know is not known', async () => {
  const none = ['not known']
  assert.deepEqual(await limitsLeft(async () => ({ rateLimits: [] })), none)
  assert.deepEqual(await limitsLeft(async () => ({})), none)
  assert.deepEqual(await limitsLeft(() => Promise.reject(new Error('gone'))), none)
  const odd = [
    { kind: 'five_hour', percentUsed: 7, resetsAt: 'soon' },
    { kind: 'seven_day', percentUsed: '9' },
  ]
  const lines = await limitsLeft(async () => ({ rateLimits: odd }))
  assert.deepEqual(lines, ['5-hour limit: 7% used'])
})

test('the tool is there before the first turn, and a refusal of it changes nothing', async () => {
  const start = async (register: (tool: { name: string }) => unknown) => {
    const mod = await load()
    const steps: string[] = []
    sent.length = 0
    const clock = { after: () => undefined, every: () => undefined, sleep: async () => undefined }
    const tool = {
      register: async (tool: { name: string }) => {
        steps.push(tool.name)
        await register(tool)
      },
    }
    await mod.get('session.start')!({ ...engine, clock, tool }, {}, () => steps.push('session'))
    await new Promise(resolve => setImmediate(resolve))
    assert.deepEqual(steps, ['limits_left', 'session'])
    assert.ok(sent.some(line => line.kind === 'session.start'))
  }
  await start(() => undefined)
  await start(() => Promise.reject(new Error('unknown field: whenToUse')))
})

test('a tool that fails, fails as it would without the mod', async () => {
  const mod = await load()
  const error = new Error('the tool broke')
  await assert.rejects(
    async () => mod.get('tool.call')!(engine, bash('1', 'ls'), () => Promise.reject(error)),
    error,
  )
})
