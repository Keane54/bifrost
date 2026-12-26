// Text a module only shows is cut to its cap on the way out, with an ellipsis and a line in the
// log, as one long string from real data used to pause the whole module. Text that means something
// to the module or to Bifrost is never cut, and is still refused. Each case runs a real bundle in
// the harness, which checks what reaches it as Heimdall does. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/long-text.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { blocks } from '../src/blocks/schema.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { limits } from '../src/client/generated/index.ts'
import type { RunOptions, ShownNode } from '../src/testing/index.ts'
import { runModule, sampleAnswers } from '../src/testing/index.ts'
import { bundle } from './bundle.ts'

const manifest = { panels: [{ id: 'main' }] }

// A run of a panel holding the JSX, in a module where long(n) is n letters.
async function draw(jsx: string, options: Partial<RunOptions> = {}) {
  const code = await bundle(`
    import * as sdk from '../src/index.ts'
    import { useState } from 'react'
    const { Badge, Button, Card, DiscussButton, EmptyState, Heading, Loading, Panels, render } = sdk
    const { Row, Segmented, Select, SourceLink, Stack, Stat, Text, TextField, ErrorLine } = sdk
    const long = (units: number) => 'a'.repeat(units)
    function Body() {
      const [step, setStep] = useState(0)
      return <Stack>{${jsx}}</Stack>
    }
    render(<Panels panels={{ main: () => <Body /> }} />)
  `)
  const run = runModule(code, { manifest, ...options })
  await run.settle()
  return run
}

const textIn = (node: ShownNode) => node.children.join('')
const cutTo = (units: number) => `${'a'.repeat(units - 1)}\u{2026}`

test('theNotesStarterShowsALongAnswer', async () => {
  const notes = join(import.meta.dirname, '..', 'recipes', 'notes', 'src', 'module.tsx')
  const code = await bundle(readFileSync(notes, 'utf8'))
  const text = 'Nine letters. '.repeat(700).slice(0, 9_000)
  const answer = sampleAnswers({ version: 1, calls: { 'llm.job': { text } } })
  const permissions = [{ id: 'llm-jobs', reason: 'Summarises the note.' }]
  const run = runModule(code, { manifest: { ...manifest, permissions }, answer })
  await run.settle()
  // There's nothing to summarise until there's a note.
  run.edit(run.find('TextField'), 'Nine')
  await run.settle()
  run.press(run.find('Button', 'Summarise'))
  await run.settle()
  assert.deepEqual(run.refusals, [])
  const shown = textIn(run.find('Text', 'Nine letters.'))
  assert.equal(shown.length, limits.longText)
  assert.equal(shown, `${text.slice(0, limits.longText - 1)}\u{2026}`)
  assert.deepEqual(run.logs, [
    'Cut the text in Text from 9000 to 8000 units, the most Bifrost takes there. ' +
      "Shorten it yourself to choose what's kept.",
  ])
})

