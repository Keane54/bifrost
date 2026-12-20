// What the build's readers and its bundle step share, kept apart from the bundler so the manifest's
// and the sample data's readers, and anything that imports them, such as the module compiler, load
// without esbuild: the error a build refuses with, reading one of the module's files, and the hash a
// built manifest gives its code.
import type { Buffer } from 'node:buffer'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

// A module the build won't make, with the reason in plain words.
export class BuildError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'BuildError'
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
