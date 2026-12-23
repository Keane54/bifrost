// The type check a build makes before it publishes: ModuleCompiler's check of the module against
// the framework's own catalogue and SDK, through the module's own tsconfig, stopped by whichever
// of its diagnostics severity.ts says stop a build. An error of any kind does, BF-CAP-001 and
// BF-CAP-003 among them, and so does BF-CAP-004, a file the check couldn't look at, unless the
// build was told to allow unchecked files, in which case the build goes ahead only partially
// validated. Warnings never stop it. The compiler loads when a build runs, so importing the build
// entry still loads neither TypeScript nor the bundler.
//
// Running the check and judging what it found are apart, so the dev command can run the same check
// in a worker of its own (src/dev/check-worker.ts), with a compiler it keeps between checks, and
// still judge what comes back here, the same way a build does.
//
// What the check found only shows while its program read nothing outside the module's view, the
// input rule's for the types (typeView in inputs.ts), as a diagnostic quotes the code it's about
// and TypeScript's messages, their chains among them, name types and values from whichever file
// declared them. Once the program read a file outside, everything the check found gives way to
// BF-INP-001 for each such file. A check that found nothing has nothing to show, so it goes ahead,
// and the bundle judges what the module takes, with its own words for an undeclared package. A
// tsconfig the project inherits is the exception, by the compiler's own list of them, as the
// settings it gives are the author's choice, such as a workspace's base config under any name: one
// outside the view only keeps a diagnostic about itself from showing, and one with no file, which
// only settings give. A file the program also read as a source, such as a JSON module named in an
// extends, is judged as a source.

import { realpathSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import type { Finding } from '../format.ts'
import { cantShowTypeErrors, typeCheckFailed, typeDiagnosticsHidden } from '../format.ts'
import type {
  Diagnostics,
  ModuleCompiler,
  ModuleDiagnostic,
  ModuleInput,
} from './compiler/index.ts'
import { inputCodes, typeView } from './inputs.ts'
import { blocks } from './severity.ts'

export type { ModuleDiagnostic, ModuleInput } from './compiler/index.ts'

/** How much of a build the type check could look at: all of it, or all but some files. */
// Those are the files BF-CAP-004 names, which a build that allows unchecked files lets through.
export type Validation = 'full' | 'partial'

/** A build the type check stopped. */
// The message names the folder it left as it was, the diagnostics are
// every one the check gave that can show, the ones that stopped it among them, and the findings
// are the refusals of the files outside the module's view that the check read, for the command to
// show.
export class CheckError extends Error {
  /** What the type check found, with a code and a place for each. */
  readonly diagnostics: readonly ModuleDiagnostic[]
  /** The files outside the module that it had to read. */
  readonly findings: readonly Finding[]

  constructor(
    folder: string,
    diagnostics: readonly ModuleDiagnostic[],
    findings: readonly Finding[] = [],
  ) {
    super(typeCheckFailed(folder))
    this.name = 'CheckError'
    this.diagnostics = diagnostics
    this.findings = findings
  }
}

export interface Checked {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly validation: Validation
}

// What the compiler found in the module and every file its program read, by full path, its
// tsconfigs among them, and nothing about whether it stops a build or what of it can show, with
// the program's sources and its tsconfigs apart when the caller has them. A list that's missing
// hides more, never less: without the sources every file read is judged as a source, and without
// the tsconfigs every file read counts as one for a diagnostic with no file.
export interface CheckRun {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly files: readonly string[]
  readonly sourceFiles?: readonly string[]
  readonly configFiles?: readonly string[]
}

export type Diagnose = (module: ModuleInput) => Promise<CheckRun>

// What of a check can show: the diagnostics, and the refusals that take the place of the ones that
// can't.
export interface Shown {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly refusals: readonly Finding[]
}

// Checks the module, and throws a CheckError naming the out folder, as it's shown, when anything
// the check found stops the build or the check read a file outside the module's view. What comes
// back is what didn't, such as warnings, and the files the check read. The check is a fresh
// compiler's, closed again afterwards, unless the caller runs it elsewhere and passes diagnose.
export async function checkModule(
  module: ModuleInput,
  options: { readonly folder: string; readonly allowUnchecked: boolean },
  diagnose: Diagnose = each => freshCheck(each),
): Promise<Checked & Pick<CheckRun, 'files'>> {
  const run = await diagnose(module)
  return { ...judge(inView(module.root, run), options), files: run.files }
}

// Whether what the check found stops the build: a CheckError naming the out folder when it does,
// as a refusal always does, and otherwise what's left and how much of the module the check could
// vouch for.
export function judge(
  shown: Shown,
  options: { readonly folder: string; readonly allowUnchecked: boolean },
): Checked {
  const { diagnostics, refusals } = shown
  if ([...refusals, ...diagnostics].some(each => blocks(each, options.allowUnchecked))) {
    throw new CheckError(options.folder, diagnostics, refusals)
  }
  const unchecked = diagnostics.some(each => each.code === 'BF-CAP-004')
  return { diagnostics, validation: unchecked ? 'partial' : 'full' }
}

// What of a check of the module in the folder can show (see the top of this file). A check that
// found nothing has nothing to judge, so it returns before the view's walk of the packages, which
// every dev rebuild would otherwise pay for. Neither does one that only found BF-CAP-007, which is
// a warning with none of the code in it, so it can show whatever the program read, and mustn't turn
// a module that builds into one that's refused. makeView is for the tests.
export function inView(folder: string, run: CheckRun, makeView = viewOf): Shown {
  if (run.diagnostics.every(each => each.code === 'BF-CAP-007'))
    return { diagnostics: run.diagnostics, refusals: [] }
  const root = realpathSync(resolve(folder))
  const view = makeView(root)
  // The files outside the view, as they're shown, each once.
  const outside = (files: readonly string[]) => [
    ...new Set(files.flatMap(file => view.outside(file) ?? [])),
  ]
  const refusal = (message: string) => (file: string) => ({ code, file, message })
  const read = outside(run.sourceFiles ?? run.files)
  if (read.length > 0)
    return { diagnostics: [], refusals: read.map(refusal(typeDiagnosticsHidden)) }
  const settings = outside(run.configFiles ?? run.files)
  const refused = new Set<string>()
  const diagnostics = run.diagnostics.filter(each => {
    const places = placesOf(each)
    const placed = places.length === 0 ? settings : outside(places.map(file => resolve(root, file)))
    for (const file of placed) refused.add(file)
    return placed.length === 0
  })
  return { diagnostics, refusals: [...refused].map(refusal(cantShowTypeErrors)) }
}

// BF-INP-001, the code the bundle refuses a file outside the module's dependencies with, which the
// type check's refusals keep, with words of their own.
const code = inputCodes.outside

// The files a diagnostic names, from the module's folder: its own, and the declaration a
// BF-CAP-006 found an API in.
function placesOf(each: ModuleDiagnostic): string[] {
  const declared = 'declaration' in each ? each.declaration?.file : undefined
  return [each.file, declared].flatMap(file => (typeof file === 'string' ? [file] : []))
}

// The view of the module in the folder, a walk of every package its types can come from.
const viewOf = (root: string) => typeView({ root, framework, typescript: typescriptFolder() })

// The framework doing the check, whose own types a module's are checked against, and the
// TypeScript it checks with, found as the compiler finds it.
const here = dirname(fileURLToPath(import.meta.url))
const framework = join(here, '..', '..')
function typescriptFolder(): string | null {
  try {
    return dirname(
      createRequire(join(here, 'compiler', 'index.js')).resolve('typescript/package.json'),
    )
  } catch {
    return null
  }
}

// A build's own check, with a compiler of its own that goes once it's done, and what the compiler
// says of the module's minimums beside what it found, which inspect project shows, along with what
// the module uses when it asks for that.
export async function freshCheck(
  module: ModuleInput,
  { uses = false }: { readonly uses?: boolean } = {},
): Promise<Diagnostics & CheckRun> {
  const compiler = await openCompiler()
  try {
    const checked = await compiler.check(module, { files: true, uses })
    return { ...checked, files: filesRead(checked.files) }
  } finally {
    // A compiler that fails to close mustn't take the place of what the check found.
    try {
      compiler.close()
    } catch {}
  }
}

// The files a check read, which the compiler gives whenever it's asked for them, as it is here.
// The source and config lists are passed on as they come, so one that's missing makes inView judge
// more, but nothing can be judged without the files, so a check that didn't give them stops.
function filesRead(files: readonly string[] | undefined): readonly string[] {
  if (files === undefined)
    throw new Error("Module compiler internal error: a check didn't say what it read.")
  return files
}

async function openCompiler(): Promise<ModuleCompiler> {
  const compiler = await import('./compiler/index.ts')
  return new compiler.ModuleCompiler({
    catalogue: compiler.frameworkCatalogue,
    sdk: compiler.frameworkSdk,
    access: compiler.frameworkAccess,
  })
}

// A compiler a long-lived caller keeps between checks, as the dev command's worker does. Each check
// still starts from a fresh project, as a build's does, so it finds exactly what a build's check
// would, and closes its TypeScript process once it's done, so nothing is held between edits. What
// stays loaded is the compiler's own code and TypeScript's API, in the worker that keeps it. A
// check gives the full path of every file it read beside what it found, whatever that is, and of
// every local import it looked for and didn't find, so the dev command can watch what the check
// depends on as well as what the bundle does, and build again once a missing import is there.
export interface KeptCompiler {
  check(module: ModuleInput): Promise<KeptCheck>
  close(): void
}

export interface KeptCheck {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly files: readonly string[]
  readonly missing: readonly string[]
  readonly sourceFiles?: readonly string[]
  readonly configFiles?: readonly string[]
}

export async function keepCompiler(): Promise<KeptCompiler> {
  const compiler = await openCompiler()
  return {
    async check(module) {
      try {
        const checked = await compiler.check(module, { files: true })
        const { diagnostics, files, missing = [], sourceFiles, configFiles } = checked
        return { diagnostics, files: filesRead(files), missing, sourceFiles, configFiles }
      } finally {
        try {
          compiler.close()
        } catch {}
      }
    },
    close: () => compiler.close(),
  }
}
