// What the build's readers and its bundle step share, kept apart from the bundler so the manifest's
// and the sample data's readers, and anything that imports them, such as the module compiler, load
// without Vite: the names of the module's files when nothing names them, the error a build refuses
// with, reading one of the module's files, and the hash a built manifest gives its code.
import type { Buffer } from 'node:buffer'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

import type { Finding } from '../format.ts'

// The names a build reads and writes when its options leave them out, kept in this one place, which
// loads no bundler, so the build, the dev command, the module compiler and Eir all read the same
// ones and dev watches exactly the files a build reads.
export const buildDefaults = Object.freeze({
  entry: 'src/module.tsx',
  manifest: 'bifrost-module.json',
  sampleData: 'sample-data.json',
  tsconfig: 'tsconfig.json',
  out: 'dist',
})

/** A module the build won't make, with the reason as its message. */
export class BuildError extends Error {
  /** For a bundle it refused, each thing that's wrong with it. */
  readonly findings: readonly Finding[]

  constructor(message: string, findings: readonly Finding[] = []) {
    super(message)
    this.name = 'BuildError'
    this.findings = findings
  }
}

// The bytes of one of the module's files, by its name from the module's folder.
export function readModuleFile(root: string, name: string): Buffer {
  const path = resolve(root, name)
  if (!existsSync(path)) throw new BuildError(`There's no ${name} in ${root}.`)
  return readFileSync(path)
}

/** The SHA-256 of a file's bytes, in lower-case hex, as Bifrost and GitHub write one. */
export function sha256(bytes: Uint8Array): string {
  return createHash('sha256').update(bytes).digest('hex')
}
