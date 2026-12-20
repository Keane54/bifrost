// The TypeScript the module compiler needs, checked before the adapter loads it. The framework
// takes TypeScript as a peer, so an installed framework finds the module's own copy, and a module
// without one, or with one too old or too new for the compiler's API, gets a reason it can act on
// rather than a module-not-found error from deep inside the build tools.
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'

import { ModuleCompilerError } from './requirements.ts'

// The framework's peer pin, which test/module-compiler.test.ts holds to its package.json.
export const requiredTypeScript = '7.1.2'

// A version as [major, minor, patch, prerelease], where a release sorts after its prereleases.
function parsed(version: string): [number, number, number, string] | undefined {
  const match = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/.exec(version)
  if (match === null) return undefined
  return [Number(match[1]), Number(match[2]), Number(match[3]), match[4] ?? '']
}

// The same major and minor as the pin, as the compiler's API can change between minors, and no
// older than the pin.
export function isCompatible(version: string): boolean {
  const found = parsed(version)
  const needed = parsed(requiredTypeScript)
  if (found === undefined || needed === undefined) return false
  if (found[0] !== needed[0] || found[1] !== needed[1]) return false
  if (found[2] !== needed[2]) return found[2] > needed[2]
  if (found[3] === needed[3]) return true
  if (found[3] === '') return true
  if (needed[3] === '') return false
  return found[3] > needed[3]
}

// Throws when the TypeScript that a file in the folder would import is missing or incompatible,
// and gives its version when it's fine.
export function checkTypeScript(folder: string): string {
  const fix = `Run pnpm add -D typescript@${requiredTypeScript}.`
  const needs = `The module compiler needs TypeScript ${requiredTypeScript}`
  let manifest: string
  try {
    manifest = createRequire(join(folder, 'index.js')).resolve('typescript/package.json')
  } catch {
    throw new ModuleCompilerError(`${needs}, which isn't installed. ${fix}`, { toolchain: true })
  }
  const version = String(JSON.parse(readFileSync(manifest, 'utf8')).version)
  if (!isCompatible(version)) {
    throw new ModuleCompilerError(`${needs}, not ${version}. ${fix}`, { toolchain: true })
  }
  return version
}
