// Tests the lines a run ends with when the change adds a call or a capability, which name the files
// still to change by hand, on a copy of the good fixture, and the same for what a module draws
// with, on the real blocks. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/hand-edits.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import { handEdits } from '../src/hand-edits.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import { run } from '../src/run.ts'
import type { UIChange } from './later-ui.ts'
import { laterUI, steps } from './later-ui.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-hand-edits-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const heimdall = 'Packages/Bifrost/Sources/Heimdall'
const services = `${heimdall}/Services`
const framework = 'modules/framework/src'
const sameBundle =
  '  Packages/Bifrost/Tests/HeimdallTests/Fixtures/SameBundle/built ' +
  '(node modules/framework/test/same-bundle.ts, last)'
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
    `  ${heimdall}/Model/SampleData.swift`,
    `  ${framework}/build/sample-data.ts`,
    `  ${services}/Capabilities/SlackSamples.swift`,
    `  ${framework}/testing/samples/slack.ts`,
    `  ${framework}/testing/sample.ts`,
    `  ${framework}/testing/call-args.ts`,
    `  ${framework}/testing/check-answer.ts`,
    `  ${framework}/client/calls.ts`,
    `  ${framework}/client/index.ts`,
    sameBundle,
  ]
  const start = "Still to change by hand for slack.rooms, where it isn't done yet:"
  assert.deepEqual(lines, [start, ...files, readme])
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
    `  ${services}/HeimdallLinks.swift`,
    `  ${services}/Capabilities/CapabilitySamples.swift`,
    '  Packages/Bifrost/Sources/BifrostApp/UI/ShellModules.swift',
    `  ${heimdall}/Model/ModuleRecord.swift`,
    `  ${heimdall}/UI/ApprovalView.swift`,
    '  Packages/Bifrost/Sources/BifrostApp/UI/HeimdallRows.swift',
    `  ${heimdall}/Model/SampleData.swift`,
    `  ${framework}/build/sample-data.ts`,
    `  ${framework}/testing/sample.ts`,
    `  ${framework}/testing/call-args.ts`,
    `  ${framework}/testing/check-answer.ts`,
    `  ${framework}/client/calls.ts`,
    `  ${framework}/client/index.ts`,
    '  modules/framework/guides/permissions.md ' +
      '(pnpm build in modules, then node modules/framework/tools/tables.ts)',
    sameBundle,
    readme,
  ])
})

// The files a new call or capability doesn't make, so each is there to change.
test('everyFileItNamesIsThere', () => {
  const lines = byHand(slack => {
    copyCall(slack, 'slack.channels', 'slack.rooms', 'rooms()')
    slack.permissions['slack-rooms'] = { ...slack.permissions['slack-read'] }
    delete slack.permissions['slack-rooms'].target
    slack.permissions['slack-rooms'].title = 'See your rooms'
    slack.permissions['slack-rooms'].tier = 'standard'
    delete slack.permissions['slack-rooms'].swift
    for (const call of Object.values<Loose>(slack.calls)) call.permission = 'slack-read'
    slack.calls['slack.rooms'].permission = 'slack-rooms'
    return undefined
  })
  const repo = join(import.meta.dirname, '..', '..', '..')
  const files = lines.filter(line => line.startsWith('  ')).map(line => line.trim().split(' (')[0])
  assert.ok(files.length > 12)
  for (const file of files) assert.ok(existsSync(join(repo, file)), file)
})

// What the generator can't make of something new in ui.json is the way Bifrost draws it.
describe('somethingNewToDrawWithEndsTheRunWithWhatDrawsIt', () => {
  const views = `  ${heimdall}/UI/Blocks (what draws it)`
  const icons = '  Packages/Bifrost/Sources/BifrostLook/UI/Icons.swift'
  const guide =
    '  modules/framework/guides/older-bifrosts.md (pnpm build in modules, then ' +
    'node modules/framework/tools/tables.ts)'
  const more = '"How `ui` grows" in modules/protocol/README.md says what each one needs.'
  const rows: [string, UIChange, string, string[]][] = [
    [
      'a block',
      steps[0],
      'Ribbon, Card.motto, Card.onFold, Toolbar.motto, SourceLink.aside',
      [views],
    ],
    [
      'a choice, an icon and children',
      ({ blocks, icons: names }) => {
        blocks.Badge.props.tone.choice.push('festive')
        blocks.Loading.children = 'text'
        names.push('kite')
      },
      'Loading.children, Badge.tone.festive, icons.kite',
      [views, icons],
    ],
    ['only an icon', ({ icons: names }) => names.push('kite'), 'icons.kite', [icons]],
  ]
  test.each(rows)('%s', (_name, change, what, files) => {
    const { lock, entries } = planLock(laterUI([]).lock, laterUI([change]).specs, nothingReleased)
    const lines = handEdits(laterUI([change]).specs, lock, entries)
    const start = `Still to change by hand for ${what}, where it isn't done yet:`
    assert.deepEqual(lines, [start, ...files, guide, sameBundle, more])
    const repo = join(import.meta.dirname, '..', '..', '..')
    for (const file of files) assert.ok(existsSync(join(repo, file.trim().split(' (')[0])), file)
  })

  test('andNothingWhenItIsAllInTheBase', () => {
    const { specs, lock } = laterUI()
    assert.deepEqual(handEdits(specs, lock, planLock(lock, specs, nothingReleased).entries), [])
  })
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
