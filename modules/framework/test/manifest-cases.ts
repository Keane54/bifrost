// The manifest cases ManifestTests.swift reads too, in fixtures/manifest-requires-cases.json, so
// both sides are held to one table: what requires can hold, what permissions can hold, and what a
// manifest only a later SDK would write reads as.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import type { ManifestRefusal } from '../src/build/manifest.ts'

// requires left out or given, with the refusal and the path it names, or null for one Bifrost
// takes.
export interface RequiresCase {
  readonly name: string
  readonly requires?: unknown
  readonly refusal: ManifestRefusal | null
  readonly shown?: string
}

// A permissions list, with what a host refuses it for, or the ids it takes, the ones it knows and
// the ones it doesn't, each with ? after an optional one. sdk is what this SDK refuses it for
// where that's something else.
export interface PermissionCase {
  readonly name: string
  readonly permissions: readonly unknown[]
  readonly refusal: ManifestRefusal | null
  readonly shown?: string
  readonly known?: readonly string[]
  readonly unknown?: readonly string[]
  readonly sdk?: { readonly refusal: ManifestRefusal; readonly shown: string }
}

// Fields put over readingBase, with how a host reads the whole: taken, refused, or incompatible,
// with its Event log line in pieces that join to it. refusal is the first thing in it a parse
// names, which an incompatible one can have too.
export interface ReadingCase {
  readonly name: string
  readonly fields: Readonly<Record<string, unknown>>
  readonly reads: 'taken' | 'incompatible' | 'refused'
  readonly refusal: ManifestRefusal | null
  readonly shown?: string
  readonly logLine?: readonly string[]
}

export const manifestCases = JSON.parse(
  readFileSync(join(import.meta.dirname, 'fixtures', 'manifest-requires-cases.json'), 'utf8'),
) as {
  readonly texts: Readonly<Record<string, readonly string[]>>
  readonly cases: readonly RequiresCase[]
  readonly permissionCases: readonly PermissionCase[]
  readonly readingBase: Readonly<Record<string, unknown>>
  readonly readingCases: readonly ReadingCase[]
}
export const { permissionCases, readingBase, readingCases } = manifestCases
