// Tests the module's React renderer against a stand-in for the host: __bifrostSend records each
// batch as the host would get it, and events go in through __bifrostOnEvent the way the host calls
// it. Each test draws into a root of its own, so none shares another's node or handler numbers. The
// elements come from createElement rather than JSX, so the file is plain TypeScript, which Vitest
// runs as it is: pnpm exec vitest run framework/test/renderer.test.ts, from modules/.
import assert from 'node:assert/strict'
import React from 'react'
import { jsx } from 'react/jsx-runtime'
import { test } from 'vitest'
import type { Op } from '../src/renderer/renderer.ts'
import { createRoot, render } from '../src/renderer/renderer.ts'
import { Tree } from '../src/renderer/tree.ts'
import type { Shown } from '../src/testing/replay.ts'
import { replay } from '../src/testing/replay.ts'
import { createOf, handlerOf, idOf, record, send, settle, waitFor } from './harness.ts'

const h = React.createElement

// What the host shows, as replay plays it, without the node ids, which these tests don't pin.
type Bare = string | { type: string; props: Record<string, unknown>; children: Bare[] }
function shown(batches: Op[][]): Bare[] {
  const bare = (items: Shown[]): Bare[] =>
    items.map(item =>
      typeof item === 'string'
        ? item
        : { type: item.type, props: item.props, children: bare(item.children) },
    )
  return bare(replay(batches))
}

test('theFirstCommitIsOneBatch', async () => {
  const batches = record()
  createRoot().render(h('Stack', { gap: 8 }, h('Text', null, 'First'), h('Text', null, 'Second')))
  await settle()

  assert.equal(batches.length, 1)
  const created = batches[0].flatMap(op => (op[0] === 'create' ? [op[2]] : []))
  assert.deepEqual(created.sort(), ['Stack', 'Text', 'Text'])
  assert.deepEqual(shown(batches), [
    {
      type: 'Stack',
      props: { gap: 8 },
      children: [
        { type: 'Text', props: {}, children: ['First'] },
        { type: 'Text', props: {}, children: ['Second'] },
      ],
    },
  ])
})

function Likes() {
  const [likes, setLikes] = React.useState(0)
  return h('Button', { label: 'Like', onPress: () => setLikes(n => n + 1) }, 'Liked ', likes)
}

// The click's batch is there as soon as the event call returns, with no timer or microtask in
// between, and nothing more comes after.
test('aClickSendsOneSetTextBeforeAnyTimer', async () => {
  const batches = record()
  createRoot().render(h(Likes))
  await settle()
  const count = batches[0].find(op => op[0] === 'text' && op[2] === '0')
  assert.ok(count, 'the count is its own text node')
  const before = batches.length

  send(handlerOf(batches[0], 'Button', 'onPress'))
  assert.equal(batches.length, before + 1)
  await settle()
  assert.equal(batches.length, before + 1)

  assert.deepEqual(batches.slice(before), [[['setText', count[1], '1']]])
})

test('aFieldEditEchoesItsSeq', async () => {
  const batches = record()
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Field() {
    const [text, setText] = React.useState('')
    return h('TextField', {
      label: 'Name',
      value: text,
      onChange: (next: string) => setText(next),
      onSubmit: () => setText(''),
    })
  }
  createRoot().render(h(Field))
  await settle()
  const field = idOf(batches[0], 'TextField')

  send(handlerOf(batches[0], 'TextField', 'onChange'), 'ab', 4)
  await settle()
  assert.deepEqual(batches.slice(1), [[['update', field, { value: 'ab', valueSeq: 4 }]]])

  // A submit carries no seq, so the value it clears goes out with the last seq the field sent.
  send(handlerOf(batches[0], 'TextField', 'onSubmit'), 'ab')
  await settle()
  assert.deepEqual(batches.slice(2), [[['update', field, { value: '', valueSeq: 4 }]]])
})

// The module turns down an edit with a digit in it, so its state stays the same and React commits
// nothing, but the field still hears back, with the module's value and the edit's seq.
test('aRejectedEditStillEchoesItsSeq', async () => {
  const batches = record()
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Letters() {
    const [text, setText] = React.useState('ab')
    return h('TextField', {
      label: 'Letters',
      value: text,
      onChange: (next: string) => setText(next.replace(/[0-9]/g, '')),
    })
  }
  createRoot().render(h(Letters))
  await settle()
  const field = idOf(batches[0], 'TextField')

  send(handlerOf(batches[0], 'TextField', 'onChange'), 'ab1', 5)
  assert.equal(batches.length, 2)
  await settle()
  assert.deepEqual(batches.slice(1), [[['update', field, { value: 'ab', valueSeq: 5 }]]])
})

