// src/requires.d.ts, which tells an editor and a plain tsc how many revisions of Blocks the module
// is sure of, so they stop asking for a check the module compiler doesn't. A build never reads it,
// so nothing here can make a module pass or fail: it goes by the manifest, and this only keeps up.
// It's written when a minimum of ui is raised past something that came later than the baseline, as
// until then the SDK's own types say all there is to say.
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path/posix'

import type { Catalogue } from '../build/compiler/index.ts'
import { buildDefaults } from '../build/files.ts'
import type { TextEdit } from './files.ts'

const capability = 'ui'

// Beside the module's entry, as a module's tsconfig takes in the folder that's in.
export const editorTypesFile = (entry: string = buildDefaults.entry): string =>
  join(dirname(entry), 'requires.d.ts')

// The newest revision of ui a module with this minimum is sure of, and whether the SDK's types need
// telling. It's undefined while no block, prop, choice or icon has come later than the first.
export function sureOf(
  { capabilities, later }: Catalogue,
  minimum: number | undefined,
): { readonly revision: number; readonly needed: boolean } | undefined {
  const ui = capabilities.find(({ name }) => name === capability)
  if (ui === undefined || later === undefined) return undefined
  const revision = Math.max(1, Math.min(minimum ?? ui.baseline, ui.latest))
  const needed = Object.values(later).some(since => since > ui.baseline && since <= revision)
  return { revision, needed }
}

const upTo = (revision: number) => Array.from({ length: revision }, (_, before) => before + 1)
const union = (revision: number) => upTo(revision).join(' | ')

// Where a file says the revisions, and which, or undefined for a file that's the author's own.
function said(
  text: string,
): (Omit<TextEdit, 'text'> & { readonly revisions: number[] }) | undefined {
  const found =
    /\bGuaranteedRevisions\s*\{\s*(?:readonly\s+)?ui\s*:\s*((?:\|\s*)?\d+(?:\s*\|\s*\d+)*)/d.exec(
      text,
    )
  const [start, end] = found?.indices?.[1] ?? []
  if (start === undefined || end === undefined) return undefined
  return { start, end, revisions: (text.slice(start, end).match(/\d+/g) ?? []).map(Number) }
}

// What the file has to become, as an edit of the text it has or as a new file's whole text, and
// undefined when it already says so, or isn't one that fix wrote.
export function editorTypesEdit(
  text: string | undefined,
  { revision, needed }: { readonly revision: number; readonly needed: boolean },
  specifier: string,
): TextEdit | undefined {
  if (text === undefined) {
    return needed ? { start: 0, end: 0, text: fresh(`'${specifier}'`, revision) } : undefined
  }
  const has = said(text)
  if (has === undefined) return undefined
  const given = new Set(has.revisions)
  if (given.size === revision && upTo(revision).every(each => given.has(each))) return undefined
  return { start: has.start, end: has.end, text: union(revision) }
}

const fresh = (sdk: string, revision: number) => `\
// Written by bifrost-module fix, so your editor and tsc know which Blocks bifrost-module.json asks
// for. Run fix again rather than edit it. A build doesn't read it.
import ${sdk}

declare module ${sdk} {
  interface GuaranteedRevisions {
    ui: ${union(revision)}
  }
}
`

// Whether the file in a module's folder is behind or ahead of the module's minimum.
export function editorTypesDiffer(
  root: string,
  entry: string | undefined,
  catalogue: Catalogue,
  minimum: number | undefined,
): { readonly file: string; readonly revision: number } | undefined {
  const sure = sureOf(catalogue, minimum)
  if (sure === undefined) return undefined
  const file = editorTypesFile(entry)
  const path = join(root, file)
  const text = existsSync(path) ? readFileSync(path, 'utf8') : undefined
  if (editorTypesEdit(text, sure, '') === undefined) return undefined
  return { file, revision: sure.revision }
}
