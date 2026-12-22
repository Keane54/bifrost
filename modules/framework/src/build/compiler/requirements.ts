// What a module can count on, worked out from its manifest, and the requires entries the catalogue
// can't meet. check and simulate both come through here, the saved manifest for a check and the
// one with the proposed change for a preview, so a preview gets exactly what a check of that
// manifest would.
import { say } from '../diagnostics.ts'
import type { Manifest, Requires } from '../manifest.ts'
import { byCodePoint, checkManifest } from '../manifest.ts'
import type { Catalogue } from './catalogue.ts'
import { laterThing } from './catalogue.ts'
import type { DrawingDiagnostic, RequirementDiagnostic } from './index.ts'
import type { LaterUse } from './later.ts'

// Inputs the compiler can't check a module with, with the reason in plain words. toolchain marks
// one that's about the tools rather than the module, such as TypeScript missing, which a command
// tells apart from a module it refuses.
export class ModuleCompilerError extends Error {
  // Declared rather than initialised, so an error that isn't the toolchain's has no such field.
  declare readonly toolchain?: true

  constructor(message: string, options: { readonly toolchain?: boolean } = {}) {
    super(message)
    this.name = 'ModuleCompilerError'
    if (options.toolchain === true) this.toolchain = true
  }
}

// Where a capability's minimum comes from: the framework baseline, which every host a module can
// run on has; a permission the module needs, as a host that doesn't know it never starts the
// module, so any that does has the revision that brought it; or the manifest's own requires. An
// optional permission is never one, as a host starts the module without knowing it. When two or
// more give the same highest revision, the minimum comes from the first of them in that order, the
// one that would still guarantee it if the others went, so a requires entry is only the source
// when nothing else guarantees as much, and a tied one is redundant.
export type MinimumSource = 'baseline' | 'permission' | 'requires'

export interface Minimum {
  readonly revision: number
  readonly source: MinimumSource
  // For a minimum a permission set, which permission it was.
  readonly permission?: string
}

// What the floor reads from a manifest.
export type FloorManifest = Pick<Manifest, 'requires' | 'permissions'>

// The effective floor: for each capability in the catalogue, the highest of the baseline, the
// revision that brought each permission the module needs, leaving out the ones marked optional, and
// the manifest's requires. None of it says what the user allows. A requires entry above what the
// SDK supports still counts as it's written, as every host that runs the module has it, and comes
// back as BF-CAP-002 beside it rather than quietly lowered.
export function floorOf(manifest: FloorManifest, catalogue: Catalogue): Record<string, Minimum> {
  const needed = new Set<string>(
    (manifest.permissions ?? []).filter(each => each.optional !== true).map(({ id }) => id),
  )
  const requires = manifest.requires ?? {}
  return Object.fromEntries(
    catalogue.capabilities.map(({ name, baseline }) => {
      const candidates: Minimum[] = [
        { revision: baseline, source: 'baseline' },
        ...catalogue.permissions
          .filter(each => each.capability === name && needed.has(each.id))
          .map(
            (each): Minimum => ({
              revision: each.introduced,
              source: 'permission',
              permission: each.id,
            }),
          ),
        ...(Object.hasOwn(requires, name)
          ? [{ revision: requires[name] ?? 0, source: 'requires' } as const]
          : []),
      ]
      // Only a higher revision takes over, so a tie keeps the source that came first.
      const highest = candidates.reduce((kept, each) =>
        each.revision > kept.revision ? each : kept,
      )
      return [name, highest]
    }),
  )
}

// The permission that set each minimum a permission set, by capability.
export function permissionsOf(floor: Readonly<Record<string, Minimum>>): Record<string, string> {
  return Object.fromEntries(
    Object.entries(floor).flatMap(([name, { permission }]) =>
      permission === undefined ? [] : [[name, permission]],
    ),
  )
}

// The requires entries that set no minimum, as the baseline or a permission the module needs
// already guarantees as much or more, by capability name in code point order. One for a capability
// the catalogue doesn't know isn't among them, as BF-CAP-002 covers it.
export function redundantOf(
  requires: Readonly<Requires>,
  floor: Readonly<Record<string, Minimum>>,
): string[] {
  return Object.keys(requires)
    .filter(name => floor[name] !== undefined && floor[name].source !== 'requires')
    .sort(byCodePoint)
}

// What a manifest guarantees and why, which every check gives beside what it found.
export interface Provenance {
  // The revision of each capability the check counted on, and where each one came from.
  readonly minimums: Readonly<Record<string, number>>
  readonly sources: Readonly<Record<string, MinimumSource>>
  // For each minimum a permission the module needs set, the permission, left out when none did.
  readonly permissions?: Readonly<Record<string, string>>
  // The manifest's requires entries that set no minimum, as the baseline or a permission already
  // guarantees as much, by name in code point order, left out when there are none. A fix can drop
  // one without changing anything a host does.
  readonly redundant?: readonly string[]
}

