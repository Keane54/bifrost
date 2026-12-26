// Tests the panels and focus signals as a module's components see them: the last panels list that a
// component mounting later still gets, usePanels, useFocus and Panels. Each test sends the list it
// needs first, and the ones that need no list yet are in panels-initial.test.ts, as the client
// keeps the last list for the whole run. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/panels.test.ts, from modules/.
import assert from 'node:assert/strict'
import type { ReactNode } from 'react'
import React from 'react'
import type { TestContext } from 'vitest'
import { test, vi } from 'vitest'

import { Text, TextField } from '../src/blocks/generated/blocks.ts'
import { onSignal, useFocus, usePanels } from '../src/client/index.ts'
import { Panels } from '../src/client/panels.ts'
import type { Op } from '../src/renderer/renderer.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { replay } from '../src/testing/replay.ts'
import { idOf, record, settle, waitFor } from './harness.ts'

const h = React.createElement

const host = globalThis as typeof globalThis & {
  __bifrostOnSignal?: (name: string, value: unknown) => void
}

// Sends a signal the way the host does.
function signal(name: string, value: unknown) {
  assert.ok(typeof host.__bifrostOnSignal === 'function', 'the client sets __bifrostOnSignal')
  host.__bifrostOnSignal(name, value)
}

// Draws an element into a root of its own and records its batches. The root is emptied after the
// test, so its components stop listening and a later signal can't draw into another test's record.
function mount(t: TestContext, element: ReactNode): Op[][] {
  const batches = record()
  const root = createRoot()
  root.render(element)
  t.onTestFinished(() => root.render(null))
  return batches
}

