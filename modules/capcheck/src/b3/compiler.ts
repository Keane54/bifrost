// B3's module compiler for later options, as a thin layer over the real one. The real
// ModuleCompiler does all the checking, check and simulate alike, against the catalogue
// compilerCatalogue makes for the module's minimums, so each call with later options is typed to
// take the ones those minimums guarantee and nothing for the rest. This layer only does two
// things the real compiler can't yet: it picks that catalogue for the minimums each call is about,
// the manifest's for a check and the manifest's with the proposed change for a preview, and it
// turns TypeScript's error about a later option into BF-CAP-001 with the option named.
//
// For withOptions, whose gate is never, the option errors are found with the checker and the
// catalogue (classify.ts), as TypeScript's wording names neither the call nor the option. The
// supports and atRevision candidates keep the Unavailable gate they were compared with, and with
// it the match on the Unavailable<...> in TypeScript's message, which is only fit for the record:
// D1 classifies through the checker.
//
// A real compiler would make the call's type from the minimum itself, rather than take a
// catalogue per minimum, so a preview could derive from the check's program as it does for calls.
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { relative, resolve, sep } from 'node:path'

import { clientDeclarations } from '../../../framework/src/build/compiler/declarations.ts'
import type {
  Diagnostics,
  ModuleDiagnostic,
  ModuleInput,
  ProposedChanges,
} from '../../../framework/src/build/compiler/index.ts'
import { ModuleCompiler } from '../../../framework/src/build/compiler/index.ts'
import { minimumsFor } from '../../../framework/src/build/compiler/requirements.ts'
import { checkRequires, ManifestError } from '../../../framework/src/build/manifest.ts'
import type { OptionError } from './classify.ts'
import { optionErrors } from './classify.ts'
import type { Candidate, Model } from './emit.ts'
import { compilerCatalogue, laterInterfaces, model } from './emit.ts'

// An unguarded later option: BF-CAP-001, as for a call, with the option it's about. introduced
// is the revision that brought the option, and the fixes are the same, guard it or require it.
export interface OptionDiagnostic {
  readonly code: 'BF-CAP-001'
  readonly file: string
  readonly line: number
  readonly column: number
  readonly operation: string
  readonly option: string
  readonly capability: string
  readonly minimum: number
  readonly introduced: number
  readonly manifest: string
  readonly fixes: readonly ['guard', 'raise-minimum']
}

export type B3Diagnostic = ModuleDiagnostic | OptionDiagnostic

export interface B3Diagnostics {
  readonly minimums: Readonly<Record<string, number>>
  readonly diagnostics: readonly B3Diagnostic[]
}

