// The module compiler: the one type check every author-facing tool goes through, so a build, a fix
// preview and anything later all see a module the same way. check looks at the module as it is,
// with the client's calls typed by what its manifest guarantees, and simulate looks at it with a
// proposed change to requires, in memory, through exactly the same steps. Both read the manifest
// with the build's own reader first, so a manifest the build would refuse, down to how its bytes
// are saved, fails them with the build's error.
// What a manifest guarantees is its effective floor (requirements.ts): for each capability, the
// highest of the framework baseline, the revision that brought each permission it asks for and its
// requires. An unguarded call to something above the floor comes back as BF-CAP-001, saying which
// of the three its minimum came from, a requires entry this SDK can't meet as BF-CAP-002, and every
// other diagnostic as TypeScript gave it. Neither writes anything: not the manifest, the project,
// a cache or a build.
//
// What comes back is plain data, usable after the compiler's gone. An instance keeps at most one
// project's baseline between calls, so a preview after a check, or a run of previews, can derive
// from it rather than start the compiler again. check always starts afresh; simulate only
// derives when the project's settings and the files the baseline read are unchanged, starts
// afresh otherwise, and even when it derives it reads the disk again, so a module or a package
// that's changed since the check is the one it answers for. Anything that goes wrong releases it
// all, as does close. A preview of other tsconfig text always starts afresh, with the compiler
// reading that text in place of the file, and keeps nothing afterwards.
//
// A caller that changes the module, such as Eir, gets three more things, none of them about who's
// asking: proposedManifest, the manifest a preview of requires checks; a fingerprint of what a
// check read, when it asks for one, to tell later whether anything has changed; and layout, where
// each member is in a JSON or JSONC text, so it can change one setting and leave the rest alone.
//
// The project checked is the one that includes the entry, which for a solution-style tsconfig is
// one of the projects it references. A capability check rests on TypeScript's own error for an
// unguarded optional call, which only comes with strictNullChecks, so a project that turns it off
// gets BF-CAP-003 saying so, and never a clean result that looks as if the check ran. In the same
// way a module file the check doesn't look at, one with // @ts-nocheck, JavaScript while checkJs is
// off, or a file a referenced project holds, comes back as BF-CAP-004 naming it, and a call a
// // @ts-ignore or // @ts-expect-error hides from TypeScript is still BF-CAP-001, as it still
// fails on an older host.
//
// The module runtime is checked the same way, against the framework's tsconfig.module.json, the
// file a module's own tsconfig extends, and module-runtime.ts, the table of what the runtime
// lacks. Declarations beyond the config that a dependency or the module's own settings bring in
// are BF-CAP-005, a warning, as a package's types alone don't prove an API is missing. A use of an
// API the table names is BF-CAP-006, whether TypeScript refused it, where its own advice to widen
// lib or add Node's types would mislead and "Cannot find name" says nothing of why, or only took it
// because of those extra declarations.

import { createHash } from 'node:crypto'
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { boundaries } from '../../reference/boundaries.ts'
import { say } from '../diagnostics.ts'
import { buildDefaults } from '../files.ts'
import type { Manifest } from '../manifest.ts'
import { byCodePoint, parseManifest } from '../manifest.ts'
import { floorLimited, hostExcluded, minimumMacOS } from '../module-runtime.ts'

import { Access } from './access.ts'
import type {
  CompilerSession,
  Derived,
  Found,
  FoundDiagnostic,
  Input,
  Overlay,
  ProjectFiles,
} from './adapter.ts'
import type { Catalogue, SdkAccess, SdkBinding, Uses } from './catalogue.ts'
import type { ClientDeclarations } from './declarations.ts'
import { callPath, clientDeclarations, clientInterface } from './declarations.ts'
import type { JsonObjectLayout } from './json.ts'
import type { LaterUI } from './later.ts'
import type { Minimum, MinimumSource, Provenance } from './requirements.ts'
import {
  drawing,
  floorOf,
  laterPanelIcons,
  laterThan,
  ModuleCompilerError,
  proposedManifest,
  provenanceOf,
  revisionsOf,
  unmetIn,
} from './requirements.ts'
import { checkTypeScript } from './toolchain.ts'
import type { Cause, Extra, Leak, OwnSettings } from './widening.ts'

export { ManifestError } from '../manifest.ts'
export type { Input } from './adapter.ts'
export type {
  Catalogue,
  CatalogueCapability,
  CatalogueOperation,
  CataloguePermission,
  CatalogueRelease,
  SdkAccess,
  SdkBinding,
} from './catalogue.ts'
export type { JsonMemberLayout, JsonObjectLayout, JsonRange, JsonValueLayout } from './json.ts'
export type { MinimumSource, Provenance } from './requirements.ts'
export { ModuleCompilerError, proposedManifest } from './requirements.ts'
export { catalogueFrom, frameworkAccess, frameworkCatalogue, frameworkSdk } from './sdk.ts'
export { requiredTypeScript } from './toolchain.ts'

// The module to check, by its folder and, where they aren't the defaults, its files in it.
export interface ModuleInput {
  readonly root: string
  // bifrost-module.json when it's left out.
  readonly manifest?: string
  // src/module.tsx when it's left out, as the build has it.
  readonly entry?: string
  // tsconfig.json when it's left out.
  readonly tsconfig?: string
}

