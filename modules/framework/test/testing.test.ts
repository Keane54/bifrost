// Tests the harness an author tests a module with: runModule against a real bundle, the batch
// checker fed raw ops so the renderer's clean can't hide a mistake, the sample answers, and the
// host's caps on calls. Every number and text the harness shares with Bifrost comes from the
// capability specs or is read from the Swift here, rather than typed in twice. Vitest runs this
// file as it is: pnpm exec vitest run framework/test/testing.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { describe, test, vi } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import { icons } from '../src/blocks/schema.ts'
import { checkRequires, ManifestError } from '../src/build/manifest.ts'
import { limits } from '../src/client/calls.ts'
import { baseline, baselineLimits } from '../src/client/generated/baseline.ts'
import type {
  Catalogue,
  CatalogueCall,
  CatalogueInventory,
} from '../src/client/generated/catalogue.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { discussCards, maxMarksPerCharacter } from '../src/testing/call-args.ts'
import { linkUnits, webLink } from '../src/testing/check-batch.ts'
import { sessionBytes, sessionRows } from '../src/testing/fit.ts'
import { parseDiscussCall } from '../src/testing/generated/discuss.ts'
import { hostInventory, permissionIds } from '../src/testing/generated/index.ts'
import { hostLimits, prelude } from '../src/testing/host.ts'
import type { Answer, Json, ModuleRun, Op, RunOptions } from '../src/testing/index.ts'
import {
  BatchChecker,
  inventoryAt,
  replay,
  runModule,
  sampleAnswers,
} from '../src/testing/index.ts'
import { incompatibleLine, inventoryFrom, playedHost, unmetOf } from '../src/testing/inventory.ts'
import { answerBytes, discussWait, permissionFor, refusalTexts } from '../src/testing/sample.ts'
import { bundle } from './bundle.ts'
import { baseline as fixtureBaseline } from './fixtures/generated/baseline.ts'
import { plainAnswer } from './plain-answer.ts'
import { findLet, matchesBetween, readSwift, swiftFile } from './swift-source.ts'

const repo = join(import.meta.dirname, '..', '..', '..')
const manifest = { panels: [{ id: 'main' }, { id: 'detail' }] }

// The ids of the Panels a run shows.
const panelIds = (run: ModuleRun) =>
  run.tree().map(panel => (typeof panel === 'string' ? panel : panel.props.id))