export function provenanceOf(
  { requires = {} }: FloorManifest,
  floor: Readonly<Record<string, Minimum>>,
): Provenance {
  const permissions = permissionsOf(floor)
  const redundant = redundantOf(requires, floor)
  return {
    minimums: revisionsOf(floor),
    sources: Object.fromEntries(Object.entries(floor).map(([name, { source }]) => [name, source])),
    ...(Object.keys(permissions).length === 0 ? {} : { permissions }),
    ...(redundant.length === 0 ? {} : { redundant }),
  }
}

// Each capability's minimum revision on its own, as the declarations take it.
export function revisionsOf(floor: Readonly<Record<string, Minimum>>): Record<string, number> {
  return Object.fromEntries(Object.entries(floor).map(([name, { revision }]) => [name, revision]))
}

// What a module can draw with that came after a revision of ui, by its path in the catalogue's
// later, with the revision that brought it.
export function laterThan(ui = 1, { later = {} }: Catalogue): ReadonlyMap<string, number> {
  return new Map(Object.entries(later).filter(([, since]) => since > ui))
}

// BF-CAP-001 for something a later ui brought, less where it is and what to do about it.
export function drawing(
  { path, on, since, held }: LaterUse,
  { revision, source, permission }: Minimum,
  manifest: string,
): Omit<DrawingDiagnostic, 'file' | 'line' | 'column' | 'fixes'> {
  return {
    code: 'BF-CAP-001',
    capability: 'ui',
    ...(path === undefined ? {} : { item: path }),
    ...(on === undefined ? {} : laterThing(on)),
    ...(path === undefined ? {} : laterThing(path)),
    ...(held === true ? { held } : {}),
    minimum: revision,
    introduced: since,
    source,
    ...(permission === undefined ? {} : { permission }),
    manifest,
  }
}

// The panels whose icon came after the ui the manifest guarantees, which an older Bifrost would
// refuse the module for. The code can't ask about one of these, so the only ways out are another
// icon and a higher minimum.
export function laterPanelIcons(
  manifest: FloorManifest & Pick<Manifest, 'panels'>,
  catalogue: Catalogue,
  file: string,
): DrawingDiagnostic[] {
  const { ui } = floorOf(manifest, catalogue)
  if (ui === undefined) return []
  const later = laterThan(ui.revision, catalogue)
  return manifest.panels.flatMap(({ id, icon }): DrawingDiagnostic[] => {
    const path = `icons.${icon}`
    const since = icon === undefined ? undefined : later.get(path)
    if (since === undefined) return []
    const place = { file, line: null, column: null, panel: id }
    return [{ ...drawing({ path, since }, ui, file), ...place, fixes: ['raise-minimum'] }]
  })
}

// The minimums for a requires alone, with no permissions, for a caller that only has that.
export function minimumsFor(
  requires: Readonly<Requires>,
  catalogue: Catalogue,
): Record<string, number> {
  return revisionsOf(floorOf({ requires: { ...requires } }, catalogue))
}

// A requires entry this SDK can't meet, which BF-CAP-002 reports: a capability it doesn't know,
// with supported null, or a revision above the newest it supports. They come in the order of the
// capabilities' names, by code point as Swift sorts them, so a preview that adds an entry reads
// the same as a check of the manifest saved with it, whatever order its keys were written in.
export interface Unmeetable {
  readonly capability: string
  readonly requested: number
  readonly supported: number | null
  readonly message: string
}

export function unmeetable(requires: Readonly<Requires>, catalogue: Catalogue): Unmeetable[] {
  const entries = Object.entries(requires).sort(([one], [other]) => byCodePoint(one, other))
  return entries.flatMap(([name, requested]): Unmeetable[] => {
    const capability = catalogue.capabilities.find(each => each.name === name)
    if (capability === undefined) {
      const names = catalogue.capabilities.map(each => each.name)
      const known = names.length === 0 ? '' : ` Known: ${names.join(', ')}.`
      const message = say('BF-CAP-002', 'unknown', { capability: name }) + known
      return [{ capability: name, requested, supported: null, message }]
    }
    const supported = capability.latest
    if (requested <= supported) return []
    const message = say('BF-CAP-002', 'tooNew', { capability: name, requested, supported })
    return [{ capability: name, requested, supported, message }]
  })
}

// Each of those as the diagnostic it is, about the manifest by the name given.
export function unmetIn(
  { requires = {} }: Pick<Manifest, 'requires'>,
  catalogue: Catalogue,
  file: string,
): RequirementDiagnostic[] {
  return unmeetable(requires, catalogue).map(each => ({
    code: 'BF-CAP-002',
    category: 'error',
    file,
    line: null,
    column: null,
    ...each,
  }))
}

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// The manifest with a proposed change to requires: the revisions it gives over the ones the
// manifest has. It goes through the build's own manifest check, so a change with a bad shape fails
// the preview exactly as it would fail the build, and when nothing's left to require the key goes,
// as an empty requires is one Bifrost refuses.
export function proposedManifest(saved: Manifest, edit: unknown): Manifest {
  const { requires: was, ...rest } = saved
  const requires = edit === undefined ? was : isObject(edit) ? { ...was, ...edit } : edit
  const empty = isObject(requires) && Object.keys(requires).length === 0
  return checkManifest(requires === undefined || empty ? rest : { ...rest, requires })
}