// A change to try out. requires gives revisions to require over the ones the manifest has, such
// as { slack: 3 }: an entry replaces the manifest's own for that capability, and a change that
// leaves nothing to require leaves requires out, never empty, as proposedManifest makes it.
// tsconfig gives other text for one of the module's tsconfigs, by its file from the module's
// folder, which the compiler reads in place of the file on disk, so a change of settings is checked
// exactly as it would be once it's saved.
export interface ProposedChanges {
  readonly requires?: Readonly<Record<string, number>>
  readonly tsconfig?: { readonly file: string; readonly text: string }
}

export interface CheckOptions {
  // Whether to give a fingerprint of what the check read, which reads each input it hasn't got in
  // memory once more, so it's only made when it's asked for.
  readonly fingerprint?: boolean
  // Whether to give the full path of every file the check read, and of every local import it
  // looked for and didn't find, for a caller that watches them.
  readonly files?: boolean
  // Whether to say what of the SDK's the module uses. The check looks for what lacks a permission
  // anyway, and this has it look for the rest on the way.
  readonly uses?: boolean
}

// What a check read, so a caller can tell later whether anything has changed since without
// checking again: each input by a name that doesn't depend on where the module is, in code point
// order, with the SHA-256 of its content, never its time, the manifest's bytes and every tsconfig
// the settings came from among them, a digest of them all, and the TypeScript that checked them.
// The same files give the same fingerprint in any folder and any process.
export interface Fingerprint {
  readonly digest: string
  readonly inputs: readonly Input[]
  readonly typescript: string
}

// An unguarded use of something that came in after the revision the module counts on: a call, or
// something it draws with.
export type CapabilityDiagnostic = CallDiagnostic | DrawingDiagnostic

export interface CallDiagnostic {
  readonly code: 'BF-CAP-001'
  // From the module's folder, with / between folders, and line and column from 1, at the call's
  // name. The column counts UTF-16 code units, as TypeScript and editors do, so an emoji before
  // the call counts as two.
  readonly file: string
  readonly line: number
  readonly column: number
  // The operation's wire name, such as slack.search, and its capability.
  readonly operation: string
  readonly capability: string
  // The call as a module makes it, such as bifrost.slack.search, however this one reached it.
  readonly call: string
  // The revision the module counts on, and the one that brought the operation in.
  readonly minimum: number
  readonly introduced: number
  // Where the minimum came from, as MinimumSource says, with a tie going to the most fundamental.
  readonly source: MinimumSource
  // The manifest checked, whose permissions and requires the minimum was worked out from.
  readonly manifest: string
  // When a permission the module needs set the minimum, which one.
  readonly permission?: string
  // Guard the call and choose a fallback, or require the newer revision.
  readonly fixes: readonly ['guard', 'raise-minimum']
  // When a // @ts-ignore or // @ts-expect-error above the call hides TypeScript's error, which
  // directive it is. The call still fails on an older host, so it's the same problem, and a fix
  // that guards the call should take out a @ts-expect-error, which would then be unused.
  readonly suppressedBy?: 'ts-ignore' | 'ts-expect-error'
  // When a non-null assertion (!) or a cast on the call is why TypeScript gave no error of its
  // own. A fix that guards the call takes the assertion out too.
  readonly asserted?: 'non-null' | 'cast'
}

// The same for a block, a prop, a choice or an icon. The place is the tag, the prop or the value
// TypeScript's own error would be at, and the other fields are as a call's are.
export interface DrawingDiagnostic
  extends Omit<CallDiagnostic, 'line' | 'column' | 'operation' | 'call' | 'fixes'> {
  // null for a panel's icon, as the manifest isn't about a line.
  readonly line: number | null
  readonly column: number | null
  readonly capability: 'ui'
  // Only a call has these, so which of the two it is can be told by them.
  readonly operation?: never
  readonly call?: never
  // What it is, by its path in the catalogue, such as Ribbon, Card.motto, Badge.tone.festive or
  // icons.kite, and the same in parts. An icon's block and prop are the ones it was given to, when
  // the types say. It's all left out when they can only say that something at this place came
  // later, which is still certain.
  readonly item?: string
  readonly block?: string
  readonly prop?: string
  readonly choice?: string
  readonly icon?: string
  // Set for a choice or an icon that isn't given to anything drawn here, such as one in a typed
  // table or one a function returns. ifSupported has nothing to be spread into at this place.
  readonly held?: true
  // The panel whose icon it is, by its id, for one the manifest gives.
  readonly panel?: string
  // Ask with ifSupported or test the block, or require the newer revision, which is all there is to
  // do for a panel's icon apart from picking another.
  readonly fixes: readonly ['guard', 'raise-minimum'] | readonly ['raise-minimum']
}

// Any other diagnostic, as TypeScript gave it.
export interface TypeScriptDiagnostic {
  readonly code: `TS${number}`
  readonly category: 'error' | 'warning' | 'suggestion' | 'message'
  // null for a diagnostic that isn't about one place, such as a setting. Line and column count
  // from 1, the column in UTF-16 code units, as TypeScript gives them.
  readonly file: string | null
  readonly line: number | null
  readonly column: number | null
  readonly message: string
  // For a name the SDK's client hasn't got, what bifrost-module inspect takes to say more: why a
  // module can't do that, or what the object it was asked of does have.
  readonly reference?: string
}

// A requires entry this SDK can't meet, as the module couldn't have typed calls for it: a
// capability the catalogue doesn't know, with supported null, or a revision above the newest it
// supports. An error, as a host that meets it has calls this SDK can't describe.
export interface RequirementDiagnostic {
  readonly code: 'BF-CAP-002'
  readonly category: 'error'
  // The manifest, from the module's folder. It isn't about a line.
  readonly file: string
  readonly line: null
  readonly column: null
  readonly message: string
  // The capability as the manifest names it, the revision it asks for and the newest this SDK
  // supports.
  readonly capability: string
  readonly requested: number
  readonly supported: number | null
}

