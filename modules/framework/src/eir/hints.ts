// Hints that change nothing, for the module as a check found it: which permission set a minimum, as
// needing a permission guarantees the revision that brought it and an optional one doesn't, and
// which requires entries set none, as the baseline or a permission already guarantees as much. Each
// comes from the compiler's own results, its minimums, their sources and permissions, and its
// redundant entries. The last is an editor's types that don't go with the module's minimum of ui
// (editor-types.ts), which the compiler never reads. None of them is a change Eir would make on its
// own.
import type { Catalogue, MinimumSource, ModuleInput, Provenance } from '../build/compiler/index.ts'
import type { Manifest } from '../build/manifest.ts'
import { byCodePoint } from '../build/manifest.ts'
import { editorTypesDiffer } from './editor-types.ts'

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
  | {
      readonly hint: 'editor-types'
      readonly capability: string
      // The file, and the revision to give fix --require to bring it up to date.
      readonly file: string
      readonly revision: number
    }

// A minimum a permission set, for each capability one did, by name in code point order.
export function permissionHints(checked: Provenance): Hint[] {
  return Object.entries(checked.permissions ?? {})
    .sort(([one], [other]) => byCodePoint(one, other))
    .flatMap(([capability, permission]): Hint[] => {
      const revision = checked.minimums[capability]
      if (revision === undefined) return []
      return [{ hint: 'permission-minimum', capability, permission, revision }]
    })
}

// A requires entry that sets no minimum, for each the compiler found, in its order.
export function redundantHints(checked: Provenance, manifest: Manifest): Hint[] {
  return (checked.redundant ?? []).flatMap((capability): Hint[] => {
    const revision = manifest.requires?.[capability]
    const minimum = checked.minimums[capability]
    const source = checked.sources[capability]
    if (revision === undefined || minimum === undefined || source === undefined) return []
    return [{ hint: 'redundant-requires', capability, revision, minimum, source }]
  })
}

// The editor's types, when they say more or less than the module's minimum of ui.
export function editorHints(
  { minimums }: Provenance,
  { module, catalogue }: { readonly module: ModuleInput; readonly catalogue: Catalogue },
): Hint[] {
  const differ = editorTypesDiffer(module.root, module.entry, catalogue, minimums.ui)
  return differ === undefined ? [] : [{ hint: 'editor-types', capability: 'ui', ...differ }]
}

// Every hint, with the editor's types among them when it's told where the module is.
export function hintsFor(
  checked: Provenance,
  manifest: Manifest,
  at?: { readonly module: ModuleInput; readonly catalogue: Catalogue },
): Hint[] {
  return [
    ...permissionHints(checked),
    ...redundantHints(checked, manifest),
    ...(at === undefined ? [] : editorHints(checked, at)),
  ]
}
