// What the module config's lib list rests on in the installed TypeScript: every lib name it knows,
// and the SHA-256 of each lib file the module config reaches. test/module-libs.test.ts holds them
// to test/module-libs.lock.json, so a TypeScript upgrade that adds a lib, renames one or changes
// one the module config uses fails until someone has reviewed the list. Once that review is done,
// node test/module-libs.ts writes the lock again.
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

import { LibFolder } from '../src/build/compiler/widening.ts'
import { moduleConfig } from './module-compiler-fixture.ts'

export const lock = join(import.meta.dirname, 'module-libs.lock.json')

// The module config's lib list.
export const moduleLibs = (): string[] =>
  JSON.parse(readFileSync(moduleConfig, 'utf8')).compilerOptions.lib

// The installed TypeScript's lib files, which it keeps in the package for this platform.
export function libFolder(): string {
  const typescript = createRequire(import.meta.url).resolve('typescript/package.json')
  const platform = `@typescript/typescript-${process.platform}-${process.arch}`
  return join(dirname(createRequire(typescript).resolve(`${platform}/package.json`)), 'lib')
}

export interface Snapshot {
  readonly typescript: string
  // Every lib name the installed TypeScript has a file for, sorted.
  readonly libs: readonly string[]
  // The SHA-256 of each lib file the module config's list reaches, by lib name.
  readonly hashes: Readonly<Record<string, string>>
}

export function snapshot(): Snapshot {
  const folder = libFolder()
  const typescript = createRequire(import.meta.url)('typescript/package.json').version as string
  const libs = readdirSync(folder)
    .flatMap(name => /^lib\.(.+)\.d\.ts$/.exec(name)?.[1] ?? [])
    .sort()
  const reached = [...new LibFolder(folder).closure(moduleLibs())].sort()
  const hashes = Object.fromEntries(
    reached.map(name => [
      name,
      createHash('sha256')
        .update(readFileSync(join(folder, `lib.${name}.d.ts`)))
        .digest('hex'),
    ]),
  )
  return { typescript, libs, hashes }
}

if (import.meta.main) {
  writeFileSync(lock, `${JSON.stringify(snapshot(), null, 2)}\n`)
  console.log(`Wrote ${lock}.`)
}