// Each text a block shows, at one over its cap and at the cap itself, which goes as it is.
test('everyTextABlockOnlyShowsIsCut', async () => {
  const { shortText, longText, discussTitle } = limits
  const options = (label: string) => `[{ value: 'a', label: ${label} }, { value: 'b', label: 'B' }]`
  const link = `slack={{ channel: 'C0123ABCD', ts: '1700000000.000001' }}`
  const cases: [string, number, (text: string) => string][] = [
    ['text in Text', longText, text => `<Text>{${text}}</Text>`],
    ['text in Heading', longText, text => `<Heading>{${text}}</Heading>`],
    ['text in Badge', longText, text => `<Badge>{${text}}</Badge>`],
    ['text in Button', longText, text => `<Button>{${text}}</Button>`],
    ['text in ErrorLine', longText, text => `<ErrorLine>{${text}}</ErrorLine>`],
    ['Card title', shortText, text => `<Card title={${text}} />`],
    ['Stat label', shortText, text => `<Stat label={${text}} value="1" />`],
    ['Stat value', shortText, text => `<Stat label="One" value={${text}} />`],
    ['Button label', shortText, text => `<Button label={${text}} />`],
    [
      'Segmented label',
      shortText,
      text => `<Segmented label={${text}} options={${options("'A'")}} />`,
    ],
    ['Segmented option label', shortText, text => `<Segmented options={${options(text)}} />`],
    ['Select label', shortText, text => `<Select label={${text}} options={${options("'A'")}} />`],
    ['Select option label', shortText, text => `<Select options={${options(text)}} />`],
    ['TextField label', shortText, text => `<TextField label={${text}} />`],
    ['TextField placeholder', shortText, text => `<TextField placeholder={${text}} />`],
    ['Loading label', shortText, text => `<Loading label={${text}} />`],
    ['EmptyState title', shortText, text => `<EmptyState title={${text}} />`],
    ['EmptyState detail', longText, text => `<EmptyState title="None" detail={${text}} />`],
    ['DiscussButton label', shortText, text => `<DiscussButton title="Ask" label={${text}} />`],
    ['DiscussButton title', discussTitle, text => `<DiscussButton title={${text}} />`],
    ['SourceLink label', shortText, text => `<SourceLink label={${text}} ${link} />`],
  ]
  const over = await draw(`<>${cases.map(([, cap, jsx]) => jsx(`long(${cap + 1})`)).join('')}</>`)
  assert.deepEqual(over.refusals, [])
  // The first batch draws them all. A later render sends the options again, as they're a new array.
  const sent = JSON.stringify(over.batches[0])
  assert.deepEqual(
    [...sent.matchAll(/a{50,}\u{2026}?/gu)].map(([text]) => text),
    cases.map(([, cap]) => cutTo(cap)),
  )
  assert.deepEqual(
    over.logs,
    cases.map(
      ([where, cap]) =>
        `Cut the ${where} from ${cap + 1} to ${cap} units, the most Bifrost takes there. ` +
        "Shorten it yourself to choose what's kept.",
    ),
  )

  const at = await draw(`<>${cases.map(([, cap, jsx]) => jsx(`long(${cap})`)).join('')}</>`)
  assert.deepEqual([at.refusals, at.logs], [[], []])
  assert.doesNotMatch(JSON.stringify(at.batches), /\u{2026}/u)

  // Every text prop the rules let it cut is in the list, so a new one can't be missed.
  const cuts = Object.entries(blocks).flatMap(([type, { props }]) =>
    Object.entries(props).flatMap(([key, rule]) => ('cut' in rule ? [`${type} ${key}`] : [])),
  )
  const tried = cases.map(([where]) => where).filter(where => !/^text in| option /.test(where))
  const missing = cuts.filter(where => !tried.includes(where))
  assert.deepEqual(missing, [], 'give each of these a line in cases')
  assert.deepEqual(tried.sort(), cuts.sort())
})

// What a reader sees as one character stays whole, so nothing is left as half an emoji, a letter
// without its accent or a flag that's become a letter.
test('aCutNeverSplitsACharacter', async () => {
  const family = '\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}'
  const flag = '\u{1F1EC}\u{1F1E7}'
  const labels: string[] = []
  const wanted: string[] = []
  for (const character of ['\u{1F600}', family, 'e\u{301}', flag, '\u{2764}\u{FE0F}']) {
    for (let room = 1; room <= character.length; room += 1) {
      const start = 'a'.repeat(limits.shortText - 1 - room)
      labels.push(`${start}${character}zz`)
      wanted.push(`${start}${room === character.length ? character : ''}\u{2026}`)
    }
  }
  const run = await draw(
    `${JSON.stringify(labels)}.map(each => <Loading key={each} label={each} />)`,
  )
  assert.deepEqual(run.refusals, [])
  const shown = run.find('Stack').children.map(each => typeof each !== 'string' && each.props.label)
  assert.deepEqual(shown, wanted)
})

