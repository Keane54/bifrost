// The module compiler: the one type check every author-facing tool goes through, so a build, a fix
// preview and anything later all see a module the same way. check looks at the module as it is,
// with the client's calls typed by what its manifest's requires guarantees, and simulate looks at
// it with a proposed change to requires, in memory, through exactly the same steps. An unguarded
// call to something the module can't count on comes back as BF-CAP-001, and every other
// diagnostic as TypeScript gave it. Neither writes anything: not the manifest, the project, a
// cache or a build.
//
// What comes back is plain data, usable after the compiler's gone. An instance keeps at most one
// project's baseline between calls, so a preview after a check, or a run of previews, can derive
// from it rather than start the compiler again. check always starts afresh; simulate only
// derives when the project's settings and the files the baseline read are unchanged, starts
// afresh otherwise, and even when it derives it reads the disk again, so a module or a package
// that's changed since the check is the one it answers for. Anything that goes wrong releases it
// all, as does close.
//
// The project checked is the one that includes the entry, which for a solution-style tsconfig is
// one of the projects it references. A capability check rests on TypeScript's own error for an
// unguarded optional call, which only comes with strictNullChecks, so a project that turns it off
// gets BF-CAP-003 saying so, and never a clean result that looks as if the check ran. In the same
// way a module file the check doesn't look at, one with // @ts-nocheck, JavaScript while checkJs is
// off, or a file a referenced project holds, comes back as BF-CAP-004 naming it, and a call a
// // @ts-ignore or // @ts-expect-error hides from TypeScript is still BF-CAP-001, as it still
// fails on an older host.
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

import type { CompilerSession, Found, FoundDiagnostic, ProjectFiles } from './adapter.ts'
import type { Catalogue, SdkBinding } from './catalogue.ts'
import { clientDeclarations } from './declarations.ts'
import type { ClientDeclarations } from './declarations.ts'
import { minimumsFor, ModuleCompilerError, requirementsOf } from './requirements.ts'
import { checkTypeScript } from './toolchain.ts'

export type { Catalogue, CatalogueCapability, CatalogueOperation, SdkBinding } from './catalogue.ts'
export { ModuleCompilerError } from './requirements.ts'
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

// A change to the manifest to try out: the revisions to require, over the ones it has.
export interface ProposedChanges {
  readonly requires: Readonly<Record<string, number>>
}

// An unguarded call to something that came in after the revision the module counts on.
export interface CapabilityDiagnostic {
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
  // The revision the module counts on, and the one that brought the operation in.
  readonly minimum: number
  readonly introduced: number
  // The manifest the minimum comes from.
  readonly manifest: string
  // Guard the call and choose a fallback, or require the newer revision.
  readonly fixes: readonly ['guard', 'raise-minimum']
  // When a // @ts-ignore or // @ts-expect-error above the call hides TypeScript's error, which
  // directive it is. The call still fails on an older host, so it's the same problem, and a fix
  // that guards the call should take out a @ts-expect-error, which would then be unused.
  readonly suppressedBy?: 'ts-ignore' | 'ts-expect-error'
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

export type ModuleDiagnostic =
  CapabilityDiagnostic | ConfigurationDiagnostic | UncheckedDiagnostic | TypeScriptDiagnostic

export interface Diagnostics {
  // The revision of each capability the check counted on.
  readonly minimums: Readonly<Record<string, number>>
  readonly diagnostics: readonly ModuleDiagnostic[]
}

export interface ModuleCompilerOptions {
  readonly catalogue: Catalogue
  readonly sdk: SdkBinding
}

interface Inputs {
  readonly files: ProjectFiles
  readonly manifest: string
  readonly requires: Readonly<Record<string, number>>
}

type Adapter = typeof import('./adapter.ts')

// The adapter, loaded once the TypeScript it imports has been checked, so a missing or wrong
// compiler gets a reason rather than a failed import. It waits for one turn of the event loop
// first: the compiler's work is synchronous, and a closed compiler's process is only reaped when
// the loop turns, so a caller awaiting check after check would otherwise collect exited ones.
async function adapter(): Promise<Adapter> {
  await new Promise(resolve => setImmediate(resolve))
  checkTypeScript(dirname(fileURLToPath(import.meta.url)))
  return import('./adapter.ts')
}

export class ModuleCompiler {
  readonly #catalogue: Catalogue
  readonly #sdk: SdkBinding
  #session: CompilerSession | undefined
  #files: ProjectFiles | undefined

  constructor(options: ModuleCompilerOptions) {
    this.#catalogue = options.catalogue
    this.#sdk = options.sdk
  }