// Project settings that stop the capability check working, which is an error, as a result
// without capability diagnostics would otherwise read as a module that has none.
export interface ConfigurationDiagnostic {
  readonly code: 'BF-CAP-003'
  // The tsconfig of the project that checks the entry, which can be one the module's tsconfig
  // references, from the module's folder, and the setting it needs on. It isn't about a line, as
  // the setting can come through extends.
  readonly file: string
  readonly line: null
  readonly column: null
  readonly setting: 'strictNullChecks'
}

// A module file the type check doesn't look at, so a capability call in it isn't checked: one
// that turns checking off with // @ts-nocheck, JavaScript while checkJs is off, or a file a
// project the module's own one references holds, which TypeScript leaves to that project. A
// result with one isn't a clean one, but it's for the caller to say whether that stops a build,
// as a module can keep JavaScript it doesn't want checked.
export interface UncheckedDiagnostic {
  readonly code: 'BF-CAP-004'
  // From the module's folder, with / between folders.
  readonly file: string
  readonly line: null
  readonly column: null
  readonly reason: 'ts-nocheck' | 'checkJs' | 'references'
  // For references, the tsconfig of the project that holds the file, from the module's folder.
  readonly project?: string
  // The tsconfig of the project the check uses, from the module's folder, which is where checkJs
  // goes, and which checks a file once no referenced project holds it.
  readonly tsconfig: string
}

// Declarations for APIs a module may not have, which a dependency, a file of the module's own,
// or the module's own lib or types setting brought into its program. A warning, as a package's
// types alone don't prove an API is missing: the module may never use them. A module whose
// tsconfig doesn't extend the module config at all, as one made before it, is told to extend it,
// with the extends to add and the settings of its own that would still override it.
export interface ExtraDeclarationsDiagnostic {
  readonly code: 'BF-CAP-005'
  readonly category: 'warning'
  // From the module's folder: the file whose /// <reference lib> or <reference types> brought
  // them in, with its line, the file declaring them when nothing referenced them, or the
  // tsconfig, with no line, for the module's own settings.
  readonly file: string
  readonly line: number | null
  readonly column: null
  readonly message: string
  // The package that brought them in, or the module's own file, from its folder.
  readonly dependency?: string
  // The module's own setting that brought them in, or extends when it's the module config that's
  // missing.
  readonly setting?: 'lib' | 'types' | 'extends'
  // For extends, the config to extend and the module's own settings that would override it.
  readonly extends?: string
  readonly remove?: readonly ('target' | 'lib' | 'types')[]
  // The APIs they declare, as JavaScript names them, such as Math.sumPrecise or fetch, for all
  // but extends, whose list would be every name in TypeScript's default lib.
  readonly names?: readonly string[]
}

// A use of an API the module runtime lacks: one from module-runtime.ts's table, which the minimum
// macOS doesn't have yet or a module never has, or any other global that only the types for a web
// page or a package with no code of its own say is there. Either TypeScript refused it, and this
// replaces its advice to widen lib or add Node's types, or it only took it because of extra
// declarations, in which case the declaration it reached and what brought that in come with it.
export interface UnavailableDiagnostic {
  readonly code: 'BF-CAP-006'
  readonly category: 'error'
  readonly file: string
  readonly line: number
  readonly column: number
  readonly message: string
  readonly api: string
  // The first macOS that has it, for an API the minimum doesn't have yet.
  readonly macOS?: string
  readonly declaration?: {
    readonly file: string
    readonly line: number
    // The package that brought it in, or the module's own file or setting.
    readonly dependency?: string
    readonly setting?: 'lib' | 'types' | 'extends'
  }
  // When a // @ts-ignore or // @ts-expect-error above the use hides TypeScript's error, which
  // directive it is. The API is still missing on the macOS it names.
  readonly suppressedBy?: 'ts-ignore' | 'ts-expect-error'
  // TypeScript's code for the error at this place, such as TS2304, when this took its place.
  readonly typescript?: string
}

// A permission the module needs, as its code certainly uses a call, a hook or a block that does,
// and that its manifest doesn't ask for, optional or not. Only a warning: Bifrost refuses the call
// or draws the block off, and whether to ask the user for more is the author's to decide.
export interface PermissionDiagnostic {
  readonly code: 'BF-CAP-007'
  readonly category: 'warning'
  // Where the module's code names what it uses.
  readonly file: string
  readonly line: number
  readonly column: number
  readonly message: string
  readonly permission: string
  // The capability the permission is of.
  readonly capability: string
  // The operation's wire name and the call as a module makes it, for a call or a hook.
  readonly operation?: string
  readonly call?: string
  // The hook that makes the call, when it isn't the module itself.
  readonly hook?: string
  // The block that needs the permission, with the prop that brings the need, if one does.
  readonly block?: string
  readonly prop?: string
  readonly manifest: string
}

// A use of a global that would be BF-CAP-006, but for an import of a package for nothing but what
// it does, as a polyfill's is. Whether one of those sets it can't be seen, so it's only a warning.
export interface ConditionalDiagnostic {
  readonly code: 'BF-CAP-009'
  readonly category: 'warning'
  readonly file: string
  readonly line: number
  readonly column: number
  readonly message: string
  readonly api: string
  // Each import that could be setting it, as the module writes it. The message names the first.
  readonly imports: readonly string[]
}