// A line for each block and prop, however many of them there are and however often they change, and
// what changes later is cut like the rest.
test('eachCutIsLoggedOnceAndUpdatesAreCutToo', async () => {
  const run = await draw(`<>
    <Button label="More" onPress={() => setStep(step + 1)} />
    <Card title={long(201 + step)} />
    <Card title={long(400)} />
    <Text>{long(step === 0 ? 5 : 8_001 + step)}</Text>
    <Heading>{long(9_000)}</Heading>
  </>`)
  const start = run.logs.length
  assert.deepEqual(
    run.logs.map(line => /^Cut the (.*?) from/.exec(line)?.[1]),
    ['Card title', 'text in Heading'],
  )
  run.press(run.find('Button'))
  await run.settle()
  run.press(run.find('Button'))
  await run.settle()
  assert.deepEqual(run.refusals, [])
  assert.equal(textIn(run.find('Text')), cutTo(8_000))
  assert.equal(run.find('Card').props.title, cutTo(200))
  assert.deepEqual(
    run.logs.slice(start).map(line => /^Cut the (.*?) from/.exec(line)?.[1]),
    ['text in Text'],
  )
})

// An id, a value, a link or a card would mean something else once it's cut, so it goes as it is and
// Heimdall says what's wrong with it.
test('textThatMeansSomethingIsRefusedRatherThanCut', async () => {
  const options = (value: string) => `[{ value: ${value}, label: 'A' }, { value: 'b', label: 'B' }]`
  const cases: [string, RegExp][] = [
    ['<sdk.Panel id={long(201)} />', /./],
    [`<Select options={${options('long(201)')}} />`, /options\[0\]\.value is 201 .* cap of 200/],
    [`<Segmented options={${options("'a'")}} value={long(201)} />`, /value is 201 .* cap of 200/],
    ['<TextField value={long(10_001)} />', /value is 10,001 .* cap of 10,000/],
    ['<TextField defaultValue={long(10_001)} />', /defaultValue is 10,001 .* cap of 10,000/],
    ["<SourceLink label='A' href={'https://example.com/' + long(2_048)} />", /href is 2,068 /],
    [
      "<DiscussButton title='Ask' cards={[{ label: long(41), text: 'a' }]} />",
      /cards aren't cards a Discuss request takes/,
    ],
    [
      "<DiscussButton title='Ask' cards={[{ label: 'A', text: long(4_001) }]} />",
      /cards aren't cards a Discuss request takes/,
    ],
  ]
  for (const [jsx, why] of cases) {
    const run = await draw(jsx)
    assert.equal(run.refusals.length, 1, jsx)
    assert.match(run.refusals[0] ?? '', why, jsx)
    assert.deepEqual(run.logs, [], jsx)
    assert.doesNotMatch(JSON.stringify(run.batches), /\u{2026}/u, jsx)
  }
})

// No Bifrost has lower caps than this SDK's yet, so this one is made by hand. The harness holds the
// module to that Bifrost's caps too, so a module that went by this SDK's would be refused.
test('anOlderHostsSmallerCapsAreKept', async () => {
  const { capabilities } = catalogue.inventory
  const { discuss, ui } = capabilities
  const inventory = {
    schema: 1,
    capabilities: {
      ...capabilities,
      discuss: { ...discuss, limits: { ...discuss.limits, discussTitle: 30 } },
      ui: { ...ui, limits: { ...ui.limits, shortText: 50, longText: 100 } },
    },
  }
  const shows = `<><Text>{long(120)}</Text><Card title={long(60)} />
    <Select options={[{ value: 'a', label: long(60) }]} />
    <DiscussButton title={long(40)} /></>`
  const run = await draw(shows, { inventory })
  assert.deepEqual(run.refusals, [])
  assert.equal(textIn(run.find('Text')), cutTo(100))
  assert.equal(run.find('Card').props.title, cutTo(50))
  assert.deepEqual(run.find('Select').props.options, [{ value: 'a', label: cutTo(50) }])
  assert.equal(run.find('DiscussButton').props.title, cutTo(30))
  assert.match(run.logs[0] ?? '', /from 120 to 100 units/)

  const value = await draw(`<Select options={[{ value: long(60), label: 'A' }]} />`, { inventory })
  assert.match(value.refusals[0] ?? '', /options\[0\]\.value is 60 .* cap of 50/)
  // A Bifrost that says nothing of its caps has the baseline's.
  assert.deepEqual((await draw(shows, { inventory: 'none' })).logs, [])
})
