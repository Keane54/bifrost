// What the renderer and client tests share: a stand-in for the host's __bifrostSend and waits for
// what React does on its own timers. Node only runs the files named *.test.ts as tests, so this one
// is loaded by the suites that import it.
import assert from 'node:assert/strict'

import type { Op } from '../src/renderer.ts'

const host = globalThis as typeof globalThis & {
  __bifrostSend?: (ops: Op[]) => void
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