// A lower-case JSX tag in the module's own code, such as <div>. React's types take it, as it's an
// element of a web page to them, but Bifrost only draws the SDK's blocks and refuses it.
export interface TagDiagnostic {
  readonly code: 'BF-CAP-008'
  readonly category: 'error'
  readonly file: string
  readonly line: number
  readonly column: number
  readonly message: string
  readonly tag: string
}

export type ModuleDiagnostic =
  | CapabilityDiagnostic
  | RequirementDiagnostic
  | ConfigurationDiagnostic
  | UncheckedDiagnostic
  | ExtraDeclarationsDiagnostic
  | UnavailableDiagnostic
  | PermissionDiagnostic
  | TagDiagnostic
  | ConditionalDiagnostic
  | TypeScriptDiagnostic

export interface Diagnostics extends Provenance {
  readonly diagnostics: readonly ModuleDiagnostic[]
  // What the check read, when it was asked for.
  readonly fingerprint?: Fingerprint
  // Where the check read from, when it was asked for: every file its program held, every tsconfig
  // its settings came from and the manifest, each by its full path, whatever the diagnostics say.
  readonly files?: readonly string[]
  // The local imports in the module's own files that resolved to nothing, when files was asked
  // for, each as the full path it names, which can be without an extension.
  readonly missing?: readonly string[]
  // What files holds, the manifest apart, as two lists, when files was asked for: the files the
  // program held as its sources, and the tsconfigs its settings came from, the project's own, what
  // it extends at any depth and each project it references, each by its full path. A file read as
  // both, such as a JSON module the code imports that's also named in an extends, is in both.
  readonly sourceFiles?: readonly string[]
  readonly configFiles?: readonly string[]
  // What of the SDK's the module's code uses, as far as the check could follow it, when it was
  // asked for and the compiler was given the access to go by.
  readonly uses?: Uses
}

export interface ModuleCompilerOptions {
  readonly catalogue: Catalogue
  readonly sdk: SdkBinding
  // Which permission each thing in the SDK needs, for a caller that wants BF-CAP-007. Eir leaves it
  // out, as none of its changes is to a permission.
  readonly access?: SdkAccess
}

interface Inputs {
  readonly files: ProjectFiles
  // The manifest's name from the module's folder and its full path, the manifest as the build's
  // check took it, and the SHA-256 of the bytes it was read from.
  readonly name: string
  readonly manifestPath: string
  readonly manifest: Manifest
  readonly manifestSha256: string
}

type Adapter = typeof import('./adapter.ts')

// The module config every module's tsconfig extends, which the framework ships beside lib/, so
// this is the same file from src/build/compiler and from the built lib/build/compiler.
const moduleConfig = fileURLToPath(new URL('../../../tsconfig.module.json', import.meta.url))

// The module config's settings, read when a check needs them, so a framework installed without
// them gets a reason rather than a check against the wrong runtime.
interface ModuleSettings {
  readonly target: string
  readonly lib: readonly string[]
  readonly types: readonly string[]
}

function moduleSettings(): ModuleSettings {
  let options: Record<string, unknown> | undefined
  try {
    options = JSON.parse(readFileSync(moduleConfig, 'utf8')).compilerOptions
  } catch {
    options = undefined
  }
  const strings = (value: unknown): value is string[] =>
    Array.isArray(value) && value.every(each => typeof each === 'string')
  const { target, lib, types } = options ?? {}
  if (typeof target !== 'string' || !strings(lib) || !strings(types)) {
    throw new ModuleCompilerError(
      `The framework's module config at ${moduleConfig} has no lib list. Reinstall the framework.`,
      { toolchain: true },
    )
  }
  return { target, lib, types }
}

const laterBuiltIns = new Map(floorLimited.map(({ name, macOS }) => [name, macOS]))
const neverAvailable = new Set(hostExcluded)

// The adapter, loaded once the TypeScript it imports has been checked, so a missing or wrong
// compiler gets a reason rather than a failed import. It waits for one turn of the event loop
// first: the compiler's work is synchronous, and a closed compiler's process is only reaped when
// the loop turns, so a caller awaiting check after check would otherwise collect exited ones.
async function adapter(): Promise<Adapter & { readonly typescript: string }> {
  await new Promise(resolve => setImmediate(resolve))
  const typescript = checkTypeScript(dirname(fileURLToPath(import.meta.url)))
  return { ...(await import('./adapter.ts')), typescript }
}

export class ModuleCompiler {
  readonly #catalogue: Catalogue
  readonly #sdk: SdkBinding
  readonly #access: Access | undefined
  #session: CompilerSession | undefined
  #files: ProjectFiles | undefined

  constructor(options: ModuleCompilerOptions) {
    this.#catalogue = options.catalogue
    this.#sdk = options.sdk
    const { catalogue, access } = options
    this.#access = access === undefined ? undefined : new Access(catalogue, access)
  }

