// The Bifrost a run plays, by its host inventory, so a test can try a module on an older or a newer
// Bifrost than the framework's own. inventoryAt makes an inventory from the catalogue for the
// revisions a test names, and the rest reads one the way the Bifrost that sent it holds it: the
// calls it answers with the arg keys each one takes, and the revisions a module's requires is held
// to before any of its code runs, with the permissions it knows and the Event log line Heimdall
// writes when something the module needs isn't there (HostInventory.unmet and
// Incompatibility.logLine). A test holds them to the case table the Swift reads too.
import type { RequestedPermission } from '../build/manifest.ts'
import { byCodePoint, printableID } from '../build/manifest.ts'
import type { CapabilityName, ClientLimits } from '../client/generated/baseline.ts'
import { baseline } from '../client/generated/baseline.ts'
import type { Catalogue, CatalogueInventory } from '../client/generated/catalogue.ts'
import { catalogue } from '../client/generated/catalogue.ts'
import { readLimits } from '../client/support.ts'

// The revision of each capability a host has. A capability left out is one it doesn't have.
export type Revisions<Name extends string = string> = { readonly [name in Name]?: number }

/**
 * Makes an older Bifrost for a test to run the module on:
 * `runModule(code, { manifest, inventory: inventoryAt({ storage: 1, slack: 1 }) })` plays one that
 * has only those two capabilities, at those revisions. It throws for a capability or a revision
 * this SDK doesn't know.
 */
// Each capability has every call, arg key and limit that revision had. The catalogue only knows
// what its own capabilities had up to their current revisions.
export function inventoryAt(revisions: Revisions<CapabilityName>): CatalogueInventory {
  return inventoryFrom(catalogue, revisions)
}

// inventoryAt over any catalogue, such as the protocol fixture's, which has a call that came later
// than its capability's first revision where the real surface has none yet.
export function inventoryFrom(
  source: Pick<Catalogue, 'capabilities' | 'calls'>,
  revisions: Revisions,
): CatalogueInventory {
  const known = new Map(Object.entries(source.capabilities))
  const given = new Map<string, number>()
  for (const [name, revision] of Object.entries(revisions)) {
    if (revision === undefined) continue
    const most = known.get(name)?.revision
    if (most === undefined) {
      throw new Error(`Unknown capability ${JSON.stringify(name)}.`)
    }
    if (typeof revision !== 'number' || !Number.isInteger(revision) || revision < 1) {
      const expected = 'Expected a whole number of 1 or more.'
      throw new Error(`Invalid revision for ${name}. ${expected} Got ${revision}.`)
    }
    if (revision > most) {
      const supported = `This SDK supports up to revision ${most}.`
      throw new Error(`Can't simulate ${name} revision ${revision}. ${supported}`)
    }
    given.set(name, revision)
  }
  const capabilities = new Map<
    string,
    { revision: number; calls: Record<string, string[]>; limits: Record<string, number> }
  >()
  for (const [name, capability] of known) {
    const revision = given.get(name)
    if (revision === undefined) continue
    const limits: Record<string, number> = {}
    for (const [limit, values] of Object.entries(capability.limits)) {
      const value = values.findLast(each => each.since <= revision)?.value
      if (value !== undefined) limits[limit] = value
    }
    capabilities.set(name, { revision, calls: {}, limits })
  }
  for (const call of Object.values(source.calls)) {
    const capability = capabilities.get(call.capability)
    if (capability === undefined || call.since > capability.revision) continue
    capability.calls[call.wire] = call.args
      .filter(arg => arg.since <= capability.revision)
      .map(arg => arg.name)
      .sort()
  }
  return { schema: 1, capabilities: Object.fromEntries(capabilities) }
}

// What the Bifrost a run plays has: each call it answers with the arg keys it takes for it, and
// each capability's revision.
export interface PlayedHost {
  readonly calls: ReadonlyMap<string, readonly string[]>
  readonly revisions: ReadonlyMap<string, number>
}

const isObject = (value: unknown): value is { readonly [key: string]: unknown } =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// The inventory as the Bifrost that sent it holds it, or null when it isn't of the form Bifrost
// sends, schema 1 with its capabilities, such as one with a schema a test hands the SDK to see it
// fall back. Bifrost never sends a part of another shape, so one is left out here: a revision
// that isn't a whole number from 1, or a call's entry that isn't a list of arg keys.
export function playedHost(inventory: unknown): PlayedHost | null {
  if (!isObject(inventory) || inventory.schema !== catalogue.inventory.schema) return null
  if (!isObject(inventory.capabilities)) return null
  const calls = new Map<string, readonly string[]>()
  const revisions = new Map<string, number>()
  for (const [name, capability] of Object.entries(inventory.capabilities)) {
    if (!isObject(capability)) continue
    const { revision } = capability
    if (typeof revision === 'number' && Number.isInteger(revision) && revision >= 1) {
      revisions.set(name, revision)
    }
    if (!isObject(capability.calls)) continue
    for (const [wire, args] of Object.entries(capability.calls)) {
      if (Array.isArray(args) && args.every(arg => typeof arg === 'string')) calls.set(wire, args)
    }
  }
  return { calls, revisions }
}

