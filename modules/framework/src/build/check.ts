// The type check a build makes before it publishes: ModuleCompiler's check of the module against
// the framework's own catalogue and SDK, through the module's own tsconfig, and which of its
// diagnostics stop the build. An error of any kind does, BF-CAP-001 and BF-CAP-003 among them, and
// so does BF-CAP-004, a file the check couldn't look at, unless the build was told to allow
// unchecked files, in which case the build goes ahead only partially validated. Warnings never
// stop it. The compiler loads when a build runs, so importing the build entry still loads neither
// TypeScript nor the bundler.
//
// Running the check and judging what it found are apart, so the dev command can run the same check
// in a worker of its own (src/dev/check-worker.ts), with a compiler it keeps between checks, and
// still judge what comes back here, the same way a build does.

import { typeCheckFailed } from '../format.ts'
import type { ModuleCompiler, ModuleDiagnostic, ModuleInput } from './compiler/index.ts'

export type { ModuleDiagnostic, ModuleInput } from './compiler/index.ts'

// How much of a built module the check could vouch for: all of it, or all but the files
// BF-CAP-004 names, which a build that allows unchecked files lets through.
export type Validation = 'full' | 'partial'

// A build the check stopped. The message names the folder it left as it was, and the diagnostics
// are every one the check gave, the ones that stopped it among them, for the command to show.
export class CheckError extends Error {
  readonly diagnostics: readonly ModuleDiagnostic[]

  constructor(folder: string, diagnostics: readonly ModuleDiagnostic[]) {
    super(typeCheckFailed(folder))
    this.name = 'CheckError'
    this.diagnostics = diagnostics
  }
}

// Whether a diagnostic stops a build.
export function blocks(each: ModuleDiagnostic, allowUnchecked: boolean): boolean {
  switch (each.code) {
    case 'BF-CAP-001':
    case 'BF-CAP-003':
      return true
    case 'BF-CAP-004':
      return !allowUnchecked
    default:
      return each.category === 'error'
  }
}

export interface Checked {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly validation: Validation
}

// What the compiler found in the module, and nothing about whether it stops a build.
export type Diagnose = (module: ModuleInput) => Promise<readonly ModuleDiagnostic[]>

// Checks the module, and throws a CheckError naming the out folder, as it's shown, when anything
// the check found stops the build. What comes back is what didn't, such as warnings. The check is
// a fresh compiler's, closed again afterwards, unless the caller runs it elsewhere and passes
// diagnose.
export async function checkModule(
  module: ModuleInput,
  options: { readonly folder: string; readonly allowUnchecked: boolean },
  diagnose: Diagnose = freshCheck,
): Promise<Checked> {
  return judge(await diagnose(module), options)
}

// Whether what the check found stops the build: a CheckError naming the out folder when it does,
// and otherwise what's left and how much of the module the check could vouch for.
export function judge(
  diagnostics: readonly ModuleDiagnostic[],
  options: { readonly folder: string; readonly allowUnchecked: boolean },
): Checked {
  if (diagnostics.some(each => blocks(each, options.allowUnchecked))) {
    throw new CheckError(options.folder, diagnostics)
  }
  const unchecked = diagnostics.some(each => each.code === 'BF-CAP-004')
  return { diagnostics, validation: unchecked ? 'partial' : 'full' }
}

// A build's own check, with a compiler of its own that goes once it's done.
async function freshCheck(module: ModuleInput): Promise<readonly ModuleDiagnostic[]> {
  const compiler = await openCompiler()
  try {
    return (await compiler.check(module)).diagnostics
  } finally {
    // A compiler that fails to close mustn't take the place of what the check found.
    try {
      compiler.close()
    } catch {}
  }
}

async function openCompiler(): Promise<ModuleCompiler> {
  const { frameworkCatalogue, frameworkSdk, ModuleCompiler } = await import('./compiler/index.ts')
  return new ModuleCompiler({ catalogue: frameworkCatalogue, sdk: frameworkSdk })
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
}

export async function keepCompiler(): Promise<KeptCompiler> {
  const compiler = await openCompiler()
  return {
    async check(module) {
      try {
        const checked = await compiler.check(module, { files: true })
        const { diagnostics, files = [], missing = [] } = checked
        return { diagnostics, files, missing }
      } finally {
        try {
          compiler.close()
        } catch {}
      }
    },
    close: () => compiler.close(),
  }
}
