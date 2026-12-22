// Writes client/generated/baseline.ts, what the SDK knows about a host before it reads one: the
// capabilities a module can ask bifrost.host about, the form of inventory it reads, and the
// framework baseline, its calls in the inventory's own shape and each limit's value, which it
// assumes for a host that sends none. The client reads this file rather than the catalogue, so
// nothing meant for tooling reaches a module's bundle.
import { literal } from './emit-catalogue.ts'
import { header, tsString } from './emit-ts.ts'
import { comment, grouped, lineMost } from './layout.ts'
import type { Lock } from './lock.ts'
import type { Baseline } from './model.ts'
import { baselineInventory, baselineLimits, inventorySchema } from './model.ts'
import type { Released } from './released.ts'
import { nothingReleased } from './released.ts'
import type { Specs } from './spec.ts'

export function tsBaseline(
  specs: Specs,
  lock: Lock,
  baseline: Baseline,
  released: Released = nothingReleased,
): string {
  const names = specs.specs.map(spec => tsString(spec.capability))
  const limits = baselineLimits(specs, lock, baseline, released)
  const union = `export type CapabilityName = ${names.join(' | ')}`
  const lines = [
    ...header('every spec it lists and wire.lock.json'),
    '',
    "// Every capability a module can ask bifrost.host about, in core.json's order.",
    ...(union.length <= lineMost
      ? [union]
      : ['export type CapabilityName =', ...names.map(name => `  | ${name}`)]),
    '',
    '// The form of inventory this SDK reads, which HostInventory.schema in Swift holds too. It',
    '// takes an inventory of any other form for none at all.',
    `export const inventorySchema = ${inventorySchema}`,
    '',
    "// The framework baseline, which every Bifrost a module can run on has, in the inventory's",
    "// own shape: each capability's revision, with each call it had by then and the arg keys it",
    '// took, sorted. The SDK assumes it for a host that sends no inventory, and a call in it is',
    '// always on bifrost, whatever an inventory says.',
    'export const baseline: {',
    '  readonly [capability: string]: {',
    '    readonly revision: number',
    '    readonly calls: { readonly [wire: string]: readonly string[] }',
    '  }',
    ...literal(baselineInventory(specs, lock, baseline), '', '} = ', ''),
    '',
    ...comment(
      [
        'Each limit a module can size what it sends by, in the units it sends: a range as its',
        'highest, a time in milliseconds and text in UTF-16 units. One that came after the',
        'framework baseline is only there when the host gives it.',
      ],
      '',
    ),
    'export interface ClientLimits {',
    ...limits.map(
      ({ name, value }) => `  readonly ${name}${value === undefined ? '?' : ''}: number`,
    ),
    '}',
    '',
    "// The capability whose entry in the host's inventory gives each limit.",
    'export const limitCapabilities: ' +
      '{ readonly [name in keyof ClientLimits]-?: CapabilityName } = {',
    ...limits.map(({ name, capability }) => `  ${name}: ${tsString(capability)},`),
    '}',
    '',
    ...comment(
      [
        'Each limit at the framework baseline, for a host that gives none. No Bifrost a module',
        'can run on has a lower one.',
      ],
      '',
    ),
    'export const baselineLimits: ClientLimits = Object.freeze({',
    ...limits.flatMap(({ name, value }) =>
      value === undefined ? [] : [`  ${name}: ${grouped(value)},`],
    ),
    '})',
  ]
  return `${lines.join('\n')}\n`
}
