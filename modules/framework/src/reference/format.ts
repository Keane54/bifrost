// The form of lib/reference/reference.json, what the SDK holds for `bifrost-module inspect` to
// answer from. tools/reference.ts writes it at the end of the package's build, and only the command
// reads it, with fs, so nothing a module bundles ever has it.

// The form's version, which goes up when a reader of an older one would misread it.
export const referenceVersion = 1

// An entry before its links are worked out.
export interface Facts {
  readonly kind: string
  // The first sentence of its doc, or null when nobody has written one, and whatever follows it.
  readonly summary: string | null
  readonly detail?: string
  // For an export, the import it comes from.
  readonly from?: string
  // The files that say it, by path from the repo's root.
  readonly sources: readonly string[]
  // What else its kind has, such as a call's args or a block's props.
  readonly [key: string]: unknown
}

export interface Entry extends Facts {
  // The ids of the entries a reader of this one is likely to want next.
  readonly related: readonly string[]
}

// The package it describes, and what that was built from.
export interface Sdk {
  readonly package: string
  readonly version: string
  readonly framework: number
  readonly catalogueVersion: number
  // local for a copy nobody released.
  readonly build: 'local' | 'release'
  // Whether the revision has been checked against the release's tag, which nothing does yet.
  readonly verified: boolean
  // The commit, or null when it was built outside a checkout.
  readonly revision: string | null
  // Whether the checkout had changes of its own, for a local build.
  readonly dirty?: boolean | null
}

export interface Reference {
  readonly referenceVersion: number
  readonly sdk: Sdk
  // What it leaves out while it's partial, and each entry nobody has described yet, so a reader can
  // tell what isn't covered from what the SDK hasn't got.
  readonly coverage: {
    readonly partial: boolean
    readonly missing: readonly string[]
    readonly undescribed: readonly string[]
  }
  // The refusals any call can be given, on top of its own.
  readonly anyCallRefusals: readonly string[]
  readonly entries: { readonly [id: string]: Entry }
  // Each other name an entry goes by, with every entry it could mean.
  readonly aliases: { readonly [name: string]: readonly string[] }
}
