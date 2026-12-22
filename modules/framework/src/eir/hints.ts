// Hints that change nothing, for the module as a check found it: which permission set a minimum, as
// needing a permission guarantees the revision that brought it and an optional one doesn't, and
// which requires entries set none, as the baseline or a permission already guarantees as much. Each
// comes from the compiler's own results, its minimums, their sources and permissions, and its
// redundant entries, and none of them is a change Eir would make on its own.
import type { Diagnostics, MinimumSource } from '../build/compiler/index.ts'
import type { Manifest } from '../build/manifest.ts'
import { byCodePoint } from '../build/manifest.ts'

export type Hint =
  | {
      readonly hint: 'permission-minimum'
      readonly capability: string
      readonly permission: string
      readonly revision: number
    }
  | {
      readonly hint: 'redundant-requires'
      readonly capability: string
      // The revision the entry asks for, and the minimum and its source that already cover it.
      readonly revision: number
      readonly minimum: number
      readonly source: MinimumSource
    }

// A minimum a permission set, for each capability one did, by name in code point order.
export function permissionHints(checked: Diagnostics): Hint[] {
  return Object.entries(checked.permissions ?? {})
    .sort(([one], [other]) => byCodePoint(one, other))
    .flatMap(([capability, permission]): Hint[] => {
      const revision = checked.minimums[capability]
      if (revision === undefined) return []
      return [{ hint: 'permission-minimum', capability, permission, revision }]
    })
}

// A requires entry that sets no minimum, for each the compiler found, in its order.
export function redundantHints(checked: Diagnostics, manifest: Manifest): Hint[] {
  return (checked.redundant ?? []).flatMap((capability): Hint[] => {
    const revision = manifest.requires?.[capability]
    const minimum = checked.minimums[capability]
    const source = checked.sources[capability]
    if (revision === undefined || minimum === undefined || source === undefined) return []
    return [{ hint: 'redundant-requires', capability, revision, minimum, source }]
  })
}

export function hintsFor(checked: Diagnostics, manifest: Manifest): Hint[] {
  return [...permissionHints(checked), ...redundantHints(checked, manifest)]
}
