// What the module compiler needs to know about capabilities, and about the SDK it checks a module
// against. Both come in from outside, so the synthetic catalogue the tests use now can give way to
// the protocol's generated one without the compiler changing.

export interface CatalogueCapability {
  // The capability's name in a manifest's requires, such as slack.
  readonly name: string
  // How a diagnostic names it, such as Slack.
  readonly title: string
  // The revision every host a module can run on has, which a module gets without asking.
  readonly baseline: number
  // The newest revision, the highest a module can require.
  readonly latest: number
}

export interface CatalogueOperation {
  // The wire name, such as slack.search.
  readonly name: string
  readonly capability: string
  // The call's name on the capability's part of the client, such as search.
  readonly member: string
  // The revision that brought the call in.
  readonly introduced: number
  // The call's TypeScript function type, which can use the names SdkBinding.imports brings in.
  readonly type: string
}

export interface Catalogue {
  readonly capabilities: readonly CatalogueCapability[]
  readonly operations: readonly CatalogueOperation[]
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
}