  async check(module: ModuleInput, options: CheckOptions = {}): Promise<Diagnostics> {
    this.close()
    const { CompilerSession, typescript } = await adapter()
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      let uses: Uses | undefined
      const checked = this.#analyse(CompilerSession, inputs, inputs.manifest, session => {
        session.baseline(this.#declarations(inputs.manifest).text)
        const later = this.#later(inputs.manifest)
        if (options.uses !== true) {
          return session.diagnostics(this.#access?.missingFrom(inputs.manifest), later)
        }
        const found = session.diagnostics(this.#access?.everything(), later)
        uses = this.#access?.usesOf(found.uses)
        return found
      })
      const used = uses === undefined ? {} : { uses }
      if (options.fingerprint !== true && options.files !== true) return { ...checked, ...used }
      // The fingerprint first, as the tsconfigs it opens for their texts give the files' config
      // list too, so the two don't open them twice.
      const fingerprint =
        options.fingerprint === true ? { fingerprint: this.#fingerprint(inputs, typescript) } : {}
      const files = options.files === true ? this.#read(inputs) : {}
      return { ...checked, ...used, ...files, ...fingerprint }
    })
  }

  // The module with the changes, previewed, and with fingerprint, what the preview read, which
  // for other settings takes in every config they bring in that the module's own check never read,
  // so a plan that rests on the preview can be told apart from one made before such a config
  // changed. With files, where the preview read from, as a check gives it, so a caller can judge
  // the preview's diagnostics by what the preview itself read, a parent config the new settings
  // extend among it. A preview of other requires changes only the client file's text, held in
  // memory, but its program reads the disk again, so its sources, the imports it didn't find and
  // its fingerprint are its own program's, which can hold a file that's appeared or changed since
  // the check, and nothing of them is gathered unless it's asked for.
  async simulate(
    module: ModuleInput,
    changes: ProposedChanges,
    options: Pick<CheckOptions, 'fingerprint' | 'files'> = {},
  ): Promise<Diagnostics> {
    const { CompilerSession, typescript } = await adapter()
    const fingerprint = options.fingerprint === true ? typescript : undefined
    const files = options.files === true
    const { tsconfig } = changes
    if (tsconfig !== undefined) {
      const reconfigured = { ...changes, tsconfig }
      return this.#reconfigured(CompilerSession, module, reconfigured, fingerprint, files)
    }
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      const proposed = proposedManifest(inputs.manifest, changes.requires)
      const preview: { derived?: Derived } = {}
      const wanted = {
        files,
        inputs: fingerprint !== undefined,
        uses: this.#access?.missingFrom(proposed),
        later: this.#later(proposed),
      }
      const previewed = this.#analyse(CompilerSession, inputs, proposed, (session, fresh) => {
        if (fresh) session.baseline(this.#declarations(inputs.manifest).text)
        preview.derived = session.derive(this.#declarations(proposed).text, wanted)
        return preview.derived
      })
      const { derived } = preview
      if (derived === undefined) throw new Error(unkept)
      const read = files ? this.#read(inputs, derived) : {}
      if (fingerprint === undefined) return { ...previewed, ...read }
      return { ...previewed, ...read, fingerprint: this.#fingerprint(inputs, fingerprint, derived) }
    })
  }

  // Where each member is in a JSON or JSONC text, such as the module's manifest or tsconfig, as
  // the compiler's own parser reads it, or nothing when it isn't an object, for a caller that
  // changes one setting and leaves every other byte as it was. It uses the compiler a check left
  // open, or one of its own for the moment.
  async layout(text: string): Promise<JsonObjectLayout | undefined> {
    const { CompilerSession } = await adapter()
    const kept = this.#session
    if (kept !== undefined) return this.#guarded(() => kept.layout(text))
    const session = CompilerSession.open(process.cwd())
    try {
      return session.layout(text)
    } finally {
      session.close()
    }
  }

  // A preview with other settings: a fresh compiler that reads the tsconfig given in place of the
  // file on disk, with the manifest the change proposes, closed again afterwards, as nothing
  // derived from settings that aren't saved can be kept. Given the TypeScript's version, it adds a
  // fingerprint of what the preview read, the configs the new settings extend among it.
  #reconfigured(
    open: Adapter['CompilerSession'],
    module: ModuleInput,
    changes: ProposedChanges & {
      readonly tsconfig: { readonly file: string; readonly text: string }
    },
    typescript?: string,
    files = false,
  ): Diagnostics {
    this.close()
    try {
      return this.#guarded(() => {
        const inputs = this.#inputs(module)
        const path = resolve(inputs.files.root, changes.tsconfig.file)
        if (!existsSync(path)) {
          throw new ModuleCompilerError(
            `There's no ${changes.tsconfig.file} in ${inputs.files.root}.`,
          )
        }
        const overlay: Overlay = { file: realpathSync(path), text: changes.tsconfig.text }
        const proposed = proposedManifest(inputs.manifest, changes.requires)
        const declarations = this.#declarations(proposed).text
        const previewed = this.#analyse(
          open,
          inputs,
          proposed,
          session => {
            session.baseline(declarations)
            return session.diagnostics(this.#access?.missingFrom(proposed), this.#later(proposed))
          },
          overlay,
        )
        const fingerprint =
          typescript === undefined ? {} : { fingerprint: this.#fingerprint(inputs, typescript) }
        const read = files ? this.#read(inputs) : {}
        return { ...previewed, ...read, ...fingerprint }
      })
    } finally {
      this.close()
    }
  }

  // Releases the compiler and the baseline it holds, which is safe to call at any time.
  close(): void {
    const session = this.#session
    this.#session = undefined
    this.#files = undefined
    session?.close()
  }

  [Symbol.dispose](): void {
    this.close()
  }

  // Where the session's last check or preview read from, as files gives it, with the program's
  // sources and its tsconfigs apart beside it: the baseline's, or a derived program's when it's
  // given one, which has the baseline's tsconfigs.
  #read(
    inputs: Inputs,
    derived?: Derived,
  ): Pick<Diagnostics, 'files' | 'missing' | 'sourceFiles' | 'configFiles'> {
    const session = this.#session
    if (session === undefined) throw new Error('Module compiler internal error: no session.')
    const own =
      derived === undefined
        ? { sourceFiles: session.sourceFiles(), missing: session.missing() }
        : derived
    if (own.sourceFiles === undefined || own.missing === undefined) throw new Error(unkept)
    const sourceFiles = [...own.sourceFiles]
    const configFiles = session.configFiles()
    return {
      files: [...new Set([...sourceFiles, ...configFiles]), inputs.manifestPath],
      missing: [...own.missing],
      sourceFiles,
      configFiles,
    }
  }

  // What the session's last check or preview read, the manifest's bytes among it, as a fingerprint:
  // the baseline's, or a derived program's when it's given one.
  #fingerprint(inputs: Inputs, typescript: string, derived?: Derived): Fingerprint {
    const session = this.#session
    if (session === undefined) throw new Error('Module compiler internal error: no session.')
    const own = derived === undefined ? session.inputs() : derived.inputs
    if (own === undefined) throw new Error(unkept)
    const read = [...own, { name: inputs.name, sha256: inputs.manifestSha256 }]
    return fingerprintOf(read, typescript)
  }

  // Runs one call, releasing everything if it fails, so a failed call can't leave a half-made
  // baseline for the next one, and throws what made it fail.
  #guarded<T>(work: () => T): T {
    try {
      return work()
    } catch (error) {
      // A compiler that died can fail to close too, which mustn't take the place of the reason
      // the call failed.
      try {
        this.close()
      } catch {}
      throw error
    }
  }

  // The shared path: the floor of the manifest checked, saved or proposed, the requires entries
  // the catalogue can't meet, the declarations for the floor, a session for the project, the type
  // check, and the mapping of what it found. The session is reused only for the same files and
  // only while the project on disk is unchanged.
  #analyse(
    open: Adapter['CompilerSession'],
    inputs: Inputs,
    manifest: Manifest,
    run: (session: CompilerSession, fresh: boolean) => Found,
    overlay?: Overlay,
  ): Diagnostics {
    const floor = floorOf(manifest, this.#catalogue)
    const provenance = provenanceOf(manifest, floor)
    const declarations = this.#declarations(manifest)
    const unmet = [
      ...unmetIn(manifest, this.#catalogue, inputs.name),
      ...laterPanelIcons(manifest, this.#catalogue, inputs.name),
    ]
    const kept = this.#session
    const sameFiles = JSON.stringify(this.#files) === JSON.stringify(inputs.files)
    const reuse =
      overlay === undefined &&
      kept !== undefined &&
      sameFiles &&
      kept.isCurrent(inputs.files, this.#sdk)
    let session = kept
    if (!reuse || session === undefined) {
      this.close()
      session = open.open(inputs.files.root, overlay)
      this.#session = session
      this.#files = inputs.files
      session.load(inputs.files, this.#sdk, moduleSettings().lib)
    }
    const found = run(session, !reuse)
    const tsconfig = fromRoot(inputs.files.root, session.tsconfig)
    const unchecked = found.unchecked.map(
      (each): UncheckedDiagnostic => ({
        code: 'BF-CAP-004',
        file: fromRoot(inputs.files.root, each.file),
        line: null,
        column: null,
        reason: each.reason,
        ...(each.project === undefined
          ? {}
          : { project: fromRoot(inputs.files.root, each.project) }),
        tsconfig,
      }),
    )
    const root = inputs.files.root
    const extras = found.extras.map(extra => extraDeclarations(root, extra, this.#sdk))
    const diagnostics = [
      ...unchecked,
      ...extras,
      ...found.diagnostics.flatMap(each => {
        const mapped = this.#diagnostic(each, inputs, floor, declarations)
        return mapped === undefined ? [] : [mapped]
      }),
      ...(this.#access?.warnings(
        found.uses.map(use => ({ ...use, file: fromRoot(root, use.file) })),
        manifest,
        inputs.name,
      ) ?? []),
    ]
    if (session.nullChecks) {
      return { ...provenance, diagnostics: [...unmet, ...diagnostics] }
    }
    const setting: ConfigurationDiagnostic = {
      code: 'BF-CAP-003',
      file: tsconfig,
      line: null,
      column: null,
      setting: 'strictNullChecks',
    }
    return { ...provenance, diagnostics: [...unmet, setting, ...diagnostics] }
  }

  #declarations(manifest: Manifest): ClientDeclarations {
    const minimums = revisionsOf(floorOf(manifest, this.#catalogue))
    return clientDeclarations(this.#catalogue, this.#sdk, minimums)
  }

  // What of ui came after the revision the manifest guarantees, for the check to tell a use of it
  // from a mistake, or nothing when the module can count on all there is, as every module can until
  // a block, a prop, a choice or an icon comes after the framework baseline.
  #later(manifest: Manifest): LaterUI | undefined {
    const minimums = revisionsOf(floorOf(manifest, this.#catalogue))
    const items = laterThan(minimums.ui, this.#catalogue)
    if (items.size === 0) return undefined
    const at = (ui: number) =>
      clientDeclarations(this.#catalogue, this.#sdk, { ...minimums, ui }).text
    return { items, at }
  }

  #inputs(module: ModuleInput): Inputs {
    const folder = resolve(module.root)
    if (!existsSync(folder)) throw new ModuleCompilerError(`There's no module folder at ${folder}.`)
    const root = realpathSync(folder)
    const manifest = module.manifest ?? buildDefaults.manifest
    const file = (name: string) => {
      const path = resolve(root, name)
      if (!existsSync(path)) throw new ModuleCompilerError(`There's no ${name} in ${root}.`)
      return realpathSync(path)
    }
    const manifestPath = file(manifest)
    // The build's own reader, so the compiler takes and refuses exactly the bytes a build would.
    const bytes = readFileSync(manifestPath)
    const checked = parseManifest(bytes)
    return {
      files: {
        root,
        tsconfig: file(module.tsconfig ?? buildDefaults.tsconfig),
        entry: file(module.entry ?? buildDefaults.entry),
      },
      name: relative(root, manifestPath).split(sep).join('/'),
      manifestPath,
      manifest: checked,
      manifestSha256: sha256(bytes),
    }
  }

  // A found diagnostic as plain data: BF-CAP-001 when its call reached an optional member of the
  // client the check made, and TypeScript's own otherwise. TypeScript's second error for a call
  // that's BF-CAP-001 goes, as it's about the same call and says nothing more, but beside any
  // other call it stays as TypeScript gave it.
  #diagnostic(
    found: FoundDiagnostic,
    inputs: Inputs,
    floor: Readonly<Record<string, Minimum>>,
    declarations: ClientDeclarations,
  ): ModuleDiagnostic | undefined {
    const file = found.file === undefined ? null : fromRoot(inputs.files.root, found.file)
    if (found.later !== undefined && floor.ui !== undefined && file !== null) {
      const { line = 1, column = 1, suppressedBy, asserted } = found
      return {
        ...drawing(found.later, floor.ui, inputs.name),
        file,
        line,
        column,
        fixes: ['guard', 'raise-minimum'],
        ...(suppressedBy === undefined ? {} : { suppressedBy }),
        ...(asserted === undefined ? {} : { asserted }),
      }
    }
    const key = found.member?.key
    const operation = key === undefined ? undefined : declarations.members.get(key)
    const minimum = operation === undefined ? undefined : floor[operation.capability]
    if (found.member !== undefined && operation !== undefined && minimum !== undefined) {
      if (file !== null && operation.introduced > minimum.revision) {
        if (found.twin === true) return undefined
        return {
          code: 'BF-CAP-001',
          file,
          line: found.member.line,
          column: found.member.column,
          operation: operation.name,
          capability: operation.capability,
          call: callPath(operation),
          minimum: minimum.revision,
          introduced: operation.introduced,
          source: minimum.source,
          ...(minimum.permission === undefined ? {} : { permission: minimum.permission }),
          manifest: inputs.name,
          fixes: ['guard', 'raise-minimum'],
          ...(found.suppressedBy === undefined ? {} : { suppressedBy: found.suppressedBy }),
          ...(found.asserted === undefined ? {} : { asserted: found.asserted }),
        }
      }
    }
    // An assertion the compiler found on its own, with no error of TypeScript's behind it, only
    // counts as the call it asserts, so one on any other optional member says nothing.
    if (found.asserted !== undefined) return undefined
    // A directive doesn't make an API the runtime lacks appear, so that use is still BF-CAP-006,
    // saying which directive hides it. Anything else a directive hides stays hidden, as the
    // directive means it to.
    if (found.suppressedBy !== undefined) {
      if (
        found.api === undefined ||
        file === null ||
        found.line === undefined ||
        found.column === undefined
      )
        return undefined
      const place = { file, line: found.line, column: found.column }
      const hidden = unavailable(place, tabled(found, found.api), inputs.files.root)
      return hidden === undefined ? undefined : { ...hidden, suppressedBy: found.suppressedBy }
    }
    if (found.tag !== undefined) {
      const { tag, line, column } = found
      if (file === null || line === undefined || column === undefined) return undefined
      const message = say('BF-CAP-008', 'tag', { tag })
      return { code: 'BF-CAP-008', category: 'error', file, line, column, message, tag }
    }
    if (found.leak !== undefined) {
      if (file === null || found.line === undefined || found.column === undefined) return undefined
      const place = { file, line: found.line, column: found.column }
      const { api, imports } = found.leak
      const missing = unavailable(place, api, inputs.files.root, found.leak)
      return missing ?? (imports === undefined ? undefined : conditional(place, api, imports))
    }
    if (
      found.api !== undefined &&
      file !== null &&
      found.line !== undefined &&
      found.column !== undefined
    ) {
      const place = { file, line: found.line, column: found.column }
      const replaced = unavailable(place, tabled(found, found.api), inputs.files.root)
      if (replaced !== undefined) return { ...replaced, typescript: `TS${found.code}` }
    }
    return {
      code: `TS${found.code}`,
      category: found.category,
      file,
      line: found.line ?? null,
      column: found.column ?? null,
      message: found.message,
      ...(found.lacks === undefined ? {} : { reference: this.#lookup(found.lacks) }),
    }
  }

  // Where to read about a name the client hasn't got.
  #lookup(lacks: NonNullable<FoundDiagnostic['lacks']>): string {
    const groups = this.#catalogue.operations.map(({ group }) => group)
    const group = groups.find(each => each !== null && clientInterface(each) === lacks.on)
    const object = group == null ? [] : [group]
    if ('member' in lacks) return ['bifrost', ...object, lacks.member].join('.')
    const asked = [...object, lacks.name].join('.')
    const settled = boundaries.find(({ names }) => names.includes(asked))
    return settled?.id ?? ['bifrost', ...object].join('.')
  }
}

function fromRoot(root: string, file: string): string {
  return relative(root, file).split(sep).join('/')
}

function sha256(bytes: Uint8Array | string): string {
  return createHash('sha256').update(bytes).digest('hex')
}

// The SHA-256 a fingerprint's input has in place of a hash when the compiler couldn't vouch for it:
// a tsconfig that changed between the session reading the settings and the fingerprint. No plan
// can rest on a fingerprint with one, and Eir refuses it.
export const changedInput = 'changed'

// A preview whose program's answer, or what it was asked to keep of what that program read, didn't
// come back, which can't happen while simulate asks derive for it.
const unkept = 'Module compiler error: incomplete preview data.'

// The inputs in code point order of their names, and of their hashes for two of one name, as a
// program can hold two copies of a package, and the digest of the lot.
function fingerprintOf(read: readonly Input[], typescript: string): Fingerprint {
  const inputs = [...read].sort(
    (one, other) => byCodePoint(one.name, other.name) || byCodePoint(one.sha256, other.sha256),
  )
  const lines = inputs.map(({ name, sha256: hash }) => `${name}\0${hash}\n`)
  return { digest: sha256(['module inputs 1\n', ...lines].join('')), inputs, typescript }
}

// What a cause is called in a diagnostic: the package's name, the module's own file from its
// folder, or the setting.
function named(
  root: string,
  cause: Cause,
): { dependency: string } | { setting: 'lib' | 'types' | 'extends' } {
  if (cause.kind === 'setting') return { setting: cause.setting }
  return { dependency: cause.kind === 'package' ? cause.name : fromRoot(root, cause.file) }
}

function extraDeclarations(
  root: string,
  extra: Extra,
  sdk: SdkBinding,
): ExtraDeclarationsDiagnostic {
  const { cause } = extra
  const shared = {
    code: 'BF-CAP-005',
    category: 'warning',
    file: fromRoot(root, extra.file),
    line: extra.line,
    column: null,
  } as const
  if (cause.kind === 'setting' && cause.setting === 'extends') {
    return {
      ...shared,
      message: say(shared.code, 'extends', {}),
      setting: 'extends',
      extends: `${sdk.specifier}/tsconfig.module.json`,
      remove: overriding(cause.own, moduleSettings()),
    }
  }
  const by = named(root, cause)
  // A package and a file of the module's own get the same words (user decision, 2026-12-18), as
  // the fields already say which it is.
  const message =
    'setting' in by
      ? say(shared.code, 'setting', { setting: by.setting })
      : say(shared.code, 'dependency', { dependency: by.dependency })
  return { ...shared, message, ...by, names: extra.names }
}

// The settings a tsconfig sets itself that would still override the module config once it
// extended it, in the order a tsconfig usually has them: a target or types that isn't the
// config's, and any lib list that isn't the config's, as TypeScript replaces the whole list.
function overriding(own: OwnSettings, config: ModuleSettings): ('target' | 'lib' | 'types')[] {
  const sameList = (value: unknown, list: readonly string[]) =>
    Array.isArray(value) &&
    value.length === list.length &&
    value.every(
      each =>
        typeof each === 'string' && list.some(other => other.toLowerCase() === each.toLowerCase()),
    )
  const differs = {
    target:
      own.target !== undefined && String(own.target).toLowerCase() !== config.target.toLowerCase(),
    lib: own.lib !== undefined && !sameList(own.lib, config.lib),
    types: own.types !== undefined && !sameList(own.types, config.types),
  }
  return (['target', 'lib', 'types'] as const).filter(key => differs[key])
}

// The API a use is about as the runtime's table would name it: the property's full name, such as
// Atomics.waitAsync, when TypeScript's error was about its object and the table names the property,
// and otherwise the name TypeScript's error was about.
function tabled(found: FoundDiagnostic, api: string): string {
  const property = found.apiProperty
  if (property === undefined) return api
  return laterBuiltIns.has(property) || neverAvailable.has(property) ? property : api
}

// BF-CAP-009 for a use of a global that's only there if one of the imports sets it.
function conditional(
  place: { readonly file: string; readonly line: number; readonly column: number },
  api: string,
  imports: readonly string[],
): ConditionalDiagnostic {
  const [first, ...others] = imports
  const named =
    others.length > 1 ? `${first}, or one of ${others.length} others,` : imports.join(' or ')
  const message = say('BF-CAP-009', 'conditional', { api, imports: named })
  return { code: 'BF-CAP-009', category: 'warning', ...place, message, api, imports }
}

// BF-CAP-006 for a use of an API the table names, or of a global the compiler is certain isn't
// there, and nothing for any other.
function unavailable(
  place: { readonly file: string; readonly line: number; readonly column: number },
  api: string,
  root: string,
  leak?: Leak,
): UnavailableDiagnostic | undefined {
  const macOS = laterBuiltIns.get(api)
  if (macOS === undefined && !neverAvailable.has(api) && leak?.absent !== true) return undefined
  const message =
    macOS === undefined
      ? say('BF-CAP-006', 'never', { api })
      : say('BF-CAP-006', 'later', { api, macOS, minimum: minimumMacOS })
  const declaration =
    leak?.declaration === undefined
      ? undefined
      : {
          file: fromRoot(root, leak.declaration.file),
          line: leak.declaration.line,
          ...named(root, leak.declaration.cause),
        }
  return {
    code: 'BF-CAP-006',
    category: 'error',
    ...place,
    message,
    api,
    ...(macOS === undefined ? {} : { macOS }),
    ...(declaration === undefined ? {} : { declaration }),
  }
}
