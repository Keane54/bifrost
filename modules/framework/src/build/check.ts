// The type check a build makes before it publishes: ModuleCompiler's check of the module against
// the framework's own catalogue and SDK, through the module's own tsconfig, and which of its
// diagnostics stop the build. An error of any kind does, BF-CAP-001 and BF-CAP-003 among them, and
// so does BF-CAP-004, a file the check couldn't look at, unless the build was told to allow
// unchecked files, in which case the build goes ahead only partially validated. Warnings never
// stop it. The compiler loads when a build runs, so importing the build entry still loads neither
// TypeScript nor the bundler.

import { typeCheckFailed } from '../format.ts'
import type { ModuleDiagnostic, ModuleInput } from './compiler/index.ts'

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

// Checks the module, and throws a CheckError naming the out folder, as it's shown, when anything
// the check found stops the build. What comes back is what didn't, such as warnings.
export async function checkModule(
  module: ModuleInput,
  options: { readonly folder: string; readonly allowUnchecked: boolean },
): Promise<Checked> {
  const { frameworkCatalogue, frameworkSdk, ModuleCompiler } = await import('./compiler/index.ts')
  const compiler = new ModuleCompiler({ catalogue: frameworkCatalogue, sdk: frameworkSdk })
  try {
    const { diagnostics } = await compiler.check(module)
    if (diagnostics.some(each => blocks(each, options.allowUnchecked))) {
      throw new CheckError(options.folder, diagnostics)
    }
    const unchecked = diagnostics.some(each => each.code === 'BF-CAP-004')
    return { diagnostics, validation: unchecked ? 'partial' : 'full' }
  } finally {
    // A compiler that fails to close mustn't take the place of what the check found.
    try {
      compiler.close()
    } catch {}
  }
}
