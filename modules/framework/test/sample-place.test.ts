// Where a refused sample-data.json is wrong and what goes there: the key path and the shape the
// specs give that place, beside Bifrost's own message, which stays word for word. The place is
// found with the same generated checks that refused the file, so the last test goes through every
// place the specs describe and breaks each one. Vitest runs this file as it is: pnpm exec vitest
// run framework/test/sample-place.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { checkSampleData, SampleDataError } from '../src/build/sample-data.ts'
import { sampleCallKeys, sampleShapes } from '../src/testing/generated/index.ts'
import { tempModule } from './temp-module.ts'

function refusal(value: unknown): SampleDataError {
  try {
    checkSampleData(value)
  } catch (error) {
    assert.ok(error instanceof SampleDataError, String(error))
    return error
  }
  return assert.fail('it was taken')
}

const calls = (name: string, value: unknown) => ({ version: 1, calls: { [name]: value } })
const says = (value: unknown) => refusal(value).remedies[0]

const channel = 'C0123ABCD'
const message = {
  ts: '1765101600.000100',
  user: 'U0123ABCD',
  text: 'Hello',
  threadTs: null,
  replies: 0,
  edited: false,
}
const session = { name: 'Notes', state: 'idle', folder: '/Users/example/notes', branch: null }
const usage = { source: 'account', updatedAt: 1, fiveHour: null, sevenDay: null }

describe('thePlaceAndWhatGoesThere', () => {
  test.each([
    [
      'a field of an item',
      calls('slack.channels', [{ id: 'team-chat', name: 'team-chat' }]),
      'Expected a Slack channel ID at calls["slack.channels"][0].id.',
    ],
    [
      'a later item',
      calls('slack.channels', [
        { id: channel, name: 'a' },
        { id: 'C0456DEFG', name: ' ' },
      ]),
      'Expected text that isn\'t blank at calls["slack.channels"][1].name.',
    ],
    [
      'an item under a key',
      calls('slack.history', { [channel]: [message, { ...message, ts: 1765101600 }] }),
      `Expected a Slack message timestamp at calls["slack.history"]["${channel}"][1].ts.`,
    ],
    [
      'one that can be null',
      calls('slack.history', { [channel]: [{ ...message, user: 'someone' }] }),
      `Expected a Slack user ID or null at calls["slack.history"]["${channel}"][0].user.`,
    ],
    [
      'a number out of range',
      calls('usage.get', { ...usage, fiveHour: { usedPercent: 101, resetsAt: null } }),
      'Expected a whole number from 0 to 100 at calls["usage.get"].fiveHour.usedPercent.',
    ],
    [
      'one whose example is null',
      calls('usage.get', { ...usage, sevenDay: { usedPercent: '1', resetsAt: null } }),
      'Expected a whole number from 0 to 100 at calls["usage.get"].sevenDay.usedPercent.',
    ],
    [
      'a time',
      calls('usage.get', { ...usage, updatedAt: '2026-01-01' }),
      'Expected a time in milliseconds since 1970 at calls["usage.get"].updatedAt.',
    ],
    [
      'a key',
      calls('slack.user', { someone: 'Sam' }),
      'Expected a Slack user ID as the key at calls["slack.user"]["someone"].',
    ],
    [
      'a key of two parts',
      calls('slack.thread', { [channel]: [message] }),
      'Expected a Slack channel ID and a Slack message timestamp with a / between them as the ' +
        `key at calls["slack.thread"]["${channel}"].`,
    ],
    [
      'an object with a key missing',
      calls('sessions.list', [session, { name: 'Notes' }]),
      'Expected an object with name, state, folder and branch at calls["sessions.list"][1].',
    ],
    [
      'an object with one it has not got',
      calls('sessions.list', [{ ...session, pinned: true }]),
      'Expected an object with name, state, folder and branch at calls["sessions.list"][0].',
    ],
    [
      'a list that repeats itself',
      calls('slack.channels', [
        { id: channel, name: 'a' },
        { id: channel, name: 'b' },
      ]),
      'Expected a list of up to 20 with a different id in each at calls["slack.channels"].',
    ],
    [
      'the whole answer',
      calls('sessions.list', null),
      'Expected a list at calls["sessions.list"].',
    ],
    [
      "a job's answer",
      calls('llm.job', { text: 1 }),
      'Expected a string at calls["llm.job"].text.',
    ],
    [
      "a job's answer with neither",
      calls('llm.job', {}),
      'Expected an object with text, json or both at calls["llm.job"].',
    ],
    ['the version', { version: 2 }, 'Expected the number 1 at version.'],
    ['calls', { version: 1, calls: [] }, 'Expected an object at calls.'],
    ['storage', { version: 1, storage: [] }, 'Expected an object at storage.'],
    [
      'a storage key',
      { version: 1, storage: { Running: 1 } },
      'Expected a key storage.set takes (1 to 64 of a-z, 0-9, ., _ and -) at storage["Running"].',
    ],
  ])('%s', (_, value, expected) => {
    assert.equal(says(value), expected)
  })

  test('aKeyNobodyKnowsIsShownTheOnesThereAre', () => {
    assert.equal(
      says({ version: 1, Calls: {} }),
      'Expected only the keys version, storage and calls at the top level.',
    )
    const last = sampleCallKeys.at(-1)
    assert.equal(
      says(calls('slack.chanels', [])),
      `Expected only the keys ${sampleCallKeys.slice(0, -1).join(', ')} and ${last} at calls.`,
    )
  })

  // A name an author made up can hold anything, and the text goes to a terminal.
  test('aKeyIsPrintable', () => {
    const { place } = refusal(calls('slack.user', { ['caf\u{E9}\u{1B}[31m']: 'Sam' }))
    assert.equal(place?.path, 'calls["slack.user"]["caf\\u00e9\\u001b[31m"]')
  })
})

