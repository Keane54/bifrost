// What the renderer and client tests share: a stand-in for the host's __bifrostSend and
// __bifrostOnEvent, ways to find a node or handler in a batch, and waits for what React does on
// its own timers. Node only runs the files named *.test.ts as tests, so this one is loaded by the
// suites that import it.
import assert from 'node:assert/strict'

import type { Op } from '../src/renderer/renderer.ts'

const host = globalThis as typeof globalThis & {
  __bifrostSend?: (ops: Op[]) => void
  __bifrostOnEvent?: (handler: number, value: unknown, seq?: number) => void
}

// Starts a fresh record of batches. Each one goes through JSON, as it does in the host, so a value
// that JSON can't carry shows up here too.
export function record(): Op[][] {
  const batches: Op[][] = []
  host.__bifrostSend = ops => {
    batches.push(JSON.parse(JSON.stringify(ops)))
  }
  return batches
}

// Sends an event the way the host does, which reaches the newest root.
export function send(handler: number, value: unknown = null, seq?: number) {
  assert.equal(typeof host.__bifrostOnEvent, 'function', 'the renderer sets __bifrostOnEvent')
  host.__bifrostOnEvent!(handler, value, seq)
}

type Create = Extract<Op, ['create', ...unknown[]]>

// The create op of the first node of a type that a batch creates.
export function createOf(batch: Op[], type: string): Create {
  const op = batch.find(op => op[0] === 'create' && op[2] === type)
  assert.ok(op?.[0] === 'create', `no ${type} in the batch`)
  return op
}

// The id of the first node of a type that a batch creates.
export function idOf(batch: Op[], type: string): number {
  return createOf(batch, type)[1]
}

// The handler number that a batch gave to a function prop of the first node of a type.
export function handlerOf(batch: Op[], type: string, prop: string): number {
  const value = createOf(batch, type)[3][prop] as { $fn?: unknown }
  assert.equal(typeof value?.$fn, 'number', `${type}.${prop} isn't sent as a handler`)
  return value.$fn as number
}

// Lets any timer or microtask that React queued run, so a late batch would show up.
export const settle = () => new Promise(resolve => setTimeout(resolve, 20))

// Waits for something that React does on a timer of its own, such as showing what a Suspense
// boundary was waiting for, for at most 2 seconds.
export async function waitFor(done: () => boolean, what: string) {
  const end = Date.now() + 2000
  while (!done()) {
    assert.ok(Date.now() < end, `timed out waiting for ${what}`)
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}