test('aRemovedOrUncontrolledFieldGetsNoEcho', async () => {
  const batches = record()
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Once() {
    const [shown, setShown] = React.useState(true)
    const field = h('TextField', { label: 'Once', value: '', onChange: () => setShown(false) })
    return h(
      'Stack',
      null,
      shown ? field : null,
      h('TextField', { label: 'Free', defaultValue: 'x', onChange: () => {} }),
    )
  }
  createRoot().render(h(Once))
  await settle()
  const stack = idOf(batches[0], 'Stack')
  const [once, free] = batches[0].flatMap(op =>
    op[0] === 'create' && op[2] === 'TextField' ? [op] : [],
  )
  assert.ok(once?.[0] === 'create' && free?.[0] === 'create')
  const onChange = (op: typeof once) => (op[3].onChange as { $fn: number }).$fn

  // The field that keeps its own text has no value to send back.
  send(onChange(free), 'xy', 3)
  await settle()
  assert.equal(batches.length, 1)

  // The edit removes its own field, so only the removal goes out, and replay would fail on an op
  // that named the field after it.
  send(onChange(once), 'a', 4)
  await settle()
  assert.deepEqual(batches.slice(1), [[['remove', stack, once[1]]]])
  assert.equal(shown(batches).length, 1)
})

test('hideAndUnhideSendTheirOwnOps', async () => {
  const batches = record()
  let resolve = (_text: string) => {}
  const loaded = new Promise<string>(done => {
    resolve = done
  })
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Late() {
    return h('Text', null, React.use(loaded))
  }
  // The Text element and the loose text node are already on screen when Late suspends, so React
  // hides them while the fallback shows, rather than removing them.
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Shelf() {
    const [waiting, setWaiting] = React.useState(false)
    return h(
      'Stack',
      null,
      h('Button', { label: 'Wait', onPress: () => setWaiting(true) }),
      h(
        React.Suspense,
        { fallback: h('Loading', { label: 'Waiting' }) },
        h('Text', null, 'Shown'),
        'Loose',
        waiting ? h(Late) : null,
      ),
    )
  }
  createRoot().render(h(Shelf))
  await settle()
  const element = idOf(batches[0], 'Text')
  const loose = batches[0].find(op => op[0] === 'text' && op[2] === 'Loose')
  assert.ok(loose, 'the loose text is its own text node')
  const press = handlerOf(batches[0], 'Button', 'onPress')
  const button = { type: 'Button', props: { label: 'Wait', onPress: { $fn: press } }, children: [] }
  const has = (op: Op) => batches.some(batch => batch.some(sent => sent.join() === op.join()))

  send(press)
  await settle()
  assert.ok(has(['hide', element]), 'the Text element is hidden')
  assert.ok(has(['hide', loose[1]]), 'the text node is hidden')
  assert.deepEqual(shown(batches), [
    {
      type: 'Stack',
      props: {},
      children: [button, { type: 'Loading', props: { label: 'Waiting' }, children: [] }],
    },
  ])

  resolve('Loaded')
  await waitFor(() => has(['unhide', element]), 'the unhide')
  assert.ok(has(['unhide', loose[1]]), 'the text node is shown again')
  assert.deepEqual(shown(batches), [
    {
      type: 'Stack',
      props: {},
      children: [
        button,
        { type: 'Text', props: {}, children: ['Shown'] },
        'Loose',
        { type: 'Text', props: {}, children: ['Loaded'] },
      ],
    },
  ])
  const hiding = batches.flat().filter(op => op[0] === 'update' && 'hidden' in op[2])
  assert.deepEqual(hiding, [], 'hiding never goes out as a prop')
})

test('aNewClosureSendsNothing', async () => {
  const batches = record()
  const seen: number[] = []
  let renders = 0
  // Every render hands the button a new closure, and nothing else about it changes.
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Presses() {
    const [presses, setPresses] = React.useState(0)
    renders += 1
    const onPress = () => {
      seen.push(presses)
      setPresses(presses + 1)
    }
    return h('Button', { label: 'Press', onPress }, 'Press')
  }
  createRoot().render(h(Presses))
  await settle()
  const handler = handlerOf(batches[0], 'Button', 'onPress')

  send(handler)
  send(handler)
  await settle()

  assert.equal(renders, 3)
  // The second press ran the second render's closure, under the same handler number.
  assert.deepEqual(seen, [0, 1])
  assert.equal(batches.length, 1)
})

test('laterCommitsKeepTheTreeInStep', async () => {
  const batches = record()
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Shelf() {
    const [items, setItems] = React.useState(['a', 'b'])
    return h(
      'Stack',
      null,
      h('Button', { label: 'Change', onPress: (next: string[]) => setItems(next) }),
      items.map(item => h('Text', { key: item }, item)),
    )
  }
  createRoot().render(h(Shelf))
  await settle()
  const handler = handlerOf(batches[0], 'Button', 'onPress')
  const shelf = (items: string[]) => [
    {
      type: 'Stack',
      props: {},
      children: [
        { type: 'Button', props: { label: 'Change', onPress: { $fn: handler } }, children: [] },
        ...items.map(item => ({ type: 'Text', props: {}, children: [item] })),
      ],
    },
  ]
  assert.deepEqual(shown(batches), shelf(['a', 'b']))

  // A new node goes in before an old one and another comes out, then an old one moves and a new
  // one goes on the end.
  for (const items of [
    ['c', 'a'],
    ['a', 'c', 'd'],
  ]) {
    const sent = batches.length
    send(handler, items)
    await settle()
    assert.equal(batches.length, sent + 1, 'each change is one batch')
    assert.deepEqual(shown(batches), shelf(items))
  }
})

