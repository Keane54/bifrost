// Runs Vitest for pnpm test:changed, test:coverage and test:types while some packages still run
// under node:test. Before and after the run it names what the run covers, what it skips and the
// command for the full suite, so a run that passes here is never taken for the full check, and it
// exits with Vitest's own status, which is the only thing to judge the run by: a type project
// whose tsc can't run still counts its tests as passed, and the JSON can say success. The lines go
// to stderr, so a run with --reporter=json keeps only the JSON on stdout. Once every package has
// moved to Vitest, this goes and the three commands call Vitest straight away.
//
// Usage: node scripts/vitest-partial.ts <vitest arguments>
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { coveredSource, vitestPackages } from '../vitest.config.ts'

const workspace = join(import.meta.dirname, '..')

// The suites pnpm test runs: the packages pnpm-workspace.yaml lists, in its order, and the
// workspace's own tests in test/, whose project will be called workspace.
function suites(): string[] {
  const yaml = readFileSync(join(workspace, 'pnpm-workspace.yaml'), 'utf8')
  const list = /^packages:\n((?:[ \t]+-[^\n]*\n)+)/m.exec(yaml)?.[1] ?? ''
  return [...[...list.matchAll(/-\s*(\S+)/g)].map(match => match[1] ?? ''), 'workspace']
}

function joined(names: readonly string[]): string {
  const shown = names.map(name => (name === 'workspace' ? "the workspace's test/" : name))
  return shown.length < 2 ? shown.join('') : `${shown.slice(0, -1).join(', ')} and ${shown.at(-1)}`
}

// What the run covers, what it skips and the command for everything, as the lines printed before
// and after it, such as "Host-check type tests only." for pnpm test:types.
export function scope(args: readonly string[]): string[] {
  const changed = args.some(arg => arg === '--changed' || arg.startsWith('--changed='))
  const types = args.some(arg => arg.endsWith(':types'))
  const coverage = args.includes('--coverage')
  const ran = joined(vitestPackages)
  const tests = `${ran.charAt(0).toUpperCase()}${ran.slice(1)} ${types ? 'type tests' : 'tests'}`
  const lines = [
    changed
      ? `${tests} affected by your changes only.`
      : coverage
        ? `${tests} only, with coverage of ${joined(coveredSource)}.`
        : `${tests} only.`,
  ]
  if (coverage) {
    lines.push(
      'Code that only runs bundled in a vm or in a child process reads 0%, ' +
        "as V8 can't see it there.",
    )
  }
  const skipped = types || changed ? [`the other tests of ${ran}`] : []
  const left = suites().filter(name => !vitestPackages.includes(name))
  if (left.length > 0) skipped.push(`${joined(left)}, which run on node:test`)
  if (skipped.length > 0) lines.push(`Skipped: ${skipped.join(', and ')}.`)
  lines.push('Run pnpm test for the full suite.')
  return lines
}

if (import.meta.main) {
  const args = process.argv.slice(2)
  const lines = scope(args).join('\n')
  const vitest = fileURLToPath(new URL('vitest.mjs', import.meta.resolve('vitest/package.json')))
  console.error(`${lines}\n`)
  const run = spawnSync(process.execPath, [vitest, ...args], { cwd: workspace, stdio: 'inherit' })
  console.error(`\n${lines}`)
  process.exit(run.status ?? 1)
}
