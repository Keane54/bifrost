// Tests what a module sees before Bifrost has sent any panels list. The client keeps the last list
// for the rest of the run, so these live in a file of their own: Vitest runs each test file in a
// process of its own, and so nothing here can follow a test that sent one. Vitest runs this file as
// it is: pnpm exec vitest run framework/test/panels-initial.test.ts, from modules/.
import assert from 'node:assert/strict'
import React from 'react'
import { test } from 'vitest'

import { Text } from '../src/blocks/generated/blocks.ts'
import { useFocus, usePanels } from '../src/client/index.ts'
import { Panels } from '../src/client/panels.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { record, settle } from './harness.ts'

const h = React.createElement

const host = globalThis as typeof globalThis & {
  __bifrostOnSignal?: (name: string, value: unknown) => void
}

// Read through a function, so the type check doesn't take the delete below as the last word.
const hook = () => host.__bifrostOnSignal

// Bifrost sends panels straight after the code line, so the dispatcher has to be there as soon as
// the client loads, before anything has called onSignal. A fresh copy of signals.ts shows it does
// that by itself: what it put on the hook keeps the list it's sent, which only its own dispatcher
// does. The fresh copy keeps that list to itself, and the copy this file loaded goes back on
// afterwards.
test('theDispatcherIsInPlaceAtImport', async () => {
  const loaded = host.__bifrostOnSignal
  assert.equal(typeof loaded, 'function')
  delete host.__bifrostOnSignal
  try {
    const url = new URL('../src/client/signals.ts?fresh', import.meta.url).href
    const fresh: typeof import('../src/client/signals.ts') = await import(url)
    const installed = hook()
    assert.ok(typeof installed === 'function')
    assert.equal(fresh.lastPanels(), null)
    installed('panels', ['main'])
    assert.deepEqual(fresh.lastPanels(), ['main'])
  } finally {
    host.__bifrostOnSignal = loaded
  }
})

// Until the first list nobody can say which panels are open, so usePanels is null and Panels draws
// nothing. The list comes straight after the code, so what's drawn first is right, and a panel that
// isn't open never runs, its effects and the calls in them included.
test('panelsDrawsNothingUntilTheFirstList', async t => {
  const batches = record()
  const seen: (readonly string[] | null)[] = []
  const ran: string[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Watcher() {
    seen.push(usePanels())
    return null
  }
  const entry = (name: string) => () => {
    React.useEffect(() => {
      ran.push(name)
    })
    useFocus(id => ran.push(`${name} heard ${id}`))
    return h(Text, null, name)
  }
  const entries = { main: entry('Main'), detail: entry('Detail') }
  const root = createRoot()
  root.render(h(React.Fragment, null, h(Watcher), h(Panels, { panels: entries })))
  t.onTestFinished(() => root.render(null))
  await settle()
  assert.deepEqual([seen, batches, ran], [[null], [], []])

  // The host runs what a line leaves on the microtask queue before it takes the next line.
  hook()?.('panels', ['detail'])
  await null
  hook()?.('focus', 'detail')
  await settle()
  const ops = batches.flat()
  assert.deepEqual(
    ops.flatMap(op => (op[0] === 'create' && op[2] === 'Panel' ? [op[3].id] : [])),
    ['detail'],
  )
  assert.deepEqual(
    ops.flatMap(op => (op[0] === 'text' ? [op[2]] : [])),
    ['Detail'],
  )
  assert.deepEqual(
    [seen, ran],
    [
      [null, ['detail']],
      ['Detail', 'Detail heard detail'],
    ],
  )
})
