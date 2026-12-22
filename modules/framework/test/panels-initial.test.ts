// Tests what a module sees before Bifrost has sent any panels list. The client keeps the last list
// for the rest of the run, so these live in a file of their own: Vitest runs each test file in a
// process of its own, and so nothing here can follow a test that sent one. Vitest runs this file as
// it is: pnpm exec vitest run framework/test/panels-initial.test.ts, from modules/.
import assert from 'node:assert/strict'
import React from 'react'
import { test } from 'vitest'

import { Text } from '../src/blocks/generated/blocks.ts'
import { usePanels } from '../src/client/index.ts'
import { Panels } from '../src/client/panels.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { record } from './harness.ts'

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

// usePanels is null until the first list, and Panels draws every entry meanwhile, so a Bifrost
// that never sends one still shows them all.
test('panelsRendersEveryPanelUntilTheFirstSignal', t => {
  const batches = record()
  const seen: (readonly string[] | null)[] = []
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Watcher() {
    seen.push(usePanels())
    return null
  }
  const entries = {
    main: () => h(Text, null, 'Main'),
    detail: () => h(Text, null, 'Detail'),
  }
  const root = createRoot()
  root.render(h(React.Fragment, null, h(Watcher), h(Panels, { panels: entries })))
  t.onTestFinished(() => root.render(null))

  assert.deepEqual(seen, [null])
  const ops = batches.flat()
  const panels = ops.flatMap(op => (op[0] === 'create' && op[2] === 'Panel' ? [op[3].id] : []))
  assert.deepEqual(panels, ['main', 'detail'])
  assert.deepEqual(
    ops.flatMap(op => (op[0] === 'text' ? [op[2]] : [])),
    ['Main', 'Detail'],
  )
})