  async check(module: ModuleInput): Promise<Diagnostics> {
    this.close()
    const { CompilerSession } = await adapter()
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      return this.#analyse(CompilerSession, inputs, inputs.requires, session => {
        session.baseline(this.#declarations(inputs.requires).text)
        return session.diagnostics()
      })
    })
  }

  async simulate(module: ModuleInput, changes: ProposedChanges): Promise<Diagnostics> {
    const { CompilerSession } = await adapter()
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      const change = requirementsOf(changes, 'Proposed change', this.#catalogue)
      const requires = { ...inputs.requires, ...change }
      return this.#analyse(CompilerSession, inputs, requires, (session, fresh) => {
        if (fresh) session.baseline(this.#declarations(inputs.requires).text)
        return session.derive(this.#declarations(requires).text)
      })
    })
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

  // Runs one call, releasing everything if it fails, so a failed call can't leave a half-made
  // baseline for the next one.
  #guarded<T>(work: () => T): T {
    try {
      return work()
    } catch (error) {
      this.close()
      throw error
    }
  }

  // The shared path: the declarations for the requirements, a session for the project, the type
  // check, and the mapping of what it found. The session is reused only for the same files and
  // only while the project on disk is unchanged.
  #analyse(
    open: Adapter['CompilerSession'],
    inputs: Inputs,
    requires: Readonly<Record<string, number>>,
    run: (session: CompilerSession, fresh: boolean) => Found,
  ): Diagnostics {
    const minimums = minimumsFor(requires, this.#catalogue)
    const declarations = this.#declarations(requires)
    const kept = this.#session
    const sameFiles = JSON.stringify(this.#files) === JSON.stringify(inputs.files)
    const reuse = kept !== undefined && sameFiles && kept.isCurrent(inputs.files, this.#sdk)
    let session = kept
    if (!reuse || session === undefined) {
      this.close()
      session = open.open(inputs.files.root)
      this.#session = session
      this.#files = inputs.files
      session.load(inputs.files, this.#sdk)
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
    const diagnostics = [
      ...unchecked,
      ...found.diagnostics.flatMap(each => {
        const mapped = this.#diagnostic(each, inputs, minimums, declarations)
        return mapped === undefined ? [] : [mapped]
      }),
    ]
    if (session.nullChecks) return { minimums, diagnostics }
    const setting: ConfigurationDiagnostic = {
      code: 'BF-CAP-003',
      file: tsconfig,
      line: null,
      column: null,
      setting: 'strictNullChecks',
    }
    return { minimums, diagnostics: [setting, ...diagnostics] }
  }

  #declarations(requires: Readonly<Record<string, number>>): ClientDeclarations {
    return clientDeclarations(this.#catalogue, this.#sdk, minimumsFor(requires, this.#catalogue))
  }

  #inputs(module: ModuleInput): Inputs {
    const folder = resolve(module.root)
    if (!existsSync(folder)) throw new ModuleCompilerError(`There's no module folder at ${folder}.`)
    const root = realpathSync(folder)
    const manifest = module.manifest ?? 'bifrost-module.json'
    const file = (name: string) => {
      const path = resolve(root, name)
      if (!existsSync(path)) throw new ModuleCompilerError(`There's no ${name} in ${root}.`)
      return realpathSync(path)
    }
    const manifestPath = file(manifest)
    let json: unknown
    try {
      json = JSON.parse(readFileSync(manifestPath, 'utf8'))
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error)
      throw new ModuleCompilerError(`${manifest} isn't valid JSON: ${reason}`)
    }
    const name = relative(root, manifestPath).split(sep).join('/')
    return {
      files: {
        root,
        tsconfig: file(module.tsconfig ?? 'tsconfig.json'),
        entry: file(module.entry ?? 'src/module.tsx'),
      },
      manifest: name,
      requires: requirementsOf(json, name, this.#catalogue),
    }
  }

  // A found diagnostic as plain data: BF-CAP-001 when its call reached an optional member of the
  // client the check made, and TypeScript's own otherwise. TypeScript's second error for a call
  // that's BF-CAP-001 goes, as it's about the same call and says nothing more, but beside any
  // other call it stays as TypeScript gave it.
  #diagnostic(
    found: FoundDiagnostic,
    inputs: Inputs,
    minimums: Readonly<Record<string, number>>,
    declarations: ClientDeclarations,
  ): ModuleDiagnostic | undefined {
    const file = found.file === undefined ? null : fromRoot(inputs.files.root, found.file)
    const key = found.member?.key
    const operation = key === undefined ? undefined : declarations.members.get(key)
    const minimum = operation === undefined ? undefined : minimums[operation.capability]
    if (found.member !== undefined && operation !== undefined && minimum !== undefined) {
      if (file !== null && operation.introduced > minimum) {
        if (found.twin === true) return undefined
        return {
          code: 'BF-CAP-001',
          file,
          line: found.member.line,
          column: found.member.column,
          operation: operation.name,
          capability: operation.capability,
          minimum,
          introduced: operation.introduced,
          manifest: inputs.manifest,
          fixes: ['guard', 'raise-minimum'],
          ...(found.suppressedBy === undefined ? {} : { suppressedBy: found.suppressedBy }),
        }
      }
    }
    // Anything else a directive hides stays hidden, as the directive means it to.
    if (found.suppressedBy !== undefined) return undefined
    return {
      code: `TS${found.code}`,
      category: found.category,
      file,
      line: found.line ?? null,
      column: found.column ?? null,
      message: found.message,
    }
  }
}

function fromRoot(root: string, file: string): string {
  return relative(root, file).split(sep).join('/')
}