// Draws a component that only runs usePanels and gives back what it returned in each render.
function watchPanels(t: TestContext): (readonly string[] | null)[] {
  const seen: (readonly string[] | null)[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Watcher() {
    seen.push(usePanels())
    return null
  }
  mount(t, h(Watcher))
  return seen
}

// The ids of the Panels that the batches create, in order.
const panelIds = (batches: Op[][]) =>
  batches.flat().flatMap(op => (op[0] === 'create' && op[2] === 'Panel' ? [op[3].id] : []))

// The text nodes that the batches create.
const texts = (batches: Op[][]) => batches.flat().flatMap(op => (op[0] === 'text' ? [op[2]] : []))

const entries = {
  main: () => h(Text, null, 'Main'),
  detail: () => h(Text, null, 'Detail'),
}

// The list comes before any component listens, and one that mounts later starts from it rather
// than from null.
test('aLateListenerGetsTheLastPanelsList', t => {
  signal('panels', ['main'])
  assert.deepEqual(watchPanels(t)[0], ['main'])
})

test('usePanelsFollowsChanges', async t => {
  signal('panels', ['main'])
  const seen = watchPanels(t)

  signal('panels', ['main', 'detail'])
  await settle()
  signal('panels', ['detail'])
  await settle()
  // The same ids again keep the list as it was, so nothing draws again.
  signal('panels', ['detail'])
  await settle()
  assert.deepEqual(seen, [['main'], ['main', 'detail'], ['detail']])
})

// A value that isn't a list of ids leaves the last good list in place, for a component that's on
// screen and one that mounts after it. A listener of its own still gets each value as it came.
test('aPanelsValueThatIsntAListOfIdsIsIgnored', async t => {
  signal('panels', ['main'])
  const seen = watchPanels(t)
  const heard: unknown[] = []
  t.onTestFinished(onSignal('panels', value => heard.push(value)))

  for (const value of ['main', [1], null]) signal('panels', value)
  await settle()
  assert.deepEqual(seen, [['main']])
  assert.deepEqual(watchPanels(t), [['main']])
  assert.deepEqual(heard, ['main', [1], null])
})

test('panelsDropsAClosedPanel', async t => {
  signal('panels', ['detail'])
  const batches = mount(t, h(Panels, { panels: entries }))
  assert.deepEqual(panelIds(batches), ['detail'])
  assert.deepEqual(texts(batches), ['Detail'])

  // An open id with no entry draws nothing, even one that every object inherits.
  signal('panels', ['main', 'detail', 'constructor', 'extra'])
  await settle()
  assert.deepEqual(panelIds(batches), ['detail', 'main'])

  // Closing main takes its Panel away again.
  const main = idOf(batches[1], 'Panel')
  signal('panels', ['detail'])
  await settle()
  assert.deepEqual(batches.at(-1), [['remove', 0, main]])
})

// Each entry draws in a component of its own, so the state of a hook it calls stays with its panel
// while another panel opens and closes. detail comes first and calls a hook of its own too, so if
// the entries shared one component, opening it would shift main's hooks and lose their state.
test('aHookInAPanelKeepsItsStateWhileAnotherOpensAndCloses', async t => {
  let bump = () => {}
  const counted = {
    detail: () => {
      const [label] = React.useState('Detail')
      return h(Text, null, label)
    },
    main: () => {
      const [count, setCount] = React.useState(0)
      bump = () => setCount(now => now + 1)
      return h(Text, null, `Count ${count}`)
    },
  }
  signal('panels', ['main'])
  const batches = mount(t, h(Panels, { panels: counted }))
  const main = idOf(batches[0], 'Panel')
  const count = batches[0].find(op => op[0] === 'text' && op[2] === 'Count 0')
  assert.ok(count, 'the count is its own text node')

  bump()
  bump()
  await settle()
  signal('panels', ['main', 'detail'])
  await settle()
  signal('panels', ['main'])
  await settle()
  bump()
  await settle()

  // detail came and went, while main's Panel and its count were made once and never taken away,
  // and the count carried on from where it was.
  const later = batches.slice(1).flat()
  assert.deepEqual(panelIds(batches), ['main', 'detail'])
  const removed = later.flatMap(op => (op[0] === 'remove' ? [op[2]] : []))
  assert.ok(!removed.includes(main) && !removed.includes(count[1]), 'main stays on screen')
  const counts = later.flatMap(op => (op[0] === 'setText' && op[1] === count[1] ? [op[2]] : []))
  assert.equal(counts.at(-1), 'Count 3')
})

test('useFocusHearsEachFocus', async t => {
  const heard: string[] = []
  let current = ''
  let gone = false
  let setLabel = (_label: string) => {}
  let setShown = (_shown: boolean) => {}
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Listener({ label }: { label: string }) {
    useFocus(panel => heard.push(`${label} ${panel}`))
    // React runs a component's effects and their clean-ups in order, so each of these says
    // useFocus's own has run.
    React.useLayoutEffect(() => {
      current = label
    })
    React.useEffect(
      () => () => {
        gone = true
      },
      [],
    )
    return null
  }
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Shelf() {
    const [label, changeLabel] = React.useState('first')
    const [shown, changeShown] = React.useState(true)
    setLabel = changeLabel
    setShown = changeShown
    return shown ? h(Listener, { label }) : null
  }
  mount(t, h(Shelf))

  // Each focus is heard, the same panel again included, as the window can come back to it.
  signal('focus', 'main')
  signal('focus', 'detail')
  signal('focus', 'detail')
  assert.deepEqual(heard, ['first main', 'first detail', 'first detail'])

  // The listener from the latest render is the one that runs.
  setLabel('second')
  await waitFor(() => current === 'second', 'the second render')
  signal('focus', 'main')
  assert.deepEqual(heard.slice(3), ['second main'])

  // Once the component has gone it hears nothing.
  setShown(false)
  await waitFor(() => gone, 'the listener to go')
  signal('focus', 'main')
  assert.equal(heard.length, 4)
})

test('useFocusIgnoresAValueThatIsntAString', t => {
  const heard: string[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Listener() {
    useFocus(panel => heard.push(panel))
    return null
  }
  mount(t, h(Listener))

  for (const value of [null, 1, ['main'], { panel: 'main' }]) signal('focus', value)
  signal('focus', 'main')
  assert.deepEqual(heard, ['main'])
})

// Bifrost sends the panels list and then the first focus straight after the code line, so as soon
// as render returns. React has run the first render's effects by then, so a component in it hears
// that focus with nothing to wait for. render can only be called once per process, so this draws
// through a root of its own as the other tests do.
test('theStartOfRunFocusReachesTheFirstRender', t => {
  const heard: string[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Listener() {
    useFocus(panel => heard.push(panel))
    return null
  }
  mount(t, h(Listener))

  signal('panels', ['main'])
  signal('focus', 'main')
  assert.deepEqual(heard, ['main'])
})

// A component that throws on data it didn't expect used to take every panel of the module with it,
// and whatever the user was typing in another one.
test('anErrorInOnePanelLeavesTheOthersAsTheyWere', async t => {
  const said = vi.spyOn(console, 'error').mockImplementation(() => {})
  let broken = true
  let type = (_text: string) => {}
  const panels = {
    main: () => {
      if (broken) throw new Error('No rows')
      return h(Text, null, 'Main')
    },
    detail: () => {
      const [typed, setTyped] = React.useState('')
      type = setTyped
      return h(TextField, { value: typed, onChange: setTyped })
    },
  }
  signal('panels', ['main', 'detail'])
  const batches = mount(t, h(Panels, { panels }))
  const shown = () => {
    const [main, detail] = replay(batches)
    assert.ok(typeof main === 'object' && typeof detail === 'object')
    return [main.children, detail.children].flat().map(block => {
      assert.ok(typeof block === 'object')
      return block.type === 'TextField' ? block.props.value : [block.type, ...block.children]
    })
  }
  const failed = ['ErrorLine', 'This panel stopped unexpectedly. Refresh to try again.']
  assert.deepEqual(shown(), [failed, ''])
  assert.deepEqual(said.mock.calls[0]?.[0], 'Uncaught render error')
  type('Half a note')
  await settle()
  assert.deepEqual(shown(), [failed, 'Half a note'])

  // Refresh tries again, and says the same while it still fails.
  signal('refresh', null)
  await settle()
  assert.deepEqual(shown(), [failed, 'Half a note'])
  assert.equal(said.mock.calls.length, 2)
  broken = false
  signal('refresh', null)
  await settle()
  assert.deepEqual(shown(), [['Text', 'Main'], 'Half a note'])
  assert.equal(said.mock.calls.length, 2)
})
