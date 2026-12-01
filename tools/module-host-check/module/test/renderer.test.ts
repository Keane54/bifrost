// Tests the module's React renderer against a stand-in for the host: __bifrostSend records each
// batch as the host would get it, and events go in through __bifrostOnEvent the way the host calls
// it. The elements come from createElement rather than JSX, so Node runs this file as it is:
// node --test test/
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import vm from 'node:vm'

import { build } from 'esbuild'
import React from 'react'

import { options } from '../build.ts'
import { render } from '../src/renderer.ts'
import type { Op } from '../src/renderer.ts'

const h = React.createElement

const host = globalThis as typeof globalThis & {
  __bifrostSend?: (ops: Op[]) => void
  __bifrostOnEvent?: (handler: number, value: unknown, seq?: number) => void
}

// Starts a fresh record of batches. Each one goes through JSON, as it does in the host, so a value
// that JSON can't carry shows up here too.
function record(): Op[][] {
  const batches: Op[][] = []
  host.__bifrostSend = ops => {
    batches.push(JSON.parse(JSON.stringify(ops)))
  }
  return batches
}

// Lets any timer or microtask that React queued run, so a late batch would show up.
const settle = () => new Promise(resolve => setTimeout(resolve, 20))

// Waits for something that React does on a timer of its own, such as showing what a Suspense
// boundary was waiting for, for at most 2 seconds.
async function waitFor(done: () => boolean, what: string) {
  const end = Date.now() + 2000
  while (!done()) {
    assert.ok(Date.now() < end, `timed out waiting for ${what}`)
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

function send(handler: number, value: unknown = null, seq?: number) {
  assert.equal(typeof host.__bifrostOnEvent, 'function', 'the renderer sets __bifrostOnEvent')
  host.__bifrostOnEvent!(handler, value, seq)
}

// The id of the first node of a type that a batch creates.
function idOf(batch: Op[], type: string): number {
  const op = batch.find(op => op[0] === 'create' && op[2] === type)
  assert.ok(op?.[0] === 'create', `no ${type} in the batch`)
  return op[1]
}

// The handler number that a batch gave to a function prop of the first node of a type.
function handlerOf(batch: Op[], type: string, prop: string): number {
  const op = batch.find(op => op[0] === 'create' && op[2] === type)
  assert.ok(op?.[0] === 'create', `no ${type} in the batch`)
  const value = op[3][prop] as { $fn?: unknown }
  assert.equal(typeof value?.$fn, 'number', `${type}.${prop} isn't sent as a handler`)
  return value.$fn as number
}

type Shown = string | { type: string; props: Record<string, unknown>; children: Shown[] }

// Plays the ops into a tree the way the host would and returns what it shows under the root, with
// each text node as its string and hidden nodes left out. A removed node is gone with everything
// under it, so an op that names a node the host doesn't have, or no longer has, fails the test.
function replay(batches: Op[][]): Shown[] {
  type Held = {
    type: string | null
    props: Record<string, unknown>
    text: string
    ids: number[]
    hidden: boolean
  }
  const held = (type: string | null, props: Record<string, unknown>, text: string): Held => ({
    type,
    props,
    text,
    ids: [],
    hidden: false,
  })
  const nodes = new Map<number, Held>([[0, held('root', {}, '')]])
  const node = (id: number) => {
    const found = nodes.get(id)
    assert.ok(found, `node ${id} wasn't created`)
    return found
  }
  const detach = (parent: number, id: number) => {
    const ids = node(parent).ids
    if (ids.includes(id)) ids.splice(ids.indexOf(id), 1)
  }
  const create = (id: number, node: Held) => {
    assert.ok(!nodes.has(id), `node ${id} was created twice`)
    nodes.set(id, node)
  }
  const drop = (id: number) => {
    for (const child of node(id).ids) drop(child)
    nodes.delete(id)
  }
  for (const op of batches.flat()) {
    switch (op[0]) {
      case 'create':
        create(op[1], held(op[2], { ...op[3] }, ''))
        break
      case 'text':
        create(op[1], held(null, {}, op[2]))
        break
      case 'append':
        node(op[2])
        detach(op[1], op[2])
        node(op[1]).ids.push(op[2])
        break
      case 'insert': {
        node(op[2])
        detach(op[1], op[2])
        const ids = node(op[1]).ids
        assert.ok(ids.includes(op[3]), `node ${op[3]} isn't a child of ${op[1]}`)
        ids.splice(ids.indexOf(op[3]), 0, op[2])
        break
      }
      case 'remove':
        assert.ok(node(op[1]).ids.includes(op[2]), `node ${op[2]} isn't a child of ${op[1]}`)
        detach(op[1], op[2])
        drop(op[2])
        break
      case 'update':
        for (const [key, value] of Object.entries(op[2])) {
          if (value === null) delete node(op[1]).props[key]
          else node(op[1]).props[key] = value
        }
        break
      case 'setText':
        node(op[1]).text = op[2]
        break
      case 'hide':
        node(op[1]).hidden = true
        break
      case 'unhide':
        node(op[1]).hidden = false
        break
      default:
        assert.fail(`unknown op ${JSON.stringify(op)}`)
    }
  }
  const show = (ids: number[]): Shown[] =>
    ids.flatMap(id => {
      const shown = node(id)
      if (shown.hidden) return []
      if (shown.type === null) return [shown.text]
      return [{ type: shown.type, props: shown.props, children: show(shown.ids) }]
    })
  return show(node(0).ids)
}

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

test('theFirstCommitIsOneBatch', async () => {
  const batches = record()
  render(h('Stack', { gap: 8 }, h('Text', null, 'First'), h('Text', null, 'Second')))
  await settle()

  assert.equal(batches.length, 1)
  const created = batches[0].flatMap(op => (op[0] === 'create' ? [op[2]] : []))
  assert.deepEqual(created.sort(), ['Stack', 'Text', 'Text'])
  assert.deepEqual(replay(batches), [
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
  render(h(Likes))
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
  function Field() {
    const [text, setText] = React.useState('')
    return h('TextField', {
      label: 'Name',
      value: text,
      onChange: (next: string) => setText(next),
      onSubmit: () => setText(''),
    })
  }
  render(h(Field))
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
  function Letters() {
    const [text, setText] = React.useState('ab')
    return h('TextField', {
      label: 'Letters',
      value: text,
      onChange: (next: string) => setText(next.replace(/[0-9]/g, '')),
    })
  }
  render(h(Letters))
  await settle()
  const field = idOf(batches[0], 'TextField')

  send(handlerOf(batches[0], 'TextField', 'onChange'), 'ab1', 5)
  assert.equal(batches.length, 2)
  await settle()
  assert.deepEqual(batches.slice(1), [[['update', field, { value: 'ab', valueSeq: 5 }]]])
})

test('aRemovedOrUncontrolledFieldGetsNoEcho', async () => {
  const batches = record()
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
  render(h(Once))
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
  assert.equal(replay(batches).length, 1)
})

test('hideAndUnhideSendTheirOwnOps', async () => {
  const batches = record()
  let resolve = (_text: string) => {}
  const loaded = new Promise<string>(done => {
    resolve = done
  })
  function Late() {
    return h('Text', null, React.use(loaded))
  }
  // The Text element and the loose text node are already on screen when Late suspends, so React
  // hides them while the fallback shows, rather than removing them.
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
  render(h(Shelf))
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
  assert.deepEqual(replay(batches), [
    {
      type: 'Stack',
      props: {},
      children: [button, { type: 'Loading', props: { label: 'Waiting' }, children: [] }],
    },
  ])

  resolve('Loaded')
  await waitFor(() => has(['unhide', element]), 'the unhide')
  assert.ok(has(['unhide', loose[1]]), 'the text node is shown again')
  assert.deepEqual(replay(batches), [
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

// Bundles app.tsx the way build.ts does and runs it in a context of its own, with only what the
// host gives a module, so this is the script the host gets.
test('theAppHasOnePanelAtTheRoot', async () => {
  const { outputFiles } = await build({ ...options, write: false })
  assert.equal(outputFiles?.length, 1)
  const batches: Op[][] = []
  const errors: unknown[] = []
  const context = vm.createContext({
    __bifrostSend: (ops: Op[]) => batches.push(JSON.parse(JSON.stringify(ops))),
    __bifrostCall: () => new Promise(() => {}),
    __bifrostEnvironment: Object.freeze({ locale: 'en-GB', timeZone: 'Europe/London' }),
    console: { log: () => {}, error: (...args: unknown[]) => errors.push(args) },
    setTimeout,
    clearTimeout,
    queueMicrotask,
  })
  vm.runInContext(outputFiles[0].text, context)
  await settle()

  assert.deepEqual(errors, [])
  assert.ok(batches.length > 0, 'the app sent its first tree')
  const roots = replay([batches[0]])
  assert.equal(roots.length, 1)
  const [panel] = roots
  assert.ok(typeof panel !== 'string')
  assert.equal(panel.type, 'Panel')
  assert.deepEqual(panel.props, { id: 'main' })
  const manifest = readFileSync(join(import.meta.dirname, '..', 'bifrost-module.json'), 'utf8')
  const panels = JSON.parse(manifest).panels as { id: string }[]
  assert.deepEqual(
    panels.map(each => each.id),
    ['main'],
  )
})

test('aNewClosureSendsNothing', async () => {
  const batches = record()
  const seen: number[] = []
  let renders = 0
  // Every render hands the button a new closure, and nothing else about it changes.
  function Presses() {
    const [presses, setPresses] = React.useState(0)
    renders += 1
    const onPress = () => {
      seen.push(presses)
      setPresses(presses + 1)
    }
    return h('Button', { label: 'Press', onPress }, 'Press')
  }
  render(h(Presses))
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
  function Shelf() {
    const [items, setItems] = React.useState(['a', 'b'])
    return h(
      'Stack',
      null,
      h('Button', { label: 'Change', onPress: (next: string[]) => setItems(next) }),
      items.map(item => h('Text', { key: item }, item)),
    )
  }
  render(h(Shelf))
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
  assert.deepEqual(replay(batches), shelf(['a', 'b']))

  // A new node goes in before an old one and another comes out, then an old one moves and a new
  // one goes on the end.
  for (const items of [['c', 'a'], ['a', 'c', 'd']]) {
    const sent = batches.length
    send(handler, items)
    await settle()
    assert.equal(batches.length, sent + 1, 'each change is one batch')
    assert.deepEqual(replay(batches), shelf(items))
  }
})
