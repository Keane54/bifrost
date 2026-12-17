// Runs Vitest for pnpm test:changed, test:coverage and test:types while some packages still run
// under node:test, and says before and after the run which packages it covers and which it leaves
// out, so a run that passes here is never taken for the full check. The lines go to stderr, so a
// run with --reporter=json keeps only the JSON on stdout. Once every package has moved to Vitest,
// this goes and the three commands call Vitest straight away.
//
// Usage: node scripts/vitest-partial.ts <vitest arguments>
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { vitestPackages } from '../vitest.config.ts'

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

// What the run covers, as the lines printed before and after it.
export function scope(args: readonly string[]): string[] {
  const changed = args.some(arg => arg === '--changed' || arg.startsWith('--changed='))
  const types = args.some(arg => arg.endsWith(':types'))
  const left = suites().filter(name => !vitestPackages.includes(name))
  const ran = joined(vitestPackages)
  const lines = [
    changed
      ? `Partial run: Vitest runs only the tests of ${ran} that your changes reach.`
      : `Partial run: Vitest runs the ${types ? 'type tests' : 'tests'} of ${ran} only.`,
  ]
  if (left.length > 0) lines.push(`Not run here, as they're still on node:test: ${joined(left)}.`)
  if (args.includes('--coverage')) {
    lines.push(`Coverage covers ${joined(vitestPackages.map(name => `${name}/src`))} only.`)
  }
  lines.push('Run pnpm test to check everything.')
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
