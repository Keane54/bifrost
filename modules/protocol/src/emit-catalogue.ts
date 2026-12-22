// Writes the SDK's catalogue for tooling, as JSON and as a typed TypeScript export beside the
// framework's generated client: each call bifrost hands a module, by its path, such as
// bifrost.slack.history, with its wire name, its capability, the revision that brought it, each of
// its args with the revision that brought that, and the permission it needs, then each
// capability's title, revision and permissions with the revision that brought each, so one with no
// calls, such as links, still lists what it lets a module ask for, each signal it sends, and each
// limit a client can read with every value it has had, then each block, prop, choice and icon that
// came after the first framework's baseline, once there is one, then the host inventory a build
// made from these specs hands every module, and last the release table: the framework
// baseline every supported host has and each release with the module host, oldest first, as
// releases.json records them. The revisions come from the lock the generator writes beside it, so
// the SDK, the host's inventory and the CLI's diagnostics all read one history.
import { header, tsString } from './emit-ts.ts'
import { comment, lineMost } from './layout.ts'
import type { Lock, LockEntry } from './lock.ts'
import { generatedBy } from './lock.ts'
import {
  clientLimits,
  clientOrder,
  clientValue,
  firstUI,
  inventory,
  inventorySchema,
  isOptional,
  laterUI,
  models,
  sdkPath,
} from './model.ts'
import type { Released, Shipped } from './released.ts'
import { shippedBy } from './released.ts'
import type { Releases } from './releases.ts'
import type { Json, Specs } from './spec.ts'

// The form of the catalogue, which goes up when a reader of an older one would misread it.
export const catalogueVersion = 1

// The catalogue as JSON, in core.json's order of the capabilities and each spec's order of its
// calls, with each call's args in the order its client takes them, the inventory as the code
// line carries it, with each call's arg keys sorted, and the release table as releases.json has
// it.
export function catalogue(
  specs: Specs,
  lock: Lock,
  releases: Releases,
  released: Released,
): { [key: string]: Json } {
  const capabilities: { [name: string]: Json } = {}
  const calls: { [path: string]: Json } = {}
  for (const model of models(specs)) {
    const name = model.spec.capability
    const { revision, introduced } = lock.capabilities[name]
    for (const call of model.calls) {
      const options = call.client.options ?? []
      calls[sdkPath(model.spec, call)] = {
        wire: call.wire,
        capability: name,
        since: introduced.calls[call.wire],
        permission: call.permission,
        args: clientOrder(call).map(arg => ({
          name: arg.name,
          since: introduced.args[call.wire][arg.name],
          optional: isOptional(arg),
          options: options.includes(arg.name),
        })),
      }
    }
    capabilities[name] = {
      title: model.spec.title ?? name,
      revision,
      permissions: Object.fromEntries(
        Object.keys(model.spec.permissions).map(id => [id, { since: introduced.permissions[id] }]),
      ),
      calls: model.calls.map(call => sdkPath(model.spec, call)),
      ...(introduced.signals === undefined
        ? {}
        : {
            signals: Object.fromEntries(
              Object.entries(introduced.signals).map(([signal, since]) => [
                signal,
                { since, keys: { ...introduced.signalKeys?.[signal] } },
              ]),
            ),
          }),
      limits: Object.fromEntries(
        clientLimits(model.spec).map(([limit]) => [
          limit,
          limitHistory(limit, lock.capabilities[name], shippedBy(released, name)),
        ]),
      ),
    }
  }
  const { schema, capabilities: inventoried } = inventory(specs, lock)
  const later = Object.fromEntries(laterUI(lock, firstUI(releases.baselines)))
  return {
    generatedBy,
    catalogueVersion,
    capabilities,
    calls,
    ...(Object.keys(later).length === 0 ? {} : { later }),
    inventory: { schema, capabilities: inventoried },
    baselines: releases.baselines,
    releases: releases.releases.map(({ bifrost, core, capabilities: shipped }) => ({
      bifrost,
      core,
      capabilities: shipped,
    })),
  }
}

// Each value a module could read for a limit, oldest first, with the revision that brought it: what
// each release shipped, and what the lock has now. Revisions between releases are nobody's host, so
// a value only one of those had isn't here.
function limitHistory(
  name: string,
  now: LockEntry,
  shipped: readonly Shipped<LockEntry>[],
): { since: number; value: number }[] {
  const history: { since: number; value: number }[] = []
  let without = 0
  for (const { revision, policy } of [...shipped.map(each => each.entry), now]) {
    const limit = policy.limits[name]
    if (limit?.client !== true) {
      without = revision
      continue
    }
    const value = clientValue(limit)
    if (history.at(-1)?.value === value) continue
    const came = now.introduced.limits[name]
    history.push({ since: history.length === 0 && came > without ? came : revision, value })
  }
  return history
}

// client/generated/catalogue.json, for tools that don't read TypeScript.
export const catalogueText = (
  specs: Specs,
  lock: Lock,
  releases: Releases,
  released: Released,
): string => `${JSON.stringify(catalogue(specs, lock, releases, released), null, 2)}\n`

// A TypeScript literal of a JSON value at indent, after lead and before tail, on one line when it
// fits and with each item on a line of its own when it doesn't, as Prettier lays one out.
export function literal(value: Json, indent: string, lead: string, tail: string): string[] {
  const line = `${indent}${lead}${inline(value)}${tail}`
  if (line.length <= lineMost || value === null || typeof value !== 'object') return [line]
  const inner = `${indent}  `
  const items = Array.isArray(value)
    ? value.flatMap(item => literal(item, inner, '', ','))
    : Object.entries(value).flatMap(([key, item]) => literal(item, inner, `${keyText(key)}: `, ','))
  const [open, close] = Array.isArray(value) ? ['[', ']'] : ['{', '}']
  return [`${indent}${lead}${open}`, ...items, `${indent}${close}${tail}`]
}

