// What the module compiler needs to know about capabilities, and about the SDK it checks a module
// against. Both come in from outside, so the tests' synthetic catalogue and the framework's own,
// which sdk.ts reads from the protocol's generated one, sit behind the same interface.

export interface CatalogueCapability {
  // The capability's name in a manifest's requires, such as slack.
  readonly name: string
  // How a diagnostic names it, such as Slack.
  readonly title: string
  // The framework baseline's revision of it: what every host a module can run on has, which a
  // module gets without asking, or 0 when a host can lack it altogether.
  readonly baseline: number
  // The newest revision, the highest this SDK supports.
  readonly latest: number
}

// A permission a manifest can ask for. A host never starts a module that needs a permission it
// doesn't know, and no later version takes one away, so needing it guarantees its capability at the
// revision that brought it. Asking for it with optional guarantees nothing.
export interface CataloguePermission {
  readonly id: string
  readonly capability: string
  readonly introduced: number
}

export interface CatalogueOperation {
  // The wire name, such as slack.search.
  readonly name: string
  readonly capability: string
  // The object on bifrost the call is on, such as slack for bifrost.slack.search, or null for a
  // call on bifrost itself, such as bifrost.notify.
  readonly group: string | null
  // The call's name there, such as search.
  readonly member: string
  // The revision that brought the call in.
  readonly introduced: number
  // The call's TypeScript function type, which can use the names SdkBinding.imports brings in.
  readonly type: string
}

// A Bifrost release that bundles the module host, with the revision of the core and of each
// capability it ships, for a caller that names the release a minimum needs.
export interface CatalogueRelease {
  readonly bifrost: string
  readonly core: number
  readonly capabilities: { readonly [name: string]: number }
}

export interface Catalogue {
  readonly capabilities: readonly CatalogueCapability[]
  readonly operations: readonly CatalogueOperation[]
  readonly permissions: readonly CataloguePermission[]
  // What a module draws with that came after ui's first revision, by a path that laterThing reads,
  // with the revision that brought it, and left out while nothing has.
  readonly later?: { readonly [path: string]: number }
  // Each release with the module host, oldest first. The compiler itself never reads them.
  readonly releases: readonly CatalogueRelease[]
}

// What a path of the catalogue's later names: a block such as Card, a prop such as Card.title, a
// choice such as Badge.tone.accent, each with the names before it, or an icon such as icons.check.
export interface LaterThing {
  readonly block?: string
  readonly prop?: string
  readonly choice?: string
  readonly icon?: string
}

const icons = 'icons.'

export function laterThing(path: string): LaterThing {
  if (path.startsWith(icons)) return { icon: path.slice(icons.length) }
  const [block, prop, ...choice] = path.split('.')
  return {
    block,
    ...(prop === undefined ? {} : { prop }),
    ...(choice.length === 0 ? {} : { choice: choice.join('.') }),
  }
}

// Where the SDK keeps the client's declarations, which the compiler replaces in memory with ones
// made for the module's minimums.
export interface SdkBinding {
  // The import a module uses, such as @bifrost-modules/module-framework.
  readonly specifier: string
  // The declaration file the compiler replaces, relative to the file the import resolves to.
  readonly clientDeclaration: string
  // The types the operations' function types use, as import type lines in the replacement.
  readonly imports: readonly { readonly from: string; readonly names: readonly string[] }[]
  // The SDK's own type for the whole client, one of the imported names, when bifrost has members
  // the catalogue doesn't list, such as bifrost.host. The replacement keeps those as that type has
  // them, on bifrost and on each of its objects, and declares only the catalogue's calls itself.
  readonly client?: string
}

// Which permission each thing in the SDK needs: a call's own, by the call as a module makes it, the
// calls each hook makes, the hooks that make whichever call they're given, and what each block
// needs, with the prop that brings the need when it isn't always there. It's apart from the
// catalogue and the binding because it changes no type, and Eir's plan ids are made from those two.
export interface SdkAccess {
  // Every block, by the name it's exported under, for a check that's asked what a module uses.
  readonly blocks: readonly string[]
  readonly permissions: { readonly [call: string]: string | null }
  readonly hookCalls: { readonly [hook: string]: readonly string[] }
  readonly hooksGivenACall: readonly string[]
  readonly blockAccess: {
    readonly [block: string]:
      | readonly { readonly permission: string; readonly prop?: string }[]
      | undefined
  }
}

// What of the SDK's a module's code uses, as far as the walk could follow it, each once and in code
// point order.
export interface Uses {
  readonly calls: readonly string[]
  readonly hooks: readonly string[]
  readonly blocks: readonly string[]
}
