// How serious a diagnostic or a finding is and whether it stops a build, decided here and nowhere
// else, so the check that stops one (check.ts) and the report that says so (../format.ts) can't
// disagree. The type check's own diagnostics that carry no category, a call the module doesn't
// guarantee, a setting the check needs and a file it couldn't look at, are errors, as each leaves
// the module unproven, and so is a finding, unless the bundler gave it as a warning.
import type { Finding } from '../format.ts'
import type { ModuleDiagnostic } from './compiler/index.ts'

const categories = ['error', 'warning', 'suggestion', 'message'] as const
export type Category = (typeof categories)[number]

export function categoryOf(each: ModuleDiagnostic | Finding): Category {
  const given = 'category' in each ? categories.find(name => name === each.category) : undefined
  if (given !== undefined) return given
  return 'level' in each && each.level === 'warn' ? 'warning' : 'error'
}

// Whether it stops the build. An error does, apart from BF-CAP-004 in a build told to allow the
// files the check couldn't look at, which stays an error and only leaves the module partially
// validated.
export function blocks(each: ModuleDiagnostic | Finding, allowUnchecked: boolean): boolean {
  if (each.code === 'BF-CAP-004' && allowUnchecked) return false
  return categoryOf(each) === 'error'
}