test('replayDeletesRemovedNodes', () => {
  const batches: Op[][] = [
    [
      ['create', 1, 'Stack', {}],
      ['create', 2, 'Text', {}],
      ['text', 3, 'Gone'],
      ['append', 2, 3],
      ['append', 1, 2],
      ['append', 0, 1],
    ],
    [['remove', 0, 1]],
  ]
  assert.deepEqual(replay(batches), [])
  // Node 3 went with its grandparent, so naming it now is an op the host would refuse.
  assert.throws(() => replay([...batches, [['setText', 3, 'Back']]]), /node 3 wasn't created/)
  assert.throws(() => replay([...batches, [['append', 0, 2]]]), /node 2 wasn't created/)
})

// The list comes straight after the code, in the manifest's order whatever order the test gives, so
// the first batch has the open panel and nothing else, and the closed one never runs. That's what
// the real host does too.
test('runModuleSendsPanelsAfterTheCode', async () => {
  const code = await bundle(`
    import { useEffect } from 'react'
    import { onSignal, Panels, render, Text } from '../src/index.ts'
    onSignal('panels', panels => console.log('panels', JSON.stringify(panels)))
    const Main = () => {
      useEffect(() => console.log('main ran'), [])
      return <Text>Main</Text>
    }
    const entries = { main: () => <Main />, detail: () => <Text>Detail</Text> }
    render(<Panels panels={entries} />)
  `)

  const one = runModule(code, { manifest, openPanels: ['detail'] })
  await one.settle()
  const created = (batch: Op[] = []) =>
    batch.flatMap(op => (op[0] === 'create' && op[2] === 'Panel' ? [op[3].id] : []))
  assert.deepEqual([one.batches.length, created(one.batches[0])], [1, ['detail']])
  assert.deepEqual(one.logs, ['panels ["detail"]'])
  assert.deepEqual(panelIds(one), ['detail'])
  assert.deepEqual(one.find('Panel').children, [
    { id: one.find('Text').id, type: 'Text', props: {}, children: ['Detail'] },
  ])
  assert.deepEqual(one.refusals, [])

  const both = runModule(code, { manifest, openPanels: ['detail', 'main'] })
  await both.settle()
  assert.deepEqual(both.logs, ['panels ["main","detail"]', 'main ran'])
  assert.deepEqual(panelIds(both), ['main', 'detail'])

  const all = runModule(code, { manifest })
  await all.settle()
  assert.deepEqual(all.logs, ['panels ["main","detail"]', 'main ran'])
  assert.throws(() => runModule(code, { manifest, openPanels: ['extra'] }), /extra/)
})

// Bifrost starts a module with its first open panel and ends it with its last, whatever it still
// has to do, so a job that only works with every panel closed can't pass here. The module's own
// timer goes on for as long as it runs, and its call is still waiting when the panels close.
test('aModuleOnlyRunsWhileAPanelIsOpen', async () => {
  const code = await bundle(`
    import { bifrost, onSignal, Panels, render, Text } from '../src/index.ts'
    onSignal('panels', panels => console.log('panels', JSON.stringify(panels)))
    const tick = () => { console.log('tick'); setTimeout(tick, 5) }
    tick()
    bifrost.usage().then(() => console.log('answered'))
    render(<Panels panels={{ main: () => <Text>Main</Text>, detail: () => <Text>Detail</Text> }} />)
  `)
  const only = /Bifrost only runs a module while one of its panels is open/
  assert.throws(() => runModule(code, { manifest, openPanels: [] }), only)

  let reply = () => {}
  const usage = new Promise<null>(resolve => {
    reply = () => resolve(null)
  })
  let say = (_text: string) => {}
  const permissions = [{ id: 'read-usage', reason: 'Reads it.' }]
  const run = runModule(code, {
    manifest: { ...manifest, permissions },
    answer: (_name, _args, context) => {
      say = text => context?.log(text)
      return usage
    },
  })
  const wait = () => new Promise(resolve => setTimeout(resolve, 40))
  await wait()
  // One panel closing leaves the module running.
  run.signal('panels', ['main'])
  await wait()
  assert.deepEqual(panelIds(run), ['main'])
  const seen = run.logs.length
  assert.ok(seen > 2)

  // The module never hears the empty list, as Bifrost has ended it by then, and nothing it had
  // going counts any more.
  run.signal('panels', [])
  const [batches, calls, logs] = [run.batches, run.calls, run.logs].map(each => [...each])
  reply()
  await wait()
  say('late')
  assert.deepEqual(run.logs, logs)
  assert.equal(run.logs.includes('panels []'), false)
  assert.equal(run.logs.includes('answered'), false)
  assert.deepEqual(run.batches, batches)
  assert.deepEqual(run.calls, calls)
  assert.deepEqual(run.tree(), [])
  const over = /The module has stopped, as its last panel closed/
  assert.throws(() => run.find('Text'), over)
  assert.throws(() => run.signal('refresh', null), over)
  assert.throws(() => run.signal('panels', ['main']), over)
  await assert.rejects(run.advance(1_000), over)
  await run.settle()
})

// A note that loads from storage, a field that edits it and a Save that stores it, run against
// sample answers the way an author's own test would.
test('aRunPressesEditsAndCallsAsBifrostWould', async () => {
  const code = await bundle(`
    import { useState } from 'react'
    import { Button, Panels, render, Stack, Text, TextField, useStorage } from '../src/index.ts'
    function Note() {
      const [note, setNote, { loading }] = useStorage('note', '')
      const [draft, setDraft] = useState<string | null>(null)
      return (
        <Stack>
          <TextField label="Note" value={draft ?? note} onChange={setDraft} />
          <Button label="Save" disabled={draft === null} onPress={() => setNote(draft ?? '')} />
          <Text>{loading ? 'Loading' : 'Saved: ' + note}</Text>
        </Stack>
      )
    }
    render(<Panels panels={{ main: () => <Note /> }} />)
  `)
  const answer = sampleAnswers({ version: 1, storage: { note: 'First' } })
  const run = runModule(code, { manifest: { panels: [{ id: 'main' }] }, answer })
  await run.settle()
  run.find('Text', 'Saved: First')
  assert.throws(() => run.press(run.find('Button', 'Save')), /Button node \d+ is disabled/)

  const field = run.find('TextField', 'Note')
  run.edit(field, 'Second')
  await run.settle()
  // The field's value comes back with the seq of the edit, so Bifrost knows it's caught up.
  const echo = run.batches.at(-1)?.find(op => op[1] === field.id)
  assert.deepEqual(echo, ['update', field.id, { value: 'Second', valueSeq: 1 }])
  run.press(run.find('Button', 'Save'))
  await run.settle()

  assert.equal(run.find('TextField', 'Note').props.value, 'Second')
  run.find('Text', 'Saved: Second')
  assert.deepEqual(run.calls, [
    { name: 'storage.get', args: { key: 'note' } },
    { name: 'storage.set', args: { key: 'note', value: 'Second' } },
  ])
  assert.equal(await answer('storage.get', { key: 'note' }), 'Second')
  assert.deepEqual(run.refusals, [])
  assert.throws(() => run.find('Text', 'Nothing like this'), /no Text holding "Nothing like this"/)
})

// Bifrost pauses a module at the first batch it refuses, so the run stops there as well.
test('aRefusedBatchPausesTheRun', async () => {
  const run = runModule(
    `__bifrostSend([['create', 1, 'Stack', {}], ['append', 0, 1]])
     __bifrostSend([['create', 2, 'Panel', { id: 'main' }], ['append', 0, 2]])`,
    { manifest },
  )
  await run.settle()
  const line = "Stack node 1 can't go at the root, which only takes Panels"
  assert.deepEqual(run.refusals, [line])
  assert.equal(run.batches.length, 2)
  assert.deepEqual(run.tree(), [])
  assert.throws(() => run.signal('refresh', null), new RegExp(`paused.*${line}`))
})

// A Panel for main at node 1, which most checks put their ops under.
const mainPanel: Op[] = [
  ['create', 1, 'Panel', { id: 'main' }],
  ['append', 0, 1],
]
const check = (ops: unknown[]) => new BatchChecker(['main']).check([...mainPanel, ...ops])

test('aGapOutsideItsRangeIsRefused', () => {
  const stack = (gap: number) => [
    ['create', 2, 'Stack', { gap }],
    ['append', 1, 2],
  ]
  assert.deepEqual(check(stack(40)), ["Stack node 2: gap 40 isn't a whole number from 0 to 32"])
  assert.deepEqual(check(stack(8.5)), ["Stack node 2: gap 8.5 isn't a whole number from 0 to 32"])
  assert.deepEqual(check(stack(32)), [])
})

// The cap counts UTF-16 units, so 100 emoji and a letter are 201 of them.
test('aLabelOverItsCapIsRefused', () => {
  const button = (label: string) => [
    ['create', 2, 'Button', { label }],
    ['append', 1, 2],
  ]
  const label = '\u{1F600}'.repeat(100) + 'x'
  assert.equal(label.length, 201)
  assert.deepEqual(check(button(label)), [
    'Button node 2: label is 201 UTF-16 units long, over its cap of 200',
  ])
  assert.deepEqual(check(button(label.slice(0, -1))), [])
})

test('aBlockInsideTextIsRefused', () => {
  const ops = [
    ['create', 2, 'Text', {}],
    ['create', 3, 'Stack', {}],
    ['append', 2, 3],
    ['append', 1, 2],
  ]
  assert.deepEqual(check(ops), ["Text node 2 only holds text, so Stack node 3 can't go in it"])
})

test('aPanelTheManifestDoesntNameIsRefused', () => {
  const checker = new BatchChecker(['main', 'detail'])
  const panel = (node: number, id: string) => [
    ['create', node, 'Panel', { id }],
    ['append', 0, node],
  ]
  assert.deepEqual(checker.check(panel(1, 'extra')), [
    'Panel node 1: the manifest has no panel "extra", only main or detail',
  ])
  assert.deepEqual(checker.check(panel(1, 'main')), [])
  // A manifest panel is drawn once, but an update can move a Panel to another one.
  assert.deepEqual(checker.check(panel(2, 'main')), [
    'Panel node 2: the panel "main" is already drawn by Panel node 1',
  ])
  assert.deepEqual(checker.check([['update', 1, { id: 'detail' }]]), [])
  assert.deepEqual(checker.check(panel(2, 'main')), [])
})

test('aBlockAtTheRootThatIsntAPanelIsRefused', () => {
  const checker = new BatchChecker(['main'])
  assert.deepEqual(
    checker.check([
      ['create', 1, 'Stack', {}],
      ['append', 0, 1],
    ]),
    ["Stack node 1 can't go at the root, which only takes Panels"],
  )
  assert.deepEqual(
    checker.check([
      ['text', 1, 'Loose'],
      ['append', 0, 1],
    ]),
    ["The text node 1 can't go at the root, which only takes Panels"],
  )
  // And a Panel only goes at the root.
  const inner = [
    ['create', 2, 'Panel', { id: 'detail' }],
    ['append', 1, 2],
  ]
  assert.deepEqual(new BatchChecker(['main', 'detail']).check([...mainPanel, ...inner]), [
    "Panel node 2 can't go in Panel node 1, as a Panel only goes at the root",
  ])
})

// Something this version of Bifrost doesn't have gets the reason the panel's own notice gives, and
// a value of the wrong type doesn't, as no version would take it.
test('somethingThisBifrostDoesntHaveSaysSo', () => {
  const line = (type: string, props: Record<string, unknown>) =>
    new BatchChecker(['main']).check([['create', 1, type, props]])
  assert.deepEqual(line('Hologram', {}), [
    `Op 0 makes a "Hologram", which is a block this version of Bifrost doesn't have`,
  ])
  assert.deepEqual(line('Toolbar', { footer: 'a' }), [
    `Toolbar node 1 has a prop ` +
      `this version of Bifrost doesn't have, "footer", as it takes no props`,
  ])
  assert.deepEqual(line('Text', { tone: 'loud' }), [
    `Text node 1: tone "loud" is a value this version of Bifrost doesn't have, as it only takes ` +
      'normal, dim and strong',
  ])
  assert.deepEqual(line('Button', { icon: 'unicorn' }), [
    `Button node 1: icon "unicorn" is a value this version of Bifrost doesn't have, as it only ` +
      `takes ${icons.slice(0, -1).join(', ')} and ${icons.at(-1)}`,
  ])
  assert.deepEqual(line('Text', { tone: 1 }), ["Text node 1: tone 1 isn't text"])
  assert.deepEqual(line('Button', { icon: 1 }), ["Button node 1: icon 1 isn't text"])
})

test('anUnknownPropIsRefused', () => {
  assert.deepEqual(
    check([
      ['create', 2, 'Stack', { colour: 'red' }],
      ['append', 1, 2],
    ]),
    [
      `Stack node 2 has a prop ` +
        `this version of Bifrost doesn't have, "colour", as it only takes gap and align`,
    ],
  )
  // A null prop is left out on the way to the screen, but an update can't take away one the block
  // doesn't have.
  assert.deepEqual(
    check([
      ['create', 2, 'Stack', { colour: null }],
      ['append', 1, 2],
    ]),
    [],
  )
  assert.deepEqual(check([['update', 1, { colour: null }]]), [
    `Panel node 1 has a prop this version of Bifrost doesn't have, "colour", as it only takes id`,
  ])
})

test('aMissingRequiredPropIsRefused', () => {
  assert.deepEqual(
    check([
      ['create', 2, 'Stat', { label: 'Sessions' }],
      ['append', 1, 2],
    ]),
    ['Stat node 2: value is required'],
  )
  // Taking one away later is refused too.
  const stat = [
    ['create', 2, 'Stat', { label: 'Sessions', value: '3' }],
    ['append', 1, 2],
  ]
  assert.deepEqual(check([...stat, ['update', 2, { value: null }]]), [
    'Stat node 2: value is required',
  ])
})

test('aHiddenCharacterInARawOpIsRefused', () => {
  const text = (content: string) => [
    ['create', 2, 'Text', {}],
    ['text', 3, content],
    ['append', 2, 3],
    ['append', 1, 2],
  ]
  assert.deepEqual(check(text('a\u{200B}b')), [
    'The text node 3 holds the hidden character U+200B, which Heimdall refuses in any text',
  ])
  // A text node can hold lines.
  assert.deepEqual(check(text('one\ntwo\tthree')), [])

  const button = (label: string) => [
    ['create', 2, 'Button', { label }],
    ['append', 1, 2],
  ]
  assert.deepEqual(check(button('Save\u{202E}')), [
    'Button node 2: label holds the hidden character U+202E, which Heimdall refuses in any text',
  ])
  assert.deepEqual(check(button('Save\nnow')), [
    'Button node 2: label has a line break or tab, but it has to be on one line',
  ])
  const select = [
    ['create', 2, 'Select', { options: [{ value: 'a', label: 'A\u{2060}' }] }],
    ['append', 1, 2],
  ]
  assert.deepEqual(check(select), [
    'Select node 2: options[0].label holds the hidden character U+2060, ' +
      'which Heimdall refuses in any text',
  ])
})

// A chain of Stacks under the Panel, where node n sits at depth n, built top down as a person
// would write the ops, or bottom up and hung on the root last, as the renderer sends a new tree.
function chain(deepest: number, bottomUp = false): Op[] {
  const stacks: { made: Op; hung: Op }[] = []
  for (let id = 2; id <= deepest; id++) {
    stacks.push({ made: ['create', id, 'Stack', {}], hung: ['append', id - 1, id] })
  }
  if (!bottomUp) return [...mainPanel, ...stacks.flatMap(stack => [stack.made, stack.hung])]
  const made = stacks.map(stack => stack.made)
  const hung = stacks.map(stack => stack.hung).reverse()
  return [['create', 1, 'Panel', { id: 'main' }], ...made, ...hung, ['append', 0, 1]]
}

test('tooDeepATreeIsRefused', () => {
  const checker = () => new BatchChecker(['main'])
  assert.deepEqual(checker().check(chain(24)), [])
  assert.deepEqual(checker().check(chain(25)), [
    "Op 49 puts node 25 in Stack node 24, which takes the tree deeper than Heimdall's cap of " +
      '24 levels',
  ])
  assert.deepEqual(checker().check(chain(24, true)), [])
  assert.deepEqual(checker().check(chain(25, true)), [
    "Op 48 puts node 2 in Panel node 1, which takes the tree deeper than Heimdall's cap of " +
      '24 levels',
  ])
})

// Node 5,001 is one over the cap, and the checker keeps its tree across batches, so it counts the
// 5,000 already there.
test('aNodeOverTheCapIsRefused', () => {
  const checker = new BatchChecker(['main'])
  const full: Op[] = [...mainPanel]
  for (let id = 2; id <= 5_000; id++) full.push(['create', id, 'Stack', {}], ['append', 1, id])
  assert.deepEqual(checker.check(full), [])
  const one = (id: number): Op[] => [
    ['create', id, 'Stack', {}],
    ['append', 1, id],
  ]
  assert.deepEqual(checker.check(one(5_001)), [
    "The tree would hold 5,001 nodes, over Heimdall's cap of 5,000 nodes",
  ])
  // Taking one away makes room again, before or after, as React makes rows that move to another
  // list before it takes the old ones away.
  assert.deepEqual(checker.check([['remove', 1, 5_000], ...one(5_001)]), [])
  assert.deepEqual(checker.check([...one(5_002), ['remove', 1, 5_001]]), [])
})

// Heimdall takes a batch whole or not at all, so after a refusal the tree is as it was, and the
// same ids can be used again.
test('aRefusedBatchChangesNothing', () => {
  const checker = new BatchChecker(['main'])
  assert.deepEqual(checker.check(mainPanel), [])
  const stack: Op[] = [
    ['create', 2, 'Stack', {}],
    ['append', 1, 2],
  ]
  assert.deepEqual(checker.check([...stack, ['setText', 2, 'Not text']]), [
    "Op 2 sets the text of Stack node 2, which isn't a text node",
  ])
  assert.deepEqual(checker.check(stack), [])
  assert.deepEqual(checker.check([['create', 3, 'Stack', {}]]), [
    'Stack node 3 was made but never put in the tree',
  ])
})

test('theOpAndTextCapsHold', () => {
  const ops = Array.from({ length: 20_001 }, (): Op => ['hide', 1])
  assert.deepEqual(new BatchChecker(['main']).check(ops), [
    "The batch has 20,001 ops, over Heimdall's cap of 20,000",
  ])

  // 50 text nodes of up to 8,000 units each, and the Panel's id, come to exactly 400,000.
  const checker = new BatchChecker(['main'])
  const texts: Op[] = [...mainPanel]
  for (let at = 0; at < 50; at++) {
    const block = 2 + at * 2
    const length = at === 49 ? 8_000 - 'main'.length : 8_000
    texts.push(['create', block, 'Text', {}], ['text', block + 1, 'x'.repeat(length)])
    texts.push(['append', block, block + 1], ['append', 1, block])
  }
  assert.deepEqual(checker.check(texts), [])
  assert.deepEqual(checker.check([['setText', 101, 'x'.repeat(7_997)]]), [
    "The tree would hold 400,001 UTF-16 units of text, over Heimdall's budget of 400,000",
  ])
})

// A batch comes on one line of at most 1 MiB, and most Chinese, Japanese and Korean characters take
// three bytes there, so 360,000 of them go over it though the tree takes 400,000 units.
test('aBatchLongerThanItsLineIsRefused', () => {
  const texts = (character: string): Op[] => [
    ...mainPanel,
    ...Array.from({ length: 45 }, (_, at): Op[] => [
      ['create', 2 + at * 2, 'Text', {}],
      ['text', 3 + at * 2, character.repeat(8_000)],
      ['append', 2 + at * 2, 3 + at * 2],
      ['append', 1, 2 + at * 2],
    ]).flat(),
  ]
  assert.deepEqual(new BatchChecker(['main']).check(texts('x')), [])
  const [line = ''] = new BatchChecker(['main']).check(texts('日'))
  assert.match(line, /^The batch is 1,08\d,\d{3} bytes of JSON, over Heimdall's cap of 1,048,576$/)
})

// Slack's ids for the tests below: two channels, a user and three messages' ts, oldest first.
const channel = 'C0123ABCD'
const otherChannel = 'C0456EFGH'
const user = 'U0123ABCD'
const [older, old, newest] = ['1765101600.000100', '1765101700.000100', '1765101800.000100']
const slackRef = { channel, ts: newest }

// A SourceLink under the Panel at node 1.
const sourceLink = (props: Record<string, Json>): Op[] => [
  ['create', 2, 'SourceLink', props],
  ['append', 1, 2],
]
const docs = 'https://example.com/docs'

test('aSourceLinkNeedsExactlyOneTarget', () => {
  assert.deepEqual(check(sourceLink({ label: 'Docs', href: docs })), [])
  assert.deepEqual(check(sourceLink({ label: 'Open', slack: slackRef, disabled: true })), [])
  // A thread of null is no thread, as a message outside one has a null threadTs.
  const reply = { ...slackRef, thread: older }
  assert.deepEqual(check(sourceLink({ label: 'Open', slack: { ...slackRef, thread: null } })), [])
  assert.deepEqual(check(sourceLink({ label: 'Open', slack: reply })), [])

  const needs = 'SourceLink node 2 needs href or slack, not both.'
  assert.deepEqual(check(sourceLink({ label: 'None' })), [needs])
  assert.deepEqual(check(sourceLink({ label: 'Both', href: docs, slack: slackRef })), [needs])
  // An update that takes the target away or adds the other is refused too, and a swap goes.
  const made = sourceLink({ label: 'Docs', href: docs })
  assert.deepEqual(check([...made, ['update', 2, { href: null }]]), [needs])
  assert.deepEqual(check([...made, ['update', 2, { slack: slackRef }]]), [needs])
  assert.deepEqual(check([...made, ['update', 2, { href: null, slack: slackRef }]]), [])
  // The label is required, on one line and never empty, and a press has no handler to call.
  assert.deepEqual(check(sourceLink({ href: docs })), ['SourceLink node 2: label is required'])
  assert.deepEqual(check(sourceLink({ label: '', href: docs })), [
    'SourceLink node 2: label is 0 UTF-16 units long, and it needs at least 1',
  ])
  assert.deepEqual(check(sourceLink({ label: 'Docs', href: docs, onPress: { $fn: 1 } })), [
    `SourceLink node 2 has a prop ` +
      `this version of Bifrost doesn't have, "onPress", as it only takes label, ` +
      'href, slack and disabled',
  ])
})

test('aSourceLinkWithABadHrefIsRefused', () => {
  const refused = (href: Json) => check(sourceLink({ label: 'Docs', href }))
  const rule = 'must be an https URL to a public host, with no login details or custom port.'
  for (const href of ['http://example.com/', 'https://a.com@evil.test/', 'https://localhost/']) {
    assert.deepEqual(refused(href), [`SourceLink node 2: href ${JSON.stringify(href)} ${rule}`])
  }
  assert.deepEqual(refused(`https://example.com/a\u{202E}b`), [
    'SourceLink node 2: href holds the hidden character U+202E, which Heimdall refuses in any text',
  ])
  assert.deepEqual(refused(`https://example.com/${'a'.repeat(2_029)}`), [
    'SourceLink node 2: href is 2,049 UTF-16 units long, over its cap of 2,048',
  ])
  assert.deepEqual(refused(7), ["SourceLink node 2: href 7 isn't text"])

  // A slack ref is exactly channel and ts, and thread for a reply, each one of Slack's ids, so a
  // channel's name, an extra key or a thread that isn't a ts is refused.
  const message = 'must be {channel, ts} with Slack ids, plus thread for a reply.'
  for (const slack of [
    { ...slackRef, channel: 'general' },
    { ...slackRef, ts: '1765101800' },
    { ...slackRef, thread: 'yes' },
    { ...slackRef, team: 'T0123ABCD' },
    { channel },
    'C0123ABCD/1765101800.000100',
  ]) {
    const json = JSON.stringify(slack)
    const shown = json.length > 40 ? `${json.slice(0, 40)}...` : json
    const lines = check(sourceLink({ label: 'Open', slack }))
    assert.deepEqual(lines, [`SourceLink node 2: slack ${shown} ${message}`], json)
  }
  const hidden = { ...slackRef, ts: '\u{200B}' }
  assert.deepEqual(check(sourceLink({ label: 'Open', slack: hidden })), [
    'SourceLink node 2: slack.ts holds the hidden character U+200B, which Heimdall refuses in ' +
      'any text',
  ])
})

// The cases of eachBadLinkIsRefused in LinkRuleTests.swift, copied in, so webLink agrees with
// LinkRule.web on each: every way a link could leave by the back door or hide what it is.
test('theLinkRulesMatchHeimdall', () => {
  assert.equal(linkUnits, findLet(readSwift('Heimdall/Model/LinkRule.swift'), 'maxUnits'))
  const long = `https://example.com/${'a'.repeat(2_029)}`
  assert.equal(long.length, 2_049)
  const refused = [
    'http://example.com/',
    'https://user:pw@example.com/',
    'https://example.com@evil.test/',
    'https://127.0.0.1/',
    'https://[::1]/',
    'https://localhost/',
    'https://printer.local/',
    'https://example.com:8443/',
    'javascript:alert(1)',
    'file:///etc/hosts',
    'https:///path',
    long,
    'https://example.com/a\u{202E}b',
    'https://example.com\\@evil.test/',
    'https://example.com/a\tb',
    'https://example.com/a\nb',
    'https://EXAMPLE.com/',
    'https://example.com./',
    'https://example.com:/',
    'https://example.com:0443/',
    'https://exa mple.com/',
    'HTTPS://example.com/',
    'https://example.com/\u{200B}',
    '',
    'https://xn--bcher-kva.example:443:443/',
    'https://example.com/a[b]',
    'https://example.com/a%zz',
    'https://example.com/a%2',
    'https://a.com/#b#',
  ]
  for (const text of refused) assert.equal(webLink(text), null, text)
  const taken = [
    'https://example.com:443/a?b=c#d',
    long.slice(0, -1),
    'https://example.com/a%2Fb?q=%E2%9C%93#top',
  ]
  for (const text of taken) assert.equal(webLink(text), text, text)
  assert.equal(webLink('https://xn--bcher-kva.example/'), 'https://xn--bcher-kva.example/')
})

const refusal = (code: string) => ({
  code,
  message: refusalTexts[code as keyof typeof refusalTexts],
})

// A state and a source this SDK doesn't know, as a later Bifrost could answer with, reach the
// module as the strings they are, while a closed enum still takes only its own values.
test('aModuleSeesAStateItDoesntKnow', async () => {
  const sessions = [{ branch: null, folder: '/work', name: 'Notes', state: 'waiting-for-review' }]
  const usage = { source: 'team', updatedAt: 1, fiveHour: null, sevenDay: null }
  const answer = sampleAnswers({
    version: 1,
    calls: { 'sessions.list': sessions, 'usage.get': usage },
  })
  assert.deepEqual(await answer('sessions.list', {}), sessions)
  assert.deepEqual(await answer('usage.get', {}), usage)
  const service = { id: 'a', name: 'A', since: null, checkedAt: null, incidents: [] }
  assert.throws(() =>
    sampleAnswers({
      version: 1,
      calls: { 'serviceStatus.get': [{ ...service, level: 'wobbly' }] },
    }),
  )
  assert.throws(() =>
    sampleAnswers({
      version: 1,
      calls: { 'sessions.list': [{ ...sessions[0], state: 'x'.repeat(41) }] },
    }),
  )
})

test('sampleAnswersServeStorageAndCalls', async () => {
  const sessions = [{ branch: null, folder: '/Users/example/notes', name: 'Notes', state: 'idle' }]
  const answer = sampleAnswers({
    version: 1,
    storage: { note: 'Kept', gone: null },
    calls: {
      'sessions.list': sessions,
      'usage.get': null,
      'llm.job': { text: 'A text answer', json: { items: ['one'] } },
    },
  })
  assert.equal(await answer('storage.get', { key: 'note' }), 'Kept')
  assert.equal(await answer('storage.get', { key: 'gone' }), null)
  assert.equal(await answer('storage.set', { key: 'note', value: 'New' }), null)
  assert.equal(await answer('storage.get', { key: 'note' }), 'New')
  assert.equal(await answer('storage.set', { key: 'note', value: null }), null)
  assert.equal(await answer('storage.get', { key: 'note' }), null)

  assert.deepEqual(await answer('llm.job', { prompt: 'Sum it up', json: true }), {
    json: { items: ['one'] },
  })
  assert.deepEqual(await answer('llm.job', { prompt: 'Sum it up' }), { text: 'A text answer' })
  assert.deepEqual(await answer('sessions.list', {}), sessions)
  // usage.get's null is the answer before Bifrost has read any usage.
  assert.equal(await answer('usage.get', {}), null)
  await assert.rejects(async () => answer('serviceStatus.get', {}), refusal('no-sample-data'))

  // Only the four calls that read Bifrost's data, and a job asking for the answer the file
  // hasn't got, have no answer.
  const empty = sampleAnswers({ version: 1, calls: { 'llm.job': { text: 'Only text' } } })
  for (const [name, args] of [
    ['sessions.list', {}],
    ['usage.get', {}],
    ['serviceStatus.get', {}],
    ['llm.job', { prompt: 'Sum it up', json: true }],
  ] as const) {
    await assert.rejects(async () => empty(name, args), refusal('no-sample-data'), name)
  }
  assert.equal(await empty('storage.get', { key: 'note' }), null)
})

// Storage keeps the real cap, measured as compact JSON: braces, "key":value and a comma between.
test('sampleStorageKeepsTheRealCap', async () => {
  const answer = sampleAnswers({ version: 1 })
  const value = (length: number) => 'x'.repeat(length)
  // {"big":"xx...x"} is 10 bytes besides the value.
  const fits = limits.storageBytes - 10
  await assert.rejects(
    async () => answer('storage.set', { key: 'big', value: value(fits + 1) }),
    refusal('storage-full'),
  )
  assert.equal(await answer('storage.get', { key: 'big' }), null)
  assert.equal(await answer('storage.set', { key: 'big', value: value(fits) }), null)
  await assert.rejects(
    async () => answer('storage.set', { key: 'b', value: 1 }),
    refusal('storage-full'),
  )
})

// Bifrost reads every call before the sample answers it, so args it would turn down are turned
// down here too.
test('aCallBifrostWouldTurnDownIsTurnedDown', async () => {
  const answer = sampleAnswers({ version: 1 })
  const turnedDown: [string, Json, string][] = [
    ['storage.list', {}, 'unknown-call'],
    ['storage.get', { key: 'Note' }, 'bad-input'],
    ['storage.get', { key: 'note', extra: 1 }, 'bad-input'],
    ['storage.set', { key: 'note' }, 'bad-input'],
    ['notify', { title: 'One\ntwo' }, 'bad-input'],
    ['llm.job', { prompt: ' \u{200B}\n' }, 'bad-input'],
    ['llm.job', { prompt: 'Sum it up', json: 'yes' }, 'bad-input'],
    ['discuss.request', { title: 'Plan', cards: [{ label: 'Notes', text: '' }] }, 'bad-input'],
    ['sessions.list', { all: true }, 'bad-input'],
  ]
  for (const [name, args, code] of turnedDown) {
    const what = `${name} ${JSON.stringify(args)}`
    await assert.rejects(async () => answer(name, args), refusal(code), what)
  }
})

// The batch checker takes a DiscussButton's cards with discuss.json's own card check, so it takes
// exactly the cards a request takes and reads them the same.
test('aButtonsCardsTakeWhatARequestTakes', () => {
  const card = (label: unknown, text: unknown) => ({ label, text })
  const values: unknown[] = [
    undefined,
    null,
    'cards',
    {},
    [],
    [card('Notes', 'One\n\ttwo')],
    Array.from({ length: limits.discussCards }, () => card('a', 'b')),
    Array.from({ length: limits.discussCards + 1 }, () => card('a', 'b')),
    [card('Notes', '')],
    [card('', 'Plan')],
    [card('a\tb', 'Plan')],
    [card('a'.repeat(limits.discussLabel), 'Plan')],
    [card('a'.repeat(limits.discussLabel + 1), 'Plan')],
    [card('Notes', 'b'.repeat(limits.discussText + 1))],
    [card('Notes', 'Plan\u{200B}')],
    [{ label: 'Notes', text: 'Plan', extra: 1 }],
    [{ label: 'Notes' }],
    ['Notes'],
  ]
  for (const value of values) {
    const args: { [key: string]: Json } = { title: 'Plan' }
    if (value !== undefined) args.cards = value as Json
    const call = parseDiscussCall('discuss.request', args)
    const want = typeof call === 'string' ? null : call.cards
    assert.deepEqual(discussCards(value), want, JSON.stringify(value) ?? 'left out')
  }
})

// As in sample mode, a notification and a Discuss request only go to the log, and a second
// request before the wait is over is turned down.
test('notifyAndDiscussAnswerAsInSampleMode', async () => {
  vi.useFakeTimers({ toFake: ['Date'], now: 0 })
  const logs: string[] = []
  const context = { log: (text: string) => logs.push(text) }
  const answer = sampleAnswers({ version: 1 })

  assert.equal(await answer('notify', { title: 'Saved', body: 'All done' }, context), null)
  const cards = [{ label: 'Notes', text: 'The plan so far' }]
  assert.equal(await answer('discuss.request', { title: 'Plan it', cards }, context), null)
  vi.setSystemTime(discussWait - 1)
  await assert.rejects(
    async () => answer('discuss.request', { title: 'Again' }, context),
    refusal('discuss-too-soon'),
  )
  vi.setSystemTime(discussWait)
  assert.equal(await answer('discuss.request', { title: 'Later' }, context), null)
  assert.deepEqual(logs, [
    'Sample data: a notification, Saved',
    'Sample data: a Discuss request, Plan it',
    'Sample data: a Discuss request, Later',
  ])

  // In a run the lines go to the run's log.
  const notifying = { ...manifest, permissions: [{ id: 'notify', reason: 'Says hello.' }] }
  const run = runModule(`__bifrostCall('notify', { title: 'Hi' })`, { manifest: notifying })
  await run.settle()
  assert.deepEqual(run.logs, ['Sample data: a notification, Hi'])
})

// Bifrost turns down a call whose permission the manifest doesn't ask for before anything answers
// it, sample data or not, so a module that forgot one fails its own test first.
test('aCallWithoutItsPermissionIsNotAllowed', async () => {
  const code = `
    for (const [name, args] of [
      ['notify', { title: 'Hi' }],
      ['sessions.list', {}],
      ['storage.get', { key: 'note' }],
      ['storage.list', {}],
    ]) {
      __bifrostCall(name, args).then(
        value => console.log(name, 'answered', JSON.stringify(value)),
        error => console.log(name, error.code, error.message),
      )
    }`
  const answered: string[] = []
  const answer = (name: string) => {
    answered.push(name)
    return name === 'sessions.list' ? [] : null
  }
  const without = runModule(code, { manifest, answer })
  await without.settle()
  const notAllowed = refusalTexts['not-allowed']
  assert.deepEqual([...without.logs].sort(), [
    `notify not-allowed ${notAllowed}`,
    `sessions.list not-allowed ${notAllowed}`,
    'storage.get answered null',
    `storage.list unknown-call ${refusalTexts['unknown-call']}`,
  ])
  // The answer only hears of a call Bifrost's router would pass on, which goes unknown name, then
  // permission, then args, so a name Bifrost doesn't know is unknown-call, never answered.
  assert.deepEqual(answered, ['storage.get'])
  assert.equal(without.calls.length, 4)
  // A name that's a key of every object still isn't a call, and a job needs llm-jobs.
  assert.equal(permissionFor('constructor'), null)
  assert.equal(permissionFor('llm.job'), 'llm-jobs')

  const permissions = [
    { id: 'notify', reason: 'Says hello.' },
    { id: 'read-sessions', reason: 'Lists your sessions.' },
  ]
  const asking = runModule(code, { manifest: { ...manifest, permissions } })
  await asking.settle()
  assert.deepEqual([...asking.logs].sort(), [
    'Sample data: a notification, Hi',
    'notify answered null',
    `sessions.list no-sample-data ${refusalTexts['no-sample-data']}`,
    'storage.get answered null',
    `storage.list unknown-call ${refusalTexts['unknown-call']}`,
  ])
})

// Bifrost's router reads a call's args last, so args in the wrong shape are bad-input only for a
// call that's allowed, and an answer of the test's own never hears them.
test('badArgsAreTurnedDownBeforeAnAnswerHearsThem', async () => {
  const code = `
    for (const [name, args] of [
      ['notify', { title: '' }],
      ['storage.get', { key: 'Bad Key' }],
      ['sessions.list', { extra: 1 }],
    ]) {
      __bifrostCall(name, args).then(
        value => console.log(name, 'answered', JSON.stringify(value)),
        error => console.log(name, error.code, error.message),
      )
    }`
  const answered: string[] = []
  const answer = (name: string) => {
    answered.push(name)
    return null
  }
  const permissions = [{ id: 'notify', reason: 'Says hello.' }]
  const run = runModule(code, { manifest: { ...manifest, permissions }, answer })
  await run.settle()
  const text = refusalTexts
  assert.deepEqual([...run.logs].sort(), [
    `notify bad-input ${text['bad-input']}`,
    `sessions.list not-allowed ${text['not-allowed']}`,
    `storage.get bad-input ${text['bad-input']}`,
  ])
  assert.deepEqual(answered, [])
})

// The sample answers take only a sample Bifrost would, which the build checks the same way.
test('aSampleBifrostWouldRefuseIsRefused', () => {
  const shape = (key: string) => ({
    name: 'SampleDataError',
    message: `sample-data.json has an answer that isn't the shape the real call gives: ${key}`,
  })
  // Only usage.get answers null, which it gives before Bifrost has read any usage.
  for (const key of ['sessions.list', 'serviceStatus.get']) {
    assert.throws(() => sampleAnswers({ version: 1, calls: { [key]: null } }), shape(key))
  }
  sampleAnswers({ version: 1, calls: { 'usage.get': null } })
  assert.throws(() => sampleAnswers({ calls: {} }), shape('version'))
  const big = { version: 1, storage: { big: 'x'.repeat(limits.storageBytes) } }
  assert.throws(() => sampleAnswers(big), shape('storage'))
  const unknown = "sample-data.json has a key Bifrost doesn't know: calls.storage.get"
  const extra = { version: 1, calls: { 'storage.get': 'x' } }
  assert.throws(() => sampleAnswers(extra), { name: 'SampleDataError', message: unknown })

  // Slack's answers have to be the shape the real calls give, as SampleData.parse reads them.
  const fine = message(newest)
  const twentyOne = Array.from({ length: 21 }, (_, index) => ({
    id: `C${String(index).padStart(8, '0')}`,
    name: `channel-${index}`,
  }))
  const slack: [string, unknown, string?][] = [
    ['slack.channels', twentyOne],
    [
      'slack.channels',
      [
        { id: channel, name: 'a' },
        { id: channel, name: 'b' },
      ],
    ],
    ['slack.channels', [{ id: 'general', name: 'general' }]],
    ['slack.channels', [{ id: channel, name: ' \u{200B} ' }]],
    ['slack.channels', [{ id: channel }], 'name'],
    ['slack.history', { general: [fine] }],
    ['slack.history', { [channel]: [{ ...fine, ts: '1765101800' }] }],
    ['slack.history', { [channel]: [{ ...fine, extra: 1 }] }, 'extra'],
    ['slack.history', { [channel]: [{ ...fine, replies: 1.5 }] }],
    ['slack.history', { [channel]: [{ ...fine, user: 'B0123ABCD' }] }],
    ['slack.history', { [channel]: fine }],
    ['slack.thread', { [channel]: [fine] }],
    ['slack.thread', { [`${channel}/${newest}/x`]: [fine] }],
    ['slack.user', { [user]: '' }],
    ['slack.user', { [user]: null }],
    ['slack.user', { [channel]: 'user-a' }],
  ]
  for (const [key, value, field] of slack) {
    const what = `${key} ${JSON.stringify(value)}`
    const refusal = shape(field === undefined ? key : `${field} in ${key}`)
    assert.throws(() => sampleAnswers({ version: 1, calls: { [key]: value } }), refusal, what)
  }
  sampleAnswers({ version: 1, calls: { 'slack.channels': twentyOne.slice(1) } })
})

// A message in the shape slack.history gives one.
function message(ts: string, fields: Record<string, Json> = {}): Record<string, Json> {
  return { ts, user, text: 'Hello', threadTs: null, replies: 0, edited: false, ...fields }
}

// Sample mode answers Slack's calls from the file, with names and text cleaned as Slack's are, a
// page that Bifrost never read from Slack, and only the messages a call asks for.
test('slackSampleAnswers', async () => {
  const parent = message(old, { threadTs: old, replies: 1 })
  const reply = message(newest, { threadTs: old, text: 'Sounds good' })
  const answer = sampleAnswers({
    version: 1,
    calls: {
      'slack.channels': [
        { id: channel, name: ' team-chat\u{200B} ' },
        { id: otherChannel, name: 'releases' },
      ],
      'slack.history': {
        [channel]: [message(newest, { text: 'Two\nlines\u{202E}', edited: true }), parent],
      },
      'slack.thread': { [`${channel}/${old}`]: [parent, reply] },
      'slack.user': { [user]: 'user-a' },
    },
  })
  assert.deepEqual(await answer('slack.channels', {}), [
    { id: channel, name: 'team-chat' },
    { id: otherChannel, name: 'releases' },
  ])
  const newestFirst = [message(newest, { text: 'Two\nlines', edited: true }), parent]
  const page = (messages: Json[]) => ({ fetchedAt: null, messages, pending: false })
  assert.deepEqual(await answer('slack.history', { channel }), page(newestFirst))
  const one = await answer('slack.history', { channel, limit: 1 })
  assert.deepEqual(one, page(newestFirst.slice(0, 1)))
  assert.deepEqual(await answer('slack.thread', { channel, ts: old }), page([parent, reply]))
  assert.deepEqual(await answer('slack.user', { id: user }), { id: user, name: 'user-a' })
  assert.equal(await answer('slack.user', { id: 'U0999ZZZZ' }), null)

  // A chosen channel or a thread the file has nothing for, and a call it has no answer for at all,
  // get no-sample-data.
  await assert.rejects(
    async () => answer('slack.history', { channel: otherChannel }),
    refusal('no-sample-data'),
  )
  await assert.rejects(
    async () => answer('slack.thread', { channel, ts: newest }),
    refusal('no-sample-data'),
  )
  const empty = sampleAnswers({ version: 1 })
  for (const [name, args] of [
    ['slack.channels', {}],
    ['slack.user', { id: user }],
  ] as const) {
    await assert.rejects(async () => empty(name, args), refusal('no-sample-data'), name)
  }

  // Bifrost reads every Slack call's args before the sample answers it.
  const turnedDown: [string, Json][] = [
    ['slack.channels', { all: true }],
    ['slack.history', { channel: 'general' }],
    ['slack.history', { channel, limit: 0 }],
    ['slack.history', { channel, limit: 51 }],
    ['slack.history', { channel, limit: 2.5 }],
    ['slack.history', { channel, limit: null }],
    ['slack.history', { channel, before: old }],
    ['slack.thread', { channel, ts: '1765101600' }],
    ['slack.thread', { channel }],
    ['slack.user', { id: 'B0123ABCD' }],
  ]
  for (const [name, args] of turnedDown) {
    const what = `${name} ${JSON.stringify(args)}`
    await assert.rejects(async () => answer(name, args), refusal('bad-input'), what)
  }
})

// The channels the sample's slack.channels lists are the ones the module counts as chosen, so a
// channel the file has messages for but doesn't list is refused, as is any channel when the file
// lists none. A run that names its own channels has those chosen instead, and slack.channels then
// lists the ones the file knows, in the run's order.
test('aChannelNotInTheSampleIsNotChosen', async () => {
  const calls = {
    'slack.history': { [channel]: [message(newest)], [otherChannel]: [message(old)] },
    'slack.thread': { [`${otherChannel}/${old}`]: [message(old)] },
  }
  const listed = { ...calls, 'slack.channels': [{ id: channel, name: 'team-chat' }] }
  const answer = sampleAnswers({ version: 1, calls: listed })
  await answer('slack.history', { channel })
  for (const [name, args] of [
    ['slack.history', { channel: otherChannel }],
    ['slack.thread', { channel: otherChannel, ts: old }],
  ] as const) {
    await assert.rejects(async () => answer(name, args), refusal('channel-not-chosen'), name)
  }
  const none = sampleAnswers({ version: 1, calls })
  await assert.rejects(
    async () => none('slack.history', { channel }),
    refusal('channel-not-chosen'),
  )

  const both = [
    { id: channel, name: 'team-chat' },
    { id: otherChannel, name: 'releases' },
  ]
  const named = sampleAnswers({ version: 1, calls: { ...calls, 'slack.channels': both } })
  const context = { log: () => {}, slackChannels: [otherChannel, 'C0999ZZZZ'] }
  assert.deepEqual(await named('slack.channels', {}, context), [both[1]])
  await named('slack.history', { channel: otherChannel }, context)
  await assert.rejects(
    async () => named('slack.history', { channel }, context),
    refusal('channel-not-chosen'),
  )
})

// Bifrost keeps a Slack page within the host's line, as 50 messages of 4,000 units are far over
// it: a channel's page keeps the newest that fit, and a thread's its parent and the newest replies,
// oldest first.
test('aSlackPageFitsTheHostsLine', async () => {
  const stamps = Array.from({ length: 50 }, (_, index) => `${1765101600 + index}.000100`)
  const oldestFirst = stamps.map(ts => message(ts, { text: '\u{E9}'.repeat(4_000) }))
  const long = [...oldestFirst].reverse()
  const threadKey = `${channel}/${stamps[0]}`
  const answer = sampleAnswers({
    version: 1,
    calls: {
      'slack.channels': [{ id: channel, name: 'team-chat' }],
      'slack.history': { [channel]: long },
      // The thread's parent, then its replies, oldest first.
      'slack.thread': { [threadKey]: oldestFirst },
    },
  })
  const fitted = async (name: string, args: Json) => {
    const page = (await answer(name, { channel, ...(args as object) })) as {
      messages: { ts: string }[]
    }
    assert.ok(Buffer.byteLength(JSON.stringify(page)) <= answerBytes, name)
    assert.ok(page.messages.length > 1 && page.messages.length < 50, name)
    return page.messages.map(each => each.ts)
  }
  const history = await fitted('slack.history', { limit: 50 })
  assert.deepEqual(history, [...stamps].reverse().slice(0, history.length))
  const thread = await fitted('slack.thread', { ts: stamps[0] })
  assert.deepEqual(thread, [stamps[0], ...stamps.slice(50 - (thread.length - 1))])
})

// A sample's session list is cut as Bifrost cuts a real one (CapabilityFit.sessions): at most
// listRows rows, and then only the rows that fit the host's line, in the file's order.
test('aSampleSessionListIsCutAsBifrostCutsIt', async () => {
  const bifrostData = readSwift('Heimdall/Model/BifrostData.swift')
  assert.equal(sessionRows, findLet(bifrostData, 'listRows'))
  const [left] = matchesBetween(
    bifrostData,
    'static let listBytes',
    '\n',
    /HostLimits\.lineBytes - ([\d_]+)/g,
    'what a session list leaves for the rest of the line',
  )
  const host = readSwift('BifrostModuleHostCore/Model/HostProtocol.swift')
  const lineBytes = findLet(host, 'lineBytes')
  assert.equal(sessionBytes, Number(lineBytes) - Number(left?.[1]?.replaceAll('_', '')))

  const row = (name: string) => ({
    name,
    state: 'idle',
    folder: '/Users/example/site',
    branch: null,
  })
  const list = async (rows: Json[]) => {
    const answer = sampleAnswers({ version: 1, calls: { 'sessions.list': rows } })
    return (await answer('sessions.list', {})) as Json[]
  }
  const many = Array.from({ length: sessionRows + 1 }, (_, index) => row(`Row ${index}`))
  assert.deepEqual(await list(many), many.slice(0, sessionRows))
  const long = Array.from({ length: 20 }, (_, index) => row(`${index} ${'x'.repeat(4_000)}`))
  const cut = await list(long)
  assert.ok(cut.length > 0 && cut.length < long.length)
  assert.deepEqual(cut, long.slice(0, cut.length))
  const bytes = (rows: Json[]) => Buffer.byteLength(JSON.stringify(rows))
  assert.ok(bytes(cut) <= sessionBytes)
  assert.ok(bytes(long.slice(0, cut.length + 1)) > sessionBytes)
})

// Every call in the lock, made with no args by a module that asks for no permission and by one
// that asks for every permission, so the router turns down exactly the calls the lock gives a
// permission, and only for that, before it looks at their args. The permission each needs is read
// from wire.lock.json as data, and the refusal's text is written out here, as the harness and the
// docs both take theirs from the specs.
const lockedCalls = Object.entries(
  JSON.parse(readFileSync(join(repo, 'modules/protocol/wire.lock.json'), 'utf8')).capabilities as {
    [name: string]: { surface: { calls: { [wire: string]: { permission: string | null } } } }
  },
).flatMap(([, entry]) =>
  Object.entries(entry.surface.calls).map(([wire, { permission }]) => ({
    wire,
    permission,
    needs: permission === null ? 'needs no permission' : `needs ${permission}`,
  })),
)

test('theLockHasCallsWithAndWithoutAPermission', () => {
  assert.ok(lockedCalls.length >= 12)
  assert.ok(lockedCalls.some(each => each.permission === null))
  assert.ok(lockedCalls.some(each => each.permission !== null))
})

test.each(lockedCalls)('$wire $needs', async ({ wire, permission }) => {
  const code = `__bifrostCall(${JSON.stringify(wire)}, {}).then(
    () => console.log('answered'),
    error => console.log(error.code, error.message),
  )`
  const notAllowed = "not-allowed This module doesn't have the permission this call needs."
  const without = runModule(code, { manifest, answer: plainAnswer })
  await without.settle()
  assert.equal(without.logs.length, 1)
  assert.equal(without.logs[0] === notAllowed, permission !== null, without.logs[0])
  const asking = { ...manifest, permissions: everyPermission }
  const allowed = runModule(code, { manifest: asking, answer: plainAnswer })
  await allowed.settle()
  assert.equal(allowed.logs.length, 1)
  assert.notEqual(allowed.logs[0], notAllowed)
})

// Each Slack call needs slack-read, and with it a run answers from the sample.
test('slackCallsNeedSlackRead', async () => {
  const code = `
    for (const [name, args] of [
      ['slack.channels', {}],
      ['slack.history', { channel: '${channel}' }],
      ['slack.thread', { channel: '${channel}', ts: '${old}' }],
      ['slack.user', { id: '${user}' }],
    ]) {
      __bifrostCall(name, args).then(
        value => console.log(name, 'answered', JSON.stringify(value).length > 0),
        error => console.log(name, error.code),
      )
    }`
  const answer = sampleAnswers({
    version: 1,
    calls: {
      'slack.channels': [{ id: channel, name: 'team-chat' }],
      'slack.history': { [channel]: [message(old, { threadTs: old, replies: 1 })] },
      'slack.thread': { [`${channel}/${old}`]: [message(old, { threadTs: old, replies: 1 })] },
      'slack.user': { [user]: 'user-a' },
    },
  })
  const without = runModule(code, { manifest, answer })
  await without.settle()
  const names = ['slack.channels', 'slack.history', 'slack.thread', 'slack.user']
  assert.deepEqual(
    [...without.logs].sort(),
    names.map(name => `${name} not-allowed`),
  )

  const permissions = [{ id: 'slack-read', reason: 'Shows the newest messages.' }]
  const asking = runModule(code, { manifest: { ...manifest, permissions }, answer })
  await asking.settle()
  assert.deepEqual(
    [...asking.logs].sort(),
    names.map(name => `${name} answered true`),
  )
})

// A run's slackChannels are the channels the user chose, so a call for any other is turned down
// before an answer of the test's own hears it, after the permission and the args, as Bifrost's
// router does.
test('aRunsSlackChannelsAreTheChosenOnes', async () => {
  const code = `
    for (const channel of ['${channel}', '${otherChannel}', 'x']) {
      const args = { channel }
      __bifrostCall('slack.history', args).then(
        () => console.log(args.channel, 'answered'),
        error => console.log(args.channel, error.code, error.message),
      )
    }`
  const heard: Json[] = []
  const answer = (name: string, args: Json) => {
    heard.push(args)
    return { fetchedAt: null, messages: [], pending: true }
  }
  const permissions = [{ id: 'slack-read', reason: 'Shows the newest messages.' }]
  const run = runModule(code, {
    manifest: { ...manifest, permissions },
    answer,
    slackChannels: [channel],
  })
  await run.settle()
  assert.deepEqual([...run.logs].sort(), [
    `${channel} answered`,
    `${otherChannel} channel-not-chosen ${refusalTexts['channel-not-chosen']}`,
    `x bad-input ${refusalTexts['bad-input']}`,
  ])
  assert.deepEqual(heard, [{ channel }])
})

// A direct or a group message's id has a channel's form, but no user could have chosen one, so a
// test hears what the real run would say of it: it isn't in the list and isn't read, whether the
// sample lists it, the run names it or the test answers for itself (SlackSamplesTests).
test.for(['D0123ABCD', 'G0123ABCD'])('aDirectMessageIsNeverChosen %s', async direct => {
  const both = [
    { id: channel, name: 'team-chat' },
    { id: direct, name: 'direct' },
  ]
  const parent = message(old, { threadTs: old, replies: 1 })
  const sample = sampleAnswers({
    version: 1,
    calls: {
      'slack.channels': both,
      'slack.history': { [direct]: [parent] },
      'slack.thread': { [`${direct}/${old}`]: [parent] },
    },
  })
  assert.deepEqual(await sample('slack.channels', {}), [both[0]])
  for (const context of [undefined, { log: () => {}, slackChannels: [channel, direct] }]) {
    for (const [name, args] of [
      ['slack.history', { channel: direct }],
      ['slack.thread', { channel: direct, ts: old }],
    ] as const) {
      await assert.rejects(async () => sample(name, args, context), refusal('channel-not-chosen'))
    }
  }

  const permissions = [{ id: 'slack-read', reason: 'Shows the newest messages.' }]
  const code = `__bifrostCall('slack.history', { channel: '${direct}' }).then(
    () => console.log('answered'),
    error => console.log(error.code),
  )`
  for (const chosen of [{}, { slackChannels: [direct] }]) {
    const answer = () => ({ fetchedAt: null, messages: [], pending: true })
    const run = runModule(code, { manifest: { ...manifest, permissions }, answer, ...chosen })
    await run.settle()
    assert.deepEqual(run.logs, ['channel-not-chosen'])
  }
})

// The module runs in a context of its own with only JavaScript's built-ins and the host's few
// globals, so nothing of Node's is there for it to lean on, and nor are the V8 globals the host
// hasn't got. Every global the check app proves missing in the real host is in the list.
test('aModuleReachesNoNodeGlobals', async () => {
  const node = ['process', 'Buffer', 'require', 'module', 'setImmediate', 'structuredClone']
  const web = ['fetch', 'XMLHttpRequest', 'WebSocket', 'Worker', 'TextEncoder']
  const v8 = ['WebAssembly', 'SharedArrayBuffer', 'Atomics']
  const names = [...node, ...web, ...v8, 'global']
  const checkApp = 'tools/module-host-check/probe/Sources/module-host-check/HostChecks.swift'
  const hostChecks = swiftFile(checkApp, readFileSync(join(repo, checkApp), 'utf8'))
  const missingInTheHost = findLet(hostChecks, 'globalNames')
  assert.ok(Array.isArray(missingInTheHost) && missingInTheHost.length > 0)
  for (const name of missingInTheHost as readonly unknown[]) {
    assert.ok(typeof name === 'string' && names.includes(name), `${String(name)} isn't checked`)
  }
  const host = ['setTimeout', 'clearTimeout', 'queueMicrotask', '__bifrostCall', '__bifrostSend']
  const run = runModule(
    `const kinds = names => names.map(name => typeof globalThis[name]).join(' ')
     console.log(kinds(${JSON.stringify(names)}))
     console.log(kinds(${JSON.stringify(host)}))
     console.log(typeof process, typeof require)`,
    { manifest },
  )
  await run.settle()
  assert.deepEqual(run.logs, [
    names.map(() => 'undefined').join(' '),
    host.map(() => 'function').join(' '),
    'undefined undefined',
  ])
})

const hostSwift = readSwift('BifrostModuleHostCore/Model/HostProtocol.swift')

test('theHostsCallCapsHold', async () => {
  const inFlight = findLet(hostSwift, 'callsInFlight')
  const argsBytes = findLet(hostSwift, 'callArgsBytes')
  assert.equal(hostLimits.callsInFlight, inFlight)
  assert.equal(hostLimits.callArgsBytes, argsBytes)
  assert.equal(hostLimits.callNameCharacters, findLet(hostSwift, 'callNameCharacters'))
  assert.equal(hostLimits.nesting, findLet(hostSwift, 'nesting'))
  assert.equal(hostLimits.replyLineBytes, findLet(hostSwift, 'replyLineBytes'))

  // Every call waits, as the answer never comes, so the one after the cap is turned down.
  const waiting = runModule(
    `for (let call = 0; call <= ${inFlight}; call++) {
       __bifrostCall('storage.get', { key: 'note' }).catch(error => console.log(error.code))
     }`,
    { manifest, answer: () => new Promise<Json>(() => {}) },
  )
  await waiting.settle()
  assert.equal(waiting.calls.length, inFlight)
  assert.deepEqual(waiting.logs, ['too-many-calls'])

  // Args right at the cap as JSON go, and one byte more is turned down.
  const around = JSON.stringify({ key: 'note', value: '' }).length
  const sized = runModule(
    `for (const [name, length] of [['at', ${Number(argsBytes) - around}],
                                   ['over', ${Number(argsBytes) - around + 1}]]) {
       __bifrostCall('storage.set', { key: 'note', value: 'x'.repeat(length) })
         .then(() => console.log(name, 'went'), error => console.log(name, error.code))
     }`,
    { manifest },
  )
  await sized.settle()
  assert.deepEqual([...sized.logs].sort(), ['at went', 'over call-too-large'])
  assert.equal(sized.calls.length, 1)
})

// The host puts the inventory on __bifrostEnvironment before the module's first line runs, frozen
// all the way down so nothing in the module can change what the SDK reads, and a Bifrost from
// before the inventory gives a module the locale and time zone with no inventory key at all. A run
// plays the framework's own Bifrost unless it's told otherwise, and the generated hostInventory
// goes in as it is.
test('aModulesFirstLineSeesTheInventory', async () => {
  const code = `
    'use strict'
    const frozen = value =>
      typeof value !== 'object' || value === null ||
      (Object.isFrozen(value) && Object.values(value).every(frozen))
    const environment = __bifrostEnvironment
    const inventory = environment.inventory
    let changed = 'unchanged'
    try {
      inventory.capabilities.storage.calls['storage.get'].push('extra')
      changed = 'changed'
    } catch (error) {
      changed = error.name
    }
    console.log(JSON.stringify({
      keys: Object.keys(environment), frozen: frozen(environment), inventory, changed,
    }))
  `
  const inventory = {
    schema: 1,
    capabilities: { storage: { revision: 1, calls: { 'storage.get': ['key'] } } },
  }
  const run = runModule(code, { manifest, inventory })
  await run.settle()
  assert.deepEqual(
    run.logs.map(line => JSON.parse(line) as unknown),
    [{ keys: ['locale', 'timeZone', 'inventory'], frozen: true, inventory, changed: 'TypeError' }],
  )

  const older = runModule(
    `console.log(JSON.stringify(Object.keys(__bifrostEnvironment)),
      Object.isFrozen(__bifrostEnvironment))`,
    { manifest, inventory: 'none' },
  )
  await older.settle()
  assert.deepEqual(older.logs, ['["locale","timeZone"] true'])

  // RunOptions takes the generated value, which is readonly all the way down, with no copy.
  const sent = 'console.log(JSON.stringify(__bifrostEnvironment.inventory))'
  const current: RunOptions[] = [{ manifest }, { manifest, inventory: hostInventory }]
  for (const options of current) {
    const run = runModule(sent, options)
    await run.settle()
    assert.deepEqual(
      run.logs.map(line => JSON.parse(line) as unknown),
      [hostInventory],
    )
  }
})

// The module's code runs in a realm of its own, so the run's locale is the default there, as the
// user's is in Bifrost, for an empty list of locales as well as none, and the test's own dates and
// numbers stay as they were.
test('theRunsLocaleIsTheModulesDefault', async () => {
  const code = `
    const day = new Date(Date.UTC(2026, 11, 21, 12))
    for (const locales of [undefined, [], 'en-US', ['en-US']]) {
      console.log([
        day.toLocaleDateString(locales), (1234.5).toLocaleString(locales),
        ['z', '\u00E4'].sort((a, b) => a.localeCompare(b, locales)).join(''),
        Intl.DateTimeFormat(locales).resolvedOptions().locale,
      ].join(' '))
    }
  `
  const own = [(1234.5).toLocaleString(), Intl.DateTimeFormat().resolvedOptions().locale]
  const given = '12/21/2026 1,234.5 \u00E4z en-US'
  const cases: [string | undefined, string][] = [
    ['en-NZ', '21/12/2026 1,234.5 \u00E4z en-NZ'],
    ['de-DE', '21.12.2026 1.234,5 \u00E4z de-DE'],
    ['sv-SE', '2026-12-21 1\u00A0234,5 z\u00E4 sv-SE'],
    [undefined, '21/12/2026 1,234.5 \u00E4z en-GB'],
  ]
  for (const [locale, left] of cases) {
    const run = runModule(code, locale === undefined ? { manifest } : { manifest, locale })
    await run.settle()
    assert.deepEqual(run.logs, [left, left, given, given])
  }
  const now = [(1234.5).toLocaleString(), Intl.DateTimeFormat().resolvedOptions().locale]
  assert.deepEqual(now, own)
})

// A module can put its own function where Intl's is, and the plain calls still go to the one that
// was there before its code ran, as JavaScriptCore's own do.
test('aModulesOwnFormatNeverReachesThePlainCalls', async () => {
  const code = `
    for (const [Made, name] of [[Intl.NumberFormat, 'format'], [Intl.Collator, 'compare']]) {
      const own = Object.getOwnPropertyDescriptor(Made.prototype, name)
      Object.defineProperty(Made.prototype, name, { ...own, get: () => () => 7 })
      globalThis['undo' + name] = () => Object.defineProperty(Made.prototype, name, own)
    }
    const plain = () => [(1234.5).toLocaleString(), 'a'.localeCompare('b')].join(' ')
    const during = plain()
    undoformat()
    undocompare()
    console.log(during + ' ' + plain())
  `
  const run = runModule(code, { manifest, locale: 'de-DE' })
  await run.settle()
  assert.deepEqual(run.logs, ['1.234,5 -1 1.234,5 -1'])
})

// The harness runs the prelude Bifrost's host runs, so the globals, the timers and the host's own
// refusal texts are the host's.
test('thePreludeIsTheHosts', () => {
  const engine = readSwift('BifrostModuleHost/Services/ModuleEngine.swift')
  const opening = 'private static let prelude = """\n'
  const from = engine.text.indexOf(opening)
  assert.ok(from >= 0, `${engine.name} has no prelude`)
  const body = engine.text.slice(from + opening.length)
  const closing = /\n( *)"""/.exec(body)
  assert.ok(closing !== null, `${engine.name}'s prelude has no end`)
  const indent = closing[1] ?? ''
  const lines = body.slice(0, closing.index).split('\n')
  assert.ok(lines.every(line => line === '' || line.startsWith(indent)))
  const text = lines.map(line => line.slice(indent.length)).join('\n')
  // A backslash would be a Swift escape, which this doesn't read.
  assert.ok(!text.includes('\\'), 'the prelude has an escape in it')
  assert.equal(prelude, text)
})

// What the call checks and the sample answers share with Bifrost that the specs don't say: the
// most marks a character can carry, a text primitive kept by hand on both sides, and a Slack page's
// room on the host's line, less a KiB for the rest of the result line. The caps and refusal texts
// come from the specs.
test('aMarkedCharacterAndAPageKeepBifrostsCaps', () => {
  const callArgs = readSwift('Heimdall/Model/CallArgs.swift')
  assert.equal(maxMarksPerCharacter, findLet(callArgs, 'maxMarksPerCharacter'))

  const [left] = matchesBetween(
    readSwift('Heimdall/Model/Slack/SlackMessage.swift'),
    'static let answerBytes',
    '\n',
    /HostLimits\.lineBytes - ([\d_]+)/g,
    'what a Slack page leaves for the rest of the line',
  )
  const lineBytes = findLet(hostSwift, 'lineBytes')
  assert.equal(answerBytes, Number(lineBytes) - Number(left?.[1]?.replaceAll('_', '')))
})

// The Bifrost a run plays. inventoryAt makes the inventory a Bifrost with those revisions of the
// catalogue's capabilities hands a module. The real surface has no call that came after its
// capability's first revision yet, so the protocol fixture's catalogue stands in for one: its
// notes.list came at notes 2, and its client is made against a baseline with notes at 1.
const fixtureCatalogue = JSON.parse(
  readFileSync(join(repo, 'modules/protocol/test/golden/client-catalogue.json.golden'), 'utf8'),
) as Catalogue

// Each capability of a catalogue at its current revision.
function revisionsOf(source: Pick<Catalogue, 'capabilities'>): Record<string, number> {
  const each = Object.entries(source.capabilities)
  return Object.fromEntries(each.map(([name, capability]) => [name, capability.revision]))
}

// The revisions with one capability at another, where 0 leaves it out.
function moved(revisions: Record<string, number>, capability: string, at: number) {
  const changed = { ...revisions, [capability]: at }
  if (at === 0) delete changed[capability]
  return changed
}

// Asks for every permission, so not-allowed never gets in the way of what a test looks at, and
// each as optional, so the module starts on a Bifrost that doesn't know one.
const everyPermission = permissionIds.map(id => ({ id, reason: 'Needs it.', optional: true }))

// What a run's module lists as it starts, and then each call's outcome, so the tests can see which
// calls were there: absent, answered or the code it was refused with. made maps each operation's
// path to a way to call it, and the module walks the path on its bifrost.
const outcomes = `
  console.log(JSON.stringify(Object.keys(made)))
  for (const [path, make] of Object.entries(made)) {
    const found = path.split('.').slice(1).reduce((on, key) => on?.[key], bifrost)
    if (typeof found !== 'function') console.log(path, 'absent')
    else make(found).then(() => console.log(path, 'answered'), e => console.log(path, e.code))
  }
`

// Every operation on the real bifrost, the hand-written ones such as bifrost.job included. Each is
// called with the args it can't leave out, which every revision of it takes, and their values come
// from an example in its spec that Bifrost answers, so a new call is tried without a line here.
const { specs } = loadSpecs(join(repo, 'modules', 'protocol'))
const answered = specs.flatMap(spec => spec.examples.filter(example => 'answer' in example))
const realOperations = `
  import { bifrost } from '../src/index.ts'
  const made = {
    ${Object.entries(catalogue.calls)
      .map(([path, call]) => `'${path}': call => call(${neededArgs(call)})`)
      .join(',\n    ')}
  }
  ${outcomes}
`

// The source of the args a call can't leave out, by position and then in its { } group.
function neededArgs({ wire, args }: CatalogueCall): string {
  // A long string is written as a $repeat, which only the examples' own test spells out.
  const example = answered.find(
    ({ call, args }) => call === wire && !JSON.stringify(args).includes('$repeat'),
  )
  assert.ok(example !== undefined, `${wire} has no answered example with its args written out`)
  const values = example.args as Record<string, Json>
  const needed = args.filter(arg => !arg.optional)
  const placed = needed.filter(arg => !arg.options).map(arg => values[arg.name])
  const grouped = needed.filter(arg => arg.options).map(arg => [arg.name, values[arg.name]])
  const group = grouped.length === 0 ? [] : [Object.fromEntries(grouped)]
  return [...placed, ...group].map(value => JSON.stringify(value)).join(', ')
}

// The fixture's notes, made the way calls.ts makes the real calls, against the fixture's baseline.
const fixtureNotes = `
  import { call } from '../src/client/calls.ts'
  import { readSupport } from '../src/client/support.ts'
  import { baseline } from './fixtures/generated/baseline.ts'
  import { notesCalls } from './fixtures/generated/notes.ts'
  const notes = notesCalls(call, readSupport(globalThis.__bifrostEnvironment, baseline))
`

const fixtureOperations = `
  ${fixtureNotes}
  const bifrost = { notes }
  const made = {
    'bifrost.notes.list': call => call(),
    'bifrost.notes.write': call => call('A title'),
    'bifrost.notes.tidy': call => call({ prompt: 'Tidy them' }),
  }
  ${outcomes}
`

// inventoryAt gives what a Bifrost with those revisions hands a module: each capability named, with
// the calls and arg keys it had by then, and nothing of the rest. At every current revision it's
// the generated inventory, and at the framework baseline it's the baseline the SDK assumes.
test('inventoryAtIsWhatABifrostWithThoseRevisionsSends', () => {
  assert.deepEqual(inventoryAt(revisionsOf(catalogue)), hostInventory)
  // The framework's own baseline holds the calls and the limits apart.
  const assumed = Object.entries(inventoryAt(catalogue.baselines[1]).capabilities)
  assert.deepEqual(
    Object.fromEntries(assumed.map(([name, { revision, calls }]) => [name, { revision, calls }])),
    baseline,
  )
  assert.deepEqual(Object.assign({}, ...assumed.map(([, each]) => each.limits)), baselineLimits)
  assert.deepEqual(inventoryAt({ storage: 1, links: 1 }), {
    schema: 1,
    capabilities: {
      storage: {
        revision: 1,
        calls: { 'storage.get': ['key'], 'storage.set': ['key', 'value'] },
        limits: { storageBytes: 1048576, storageKey: 64 },
      },
      links: { revision: 1, calls: {}, limits: {} },
    },
  })
  // A capability left out, or left undefined, is one that Bifrost doesn't have, and llm.job came at
  // jobs 1, so a Bifrost on jobs 1 has it.
  assert.deepEqual(inventoryAt({ jobs: 1, slack: undefined }).capabilities, {
    jobs: {
      revision: 1,
      calls: { 'llm.job': ['input', 'json', 'prompt'] },
      limits: { jobPrompt: 8000, jobInput: 24000 },
    },
  })

  // A release row's revisions go straight in, and the fixture's first release, on notes 1, has
  // neither notes.list nor its limit.
  const [first, second] = fixtureCatalogue.releases
  assert.ok(first !== undefined && second !== undefined)
  const notesAt = (row: typeof first) => inventoryFrom(fixtureCatalogue, row.capabilities)
  assert.deepEqual(Object.keys(notesAt(first).capabilities.notes?.calls ?? {}).sort(), [
    'notes.tidy',
    'notes.write',
  ])
  assert.ok(!('noteList' in (notesAt(first).capabilities.notes?.limits ?? {})))
  assert.deepEqual(notesAt(second), fixtureCatalogue.inventory)

  // The catalogue can't say what a capability it doesn't know, or a later revision, would have.
  const unknownName = { message: 'Unknown capability "github".' }
  // @ts-expect-error github isn't a capability this framework knows
  assert.throws(() => inventoryAt({ github: 1 }), unknownName)
  for (const revision of [0, -1, 1.5, Number.NaN]) {
    const message =
      'Invalid revision for slack. Expected a whole number of 1 or more. ' + `Got ${revision}.`
    assert.throws(() => inventoryAt({ slack: revision }), { message })
  }
  const newest = catalogue.capabilities.slack.revision
  const message =
    `Can't simulate slack revision ${newest + 1}. ` + `This SDK supports up to revision ${newest}.`
  assert.throws(() => inventoryAt({ slack: newest + 1 }), { message })
})

// Swift takes two texts for the same when they'd read the same, however their accents are written,
// so an option from outside, such as a file's name, can be a second one to Heimdall alone.
test('twoOptionsWrittenDifferentlyThatReadTheSameAreRefused', async () => {
  const option = (value: string) => ({ value, label: value })
  const select = (options: Json) => [
    ['create', 1, 'Panel', { id: 'main' }],
    ['create', 2, 'Select', { value: null, options, onChange: { $fn: 1 } }],
    ['append', 1, 2],
    ['append', 0, 1],
  ]
  const refusalsOf = async (...values: string[]) => {
    const run = runModule(`__bifrostSend(${JSON.stringify(select(values.map(option)))})`, {
      manifest,
    })
    await run.settle()
    return run.refusals
  }
  assert.deepEqual(await refusalsOf('caf\u00e9', 'cafe'), [])
  assert.deepEqual(await refusalsOf('caf\u00e9', 'cafe\u0301'), [
    'Select node 2: options[1] has the value "cafe\u0301" again',
  ])
})

// A refused call looks like any other in run.calls, and what it left off the screen is where a test
// first notices.
test('aBlockThatIsntThereSaysWhichCallWasRefused', async () => {
  const call = (name: string, args: string) => `__bifrostCall('${name}', ${args}).catch(() => {});`
  const failure = async (code: string) => {
    const run = runModule(code, { manifest })
    await run.settle()
    return () => run.find('Panel')
  }
  const kept = call('storage.set', "{ key: 'kept', value: 1 }")
  const capitals = call('storage.set', "{ key: 'ignored.C0HELP0001', value: 1 }")
  const long = call('storage.set', "{ key: 'long', value: 'x'.repeat(40_000) }")
  const says = "There's no Panel on screen"
  assert.throws(await failure(kept), { message: says })
  assert.throws(await failure(capitals + kept), {
    message: `${says}. The last call Bifrost refused was storage.set (bad-input)`,
  })
  assert.throws(await failure(long), {
    message: `${says}. The last call Bifrost refused was storage.set (call-too-large)`,
  })
  const uncaught = 'Uncaught Error: No rows'
  assert.throws(await failure(`${call('usage.get', '{}')} throw new Error('No rows')`), {
    message:
      `${says}. The last call Bifrost refused was usage.get (not-allowed). ` +
      `The module has an error it didn't catch: ${uncaught}`,
  })
})

// A module that throws as it loads draws nothing, and an empty tree on its own never said why.
test('anErrorTheModuleDidntCatchSaysWhatItWas', async () => {
  const run = runModule("process.env.DEBUG; console.log('never')", { manifest })
  await run.settle()
  const uncaught = 'Uncaught ReferenceError: process is not defined'
  assert.deepEqual(run.errors, [uncaught])
  assert.throws(() => run.find('Panel'), {
    message: `There's no Panel on screen. The module has an error it didn't catch: ${uncaught}`,
  })

  const code = await bundle(`
    import { createElement } from 'react'
    import { Panel, render } from '../src/index.ts'
    const Broken = () => { throw new Error('No rows') }
    render(createElement(Panel, { id: 'main' }, createElement(Broken)))
  `)
  const drawn = runModule(code, { manifest })
  await drawn.settle()
  assert.equal(drawn.errors.length, 1)
  assert.match(drawn.errors[0] ?? '', /^Uncaught render error.*No rows/)

  const fine = runModule("console.log('fine')", { manifest })
  await fine.settle()
  assert.deepEqual(fine.errors, [])
  assert.throws(() => fine.find('Text', 'Hi'), {
    message: 'There\'s no Text holding "Hi" on screen',
  })
})

// The Bifrost a run plays answers only what its inventory lists. Its router reads the name first,
// so a call it hasn't got is unknown-call before its permission is looked at, and an arg key it
// doesn't list for the call is bad-input. A listed call the framework doesn't know goes to the
// answer as it is. With 'none', or an inventory that isn't schema 1, the framework's own calls are
// what it answers.
test('aRunAnswersOnlyWhatItsBifrostHas', async () => {
  const code = `
    for (const [name, args] of [
      ['storage.get', { key: 'note' }],
      ['storage.set', { key: 'note', value: 'kept' }],
      ['slack.channels', {}],
      ['notes.list', {}],
    ]) {
      __bifrostCall(name, args).then(
        value => console.log(name, 'answered', JSON.stringify(value)),
        error => console.log(name, error.code),
      )
    }`
  const play = async (inventory: RunOptions['inventory']) => {
    const answered: string[] = []
    const answer = (name: string) => {
      answered.push(name)
      return null
    }
    const given = inventory === undefined ? {} : { inventory }
    const run = runModule(code, { manifest, answer, ...given })
    await run.settle()
    assert.equal(run.calls.length, 4)
    return { logs: [...run.logs].sort(), answered: answered.sort() }
  }

  const other = {
    schema: 1,
    capabilities: {
      storage: { revision: 1, calls: { 'storage.get': ['key'], 'storage.set': ['key'] } },
      notes: { revision: 2, calls: { 'notes.list': [] } },
    },
  }
  assert.deepEqual(await play(other), {
    logs: [
      'notes.list answered null',
      'slack.channels unknown-call',
      'storage.get answered null',
      'storage.set bad-input',
    ],
    answered: ['notes.list', 'storage.get'],
  })
  assert.deepEqual((await play(inventoryAt({ storage: 1 }))).logs, [
    'notes.list unknown-call',
    'slack.channels unknown-call',
    'storage.get answered null',
    'storage.set answered null',
  ])
  const own = {
    logs: [
      'notes.list unknown-call',
      'slack.channels not-allowed',
      'storage.get answered null',
      'storage.set answered null',
    ],
    answered: ['storage.get', 'storage.set'],
  }
  for (const inventory of [undefined, hostInventory, 'none' as const, { ...other, schema: 2 }]) {
    assert.deepEqual(await play(inventory), own, JSON.stringify(inventory))
  }
})

// Heimdall holds a module's requires to its inventory before any of its code runs, and a module
// it can't meet never starts: the run holds only the line Heimdall writes to the Event log, and
// find, press, edit and signal throw with it. A Bifrost from before the inventory doesn't know the
// requires key at all, so on 'none' a manifest with one never starts either, with its Load's text.
test('aModuleWhoseRequiresIsntMetNeverStarts', async () => {
  const code = await bundle(`
    import { Button, Panels, render } from '../src/index.ts'
    console.log('started')
    const go = () => console.log('pressed')
    render(<Panels panels={{ main: () => <Button label="Go" onPress={go} /> }} />)
  `)
  const finder = { ...manifest, id: 'finder', version: '1.5.0' }
  const requiring = (requires: Json) => ({ ...finder, requires })

  const met = runModule(code, { manifest: requiring({ slack: 1 }) })
  await met.settle()
  const go = met.find('Button', 'Go')
  met.press(go)
  await met.settle()
  assert.deepEqual(met.logs, ['started', 'pressed'])

  // Each way of using a run that never started throws why, find included.
  const neverStarted = async (run: ModuleRun, line: string) => {
    await run.settle()
    assert.deepEqual(run.logs, [line])
    assert.deepEqual([run.batches, run.calls, run.refusals, run.tree()], [[], [], [], []])
    const thrown = { message: `Module couldn't start. ${line}` }
    assert.throws(() => run.find('Button'), thrown)
    assert.throws(() => run.press(go), thrown)
    assert.throws(() => run.edit(go, 'text'), thrown)
    assert.throws(() => run.signal('refresh', null), thrown)
  }
  const newest = catalogue.capabilities.slack.revision
  const refused = runModule(code, { manifest: requiring({ slack: newest + 1, storage: 1 }) })
  const line = `finder 1.5.0 incompatible. Requires slack@${newest + 1} (available: ${newest}).`
  await neverStarted(refused, line)
  const older = runModule(code, {
    manifest: requiring({ slack: 1 }),
    inventory: inventoryAt({ storage: 1 }),
  })
  await neverStarted(older, 'finder 1.5.0 incompatible. Requires slack@1 (unavailable).')

  // A Bifrost from before the inventory turns the key down before it reads what's in it, and
  // starts a module whose manifest has none.
  const unknownKey = new ManifestError('unknownKey', 'requires').message
  assert.equal(unknownKey, "bifrost-module.json has a key Bifrost doesn't know: requires")
  const anyShape: Json[] = [{ slack: 1 }, {}]
  for (const requires of anyShape) {
    const before = runModule(code, { manifest: requiring(requires), inventory: 'none' })
    await neverStarted(before, unknownKey)
  }
  const without = runModule(code, { manifest: finder, inventory: 'none' })
  assert.deepEqual(without.logs, ['started'])
  // An inventory that isn't schema 1 holds requires to nothing.
  const unknown = { ...hostInventory, schema: 2 }
  const unread = runModule(code, { manifest: requiring({ slack: 9 }), inventory: unknown })
  assert.deepEqual(unread.logs, ['started'])

  // A requires Bifrost's Load would refuse throws a ManifestError with Bifrost's own text, as the
  // build does, and so does one it can't meet when there's nothing to name the module by.
  const badRevision = new ManifestError('badRequiresRevision', 'requires.slack')
  const refusals: [Json, ManifestError][] = [
    [{}, new ManifestError('badRequires')],
    [[], new ManifestError('badRequires')],
    [null, new ManifestError('badRequires')],
    ['slack', new ManifestError('badRequires')],
    [{ slack: '2' }, badRevision],
    [{ slack: 0 }, badRevision],
    [{ slack: 1.5 }, badRevision],
    [{ Slack: 1 }, new ManifestError('badRequiresName', 'requires.Slack')],
  ]
  for (const [requires, error] of refusals) {
    const { name, message, refusal: which } = error
    const run = () => runModule(code, { manifest: requiring(requires) })
    assert.throws(run, { name, message, refusal: which }, JSON.stringify(requires))
  }
  const nameless = { ...manifest, requires: { slack: newest + 1 } }
  const named = { message: 'The manifest needs an id and version for the Event log.' }
  assert.throws(() => runModule(code, { manifest: nameless }), named)
})

// The case table Swift's HostInventoryTests reads too, so the harness and Heimdall agree on each
// case's unmet list and on the Event log line of each one that's refused, word for word. The
// Swift builds its manifest directly, so {} and the odd name are cases for the unmet list but not
// for a whole run, which turns them down as Bifrost's Load does.
const requiresTable = JSON.parse(
  readFileSync(join(repo, 'modules/protocol/test/fixtures/requires-cases.json'), 'utf8'),
) as {
  inventory: CatalogueInventory
  module: { id: string; version: string }
  cases: {
    name: string
    requires: Record<string, number>
    unmet: Parameters<typeof incompatibleLine>[2]
    logLine: string[] | null
  }[]
}

describe('theRequiresCheckFollowsTheSharedCases', () => {
  const host = playedHost(requiresTable.inventory)

  test('theTableHasEnoughCasesAndOnlyTwoLoadTurnsDown', () => {
    assert.ok(host !== null)
    assert.ok(requiresTable.cases.length >= 8)
    assert.ok(requiresTable.cases.filter(each => each.logLine !== null).length >= 4)
    const turnedDown = requiresTable.cases.filter(each => loadRefusalOf(each.requires) !== null)
    assert.deepEqual(
      turnedDown.map(each => each.name),
      ['nothing required', 'an odd name, made printable'],
    )
  })

  test.each(requiresTable.cases)('$name', async each => {
    assert.ok(host !== null)
    assert.deepEqual(unmetOf(host, each.requires), each.unmet)
    // A long line is kept as pieces that join to it, as a JSON string can't wrap.
    const line = each.logLine === null ? null : each.logLine.join('')
    if (line !== null) {
      const { id, version } = requiresTable.module
      assert.equal(incompatibleLine(id, version, each.unmet), line)
    }
    const requiring = { ...requiresTable.module, panels: [{ id: 'main' }], requires: each.requires }
    const play = () =>
      runModule("console.log('started')", {
        manifest: requiring,
        inventory: requiresTable.inventory,
      })
    const refusal = loadRefusalOf(each.requires)
    if (refusal !== null) {
      assert.throws(play, { name: 'ManifestError', message: refusal.message })
      return
    }
    const run = play()
    await run.settle()
    assert.deepEqual(run.logs, [line ?? 'started'])
  })
})

// What Bifrost's Load turns a requires down with, or null when it takes it.
function loadRefusalOf(requires: unknown): ManifestError | null {
  try {
    checkRequires(requires)
    return null
  } catch (error) {
    if (error instanceof ManifestError) return error
    throw error
  }
}

// D2's fast matrix. Each operation is tried on a Bifrost at the revision before its capability had
// it, the first that had it and the current one, with everything else current. A call in the
// baseline is always on bifrost, so where that Bifrost lacks it the call goes out and gets
// unknown-call, and any other is only there when that Bifrost lists it, so its fallback makes no
// call. Hand-written members such as bifrost.job are walked by their path like the rest, so one
// that stayed while its call was absent would fail here. A module that requires the operation's
// capability at the revision that brought it starts only where that Bifrost has it. Each point is a
// test of its own, named by the operation and the Bifrost, and what it expects comes from comparing
// the revision that brought the operation with that Bifrost's, never from the harness under test.
interface MatrixPoint {
  readonly path: string
  readonly wire: string
  readonly capability: string
  readonly since: number
  readonly when: 'before' | 'first' | 'current'
  readonly at: number
  // The Bifrost as a test's name has it, such as 'with slack 2' or 'without slack'.
  readonly bifrost: string
  readonly outcome: 'answered' | 'unknown-call' | 'absent'
}

function matrixPoints(
  source: Pick<Catalogue, 'capabilities' | 'calls'>,
  assumed: { readonly [capability: string]: { readonly calls: object } },
  paths: readonly string[],
): MatrixPoint[] {
  return paths.flatMap(path => {
    const call = source.calls[path]
    if (call === undefined) throw new Error(`${path} isn't in the catalogue.`)
    const latest = source.capabilities[call.capability]?.revision ?? 0
    const inBaseline = Object.hasOwn(assumed[call.capability]?.calls ?? {}, call.wire)
    const points = [
      ['before', call.since - 1],
      ['first', call.since],
      ['current', latest],
    ] as const
    return points.map(([when, at]) => ({
      path,
      wire: call.wire,
      capability: call.capability,
      since: call.since,
      when,
      at,
      bifrost: at === 0 ? `without ${call.capability}` : `with ${call.capability} ${at}`,
      outcome: at >= call.since ? 'answered' : inBaseline ? 'unknown-call' : 'absent',
    }))
  })
}

// The matrix's tests for one catalogue: the module lists every operation on the current Bifrost,
// then each point runs on its own Bifrost. A run is shared by every point that plays the same one.
function playMatrix(
  source: Pick<Catalogue, 'capabilities' | 'calls'>,
  assumed: { readonly [capability: string]: { readonly calls: object } },
  operations: string,
  paths: readonly string[],
) {
  const current = revisionsOf(source)
  const played = new Map<string, Promise<ModuleRun>>()
  let code: Promise<string> | undefined
  const play = (revisions: Record<string, number>) => {
    const key = JSON.stringify(revisions)
    const known = played.get(key)
    if (known !== undefined) return known
    const running = (async () => {
      code ??= bundle(operations)
      const run = runModule(await code, {
        manifest: { ...manifest, permissions: everyPermission },
        inventory: inventoryFrom(source, revisions),
        answer: plainAnswer,
      })
      await run.settle()
      return run
    })()
    played.set(key, running)
    return running
  }

  test('theModuleListsEveryOperationOnTheCurrentBifrost', async () => {
    assert.deepEqual(JSON.parse((await play(current)).logs[0] ?? '[]'), paths)
  })

  test.each(matrixPoints(source, assumed, paths))(
    '$path $when, on a Bifrost $bifrost',
    async ({ path, wire, capability, since, at, outcome }) => {
      const revisions = moved(current, capability, at)
      const run = await play(revisions)
      assert.ok(run.logs.includes(`${path} ${outcome}`), run.logs.join(', '))
      assert.equal(
        run.calls.some(made => made.name === wire),
        outcome !== 'absent',
      )

      const requires = { [capability]: since }
      const needing = { ...manifest, id: 'matrix', version: '1.0.0', requires }
      const inventory = inventoryFrom(source, revisions)
      const start = runModule("console.log('started')", { manifest: needing, inventory })
      const available = at === 0 ? 'unavailable' : `available: ${at}`
      const line = `matrix 1.0.0 incompatible. Requires ${capability}@${since} (${available}).`
      assert.deepEqual(start.logs, [at >= since ? 'started' : line])
    },
  )
}

describe('everyOperationOnTheBifrostBeforeItTheFirstWithItAndTheCurrentOne', () => {
  const paths = Object.keys(catalogue.calls)
  test('theRealSurfaceHasEveryOperation', () => assert.ok(paths.length >= 12))
  playMatrix(catalogue, baseline, realOperations, paths)
})

// The same over the fixture's notes, whose notes.list came after the baseline the fixture's client
// is made against, so on notes 1 it isn't there and makes no call.
describe('theFixturesLaterCallOnTheBifrostBeforeItTheFirstWithItAndTheCurrentOne', () => {
  const calls = Object.entries(fixtureCatalogue.calls)
  const paths = calls.filter(([, call]) => call.capability === 'notes').map(([path]) => path)
  test('theFixtureHasACallPastItsBaseline', () => {
    assert.ok(calls.some(([, call]) => call.capability === 'notes' && call.since > 1))
  })
  playMatrix(fixtureCatalogue, fixtureBaseline, fixtureOperations, paths)
})

// One bundle on three Bifrosts: one with notes.list, where it's there and its answer is shown; one
// without, where it isn't there and the fallback runs with no call; and one with it but without
// its permission, where it's still there and not-allowed comes back, with no fallback. The
// framework doesn't know the fixture's permissions, so a stand-in for that Bifrost's router turns
// the call down, as Bifrost would.
test('oneBundleWithTheCallWithoutItAndWithoutItsPermission', async () => {
  const code = await bundle(`
    ${fixtureNotes}
    const list = notes.list
    if (list) {
      list({ limit: 5 }).then(
        found => console.log('listed', found.length),
        error => console.log('refused', error.code),
      )
    } else {
      console.log('fell back to the notes it has')
    }
  `)
  const latest = revisionsOf(fixtureCatalogue)
  const withList = inventoryFrom(fixtureCatalogue, latest)
  const withoutList = inventoryFrom(fixtureCatalogue, { ...latest, notes: 1 })
  // The fixture's notes have a permission the framework doesn't know, so the answer stands in for
  // the user's side of it rather than the manifest.
  const router =
    (allowed: boolean): Answer =>
    name => {
      if (name === 'notes.list' && !allowed) throw refusal('not-allowed')
      return []
    }
  const cases: [boolean, CatalogueInventory, string, number][] = [
    [true, withList, 'listed 0', 1],
    [true, withoutList, 'fell back to the notes it has', 0],
    [false, withList, 'refused not-allowed', 1],
  ]
  for (const [allowed, inventory, shown, calls] of cases) {
    const run = runModule(code, { manifest, inventory, answer: router(allowed) })
    await run.settle()
    assert.deepEqual(run.logs, [shown])
    assert.deepEqual(run.calls, calls === 0 ? [] : [{ name: 'notes.list', args: { limit: 5 } }])
  }
})

// Runs a module through runModule in a Node process of its own with unhandled rejections strict,
// where a rejection that nothing handles is thrown as an uncaught error and ends the process, and
// gives back how the process ended, what it wrote to stderr and what the run held.
async function strictRun(code: string, options: Omit<RunOptions, 'answer'>, env = {}) {
  const harness = pathToFileURL(join(import.meta.dirname, '..', 'src', 'testing', 'index.ts'))
  const script = `
    import { runModule } from ${JSON.stringify(harness.href)}
    let input = ''
    for await (const chunk of process.stdin) input += chunk
    const { code, options } = JSON.parse(input)
    const run = runModule(code, options)
    await run.settle()
    const own = Intl.DateTimeFormat().resolvedOptions().locale
    console.log(JSON.stringify({ logs: run.logs, calls: run.calls, tree: run.tree(), own }))
  `
  const flags = ['--unhandled-rejections=strict', '--input-type=module', '--eval', script]
  const child = spawn(process.execPath, flags, {
    timeout: 60_000,
    env: { ...process.env, ...env },
  })
  let stdout = ''
  let stderr = ''
  child.stdout.on('data', (chunk: Buffer) => (stdout += chunk.toString()))
  child.stderr.on('data', (chunk: Buffer) => (stderr += chunk.toString()))
  child.stdin.end(JSON.stringify({ code, options }))
  const status = await new Promise<number | null>(resolve => child.on('close', resolve))
  return { status, stdout, stderr }
}

// Bifrost's host gives a module US English for a locale it can't use, whatever Mac it's on, so a
// run does too, here in a process whose own locale is German. The module still gets the text as it
// is.
test('aLocaleNothingCanUseGivesUSEnglish', async () => {
  const code = `
    const day = new Date(Date.UTC(2026, 11, 21, 12))
    console.log([
      __bifrostEnvironment.locale, day.toLocaleDateString(), (1234.5).toLocaleString(),
      Intl.DateTimeFormat().resolvedOptions().locale, (1234.5).toLocaleString('de-DE'),
    ].join(' '))
    setTimeout(() => console.log('fired'), 0)
  `
  const locales = ['', 'en_GB', 'zz-ZZ', 'x-private']
  const runs = await Promise.all(
    locales.map(locale => strictRun(code, { manifest, locale }, { LC_ALL: 'de_DE.UTF-8' })),
  )
  for (const [place, { stdout, stderr }] of runs.entries()) {
    assert.equal(stderr, '')
    const { own, logs } = JSON.parse(stdout)
    assert.equal(own, 'de-DE')
    assert.deepEqual(logs, [`${locales[place]} 12/21/2026 1,234.5 en-US 1.234,5`, 'fired'])
  }
})

// A hook over a call Bifrost hasn't got handles its own refusal, so nothing is left uncaught or
// unhandled: a hook over a call above the baseline makes no call and shows not-available-yet, and
// useSlackChannels on a Bifrost without Slack gets unknown-call. A module that does leave a
// rejection unhandled shows the strict process would catch one.
test('aHookOverACallBifrostHasntGotLeavesNothingUnhandled', async () => {
  const code = await bundle(`
    import React from 'react'
    import { Panels, render, Text, useSlackChannels } from '../src/index.ts'
    import { orAbsent } from '../src/client/hooks.ts'
    ${fixtureNotes}
    function useNotes() {
      const [shown, setShown] = React.useState('notes waiting')
      React.useEffect(() => {
        orAbsent(notes.list)({ limit: 5 }).then(
          found => setShown('notes listed ' + found.length),
          error => setShown('notes ' + error.code),
        )
      }, [])
      return shown
    }
    function Main() {
      const notesShown = useNotes()
      const { error } = useSlackChannels()
      return <Text>{notesShown + ', slack ' + (error ? error.code : 'waiting')}</Text>
    }
    render(<Panels panels={{ main: () => <Main /> }} />)
  `)
  // Notes at 1, without notes.list, and no Slack.
  const inventory = inventoryFrom(fixtureCatalogue, { storage: 1, notes: 1, board: 1 })
  const ran = await strictRun(code, { manifest, inventory })
  assert.deepEqual([ran.status, ran.stderr], [0, ''])
  const run = JSON.parse(ran.stdout) as { logs: string[]; calls: { name: string }[]; tree: Json }
  assert.deepEqual(run.logs, [])
  assert.deepEqual(
    run.calls.map(made => made.name),
    ['slack.channels'],
  )
  assert.ok(JSON.stringify(run.tree).includes('"notes not-available-yet, slack unknown-call"'))

  const left = await strictRun("Promise.reject(new Error('left alone'))", { manifest })
  assert.notEqual(left.status, 0)
  assert.match(left.stderr, /left alone/)
})

// C2.2 review M3, at the C2W join: a later arg on the Bifrost a run plays. The protocol fixture's
// next step has board.cards take limit from board 2, and the framework doesn't know board.cards,
// so the run's Bifrost reads its args only from the inventory inventoryFrom makes, which leaves out
// an arg that came after the revision it plays. A Bifrost on board 1 doesn't list limit, so sending
// it anyway is bad-input, withOptions('limit') finds it missing and the module's fallback runs with
// no call, and a Bifrost on board 2 takes it and gets it exactly once.
const laterGolden = 'modules/protocol/test/golden/later-client-catalogue.json.golden'
const laterCatalogue = JSON.parse(readFileSync(join(repo, laterGolden), 'utf8')) as Catalogue

// The fixture's next step's board, made the way calls.ts makes the real calls.
const laterBoard = `
  import { call } from '../src/client/calls.ts'
  import { readSupport } from '../src/client/support.ts'
  import { baseline } from './fixtures/generated/baseline.ts'
  import { boardCalls } from './fixtures/generated/board.ts'
  const board = boardCalls(call, readSupport(globalThis.__bifrostEnvironment, baseline))
`

test('aLaterArgIsOnlyTakenByABifrostWhoseInventoryListsIt', async () => {
  const latest = revisionsOf(laterCatalogue)
  const older = inventoryFrom(laterCatalogue, { ...latest, board: 1 })
  const newer = inventoryFrom(laterCatalogue, latest)
  assert.deepEqual(older.capabilities.board?.calls['board.cards'], ['filter'])
  assert.deepEqual(newer.capabilities.board?.calls['board.cards'], ['filter', 'limit'])

  // Sent straight to the older Bifrost, past the types, limit is bad-input.
  const direct = await bundle(`
    ${laterBoard}
    board.cards({ limit: 5 }).then(() => console.log('answered'), e => console.log(e.code))
  `)
  const sent = runModule(direct, { manifest, inventory: older, answer: () => [] })
  await sent.settle()
  assert.deepEqual(sent.logs, ['bad-input'])
  assert.deepEqual(sent.calls, [{ name: 'board.cards', args: { limit: 5 } }])

  // Asked for first, it's missing there, so the fallback runs and nothing is sent, while the newer
  // Bifrost takes it and gets it once.
  const guarded = await bundle(`
    ${laterBoard}
    const top = board.cards.withOptions('limit')
    if (top) {
      top({ limit: 5 }).then(found => console.log('top', found.length), e => console.log(e.code))
    } else {
      console.log('every card')
    }
  `)
  const cases: [CatalogueInventory, string, number][] = [
    [older, 'every card', 0],
    [newer, 'top 1', 1],
  ]
  for (const [inventory, shown, calls] of cases) {
    const run = runModule(guarded, { manifest, inventory, answer: () => [{ title: 'Plans' }] })
    await run.settle()
    assert.deepEqual(run.logs, [shown], shown)
    assert.deepEqual(run.calls, calls === 0 ? [] : [{ name: 'board.cards', args: { limit: 5 } }])
  }
})