// A module has one root, so a second render is a mistake that throws, rather than a second tree
// drawn over the numbers of the first. This is the only test here that uses render, as the first
// call takes the one a process has.
test('aSecondRenderThrows', async () => {
  const batches = record()
  render(h('Text', null, 'Once'))
  await settle()
  assert.equal(batches.length, 1)
  assert.throws(() => render(h('Text', null, 'Twice')), /^Error: render can only be called once$/)
  await settle()
  assert.equal(batches.length, 1, 'the second call sent nothing')
})

test('eachRootStartsItsOwnNumbers', async () => {
  const pressed: string[] = []
  const app = (name: string) => h('Button', { label: name, onPress: () => pressed.push(name) })
  const first = record()
  createRoot().render(app('First'))
  const second = record()
  createRoot().render(app('Second'))
  await settle()

  for (const [batches, name] of [
    [first, 'First'],
    [second, 'Second'],
  ] as const) {
    assert.deepEqual(batches, [
      [
        ['create', 1, 'Button', { label: name, onPress: { $fn: 1 } }],
        ['append', 0, 1],
      ],
    ])
  }
  // Both roots have a handler 1, and the event goes to the newest one.
  send(1)
  assert.deepEqual(pressed, ['Second'])
})

// insertBefore used to splice at indexOf's -1 when before wasn't a child, which put the child in
// before the last one and left the tree out of step with what the host was told.
test('insertBeforeAMissingNodeThrows', () => {
  const tree = new Tree()
  const parent = tree.createNode('Stack', {})
  const [a, b, moved, stranger] = ['a', 'b', 'c', 'd'].map(text => tree.createText(text))
  tree.appendChild(tree.root, parent)
  for (const child of [a, b, moved]) tree.appendChild(parent, child)
  tree.take()

  assert.throws(
    () => tree.insertBefore(parent, moved, stranger),
    new RegExp(`node ${stranger.id} isn't a child of node ${parent.id}`),
  )
  assert.deepEqual(parent.children, [a, b, moved], 'nothing moved')
  assert.deepEqual(tree.take(), [], 'nothing was sent')

  // A before that is a child still works.
  tree.insertBefore(parent, moved, a)
  assert.deepEqual(parent.children, [moved, a, b])
  assert.deepEqual(tree.take(), [['insert', parent.id, moved.id, a.id]])
})

// A key named __proto__, as JSON.parse can make, goes on to Heimdall like any other key, so
// Heimdall sees what the module really sent. React keeps it at the top of an element's props only
// when the JSX runtime makes an element with no key, and keeps it in an option or a card always.
test('aProtoKeyReachesTheBatch', async () => {
  const batches = record()
  const root = createRoot()
  const options = JSON.parse('[{"value": "a", "label": "A", "__proto__": "x\\ty"}]') as unknown
  const select = (fields: string) =>
    Object.assign(JSON.parse(`{${fields}}`) as Record<string, unknown>, { options })
  const discuss = JSON.parse(
    '{"title": "Ask", "cards": [{"label": "L", "text": "T", "__proto__": "c\\nd"}]}',
  ) as Record<string, unknown>
  const app = (props: Record<string, unknown>) =>
    jsx('Stack' as never, {
      children: [jsx('Select' as never, props), jsx('DiscussButton' as never, discuss)],
    })
  root.render(app(select('"label": "Pick", "__proto__": "one"')))
  await settle()

  const created = createOf(batches[0], 'Select')[3]
  assert.ok(Object.hasOwn(created, '__proto__'))
  assert.equal(created.__proto__, 'one')
  // An option's and a card's fields are cleaned as one line, __proto__ among them.
  assert.equal(JSON.stringify(created.options), '[{"value":"a","label":"A","__proto__":"x y"}]')
  const card = JSON.stringify(createOf(batches[0], 'DiscussButton')[3].cards)
  assert.equal(card, '[{"label":"L","text":"T","__proto__":"c d"}]')

  // A change to it goes out as an update of that prop alone, and so does its removal.
  const id = idOf(batches[0], 'Select')
  const updateOf = (batch: Op[] | undefined) => {
    const op = batch?.find(each => each[0] === 'update' && each[1] === id)
    assert.ok(op?.[0] === 'update', 'no update for the Select')
    return JSON.stringify(op[2])
  }
  root.render(app(select('"label": "Pick", "__proto__": "two"')))
  await settle()
  assert.equal(updateOf(batches.at(-1)), '{"__proto__":"two"}')
  root.render(app(select('"label": "Pick"')))
  await settle()
  assert.equal(updateOf(batches.at(-1)), '{"__proto__":null}')
})