// With the Unavailable gate, TypeScript names the type an option was refused for, which for a
// later option is Unavailable<"slack.history", "cursor", 2>, on its own or in an intersection.
const unavailable = /Unavailable<"([^"]+)", "([^"]+)", (\d+)>/

// A diagnostic's place and code, which a TypeScript diagnostic and an option error share.
const placeOf = (file: string, line: number, column: number, code: string) =>
  `${file}\0${line}\0${column}\0${code}`

export class OptionCompiler {
  readonly #model: Model

  constructor(candidate: Candidate) {
    this.#model = model(candidate)
  }

  async check(module: ModuleInput): Promise<B3Diagnostics> {
    const { requires, manifest } = this.#saved(module)
    return this.#run(module, requires, manifest, compiler => compiler.check(module))
  }

  async simulate(module: ModuleInput, changes: ProposedChanges): Promise<B3Diagnostics> {
    const { requires, manifest } = this.#saved(module)
    const asked = changes.requires ?? {}
    const change = Object.keys(asked).length === 0 ? {} : checkRequires(asked)
    return this.#run(module, { ...requires, ...change }, manifest, compiler =>
      compiler.simulate(module, changes),
    )
  }

  async #run(
    module: ModuleInput,
    requires: Readonly<Record<string, number>>,
    manifest: string,
    work: (compiler: ModuleCompiler) => Promise<Diagnostics>,
  ): Promise<B3Diagnostics> {
    const base = compilerCatalogue(this.#model).catalogue
    const { catalogue, sdk } = compilerCatalogue(this.#model, minimumsFor(requires, base))
    const compiler = new ModuleCompiler({ catalogue, sdk })
    try {
      const found = await work(compiler)
      // The declarations the module compiler checked with, for the classifier's own program.
      const declarations = clientDeclarations(catalogue, sdk, minimumsFor(requires, catalogue))
      const options = this.#optionErrors(module, found, declarations.text)
      return {
        minimums: found.minimums,
        diagnostics: found.diagnostics.map(each =>
          this.#option(each, found.minimums, manifest, options),
        ),
      }
    } finally {
      compiler.close()
    }
  }

  // withOptions' option errors, by their place and code, found when the check has TypeScript
  // errors in the module's files to look at.
  #optionErrors(
    module: ModuleInput,
    found: Diagnostics,
    declarations: string,
  ): ReadonlyMap<string, OptionError> {
    if (this.#model.candidate !== 'with-options') return new Map()
    const errors = found.diagnostics.filter(
      each =>
        each.code.startsWith('TS') &&
        each.file !== null &&
        'category' in each &&
        each.category === 'error',
    )
    if (errors.length === 0) return new Map()
    const root = realpathSync(resolve(module.root))
    const { sdk } = compilerCatalogue(this.#model)
    const classified = optionErrors({
      root,
      tsconfig: realpathSync(resolve(root, module.tsconfig ?? 'tsconfig.json')),
      entry: realpathSync(resolve(root, module.entry ?? 'src/module.tsx')),
      specifier: sdk.specifier,
      clientDeclaration: sdk.clientDeclaration,
      declarations,
      calls: laterInterfaces(this.#model),
    })
    return new Map(
      classified.map(each => {
        const file = relative(root, each.file).split(sep).join('/')
        return [placeOf(file, each.line, each.column, `TS${each.code}`), each]
      }),
    )
  }

  // The manifest's requires as the build's check takes them, which the real compiler checks again
  // itself.
  #saved(module: ModuleInput): { requires: Record<string, number>; manifest: string } {
    const root = realpathSync(resolve(module.root))
    const path = resolve(root, module.manifest ?? 'bifrost-module.json')
    if (!existsSync(path)) return { requires: {}, manifest: '' }
    const manifest = relative(root, realpathSync(path)).split(sep).join('/')
    let json: unknown
    try {
      json = JSON.parse(readFileSync(path, 'utf8'))
    } catch {
      return { requires: {}, manifest }
    }
    const saved = (json as { requires?: unknown } | null)?.requires
    if (saved === undefined) return { requires: {}, manifest }
    try {
      return { requires: checkRequires(saved), manifest }
    } catch (error) {
      if (error instanceof ManifestError) return { requires: {}, manifest }
      throw error
    }
  }

  #option(
    each: ModuleDiagnostic,
    minimums: Readonly<Record<string, number>>,
    manifest: string,
    options: ReadonlyMap<string, OptionError>,
  ): B3Diagnostic {
    if (!each.code.startsWith('TS') || !('message' in each) || each.file === null) return each
    if (this.#model.candidate === 'with-options') {
      const found = options.get(placeOf(each.file, each.line ?? 0, each.column ?? 0, each.code))
      if (found === undefined) return each
      return {
        code: 'BF-CAP-001',
        file: each.file,
        line: found.line,
        column: found.column,
        operation: found.call.wire,
        option: found.option,
        capability: found.call.capability,
        minimum: minimums[found.call.capability] ?? 1,
        introduced: found.introduced,
        manifest,
        fixes: ['guard', 'raise-minimum'],
      }
    }
    const match = unavailable.exec(each.message)
    if (match === null) return each
    const [, operation = '', option = '', since = ''] = match
    const call = this.#model.calls.find(found => found.wire === operation)
    if (call === undefined) return each
    return {
      code: 'BF-CAP-001',
      file: each.file,
      line: each.line ?? 1,
      column: each.column ?? 1,
      operation,
      option,
      capability: call.capability,
      minimum: minimums[call.capability] ?? 1,
      introduced: Number(since),
      manifest,
      fixes: ['guard', 'raise-minimum'],
    }
  }
}

const titles: Record<string, string> = { slack: 'Slack', storage: 'Storage' }

// How each candidate would say to guard an option, in the readable form.
const guards: Record<Candidate, (call: string, option: string, at: number) => string> = {
  supports: (call, option) => `bifrost.host.supports(${call}, '${option}')`,
  'with-options': (call, option) => `${call}.withOptions('${option}')`,
  revision: (_call, _option, at) => `bifrost.slack.atRevision(${at})`,
  separate: call => call,
}

// A diagnostic as an author reads it, with the words the plan proposes for BF-CAP-001 and the
// candidate's guard for an option. These are draft texts for the user's approval.
export function readable(each: B3Diagnostic, candidate: Candidate): string {
  const place = each.line === null ? each.file : `${each.file}:${each.line}:${each.column}`
  const where = each.file === null ? each.code : `${place}  ${each.code}`
  if (each.code !== 'BF-CAP-001') return 'message' in each ? `${where}\n${each.message}` : where
  const title = titles[each.capability] ?? each.capability
  const [older, newer] = [`${title} ${each.minimum}`, `${title} ${each.introduced}`]
  const member = each.operation.slice(each.capability.length + 1)
  if ('option' in each) {
    const guard = guards[candidate](member, each.option, each.introduced)
    return [
      where,
      `${each.operation}'s ${each.option} needs ${newer}. This module guarantees ${older}.`,
      `  Keep ${older} support with ${guard} and a fallback.`,
      `  Require ${newer} to use it directly. Older hosts will reject this update.`,
    ].join('\n')
  }
  return [
    where,
    `${each.operation} needs ${newer}. This module guarantees ${older}.`,
    `  Keep ${older} support by guarding ${member} and choosing a fallback.`,
    `  Require ${newer} to call it directly. Older hosts will reject this update.`,
  ].join('\n')
}