const keyText = (key: string) => (/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(key) ? key : tsString(key))

function inline(value: Json): string {
  if (value === null || typeof value !== 'object') {
    return typeof value === 'string' ? tsString(value) : String(value)
  }
  if (Array.isArray(value)) return `[${value.map(inline).join(', ')}]`
  const entries = Object.entries(value)
  if (entries.length === 0) return '{}'
  return `{ ${entries.map(([key, item]) => `${keyText(key)}: ${inline(item)}`).join(', ')} }`
}

// client/generated/catalogue.ts: the same catalogue, typed, for the framework's own tools.
export function tsCatalogue(
  specs: Specs,
  lock: Lock,
  releases: Releases,
  released: Released,
): string {
  const {
    capabilities,
    calls,
    later,
    inventory: inventoried,
    baselines,
    releases: rows,
  } = catalogue(specs, lock, releases, released)
  const lines = [
    ...header('every spec it lists and wire.lock.json'),
    '',
    "// The SDK's catalogue for tooling: each call bifrost hands a module, by its path, with its",
    '// wire name, its capability, the revision of that capability that brought it, each of its',
    '// args with the revision that brought that, and the permission it needs, then each',
    "// capability's title, revision, permissions, signals and limits, one with no calls",
    '// included, the host inventory a build made from these specs hands every module, and the',
    '// release table.',
    "// catalogue.json beside it holds the same for tools that don't read TypeScript.",
    'export interface CatalogueArg {',
    '  readonly name: string',
    '  readonly since: number',
    '  readonly optional: boolean',
    "  // True for an arg in the call's { } group, and false for one it takes by position.",
    '  readonly options: boolean',
    '}',
    '',
    'export interface CatalogueCall {',
    '  readonly wire: string',
    '  readonly capability: string',
    '  readonly since: number',
    '  readonly permission: string | null',
    '  readonly args: readonly CatalogueArg[]',
    '}',
    '',
    'export interface CatalogueCapability {',
    '  // What a diagnostic calls it, such as Slack, or its name when its spec gives no title.',
    '  readonly title: string',
    '  readonly revision: number',
    '  readonly permissions: { readonly [id: string]: { readonly since: number } }',
    '  readonly calls: readonly string[]',
    '  // Each signal it sends and each key of its value, with the revision that brought it, or',
    '  // nothing for one that sends none.',
    '  readonly signals?: {',
    '    readonly [name: string]: {',
    '      readonly since: number',
    '      readonly keys: { readonly [key: string]: number }',
    '    }',
    '  }',
    ...comment(
      [
        'Each limit a module can size what it sends by, with every value it has had, oldest first,',
        'and the revision that brought each, in the units of the inventory.',
      ],
      '  ',
    ),
    '  readonly limits: {',
    '    readonly [name: string]: readonly { readonly since: number; readonly value: number }[]',
    '  }',
    '}',
    '',
    '// What a build of Bifrost implements, as its code line hands every module: each',
    "// capability's revision, with each call's wire name and the arg keys Bifrost takes for it,",
    '// sorted, and its limits. HostInventory.current is this one in Swift.',
    'export interface CatalogueInventory {',
    `  readonly schema: ${inventorySchema}`,
    '  readonly capabilities: {',
    '    readonly [name: string]: {',
    '      readonly revision: number',
    '      readonly calls: { readonly [wire: string]: readonly string[] }',
    '      readonly limits: { readonly [name: string]: number }',
    '    }',
    '  }',
    '}',
    '',
    '// A Bifrost release that bundles the module host, with the revision of the core and of each',
    '// capability it ships, as its wire.lock.json has them.',
    'export interface CatalogueRelease {',
    '  readonly bifrost: string',
    '  readonly core: number',
    '  readonly capabilities: { readonly [name: string]: number }',
    '}',
    '',
    'export interface Catalogue {',
    `  readonly catalogueVersion: ${catalogueVersion}`,
    '  readonly capabilities: { readonly [name: string]: CatalogueCapability }',
    '  readonly calls: { readonly [path: string]: CatalogueCall }',
    '  // The revision of ui that brought each block, prop, choice and icon that came after its',
    '  // first, such as Card, Card.title and Badge.tone.accent. Left out while there are none.',
    '  readonly later?: { readonly [path: string]: number }',
    '  readonly inventory: CatalogueInventory',
    '  // The capability revisions every supported host of each framework has, by framework.',
    '  readonly baselines: { readonly [framework: string]: { readonly [name: string]: number } }',
    '  // Each release with the module host, oldest first.',
    '  readonly releases: readonly CatalogueRelease[]',
    '}',
    '',
    ...literal(
      {
        catalogueVersion,
        capabilities,
        calls,
        ...(later === undefined ? {} : { later }),
        inventory: inventoried,
        baselines,
        releases: rows,
      },
      '',
      'export const catalogue = ',
      ' as const satisfies Catalogue',
    ),
    '',
    "// Every path the catalogue has, such as 'bifrost.slack.history'.",
    'export type SdkPath = keyof typeof catalogue.calls',
  ]
  return `${lines.join('\n')}\n`
}
