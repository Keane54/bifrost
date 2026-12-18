// B3 prototype: what the SDK knows about the host it's running on, read once when the module's
// code is evaluated, as C2's support.ts will. The host puts its inventory on
// __bifrostEnvironment, and the SDK trusts one it can read. With none, or a schema it doesn't
// know, it assumes the framework baseline, which b3-tables.ts generates from the catalogue. This
// is advice for the client only: Heimdall checks every call and every arg again, so a wrong
// answer here can only cost a module a feature, never get it one.
import { baseline } from './b3-tables.ts'

interface Capability {
  readonly revision: number
  // Each call's wire name and the arg keys the host takes for it.
  readonly calls: { readonly [wire: string]: readonly string[] }
}

type Inventory = { readonly [capability: string]: Capability | undefined }

const environment = (globalThis as { __bifrostEnvironment?: { inventory?: unknown } })
  .__bifrostEnvironment

function read(value: unknown): Inventory | undefined {
  if (typeof value !== 'object' || value === null) return undefined
  const { schema, capabilities } = value as { schema?: unknown; capabilities?: unknown }
  if (schema !== 1 || typeof capabilities !== 'object' || capabilities === null) return undefined
  return capabilities as Inventory
}

const inventory: Inventory = read(environment?.inventory) ?? baseline

// Whether the host has the call.
export function has(capability: string, wire: string): boolean {
  return Object.hasOwn(inventory[capability]?.calls ?? {}, wire)
}

// Whether the host takes the arg on the call.
export function hasArg(capability: string, wire: string, arg: string): boolean {
  return has(capability, wire) && inventory[capability]?.calls[wire]?.includes(arg) === true
}

// The host's revision of the capability, or undefined when it doesn't have it.
export function revision(capability: string): number | undefined {
  return inventory[capability]?.revision
}

// What the real generator's factories ask of the host, for one capability, answered from this
// inventory, so the lab's calls follow its own tables rather than the framework's support.ts.
export function supportFor(capability: string) {
  return {
    has: (wire: string) => has(capability, wire),
    hasArg: (wire: string, arg: string) => hasArg(capability, wire, arg),
  }
}
