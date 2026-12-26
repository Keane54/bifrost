// Tests that the renderer takes hidden characters out of everything it sends, by each block's rule,
// so a session name, a job's answer or a field's text with one in it never pauses the module.
// Each test draws into a root of its own, and the shapes of a card and an option, which the block
// rules don't hold, are read from discuss.json and from Heimdall's own Swift.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ReactElement } from 'react'
import React from 'react'
import { test } from 'vitest'

import { cardLines, cleanProps, optionLines } from '../src/renderer/clean.ts'
import type { Op } from '../src/renderer/renderer.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { createOf, handlerOf, idOf, record, send, settle } from './harness.ts'
import { matchesBetween, readSwift } from './swift-source.ts'

const h = React.createElement

// Draws an element into a new root and gives back the batches it has sent so far.
async function draw(element: ReactElement): Promise<Op[][]> {
  const batches = record()
  createRoot().render(element)
  await settle()
  return batches
}

// The text op of the first text node in a batch.
function textOf(batch: Op[]): Extract<Op, ['text', ...unknown[]]> {
  const op = batch.find(op => op[0] === 'text')
  assert.ok(op?.[0] === 'text', 'no text node in the batch')
  return op
}

test('aZeroWidthSpaceInTextNeverReachesTheHost', async () => {
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Words() {
    const [text, setText] = React.useState('a\u{200B}b')
    return h('Button', { label: 'Change', onPress: () => setText('c\u{200B}d') }, text)
  }
  const batches = await draw(h(Words))
  const [, id, text] = textOf(batches[0])
  assert.equal(text, 'ab')

  send(handlerOf(batches[0], 'Button', 'onPress'))
  await settle()
  assert.deepEqual(batches.slice(1), [[['setText', id, 'cd']]])
  assert.doesNotMatch(JSON.stringify(batches), /\u{200B}/u)
})

test('aLineBreakInAShortPropBecomesASpace', async () => {
  const batches = await draw(h('Button', { label: 'a\nb' }))
  assert.deepEqual(createOf(batches[0], 'Button')[3], { label: 'a b' })
})

// A detail and a text node can hold lines, so LF and tab stay, while a CR, which Heimdall refuses
// anywhere, goes.
test('aDetailKeepsItsLineBreaks', async () => {
  const batches = await draw(
    h(
      'Stack',
      null,
      h('EmptyState', { title: 'Nothing\there', detail: 'a\r\n\tb' }),
      h('Text', null, 'a\r\n\tb'),
    ),
  )
  assert.deepEqual(createOf(batches[0], 'EmptyState')[3], {
    title: 'Nothing here',
    detail: 'a\n\tb',
  })
  assert.equal(textOf(batches[0])[2], 'a\n\tb')
})

// A message or a name can be empty, or have nothing but hidden characters in it, and a link and a
// Discuss button can't, so it's an ellipsis rather than a pause for the whole module.
test('anEmptyTextWhereThereHasToBeOneIsAnEllipsis', () => {
  const cleaned = [
    cleanProps('SourceLink', { label: '' }),
    cleanProps('SourceLink', { label: '\u{200B}' }),
    cleanProps('DiscussButton', { title: '', label: '' }),
    cleanProps('SourceLink', { label: 'a' }),
    cleanProps('Card', { title: '' }),
  ]
  assert.deepEqual(cleaned, [
    { label: '\u{2026}' },
    { label: '\u{2026}' },
    { title: '\u{2026}', label: '' },
    { label: 'a' },
    { title: '' },
  ])
})

test('optionsAndCardsAreCleaned', async () => {
  const options = [
    { value: 'x\u{2066}', label: 'X\u{2066}' },
    { value: 'y', label: 'Y' },
  ]
  const cards = [{ label: 'a\nb', text: 'c\nd' }]
  const batches = await draw(
    h(
      'Stack',
      null,
      h('Select', { options, value: 'x\u{2066}' }),
      h('DiscussButton', { title: 'Ask', cards }),
    ),
  )
  assert.deepEqual(createOf(batches[0], 'Select')[3], {
    options: [
      { value: 'x', label: 'X' },
      { value: 'y', label: 'Y' },
    ],
    value: 'x',
  })
  assert.deepEqual(createOf(batches[0], 'DiscussButton')[3], {
    title: 'Ask',
    cards: [{ label: 'a b', text: 'c\nd' }],
  })
  // The module's own objects are left as they were, as the next render compares against them.
  assert.equal(options[0]?.value, 'x\u{2066}')
  assert.equal(cards[0]?.label, 'a\nb')
})

