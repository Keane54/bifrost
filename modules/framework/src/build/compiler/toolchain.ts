// The tools a build needs and the React a module does, each held to the framework's peer pin. The
// framework takes all three as peers, so an installed framework finds the module's own copies, and
// pnpm only warns about one that doesn't match. TypeScript is checked before the adapter loads it
// and Vite before the bundle step does, and React once the bundle says which copy it read. A
// module without one of the tools, or with one too old or too new, gets a reason it can act on
// rather than a failure from deep inside the build, or a build that draws nothing. dev keeps the
// tools it started with, and an install can give the framework itself another folder in pnpm's
// store, so the reasons for the first two say to start it again.
import { readFileSync } from 'node:fs'
import { createRequire, findPackageJSON } from 'node:module'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { ModuleCompilerError } from './requirements.ts'

// The framework's peer pins, which test/module-compiler.test.ts and test/toolchain.test.ts hold to
// its package.json.
export const requiredTypeScript = '7.1.2'
export const requiredReact = '19.3.1'
export const requiredVite = '8.4.4'

// A version as [major, minor, patch, prerelease], where a release sorts after its prereleases.
function parsed(version: string): [number, number, number, string] | undefined {
  const match = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/.exec(version)
  if (match === null) return undefined
  return [Number(match[1]), Number(match[2]), Number(match[3]), match[4] ?? '']
}

// The same major and minor as the pin, as the compiler's API, the bundler's plugins and what the
// renderer asks of React can change between minors, and no older than the pin.
export function isCompatible(version: string, pin = requiredTypeScript): boolean {
  const found = parsed(version)
  const needed = parsed(pin)
  if (found === undefined || needed === undefined) return false
  if (found[0] !== needed[0] || found[1] !== needed[1]) return false
  if (found[2] !== needed[2]) return found[2] > needed[2]
  if (found[3] === needed[3]) return true
  if (found[3] === '') return true
  if (needed[3] === '') return false
  return found[3] > needed[3]
}

const thenDev = ", then start dev again if it's running."

// Throws when the TypeScript that a file in the folder would import is missing or incompatible,
// and gives its version when it's fine.
export function checkTypeScript(folder: string): string {
  const fix = `Run pnpm add -D typescript@${requiredTypeScript}${thenDev}`
  const needs = `The module compiler needs TypeScript ${requiredTypeScript}`
  const find = (from: string) => createRequire(from).resolve('typescript/package.json')
  return checkInstalled(folder, find, requiredTypeScript, needs, fix)
}

// The same for Vite, whose private behaviour some of the build's guards rest on, so another one
// could let through what they refuse and say nothing.
export function checkVite(folder: string): string {
  const fix = `Run pnpm add -D vite@${requiredVite}${thenDev}`
  // Found as an import finds it, which is how it's loaded. require also looks in NODE_PATH, which
  // pnpm sets for the tools it runs, and could name a copy that isn't the one that loads.
  const find = (from: string) => findPackageJSON('vite', pathToFileURL(from))
  return checkInstalled(folder, find, requiredVite, `The build needs Vite ${requiredVite}`, fix)
}

function checkInstalled(
  folder: string,
  find: (from: string) => string | undefined,
  pin: string,
  needs: string,
  fix: string,
): string {
  let manifest: string | undefined
  try {
    manifest = find(join(folder, 'index.js'))
  } catch {}
  if (manifest === undefined) {
    throw new ModuleCompilerError(`${needs}, which isn't installed. ${fix}`, { toolchain: true })
  }
  const version = String(JSON.parse(readFileSync(manifest, 'utf8')).version)
  if (!isCompatible(version, pin)) {
    throw new ModuleCompilerError(`${needs}, not ${version}. ${fix}`, { toolchain: true })
  }
  return version
}

// Throws when the React a bundle read isn't one the renderer works with. The bundle says which it
// was, so nothing looks for it twice, and a module that has no React has nothing to check.
export function checkReact(version: string | null): void {
  if (version !== null && isCompatible(version, requiredReact)) return
  throw new ModuleCompilerError(
    `A module needs React ${requiredReact}, not ${version ?? 'one with no version'}. ` +
      `Run pnpm add react@${requiredReact}.`,
    { toolchain: true },
  )
}
