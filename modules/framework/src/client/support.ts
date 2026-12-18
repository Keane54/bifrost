// What the SDK knows about the Bifrost it runs on, read once from the host inventory, which the
// host puts on __bifrostEnvironment, frozen, before the module's first line runs. The generated
// calls ask it whether the host has a call that came after the framework baseline, and leave the
// call out when it doesn't, so a module can test for one and fall back without making it. With no
// inventory, or one of a form this SDK doesn't read, it assumes the baseline, which every Bifrost
// a module can run on has. It's advice for the module's own client and nothing more: Heimdall
// checks every call again, so a wrong answer here can only cost a module a call, never get it
// one, and nothing here knows what the user allowed or connected.

import type { CapabilityName } from './generated/baseline.ts'
import { baseline, inventorySchema } from './generated/baseline.ts'

// A capability as the inventory holds it: its revision, and each call's wire name with the arg
// keys the host takes for it.
export interface InventoryCapability {
  readonly revision: number
  readonly calls: { readonly [wire: string]: readonly string[] }
}

export type InventoryCapabilities = { readonly [name: string]: InventoryCapability }

export interface Support {
  // Whether the host has the call.
  has(wire: string): boolean
  // Whether the host takes the arg on the call, which withOptions asks for an option that came
  // after its call. An arg the baseline has for the call counts whatever the inventory says, as
  // the call's type already takes it directly.
  hasArg(wire: string, arg: string): boolean
  // The host's revision of the capability, or undefined when it doesn't have it.
  revision(capability: string): number | undefined
}

const isObject = (value: unknown): value is { readonly [key: string]: unknown } =>
  typeof value === 'object' && value !== null

// A revision is a whole number from 1, and anything else is left out rather than believed.
const isRevision = (value: unknown): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= 1

// A call's entry is the list of arg keys the host takes, which can be empty. Anything else, such
// as null, false or a list holding something that isn't text, isn't a call the host has.
const isArgs = (value: unknown): value is readonly string[] =>
  Array.isArray(value) && value.every(arg => typeof arg === 'string')

// The capabilities the environment's inventory lists, or undefined when there's no inventory of
// the form this SDK reads.
function listed(environment: unknown): { readonly [name: string]: unknown } | undefined {
  if (!isObject(environment)) return undefined
  const inventory = environment.inventory
  if (!isObject(inventory) || inventory.schema !== inventorySchema) return undefined
  return isObject(inventory.capabilities) ? inventory.capabilities : undefined
}

// What the host has, from __bifrostEnvironment as given, or the capabilities assumed when it holds
// no inventory this SDK reads, which is the baseline. A part of an inventory that isn't the shape
// it should be counts as missing rather than stopping the module, but an arg the baseline has is
// always taken, so a module's guard for one gets the call whatever the inventory says.
export function readSupport(
  environment: unknown,
  assumed: InventoryCapabilities = baseline,
): Support {
  const calls = new Map<string, readonly string[]>()
  const revisions = new Map<string, number>()
  for (const [name, capability] of Object.entries(listed(environment) ?? assumed)) {
    if (!isObject(capability)) continue
    if (isRevision(capability.revision)) revisions.set(name, capability.revision)
    if (!isObject(capability.calls)) continue
    for (const [wire, args] of Object.entries(capability.calls)) {
      if (isArgs(args)) calls.set(wire, args)
    }
  }
  // The arg keys the baseline has for each call, which every host takes.
  const guaranteed = new Map<string, readonly string[]>()
  for (const capability of Object.values(assumed)) {
    for (const [wire, args] of Object.entries(capability.calls)) guaranteed.set(wire, args)
  }
  const takes = (from: ReadonlyMap<string, readonly string[]>, wire: string, arg: string) =>
    from.get(wire)?.includes(arg) === true
  return Object.freeze({
    has: (wire: string) => calls.has(wire),
    hasArg: (wire: string, arg: string) => takes(calls, wire, arg) || takes(guaranteed, wire, arg),
    revision: (capability: string) => revisions.get(capability),
  })
}

// What the host has, read once, as this module is evaluated.
export const support = readSupport(
  (globalThis as { readonly __bifrostEnvironment?: unknown }).__bifrostEnvironment,
)

// What bifrost.host tells a module about the Bifrost it runs on. Whether a call is there is the
// guard for a whole call, and revision is for the rest, such as telling a newer refusal apart.
export interface Host {
  // The host's revision of the capability, or undefined when it doesn't have it. With no
  // inventory it's the baseline's.
  revision(capability: CapabilityName): number | undefined
}

export function hostFrom(read: Support): Host {
  return Object.freeze({ revision: (capability: CapabilityName) => read.revision(capability) })
}
