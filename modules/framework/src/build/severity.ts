// How serious a diagnostic or a finding is and whether it stops a build, decided here and nowhere
// else, so the check that stops one (check.ts) and the report that says so (../format.ts) can't
// disagree. For a code of Bifrost's own it's what diagnostics.ts says of the code. TypeScript's
// come with a category, and any other finding is an error unless the bundler gave it as a warning.
import type { Finding } from '../format.ts'
import type { ModuleDiagnostic } from './compiler/index.ts'
import { diagnostics, isDiagnosticCode } from './diagnostics.ts'

const categories = ['error', 'warning', 'suggestion', 'message'] as const
export type Category = (typeof categories)[number]

export function categoryOf(each: ModuleDiagnostic | Finding): Category {
  if (isDiagnosticCode(each.code)) {
    return diagnostics[each.code].blocks === 'never' ? 'warning' : 'error'
  }
  const given = 'category' in each ? categories.find(name => name === each.category) : undefined
  if (given !== undefined) return given
  return 'level' in each && each.level === 'warn' ? 'warning' : 'error'
}

// Whether it stops the build. An error does, apart from one a build told to allow unchecked files
// lets through, which stays an error and only leaves the module partially validated.
export function blocks(each: ModuleDiagnostic | Finding, allowUnchecked: boolean): boolean {
  if (isDiagnosticCode(each.code) && diagnostics[each.code].blocks === 'unless-allowed') {
    return !allowUnchecked
  }
  return categoryOf(each) === 'error'
}
