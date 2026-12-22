// Writes every file of a fix or none of them, as a fix that raises Blocks changes the manifest and
// the editor's types (editor-types.ts), and one without the other is what it's there to prevent.
import { existsSync, rmSync, writeFileSync } from 'node:fs'

import type { Read } from './files.ts'
import { compareAndSwap, readFile, sha256 } from './files.ts'

// A file to write: the bytes it was read as, or undefined for one that wasn't there, and its new
// ones.
export interface Write {
  readonly path: string
  readonly read: Read | undefined
  readonly bytes: Uint8Array
}

// Writes each file in turn, and gives the first that isn't what was read any more. The ones written
// before it are put back then, each only if it's still as this left it, so a fix that's refused
// leaves the module as it was.
export function writeAll<W extends Write>(writes: readonly W[]): W | undefined {
  const done: W[] = []
  for (const write of writes) {
    const { path, read, bytes } = write
    if (!(read === undefined ? create(path, bytes) : compareAndSwap(path, read.sha256, bytes))) {
      for (const each of done.reverse()) putBack(each)
      return write
    }
    done.push(write)
  }
  return undefined
}

// Writes a file that isn't there, and says whether it did, as one an author made since is kept.
function create(path: string, bytes: Uint8Array): boolean {
  try {
    writeFileSync(path, bytes, { flag: 'wx' })
    return true
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'EEXIST') return false
    throw error
  }
}

function putBack({ path, read, bytes }: Write): void {
  if (read !== undefined) compareAndSwap(path, sha256(bytes), read.bytes)
  else if (existsSync(path) && readFile(path).sha256 === sha256(bytes)) rmSync(path)
}
