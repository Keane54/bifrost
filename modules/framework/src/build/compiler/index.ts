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
// derives when the project on disk is still the one the baseline describes, and starts afresh
// otherwise. Anything that goes wrong releases it all, as does close.
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { relative, resolve, sep } from 'node:path'

import { CompilerSession } from './adapter.ts'
import type { FoundDiagnostic, ProjectFiles } from './adapter.ts'
import type { Catalogue, SdkBinding } from './catalogue.ts'
import { clientDeclarations } from './declarations.ts'
import type { ClientDeclarations } from './declarations.ts'
import { minimumsFor, ModuleCompilerError, requirementsOf } from './requirements.ts'

export type { Catalogue, CatalogueCapability, CatalogueOperation, SdkBinding } from './catalogue.ts'
export { ModuleCompilerError } from './requirements.ts'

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
  // name.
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
}

// Any other diagnostic, as TypeScript gave it.
export interface TypeScriptDiagnostic {
  readonly code: `TS${number}`
  readonly category: 'error' | 'warning' | 'suggestion' | 'message'
  // null for a diagnostic that isn't about one place, such as a setting.
  readonly file: string | null
  readonly line: number | null
  readonly column: number | null
  readonly message: string
}

export type ModuleDiagnostic = CapabilityDiagnostic | TypeScriptDiagnostic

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
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      return this.#analyse(inputs, inputs.requires, session => {
        session.baseline(this.#declarations(inputs.requires).text)
        return session.diagnostics()
      })
    })
  }

  async simulate(module: ModuleInput, changes: ProposedChanges): Promise<Diagnostics> {
    return this.#guarded(() => {
      const inputs = this.#inputs(module)
      const proposed = { requires: { ...inputs.requires, ...changes.requires } }
      const requires = requirementsOf(proposed, inputs.manifest, this.#catalogue)
      return this.#analyse(inputs, requires, (session, fresh) => {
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
    inputs: Inputs,
    requires: Readonly<Record<string, number>>,
    run: (session: CompilerSession, fresh: boolean) => FoundDiagnostic[],
  ): Diagnostics {
    const minimums = minimumsFor(requires, this.#catalogue)
    const declarations = this.#declarations(requires)
    const kept = this.#session
    const sameFiles = JSON.stringify(this.#files) === JSON.stringify(inputs.files)
    const reuse = kept !== undefined && sameFiles && kept.isCurrent(inputs.files, this.#sdk)
    let session = kept
    if (!reuse || session === undefined) {
      this.close()
      session = CompilerSession.open(inputs.files.root)
      this.#session = session
      this.#files = inputs.files
      session.load(inputs.files, this.#sdk)
    }
    const found = run(session, !reuse)
    return {
      minimums,
      diagnostics: found.map(each => this.#diagnostic(each, inputs, minimums, declarations)),
    }
  }

  #declarations(requires: Readonly<Record<string, number>>): ClientDeclarations {
    return clientDeclarations(this.#catalogue, this.#sdk, minimumsFor(requires, this.#catalogue))
  }

  #inputs(module: ModuleInput): Inputs {
    const folder = resolve(module.root)
    if (!existsSync(folder)) throw new ModuleCompilerError(`There's no module folder at ${folder}.`)
    const root = realpathSync(folder)
    const manifest = module.manifest ?? 'bifrost-module.json'
    const file = (name: string, what: string) => {
      const path = resolve(root, name)
      if (!existsSync(path)) throw new ModuleCompilerError(`There's no ${name} for the ${what}.`)
      return realpathSync(path)
    }
    const manifestPath = file(manifest, 'manifest')
    let json: unknown
    try {
      json = JSON.parse(readFileSync(manifestPath, 'utf8'))
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error)
      throw new ModuleCompilerError(`${manifest} isn't readable JSON: ${reason}`)
    }
    const name = relative(root, manifestPath).split(sep).join('/')
    return {
      files: {
        root,
        tsconfig: file(module.tsconfig ?? 'tsconfig.json', "project's settings"),
        entry: file(module.entry ?? 'src/module.tsx', "module's code"),
      },
      manifest: name,
      requires: requirementsOf(json, name, this.#catalogue),
    }
  }

  // A found diagnostic as plain data: BF-CAP-001 when its call reached an optional member of the
  // client the check made, and TypeScript's own otherwise.
  #diagnostic(
    found: FoundDiagnostic,
    inputs: Inputs,
    minimums: Readonly<Record<string, number>>,
    declarations: ClientDeclarations,
  ): ModuleDiagnostic {
    const file = found.file === undefined ? null : fromRoot(inputs.files.root, found.file)
    const key = found.member?.key
    const operation = key === undefined ? undefined : declarations.members.get(key)
    const minimum = operation === undefined ? undefined : minimums[operation.capability]
    if (found.member !== undefined && operation !== undefined && minimum !== undefined) {
      if (file !== null && operation.introduced > minimum) {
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
        }
      }
    }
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
