// Signals from Bifrost itself, which the host hands to __bifrostOnSignal with a name and a value.
// One dispatcher sits there and passes each signal to every listener for its name, so any number
// of components can listen without taking the hook from each other.
import type { Json } from './calls.ts'

// refresh comes when the user presses Refresh in the panel's title bar. panels comes straight
// after the code runs and again whenever the module's open panels change, with their ids in the
// manifest's order, minimised ones included. focus comes with a panel's id when that panel gets
// the focus, and again when the window comes back to it. update is for Slack's changes, which a
// later Bifrost sends.
export type SignalName = 'refresh' | 'panels' | 'focus' | 'update'
export type SignalListener = (value: Json) => void

const host = globalThis as typeof globalThis & {
  __bifrostOnSignal?: (name: string, value: Json) => void
}

// Each listener is kept in an entry of its own, so the same function added twice is two listeners
// and each unsubscribe takes away only its own.
const listeners = new Map<string, Set<{ listener: SignalListener }>>()

// A listener that throws is reported and the rest still run. The list is copied first, so one that
// unsubscribes while the signal goes round doesn't make another miss it.
function dispatch(name: string, value: Json) {
  for (const entry of [...(listeners.get(name) ?? [])]) {
    try {
      entry.listener(value)
    } catch (error) {
      console.error(`A ${name} listener failed`, error)
    }
  }
}

// Adds a listener and gives back the function that takes it away again, which is harmless to call
// more than once. The dispatcher goes on __bifrostOnSignal the first time, or again if something
// else replaced it.
export function onSignal(name: SignalName, listener: SignalListener): () => void {
  host.__bifrostOnSignal = dispatch
  const entry = { listener }
  let entries = listeners.get(name)
  if (entries === undefined) {
    entries = new Set()
    listeners.set(name, entries)
  }
  entries.add(entry)
  return () => {
    entries.delete(entry)
  }
}
