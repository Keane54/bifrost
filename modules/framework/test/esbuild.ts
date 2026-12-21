// What's left of esbuild in the workspace now the build bundles with Vite: the test modules' own
// bundle (bundle.ts), the Slack hooks module the same-bundle tests bundle from text, and the
// capability lab's size row, until each moves to the Vite build and esbuild leaves the workspace.

import type { BuildFailure, Message } from 'esbuild'
import { formatMessagesSync } from 'esbuild'

// ES2025, the newest edition esbuild 0.28.2 takes, as it refuses es2026.
export const esbuildTarget = 'es2025'

// esbuild 0.28.2 doesn't know ES2026 as a target, and warns whenever a tsconfig it reads says it,
// which the workspace's own tsconfigs do. It means nothing here, as the bundle has a target of its
// own, so only that exact warning is left out, and everything else esbuild has to say is printed.
const es2026Target = /^Unrecognized target environment "es2026"$/i

export function report(warnings: readonly Message[], errors: readonly Message[]): void {
  const shown = warnings.filter(
    each => each.id !== 'tsconfig.json' || !es2026Target.test(each.text),
  )
  const color = process.stderr.isTTY === true
  for (const [kind, messages] of [
    ['warning', shown],
    ['error', errors],
  ] as const) {
    if (messages.length === 0) continue
    process.stderr.write(formatMessagesSync([...messages], { kind, color }).join(''))
  }
}

export function isBuildFailure(error: unknown): error is BuildFailure {
  return error instanceof Error && 'errors' in error && 'warnings' in error
}