// The commitUpdate path: only what changed goes out, and it's cleaned by the same rules.
test('anUpdateIsCleanedToo', async () => {
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Shelf() {
    const [text, setText] = React.useState('a')
    return h(
      'Stack',
      null,
      h('Button', { label: text, onPress: () => setText('b\u{200B}\nc') }),
      h('EmptyState', { title: 'Empty', detail: text }),
      h('Segmented', {
        options: [
          { value: 'one', label: 'One' },
          { value: 'two', label: text },
        ],
      }),
    )
  }
  const batches = await draw(h(Shelf))
  const [button, empty, segmented] = ['Button', 'EmptyState', 'Segmented'].map(type =>
    idOf(batches[0], type),
  )

  send(handlerOf(batches[0], 'Button', 'onPress'))
  await settle()
  assert.deepEqual(batches.slice(1), [
    [
      ['update', button, { label: 'b c' }],
      ['update', empty, { detail: 'b\nc' }],
      [
        'update',
        segmented,
        {
          options: [
            { value: 'one', label: 'One' },
            { value: 'two', label: 'b c' },
          ],
        },
      ],
    ],
  ])
})

// The module turns the edit down, so React commits nothing and the field's value goes back on its
// own as the echo, cleaned like any other value. An edit the module takes goes out through the
// commit, cleaned there.
test('theEchoedValueIsCleaned', async () => {
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Fields() {
    const [text, setText] = React.useState('')
    return h(
      'Stack',
      null,
      h('TextField', { label: 'Fixed', value: 'a\u{200B}\tb', onChange: () => {} }),
      h('TextField', { label: 'Free', value: text, onChange: (next: string) => setText(next) }),
    )
  }
  const batches = await draw(h(Fields))
  const [fixed, free] = batches[0].flatMap(op =>
    op[0] === 'create' && op[2] === 'TextField' ? [op] : [],
  )
  assert.ok(fixed?.[0] === 'create' && free?.[0] === 'create')
  assert.equal(fixed[3].value, 'a\tb')
  const onChange = (op: typeof fixed) => (op[3].onChange as { $fn: number }).$fn

  send(onChange(fixed), 'typed', 7)
  await settle()
  assert.deepEqual(batches.slice(1), [[['update', fixed[1], { value: 'a\tb', valueSeq: 7 }]]])

  send(onChange(free), 'x\u{200B}y', 8)
  await settle()
  assert.deepEqual(batches.slice(2), [[['update', free[1], { value: 'xy', valueSeq: 8 }]]])
})

// JSON.stringify writes a lone surrogate as a \u escape, which Bifrost's JSON decoder refuses, and
// the whole batch would be lost. Each one becomes U+FFFD, while a real pair stays as it is.
test('aLoneSurrogateBecomesAReplacementCharacter', async () => {
  const batches = await draw(
    h(
      'Stack',
      null,
      h('Button', { label: 'c\u{DC00}' }),
      h('Text', null, 'a\u{D800}b \u{1F600} \u{DC00}\u{D800}'),
    ),
  )
  assert.deepEqual(createOf(batches[0], 'Button')[3], { label: 'c\u{FFFD}' })
  assert.equal(textOf(batches[0])[2], 'a\u{FFFD}b \u{1F600} \u{FFFD}\u{FFFD}')
  assert.doesNotMatch(JSON.stringify(batches), /\\ud[89a-f]/i)
})

