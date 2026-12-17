// Spike for N26: what can make a module's program wider than the module config allows, as plain
// data. A lib reference anywhere in the program, or the module's own lib setting, can bring in lib
// files outside the config's list, and a dependency's types can bring in globals that nothing the
// config allows declares. The compiler session finds both in the program it already builds (see
// CompilerSession.widening). Nothing reports them yet, as what to show an author, and whether it
// stops a build, is still the user's to decide.
import { closeSync, openSync, readSync } from 'node:fs'
import { join } from 'node:path'

// What brought something in: the file whose /// <reference> did, with its line from 1 and the
// reference, such as lib="es2026" or types="node", or the tsconfig with no line when its own lib
// or types setting did.
export interface Cause {
  readonly file: string
  readonly line: number | null
  readonly reference?: string
}

// One way the program is wider than the config: lib files outside its list, or globals nothing
// allowed declares, with what brought them in. For globals no reference or setting explains,
// such as a declare global in a package something imports, the file that declares the first of
// them stands in for the cause.
export interface Widening extends Cause {
  readonly kind: 'lib' | 'global'
  // The libs it adds that declare something, such as es2026.math, or the globals, such as
  // process, sorted.
  readonly adds: readonly string[]
  // When the file is in a package something else brought in, such as Node's types, what did,
  // preferring a reference in the module or a package its package.json names, then the
  // tsconfig, which is where an author can do something about it.
  readonly via?: Cause
}

// A triple-slash reference, by kind, name and line from 1.
export interface Reference {
  readonly kind: 'lib' | 'types' | 'path'
  readonly name: string
  readonly line: number
}

const blank = /\s*/y
const lineComment = /\/\/([^\n]*)/y
const blockComment = /\/\*[\s\S]*?\*\//y
const reference = /^\/\s*<reference\s+(lib|types|path)\s*=\s*(["'])([^"']*)\2/

// The references in the comments a file starts with, which is the only place TypeScript reads
// them, whether anything comes after those comments, which a lib file that only gathers others,
// such as lib.es2026.d.ts, doesn't have, and where the comments end.
export function header(text: string): {
  references: Reference[]
  declares: boolean
  end: number
} {
  const references: Reference[] = []
  let at = text.startsWith('\uFEFF') ? 1 : 0
  if (text.startsWith('#!', at)) {
    const end = text.indexOf('\n', at)
    at = end === -1 ? text.length : end
  }
  for (;;) {
    blank.lastIndex = at
    at += blank.exec(text)?.[0].length ?? 0
    lineComment.lastIndex = at
    const line = lineComment.exec(text)
    if (line !== null) {
      const found = reference.exec(line[1] ?? '')
      if (found !== null) {
        const number = text.slice(0, at).split('\n').length
        const kind = found[1] as Reference['kind']
        references.push({ kind, name: found[3] ?? '', line: number })
      }
      at += line[0].length
      continue
    }
    blockComment.lastIndex = at
    const block = blockComment.exec(text)
    if (block === null) return { references, declares: at < text.length, end: at }
    at += block[0].length
  }
}

// As much of a file as its header needs, read a piece at a time, as the header is a few lines
// and the file can be hundreds of kilobytes: reading every declaration file whole cost more than
// the rest of the search put together. It's done once the header ends on something other than
// the start of a comment that the piece read so far cuts off. Nothing for a file that can't be
// read.
export function headOf(path: string): string | undefined {
  let descriptor: number
  try {
    descriptor = openSync(path, 'r')
  } catch {
    return undefined
  }
  try {
    const piece = Buffer.alloc(8192)
    const pieces: Buffer[] = []
    for (;;) {
      const read = readSync(descriptor, piece, 0, piece.length, null)
      if (read > 0) pieces.push(Buffer.from(piece.subarray(0, read)))
      const text = Buffer.concat(pieces).toString('utf8')
      if (read === 0) return text
      const { end } = header(text)
      const opensComment = text[end] === '/' && '/*'.includes(text[end + 1] ?? '')
      if (end < text.length - 1 && !opensComment) return text
    }
  } catch {
    return undefined
  } finally {
    closeSync(descriptor)
  }
}

// One LibFolder for each folder, kept for the life of the process, as an installed TypeScript's
// lib files don't change.
const folders = new Map<string, LibFolder>()

export function libFolderAt(folder: string): LibFolder {
  const found = folders.get(folder) ?? new LibFolder(folder)
  folders.set(folder, found)
  return found
}

// TypeScript's lib files in one folder, each read once: the libs each one references, and
// whether it declares anything itself. A name with no file of its own, such as esnext.float16,
// which TypeScript maps onto es2025.float16 in a table its API doesn't give, has neither, so
// it's left out of every closure.
export class LibFolder {
  readonly #folder: string
  readonly #read = new Map<string, { references: string[]; declares: boolean } | undefined>()

  constructor(folder: string) {
    this.#folder = folder
  }

  // Which of the candidates the given libs reach, reading as few lib files as it can: it stops
  // as soon as every candidate is reached, which for the module config's list and the libs
  // lib.es5.d.ts always brings, decorators and decorators.legacy, is after the first file.
  reachable(from: Iterable<string>, candidates: Iterable<string>): Set<string> {
    const left = new Set([...candidates].map(name => name.toLowerCase()))
    const reached = new Set<string>()
    const seen = new Set<string>()
    const pending = [...from].map(name => name.toLowerCase()).reverse()
    for (let name = pending.pop(); name !== undefined && left.size > 0; name = pending.pop()) {
      if (seen.has(name)) continue
      seen.add(name)
      for (const next of this.#lib(name)?.references ?? []) {
        if (left.delete(next)) reached.add(next)
        pending.push(next)
      }
    }
    return reached
  }

  // The libs the given ones reach, themselves included, by their lower-case names.
  closure(names: Iterable<string>): Set<string> {
    const reached = new Set<string>()
    const pending = [...names].map(name => name.toLowerCase())
    for (let name = pending.pop(); name !== undefined; name = pending.pop()) {
      if (reached.has(name)) continue
      const lib = this.#lib(name)
      if (lib === undefined) continue
      reached.add(name)
      pending.push(...lib.references)
    }
    return reached
  }

  declares(name: string): boolean {
    return this.#lib(name.toLowerCase())?.declares ?? false
  }

  #lib(name: string): { references: string[]; declares: boolean } | undefined {
    if (this.#read.has(name)) return this.#read.get(name)
    const text = headOf(join(this.#folder, `lib.${name}.d.ts`))
    const found = text === undefined ? undefined : header(text)
    const lib = found === undefined ? undefined : {
      references: found.references.flatMap(each =>
        each.kind === 'lib' ? [each.name.toLowerCase()] : [],
      ),
      declares: found.declares,
    }
    this.#read.set(name, lib)
    return lib
  }
}
