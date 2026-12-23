// What an entry means for the module inspect was run in, kept as four facts that never stand in
// for each other: whether the SDK has it, whether every Bifrost the module runs on has it, whether
// the manifest asks for the permission it needs, and whether the user allows it, which nothing
// here can know. With no module, or one whose manifest can't be read, only what the SDK knows is
// left, and the reason goes with it.
import { existsSync } from 'node:fs'
import { join } from 'node:path'

import type { Minimum } from '../build/compiler/requirements.ts'
import { floorOf } from '../build/compiler/requirements.ts'
import { buildDefaults } from '../build/files.ts'
import type { Manifest } from '../build/manifest.ts'
import { readManifest } from '../build/manifest.ts'
import type { Entry } from './format.ts'
import type { Knowledge } from './knowledge.ts'

export type Module =
  | { readonly available: true; readonly manifest: Manifest }
  // missing when there's no manifest, rather than one that can't be read.
  | { readonly available: false; readonly missing: boolean; readonly reason: string }

// The module in the folder, if there is one. It never throws, as a lookup answers either way.
export function moduleIn(root: string): Module {
  const name = buildDefaults.manifest
  if (!existsSync(join(root, name))) {
    return { available: false, missing: true, reason: `There's no ${name} in this folder.` }
  }
  try {
    return { available: true, manifest: readManifest(root) }
  } catch (error) {
    const known = error instanceof Error && error.name === 'ManifestError'
    return {
      available: false,
      missing: false,
      reason: known ? error.message : `${name} can't be read.`,
    }
  }
}

export interface PermissionFact {
  readonly id: string
  // The prop of a block that brings the need.
  readonly prop?: string
  // Both left out with no module to ask.
  readonly declared?: boolean
  readonly optional?: true
  // Only ever known when the module runs.
  readonly grant: 'unknown'
}

export interface CallFacts {
  readonly operation: string
  readonly support: { readonly inSdk: true; readonly since: number }
  readonly availability?: {
    readonly guaranteedByMinimum: boolean
    readonly minimumRevision: number
    readonly minimumSource: Minimum['source']
  }
  readonly permission?: PermissionFact
}

export function permissionFact(id: string, module: Module, prop?: string): PermissionFact {
  const asked = module.available
    ? (module.manifest.permissions ?? []).find(each => each.id === id)
    : undefined
  return {
    id,
    ...(prop === undefined ? {} : { prop }),
    ...(module.available ? { declared: asked !== undefined } : {}),
    ...(asked?.optional === true ? { optional: true } : {}),
    grant: 'unknown',
  }
}

// Each capability's minimum for the module, with where it comes from.
export function minimumOf(entry: Entry, module: Module, knowledge: Knowledge): Minimum | undefined {
  if (!module.available || typeof entry.capability !== 'string') return undefined
  return floorOf(module.manifest, knowledge.catalogue)[entry.capability]
}

export function callFacts(id: string, module: Module, knowledge: Knowledge): CallFacts {
  const entry = knowledge.entries[id]
  if (entry === undefined || typeof entry.since !== 'number') {
    throw new Error(`The reference has no call ${id}.`)
  }
  const minimum = minimumOf(entry, module, knowledge)
  return {
    operation: id,
    support: { inSdk: true, since: entry.since },
    ...(minimum === undefined
      ? {}
      : {
          availability: {
            guaranteedByMinimum: entry.since <= minimum.revision,
            minimumRevision: minimum.revision,
            minimumSource: minimum.source,
          },
        }),
    ...(typeof entry.permission === 'string'
      ? { permission: permissionFact(entry.permission, module) }
      : {}),
  }
}
