// What the build's readers and its bundle step share, kept apart from the bundler so the manifest's
// and the sample data's readers, and anything that imports them, such as the module compiler, load
// without Vite: the error a build refuses with, reading one of the module's files, and the hash a
// built manifest gives its code.
import type { Buffer } from 'node:buffer'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

import type { Finding } from '../format.ts'

// A module the build won't make, with the reason in plain words, and for a bundle it refused, what
// it found, a finding each.
export class BuildError extends Error {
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

export function sha256(bytes: Uint8Array): string {
  return createHash('sha256').update(bytes).digest('hex')
}