/** The Bifrost a run plays, for an answer that depends on what it has. */
export interface AnswerHost {
  /** Its revision of a capability, or undefined when it hasn't got it. */
  revision(capability: string): number | undefined
  /** The caps it keeps. */
  readonly limits: ClientLimits
}

// That for the inventory a run hands its module, with what playedHost made of it. One with nothing
// to go by has the baseline's revisions and limits, and a limit it doesn't give is the baseline's,
// both as the module's own client takes them.
export function answerHost(inventory: unknown, host: PlayedHost | null): AnswerHost {
  return Object.freeze({
    revision: (capability: string) =>
      host === null ? baseline[capability]?.revision : host.revisions.get(capability),
    limits: readLimits({ inventory }),
  })
}

// Why the Bifrost a run plays would never send a signal, or a key of its value, or null when it
// could. Whatever the baseline has, every Bifrost that runs modules sends, so only what came after
// it is held to the revisions a test gives, which can leave out the ones it isn't about.
export function neverSent(host: PlayedHost | null, name: string, value: unknown): string | null {
  const { capabilities }: Catalogue = catalogue
  for (const [capability, { signals = {}, title }] of Object.entries(capabilities)) {
    if (!Object.hasOwn(signals, name)) continue
    const { since, keys } = signals[name]
    const floor = baseline[capability]?.revision ?? 0
    const has = host === null ? floor : (host.revisions.get(capability) ?? 0)
    const missing = (came: number) => came > floor && came > has
    const say = (what: string, came: number) =>
      `This Bifrost never sends ${what}. It came in ${title} ${came}, and this one has ` +
      `${has === 0 ? `no ${title}` : has}.`
    if (missing(since)) return say(`"${name}"`, since)
    const late = Object.entries(keys).find(
      ([key, came]) => missing(came) && isObject(value) && Object.hasOwn(value, key),
    )
    return late === undefined ? null : say(`${late[0]} in "${name}"`, late[1])
  }
  return `Bifrost has no signal called "${name}".`
}

// A requirement the host can't meet (UnmetRequirement): the capability as the manifest names it,
// made printable, the revision the module needs, and the one the host has, or null for none.
export interface Unmet {
  readonly capability: string
  readonly needs: number
  readonly has: number | null
}

// The requirements the host can't meet, sorted by capability name, and two names that print the
// same by their own code points, as HostInventory.unmet sorts them.
export function unmetOf(host: PlayedHost, requires: { readonly [name: string]: number }): Unmet[] {
  const found: { name: string; unmet: Unmet }[] = []
  for (const [name, needs] of Object.entries(requires)) {
    const has = host.revisions.get(name) ?? null
    if (has !== null && has >= needs) continue
    found.push({ name, unmet: { capability: printableID(name), needs, has } })
  }
  const order = (one: (typeof found)[number], other: (typeof found)[number]) =>
    byCodePoint(one.unmet.capability, other.unmet.capability) || byCodePoint(one.name, other.name)
  return found.sort(order).map(each => each.unmet)
}

// The permissions the module needs that the host doesn't know, as it hasn't got the revision that
// brought them, in the manifest's order. An optional one isn't among them, as the module starts
// without it, and none of this says what the user allowed.
export function unknownTo(
  host: PlayedHost,
  permissions: readonly RequestedPermission[],
): readonly string[] {
  const knows = (id: string) =>
    Object.entries(catalogue.capabilities).some(([name, { permissions: brought }]) => {
      const since = Object.entries(brought).find(([known]) => known === id)?.[1].since
      return since !== undefined && (host.revisions.get(name) ?? 0) >= since
    })
  return permissions.filter(each => each.optional !== true && !knows(each.id)).map(({ id }) => id)
}

// The most requirements, and the most permissions, the line names (Incompatibility.named).
const named = 32

const listed = (items: readonly string[]): string => {
  const shown = items.slice(0, named).join(', ')
  return items.length > named ? `${shown} and ${items.length - named} more` : shown
}

// The Event log line for a module the host can't run, with every unmet requirement as
// capability@revision and what the host has of it, then every permission it needs that the host
// doesn't know (Incompatibility.logLine). Past 32 of either it only says how many more.
export function incompatibleLine(
  id: string,
  version: string,
  unmet: readonly Unmet[],
  unknown: readonly string[] = [],
): string {
  const each = unmet.map(requirement => {
    const has = requirement.has === null ? 'unavailable' : `available: ${requirement.has}`
    return `${requirement.capability}@${requirement.needs} (${has})`
  })
  const asked = unknown.map(permission => `${permission} (unavailable)`)
  return [
    `${id} ${version} incompatible.`,
    ...(each.length === 0 ? [] : [`Requires ${listed(each)}.`]),
    ...(asked.length === 0 ? [] : [`Asks for ${listed(asked)}.`]),
  ].join(' ')
}