// Heimdall refuses a block or prop it doesn't know, but what's sent still holds no hidden
// character, so the refusal names the prop rather than the character. Values that aren't strings
// go as they are.
test('anUnknownBlockOrPropIsCleanedAsOneLine', () => {
  assert.deepEqual(cleanProps('Gauge', { label: 'a\nb\u{200B}' }), { label: 'a b' })
  assert.deepEqual(cleanProps('Text', { note: 'a\tb' }), { note: 'a b' })
  assert.deepEqual(cleanProps('constructor', { toString: 'a\nb' }), { toString: 'a b' })
  const plain = { onPress: { $fn: 1 }, disabled: true, label: null, gap: 8 }
  assert.deepEqual(cleanProps('Button', plain), plain)
})

// A key named __proto__, as JSON.parse can make, stays an own key of the copy, so Heimdall sees it
// and refuses it by name, rather than it quietly setting the copy's prototype and going missing.
test('aProtoKeyGoesOnToTheHost', () => {
  const prop = cleanProps('Gauge', JSON.parse('{"__proto__": "a\\nb"}') as Record<string, unknown>)
  assert.ok(Object.hasOwn(prop, '__proto__'))
  assert.equal(JSON.stringify(prop), '{"__proto__":"a b"}')
  assert.equal(Object.getPrototypeOf(prop), Object.prototype)

  const option = JSON.parse('{"value": "v", "label": "l", "__proto__": "x\\ty"}') as unknown
  const { options } = cleanProps('Select', { options: [option] }) as { options: object[] }
  assert.equal(JSON.stringify(options), '[{"value":"v","label":"l","__proto__":"x y"}]')
  assert.equal(Object.getPrototypeOf(options[0]), Object.prototype)
})

const blocksSwift = readSwift('Heimdall/Model/Blocks.swift')

// Whether a card field's lines in the spec, such as "\n\t", lets lines in. Any other list is
// something this test doesn't know how to read.
function keepsLines(lines: string | undefined): boolean {
  if (lines === undefined) return false
  assert.deepEqual([...lines].sort(), ['\t', '\n'], `lines: ${JSON.stringify(lines)}`)
  return true
}

// A card's label is on one line and its text can hold lines, as discuss.json's DiscussCard takes
// them, which the call and a DiscussButton's cards both check against, and a card holds nothing
// else.
test('aCardIsCleanedAsDiscussJsonTakesIt', () => {
  const file = join(import.meta.dirname, '..', '..', 'protocol', 'capabilities', 'discuss.json')
  const spec = JSON.parse(readFileSync(file, 'utf8')) as {
    types: { DiscussCard: { fields: Record<string, { lines?: string }> } }
  }
  const fields = Object.entries(spec.types.DiscussCard.fields)
  const read = Object.fromEntries(fields.map(([key, form]) => [key, keepsLines(form.lines)]))
  assert.deepEqual(read, { ...cardLines })
})

// An option's value and label are both on one line, as the options check in PropType.check takes
// them, and an option holds nothing else.
test('anOptionIsCleanedAsBlocksSwiftTakesIt', () => {
  const [start, end] = ['case (.options(let range), .array(let items)):', 'case (.handler']
  const bound = matchesBetween(
    blocksSwift,
    start,
    end,
    /case \.string\(let (\w+)\)\? = fields\["(\w+)"\]/g,
    "the option's fields",
  )
  const count = matchesBetween(blocksSwift, start, end, /fields\.count == (\d+)/g, 'the count')
  const looped = matchesBetween(blocksSwift, start, end, /for text in \[([^\]]*)\]/g, 'the loop')
  const checked = matchesBetween(
    blocksSwift,
    start,
    end,
    /checkText\(\s*text, max: limits\.shortText, lines: (true|false),/g,
    "the option's check",
  )
  assert.equal(looped.length, 1)
  assert.equal(checked.length, 1)
  assert.equal(Number(count[0]?.[1]), bound.length, 'an option holds only the fields it checks')
  const inLoop = (looped[0]?.[1] ?? '').split(',').map(name => name.trim())
  const lines = checked[0]?.[1] === 'true'
  const read = Object.fromEntries(
    bound.map(([, name, key]) => {
      assert.ok(inLoop.includes(name ?? ''), `${key} is checked as text`)
      return [key, lines]
    }),
  )
  assert.deepEqual(read, { ...optionLines })
})
