// Tests the lines a run ends with when the change adds a call or a capability, which name the files
// still to change by hand, on a copy of the good fixture. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/hand-edits.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, test } from 'vitest'

import { run } from '../src/run.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-hand-edits-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const services = 'Packages/Bifrost/Sources/Heimdall/Services'
const framework = 'modules/framework/src'
const readme = '"What a new call costs" in modules/protocol/README.md says what each one needs.'

// The parts of a spec file these tests change, read as plain JSON.
type Loose = ReturnType<typeof JSON.parse>

// What a run over the fixture says is left to do by hand, once its slack.json and core.json have
// been changed.
function byHand(change: (slack: Loose, core: Loose) => Loose | undefined): string[] {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  const slackPath = join(protocol, 'capabilities', 'slack.json')
  const corePath = join(protocol, 'core.json')
  const [slack, core] = [slackPath, corePath].map(path => JSON.parse(readFileSync(path, 'utf8')))
  const added = change(slack, core)
  writeSpec(slackPath, slack)
  writeSpec(corePath, core)
  if (added !== undefined) {
    writeSpec(join(protocol, 'capabilities', `${added.capability}.json`), added)
  }
  const result = run(protocol, root, false, { noDocs: true })
  assert.deepEqual(result.breaches, [])
  return result.byHand
}

// Writes a spec as ASCII, as one has to be.
function writeSpec(path: string, value: Loose) {
  const ascii = JSON.stringify(value, null, 2).replace(
    /[\x80-\uffff]/g,
    char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
  )
  writeFileSync(path, ascii)
}

// A copy of a call under another name, with its samples and examples.
function copyCall(slack: Loose, from: string, to: string, client: string) {
  slack.calls[to] = { ...slack.calls[from], client }
  slack.samples.demo[to] = slack.samples.demo[from]
  const own = slack.examples.filter((example: Loose) => example.call === from)
  for (const example of own) {
    const name = example.name === undefined ? {} : { name: `${example.name}Again` }
    slack.examples.push({ ...example, ...name, call: to })
  }
}

test('aNewCallEndsTheRunWithTheFilesToChangeByHand', () => {
  const lines = byHand(slack => {
    copyCall(slack, 'slack.channels', 'slack.rooms', 'rooms()')
    return undefined
  })
  const files = [
    `  ${services}/Capabilities/SlackService.swift`,
    `  ${services}/Capabilities/SlackSamples.swift`,
    `  ${framework}/testing/samples/slack.ts`,
    `  ${framework}/testing/sample.ts`,
    `  ${framework}/client/calls.ts`,
    `  ${framework}/client/index.ts`,
  ]
  const start = "Still to change by hand for slack.rooms, where it isn't done yet:"
  assert.deepEqual(lines, [start, ...files, readme])

  // One whose arg has a target needs the harness to know which channel it reads too.
  const targeted = byHand(slack => {
    copyCall(slack, 'slack.thread', 'slack.replies', 'replies(channel, ts)')
    return undefined
  })
  assert.ok(targeted.includes(`  ${framework}/testing/call-args.ts`))
})

test('aNewCapabilityEndsTheRunWithItsServiceAndSampleToo', () => {
  const lines = byHand((_slack, core) => {
    core.capabilities.push('calendar')
    return {
      capability: 'calendar',
      doc: ["Reads the user's calendar."],
      permissions: {
        'read-calendar': {
          tier: 'permissive',
          approved: '2026-12-21',
          title: 'Read your calendar',
        },
      },
      calls: {
        'calendar.next': {
          client: 'next()',
          args: {},
          answer: 'string',
          doc: ["The next event's title."],
          table: { answer: 'A title' },
          sample: { shape: 'string' },
        },
      },
      samples: { demo: { 'calendar.next': 'Stand-up' } },
      examples: [
        { call: 'calendar.next', args: {}, sample: 'demo', answer: 'Stand-up' },
        { call: 'calendar.next', args: {}, grants: [], refused: 'not-allowed' },
      ],
    }
  })
  assert.deepEqual(lines, [
    'Still to change by hand for the calendar capability, with calendar.next, ' +
      "where it isn't done yet:",
    `  ${services}/Capabilities/CalendarService.swift`,
    `  ${services}/HeimdallCore.swift`,
    `  ${services}/Capabilities/CapabilitySamples.swift`,
    `  ${framework}/testing/sample.ts`,
    `  ${framework}/client/calls.ts`,
    `  ${framework}/client/index.ts`,
    readme,
  ])
})

test('aChangeThatAddsNoCallNamesNoFiles', () => {
  const none = byHand(() => undefined)
  assert.deepEqual(none, [])
  const withArg = byHand(slack => {
    slack.calls['slack.history'].client = 'history(channel, { limit, oldest })'
    slack.calls['slack.history'].args.oldest = { format: 'ts', optional: true }
    return undefined
  })
  assert.deepEqual(withArg, [])
})