test('theCommandGivesTheFileThePathAndTheShape', () => {
  const sample = JSON.stringify(calls('slack.channels', [{ id: 'x', name: 'team-chat' }]))
  const root = tempModule({ onTestFinished }, { 'sample-data.json': sample })
  const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
  const build = (...args: string[]) =>
    spawnSync(process.execPath, [cli, 'build', ...args], { cwd: root, encoding: 'utf8' })
  const { status, stdout } = build('--json')
  assert.equal(status, 1)
  const [found] = JSON.parse(stdout).diagnostics
  const { file, path, expected, remedies } = found
  assert.deepEqual(
    { file, path, expected },
    {
      file: 'sample-data.json',
      path: 'calls["slack.channels"][0].id',
      expected: 'a Slack channel ID',
    },
  )
  assert.match(found.message, /isn't the shape the real call gives: slack\.channels$/)
  assert.equal(remedies[0], 'Expected a Slack channel ID at calls["slack.channels"][0].id.')
  assert.match(remedies[1], /^calls\["slack\.channels"\] takes SlackChannel\[\], such as /)
  assert.match(build().stderr, /Expected a Slack channel ID at calls\["slack\.channels"\]\[0\]\.id/)
})

// Each place, with something no form takes put there in the call's own example, comes back as the
// one at fault. The week's window is null in its example, so it's broken in one like the five
// hours'.
const places = Object.entries(sampleShapes).flatMap(([name, { under, expects = {}, example }]) =>
  Object.entries(expects)
    .filter(([place]) => !place.endsWith('{key}'))
    .map(([place, expected]) => ({ name, under, place, example, expected })),
)
test.each(places)('$name $place is found', ({ name, under, place, example, expected }) => {
  let path = under
  const breaking = (value: unknown, [step, ...rest]: readonly string[]): unknown => {
    if (step === undefined) return -1.5
    if (step === '[]') {
      path += '[0]'
      return [breaking((value as unknown[])[0], rest)]
    }
    const fields = (value ?? { usedPercent: 1, resetsAt: null }) as Record<string, unknown>
    const key = step === '{}' ? (Object.keys(fields)[0] ?? '') : step
    path += step === '{}' ? `["${key}"]` : `.${key}`
    return { ...fields, [key]: breaking(fields[key], rest) }
  }
  const { place: found } = refusal(
    calls(name, breaking(example, place.match(/\[\]|\{\}|\w+/g) ?? [])),
  )
  assert.deepEqual(found, { path, expected })
})
