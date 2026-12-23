// Signals from Bifrost itself, which the host hands to __bifrostOnSignal with a name and a value.
// One dispatcher sits there and passes each signal to every listener for its name, so any number
// of components can listen without taking the hook from each other. It goes on as soon as this
// file loads, because Bifrost sends panels straight after the code line, which can be before any
// component listens, and it keeps the last list so a component that mounts later still gets it.
import type { Json } from './calls.ts'
import type { Signals } from './generated/signals.ts'

/** The signals Bifrost sends a module, which `Signals` gives the value of each for. */
// refresh comes when the user presses Refresh in the panel's title bar. panels comes straight
// after the code runs and again whenever the module's open panels change, with their ids in the
// manifest's order, minimised ones included, and never as an empty list, as Bifrost ends the module
// when its last panel closes. focus comes with a panel's id when that panel gets
// the focus, and again when the window comes back to it. update comes as {slack: [ids]} with the
// module's channels whose messages Bifrost has read again or whose pending read has ended, as
// {slack: [ids], chosen: true} with the ones the user has just chosen or unticked, or all of them
// when slack-read goes off or on, and as {slack: [ids], connection: true} when Slack connects or
// goes, with the ones in that workspace, which can be none.
export type SignalName = keyof Signals
/**
 * Hears one of Bifrost's signals. The value is JSON as it came, so check it before you use it. A
 * later Bifrost can put more in the value, so read what you know and leave the rest.
 */
export type SignalListener = (value: Json) => void

const host = globalThis as typeof globalThis & {
  __bifrostOnSignal?: (name: string, value: Json) => void
}

// Each listener is kept in an entry of its own, so the same function added twice is two listeners
// and each unsubscribe takes away only its own.
const listeners = new Map<string, Set<{ listener: SignalListener }>>()

// The newest list of open panels, or null until Bifrost sends the first. A value that isn't a list
// of ids leaves it as it was, and the same ids again keep the same array, so a component that
// reads it only draws again when the list really changes.
let panels: readonly string[] | null = null

function keepPanels(value: Json) {
  if (!Array.isArray(value) || !value.every((id): id is string => typeof id === 'string')) return
  const last = panels
  if (last?.length === value.length && value.every((id, index) => last[index] === id)) return
  panels = Object.freeze([...value])
}

// A listener that throws is reported and the rest still run. The list is copied first, so one that
// unsubscribes while the signal goes round doesn't make another miss it. A panels list is kept
// before any listener runs, so they all read the new one, but each still gets the value as it came.
function dispatch(name: string, value: Json) {
  if (name === 'panels') keepPanels(value)
  for (const entry of [...(listeners.get(name) ?? [])]) {
    try {
      entry.listener(value)
    } catch (error) {
      console.error(`A ${name} listener failed`, error)
    }
  }
}

host.__bifrostOnSignal = dispatch

// The last valid panels list Bifrost sent, which usePanels (panels.ts) reads.
export function lastPanels(): readonly string[] | null {
  return panels
}

/**
 * Listens for one of Bifrost's signals and gives back the function that stops it:
 * `useEffect(() => onSignal('update', value => { ... }), [])`. In a component, `useRefresh`,
 * `usePanels` and `useFocus` are easier, and the Slack hooks already follow `update`.
 *
 * A signal isn't kept, so a listener only hears the ones that come after it. Bifrost can drop one
 * while the module's busy, so don't make it the only way to find something out. Needs no
 * permission.
 */
// Taking a listener away twice does no harm. The dispatcher is already on __bifrostOnSignal from
// when this file loaded, and it goes back on here if something else has replaced it since.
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
