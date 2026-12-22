// Tests the half of the SDK's reference that comes from the specs: what it says about each call,
// permission, refusal, limit, type and signal, on the good fixture, on the fixture one step on,
// where some args and fields came later, and on the real specs. emit.test.ts holds the whole file
// to its golden copies. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/reference.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../src/check.ts'
import { protocolReferenceText } from '../src/emit-reference.ts'
import type { Lock } from '../src/lock.ts'
import { readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { Releases } from '../src/releases.ts'
import { loadReleases } from '../src/releases.ts'
import type { Json, Specs } from '../src/spec.ts'
import { laterFixture } from './later.ts'

const real = join(import.meta.dirname, '..')
const good = join(import.meta.dirname, 'fixtures', 'good')
const path = 'modules/framework/src/reference/generated/protocol.json'

const lockIn = (folder: string) => readLock(readFileSync(join(folder, 'wire.lock.json'), 'utf8'))

function reference(specs: Specs, lock: Lock, releases: Releases) {
  const text = outputs(specs, lock, releases, nothingReleased).get(path)
  assert.ok(text !== undefined, `nothing writes ${path}`)
  return JSON.parse(text)
}

const fixture = () => reference(loadSpecs(good), lockIn(good), loadReleases(good))
const whole = () => reference(loadSpecs(real), lockIn(real), loadReleases(real))

// What an author has to know to write the call's sample: where it goes, its shape, with what a map
// is keyed by, and a short value that passes. A list in the example has one item.
test('aSampleSaysItsShapeAndGivesAnExample', () => {
  const { operations } = whole()
  const samples = Object.values(operations as Record<string, { sample: Json }>)
    .map(each => each.sample as { under: string; takes?: string; example?: Json } | null)
    .filter(each => each !== null)
  for (const sample of samples) assert.notEqual(sample.example ?? null, null, sample.under)
  const message = {
    ts: '1765101600.000100',
    user: 'U0123ABCD',
    text: 'Hello',
    threadTs: '1765101600.000100',
    replies: 1,
    edited: false,
  }
  assert.deepEqual(operations['bifrost.slack.history'].sample, {
    under: 'calls["slack.history"]',
    type: '{ readonly [key: string]: SlackMessage[] }',
    takes: 'SlackMessage[] for each channel',
    example: { C0123ABCD: [message] },
  })
  // Bifrost only reads a thread whose parent has a reply, so the example has one too.
  const reply = { ...message, ts: '1765101660.000200', text: 'Hello again', replies: 0 }
  assert.deepEqual(operations['bifrost.slack.thread'].sample.example, {
    'C0123ABCD/1765101600.000100': [message, reply],
  })
  assert.equal(operations['bifrost.slack.user'].sample.takes, 'string for each user')
  assert.equal(operations['bifrost.sessions'].sample.takes, 'Session[]')
  assert.equal(operations['bifrost.sessions'].sample.example.length, 1)
})

test('aTimeSaysItsUnitAndASignalSaysWhoseItIs', () => {
  const { signals, types } = whole()
  type Field = { name: string; unit?: string }
  const units = Object.values(types as Record<string, { fields?: Field[] }>)
    .flatMap(({ fields = [] }) => fields)
    .filter(field => /At$|^since$/.test(field.name))
  assert.equal(units.length, 6)
  for (const { name, unit } of units) assert.equal(unit, 'milliseconds since 1970', name)
  assert.deepEqual([signals.panels.capability, signals.update.capability], ['ui', 'slack'])
})

test('anOperationHoldsWhatItsSpecSays', () => {
  const { operations } = fixture()
  const history = operations['bifrost.slack.history']
  assert.equal(history.wire, 'slack.history')
  assert.equal(history.capability, 'slack')
  assert.equal(history.since, 1)
  assert.equal(history.permission, 'slack-read')
  assert.deepEqual(history.doc, [
    "The channel's newest messages, newest first, up to limit of them.",
  ])
  assert.deepEqual(history.answer, { type: 'SlackPage' })
  assert.deepEqual(history.limits, ['slackHistory', 'slackHistoryDefault'])
  const [channel, limit] = history.args
  assert.deepEqual(channel, {
    name: 'channel',
    type: 'string',
    since: 1,
    later: false,
    optional: false,
    options: false,
    format: 'channel',
    pattern: 'C[A-Z0-9]{8,12}',
    target: 'slack-read',
  })
  assert.deepEqual(limit, {
    name: 'limit',
    type: 'number',
    since: 1,
    later: false,
    optional: true,
    options: true,
    min: 1,
    max: 50,
    default: 30,
  })
  const get = operations['bifrost.storage.get']
  assert.equal(get.permission, null)
  // The spec's pattern names the limit, which means nothing outside it.
  assert.equal(get.args[0].pattern, '[a-z0-9._-]{1,64}')
  assert.deepEqual(get.limits, ['storageKey'])
})

// A module that never asked for the permission is only one of the ways a call is turned down, and
// a code is only put down to a call when its spec ties the two together.
test('aCallsRefusalsAreOnlyTheOnesItsSpecTiesToIt', () => {
  const { operations, anyCallRefusals } = fixture()
  const history = operations['bifrost.slack.history']
  assert.deepEqual(history.refusals, ['not-allowed', 'channel-not-chosen'])
  assert.deepEqual(history.capabilityRefusals, ['slack-not-connected'])
  // user takes no channel, so it can't be refused one.
  const user = operations['bifrost.slack.user']
  assert.deepEqual(user.refusals, ['not-allowed'])
  assert.deepEqual(user.capabilityRefusals, ['slack-not-connected'])
  assert.deepEqual(operations['bifrost.storage.get'].refusals, [])
  // The only call its capability has, so there's nobody else to give them.
  const job = whole().operations['bifrost.job']
  assert.ok(job.refusals.includes('job-timed-out'))
  assert.deepEqual(job.capabilityRefusals, [])
  assert.ok(anyCallRefusals.includes('bad-input'))
  assert.ok(!anyCallRefusals.includes('not-allowed'))
})

test('whatCameLaterSaysSo', () => {
  const { specs, lock } = laterFixture()
  const { operations, types } = reference(specs, lock, loadReleases(good))
  const args = Object.fromEntries(
    operations['bifrost.slack.history'].args.map(
      (arg: { name: string; since: number; later: boolean }) => [arg.name, [arg.since, arg.later]],
    ),
  )
  assert.deepEqual(args, {
    channel: [1, false],
    limit: [1, false],
    cursor: [2, true],
    since: [3, true],
  })
  const { fields } = types.SlackMessage
  assert.deepEqual(
    fields
      .filter((field: { later: boolean }) => field.later)
      .map((field: { name: string; since: number }) => [field.name, field.since]),
    [['reactions', 2]],
  )
  // notes.list came after its capability, but with every arg it had then.
  const list = operations['bifrost.notes.list']
  assert.equal(list.since, 2)
  assert.deepEqual(
    list.args
      .filter((arg: { later: boolean }) => arg.later)
      .map((arg: { name: string }) => arg.name),
    ['after'],
  )
})

// inspect is where an author looks a signal up, so a key that came later says which revision
// brought it and what to do without it, and never looks as if it's always there.
test('aSignalsLaterKeySaysWhenItCame', () => {
  const first = loadSpecs(good)
  const slackIn = (specs: Specs) => {
    const slack = specs.specs.find(each => each.capability === 'slack')
    assert.ok(slack)
    return slack
  }
  slackIn(first).signals = { update: { slack: { list: 'string' } } }
  slackIn(first).signalDocs = { update: ['Slack has something new.'] }
  const before = planLock(lockIn(good), first, nothingReleased).lock
  const later = structuredClone(first)
  Object.assign(slackIn(later).signals.update, { users: { list: 'string' }, team: 'string' })
  slackIn(later).signalsWithout = {
    'update.users': ['Ask for the names it draws.'],
    'update.team': ['Leave it out.'],
  }
  const { lock } = planLock(before, later, nothingReleased)
  const { revision } = before.capabilities.slack
  const { signals } = reference(later, lock, {
    baselines: { 1: { slack: revision } },
    releases: [],
  })
  const since = revision + 1
  assert.equal(
    signals.update.doc.join(' '),
    `Slack has something new. Since slack ${since}, so an older Bifrost never sends users. Ask ` +
      `for the names it draws. Since slack ${since}, so an older Bifrost never sends team. Leave ` +
      'it out.',
  )
  assert.deepEqual(signals.update.value, {
    slack: { list: 'string' },
    users: { list: 'string', optional: true, since },
    team: { type: 'string', optional: true, since },
  })
})

test('everyCallPermissionRefusalLimitAndSignalIsThere', () => {
  const specs = loadSpecs(real)
  const made = whole()
  const every = <T>(pick: (spec: Specs['specs'][number]) => T[]) => specs.specs.flatMap(pick).sort()
  assert.deepEqual(
    Object.values<{ wire: string }>(made.operations)
      .map(call => call.wire)
      .sort(),
    every(spec => Object.keys(spec.calls)),
  )
  assert.deepEqual(
    Object.keys(made.permissions).sort(),
    every(spec => Object.keys(spec.permissions)),
  )
  assert.deepEqual(
    Object.keys(made.refusals).sort(),
    [
      ...every(spec => Object.keys(spec.refusals)),
      ...Object.keys(specs.core.refusals),
      ...specs.core.hostRefusals,
    ].sort(),
  )
  assert.deepEqual(
    Object.keys(made.limits).sort(),
    every(spec =>
      Object.entries(spec.limits)
        .filter(([, limit]) => limit.client === true)
        .map(([name]) => name),
    ),
  )
  assert.deepEqual(
    Object.keys(made.signals).sort(),
    every(spec => Object.keys(spec.signals)),
  )
  for (const kind of ['operations', 'permissions', 'refusals', 'limits', 'signals']) {
    for (const [name, entry] of Object.entries<{ since: unknown }>(made[kind])) {
      assert.ok(Number.isInteger(entry.since), `${kind}.${name} has no revision`)
    }
  }
  for (const kind of ['operations', 'types', 'signals']) {
    for (const [name, entry] of Object.entries<{ doc: string[] }>(made[kind])) {
      assert.ok(entry.doc.join(' ') !== '', `${kind}.${name} has no doc`)
    }
  }
})

// open-links belongs to no call, as only a SourceLink uses it.
test('aPermissionNamesItsCallsAndItsTarget', () => {
  const { permissions } = whole()
  assert.deepEqual(permissions['open-links'].operations, [])
  assert.equal(permissions['open-links'].target.chosenBy, 'manifest')
  assert.ok(permissions['slack-read'].operations.includes('bifrost.slack.history'))
  assert.equal(permissions['slack-read'].tier, 'permissive')
  assert.equal(permissions.notify.target, null)
})

// The docs' own tables refuse one, as Markdown has no escape, but JSON has.
test('aCharacterOutsideASCIIIsAnEscape', () => {
  const specs = loadSpecs(good)
  specs.core.refusals['module-off'].message = 'It\u2019s off.'
  const text = protocolReferenceText(specs, lockIn(good), {})
  assert.ok(text.includes('It\\u2019s off.'))
  assert.deepEqual(JSON.parse(text).refusals['module-off'].message, ['It\u2019s off.'])
})
