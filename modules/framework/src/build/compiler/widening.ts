// What can make a module's program wider than the module config, as plain data, and the helpers
// for finding it that don't need the compiler. A /// <reference lib> anywhere in the program, or
// the module's own lib setting, can bring in lib files outside the config's list, and a
// dependency's types can bring in globals, or members of the globals the config has, that the
// module runtime may not have. The compiler session finds both in the program it already builds,
// and the uses of them in the module's own code.
import { closeSync, openSync, readFileSync, readSync } from 'node:fs'
import { join } from 'node:path'

// What brought extra declarations into the program: a package, a file of the module's own, or the
// module's own settings, which are its own lib or types on top of the module config, or a
// tsconfig that doesn't extend the module config at all, as every module made before it, with
// the target, lib and types that tsconfig sets itself.
export type Cause =
  | { readonly kind: 'package'; readonly name: string }
  | { readonly kind: 'file'; readonly file: string }
  | { readonly kind: 'setting'; readonly setting: 'lib' | 'types' }
  | { readonly kind: 'setting'; readonly setting: 'extends'; readonly own: OwnSettings }

// A tsconfig's own target, lib and types, as written, for those it sets.
export interface OwnSettings {
  readonly target?: unknown
  readonly lib?: unknown
  readonly types?: unknown
}

// Declarations for APIs the module runtime may not have, grouped by what brought them in. The file
// and line are the /// <reference> that did, the declaration itself when nothing referenced it,
// such as a declare global in a package something imports, or the tsconfig with no line for a
// setting. The names are the APIs as JavaScript names them, such as Math.sumPrecise or fetch.
export interface Extra {
  readonly cause: Cause
  readonly file: string
  readonly line: number | null
  readonly names: readonly string[]
}

// A use in the module's own files of an API only extra declarations have, at the use's name, with
// the declaration it reached and what brought that in, or of process, which has neither when the
// SDK's own declaration for process.env.NODE_ENV is all there is.
export interface Leak {
  readonly api: string
  readonly declaration:
    | { readonly file: string; readonly line: number; readonly cause: Cause }
    | undefined
  // Set on a global that certainly isn't there as the code runs, whether or not the runtime's
  // table has it: see the leaks in adapter.ts.
  readonly absent?: true
  // Set in its place when the module imports packages for nothing but what they do, as one of them
  // could be setting the global: each import as it's written, once.
  readonly imports?: readonly string[]
}

// The names of the globals, and of the ones among them with a value, which tell a member's
// JavaScript name.
export interface Globals {
  readonly all: ReadonlySet<string>
  readonly values: ReadonlySet<string>
}

// The name JavaScript gives a member of one of the global interfaces TypeScript declares. A
// constructor's interface, such as IteratorConstructor, holds its statics; an interface that has
// one of those, such as Map, holds what its instances have on their prototype; an interface that's
// only the type of a lower-case global, as Console is console's, holds that object's members; and
// the rest, such as Math, are objects of their own.
export function jsName(container: string, member: string, globals: Globals): string {
  const base = container.endsWith('Constructor') ? container.slice(0, -'Constructor'.length) : ''
  if (base !== '' && globals.values.has(base)) return `${base}.${member}`
  if (globals.all.has(`${container}Constructor`)) return `${container}.prototype.${member}`
  const object = `${container.charAt(0).toLowerCase()}${container.slice(1)}`
  if (!globals.values.has(container) && globals.values.has(object)) return `${object}.${member}`
  return `${container}.${member}`
}

// Whether a member of a global with this name is something a module could reach at run time:
// the global has a value, or it's the constructor interface or the type of a global that does.
// ArrayBufferTypes or ImportMeta, which are only types, have nothing to call.
export function callable(container: string, globals: Globals): boolean {
  if (globals.values.has(container)) return true
  const base = container.endsWith('Constructor') ? container.slice(0, -'Constructor'.length) : ''
  if (base !== '' && globals.values.has(base)) return true
  return globals.values.has(`${container.charAt(0).toLowerCase()}${container.slice(1)}`)
}

// The packages a module's package.json names as its own dependencies of any kind.
export function directDependencies(root: string): Set<string> {
  let json: unknown
  try {
    json = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'))
  } catch {
    return new Set()
  }
  if (typeof json !== 'object' || json === null) return new Set()
  const fields = ['dependencies', 'devDependencies', 'peerDependencies', 'optionalDependencies']
  return new Set(
    fields.flatMap(field => {
      const value = (json as Record<string, unknown>)[field]
      return typeof value === 'object' && value !== null ? Object.keys(value) : []
    }),
  )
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
    const lib =
      found === undefined
        ? undefined
        : {
            references: found.references.flatMap(each =>
              each.kind === 'lib' ? [each.name.toLowerCase()] : [],
            ),
            declares: found.declares,
          }
    this.#read.set(name, lib)
    return lib
  }
}
