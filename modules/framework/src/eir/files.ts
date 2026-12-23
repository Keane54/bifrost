// How Eir reads the files a remedy changes and writes them back: each is read once, as bytes, with
// the hash the plan binds and the text its edits are worked out on, and written only when it still
// hashes to what was read when the write compares it, so an edit an author made before then is
// kept.
import { createHash, randomBytes } from 'node:crypto'
import { readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'

// A file as Eir read it: its bytes, their SHA-256, and its text without the byte order mark it
// may start with, which a change keeps.
export interface Read {
  readonly bytes: Uint8Array
  readonly sha256: string
  readonly text: string
  readonly bom: boolean
}

const bom = '\uFEFF'

export function sha256(bytes: Uint8Array | string): string {
  return createHash('sha256').update(bytes).digest('hex')
}

export function readFile(path: string): Read {
  const bytes = readFileSync(path)
  // ignoreBOM keeps the mark in the text, rather than dropping it unseen, so it can be put back.
  const decoded = new TextDecoder('utf-8', { ignoreBOM: true }).decode(bytes)
  const marked = decoded.startsWith(bom)
  return { bytes, sha256: sha256(bytes), text: marked ? decoded.slice(1) : decoded, bom: marked }
}

// The bytes for a file's new text, with the byte order mark it was read with, if any.
export function encode(text: string, read: Pick<Read, 'bom'>): Uint8Array {
  return new TextEncoder().encode(read.bom ? `${bom}${text}` : text)
}

// A stretch of a text to replace, by UTF-16 offsets into the text without its byte order mark.
export interface TextEdit {
  readonly start: number
  readonly end: number
  readonly text: string
}

// The text with each edit made, which mustn't overlap, whatever order they come in.
export function applyEdits(text: string, edits: readonly TextEdit[]): string {
  const sorted = [...edits].sort((one, other) => one.start - other.start || one.end - other.end)
  sorted.forEach((edit, index) => {
    const next = sorted[index + 1]
    if (edit.start > edit.end || edit.end > text.length || (next && next.start < edit.end)) {
      throw new Error(`Eir internal error: overlapping or misplaced edits at ${edit.start}.`)
    }
  })
  let result = text
  for (const edit of sorted.reverse()) {
    result = `${result.slice(0, edit.start)}${edit.text}${result.slice(edit.end)}`
  }
  return result
}

// Writes the bytes over the file only when it still hashes to what was read, and says whether it
// did. They go to a file beside it first, the hash is compared once that's written, and a rename
// puts them in place, so a reader never sees half a file and an edit saved before the compare is
// kept. An edit saved between the compare and the rename is replaced, as nothing that editors
// honour can lock a file against that. A link is followed, so the file it points at is the one
// replaced, and the file keeps its permissions.
export function compareAndSwap(path: string, expected: string, bytes: Uint8Array): boolean {
  let target: string
  try {
    target = realpathSync(path)
  } catch {
    return false
  }
  const { mode } = statSync(target)
  const temporary = join(dirname(target), `.${basename(target)}.${randomBytes(6).toString('hex')}`)
  writeFileSync(temporary, bytes, { flag: 'wx', mode })
  try {
    let current: string | undefined
    try {
      current = sha256(readFileSync(target))
    } catch {
      current = undefined
    }
    if (current !== expected) {
      rmSync(temporary, { force: true })
      return false
    }
    renameSync(temporary, target)
    return true
  } catch (error) {
    rmSync(temporary, { force: true })
    throw error
  }
}
