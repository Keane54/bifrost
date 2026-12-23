// Writes the parts of the guides that follow from something the SDK holds: the codes a build gives,
// from src/build/diagnostics.ts, the permissions, from the reference, and what there is to say of
// blocks, which is later-blocks.md once one has come later, and until then that none has. Each goes
// between two markers in its guide and the rest is left alone. Run node
// modules/framework/tools/tables.ts after pnpm build, or with --check to only say what's out of
// date. guides.test.ts checks the same, so a change to any of them can't leave a guide behind.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { frameworkCatalogue } from '../src/build/compiler/sdk.ts'
import type { DiagnosticInfo } from '../src/build/diagnostics.ts'
import { diagnostics } from '../src/build/diagnostics.ts'
import { permissionIds } from '../src/build/manifest.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'

const guides = join(import.meta.dirname, '..', 'guides')

const row = (...cells: readonly string[]) => `| ${cells.join(' | ')} |`
const tableOf = (heads: readonly string[], rows: readonly string[]) =>
  [row(...heads), row(...heads.map(() => '---')), ...rows].join('\n')

function codes(): string {
  const said = {
    always: '',
    'unless-allowed': ' It builds with `--allow-unchecked`.',
    never: ' Only a warning.',
  }
  const rows = Object.entries(diagnostics).map(
    ([code, { about, blocks }]: [string, DiagnosticInfo]) => row(code, about + said[blocks]),
  )
  return tableOf(['Code', "What it's about"], rows)
}

function permissions(): string {
  const { entries } = shippedKnowledge()
  const rows = permissionIds.map(id => {
    const { summary, tier } = entries[`permission.${id}`] ?? {}
    const kind = tier === 'permissive' ? 'Permissive' : 'Standard'
    return row(`\`${id}\``, kind, summary ?? '')
  })
  return tableOf(['Permission', 'Kind', 'What the user is asked to allow'], rows)
}

// What the guide to older Bifrosts says of blocks.
export const blocksSection = ({ later }: { readonly later?: object }): string =>
  later === undefined
    ? 'Blocks work the same way, and every block, prop, choice and icon so far is on every\n' +
      'Bifrost with modules. When one comes later, the build says so and what to write.'
    : readFileSync(join(import.meta.dirname, 'later-blocks.md'), 'utf8').trim()

// The page with each table between its markers.
export function withTables(page: string, tables: Readonly<Record<string, string>>): string {
  return Object.entries(tables).reduce((text, [name, made]) => {
    const [open, close] = [`<!-- ${name} -->\n`, `<!-- /${name} -->`]
    const [start, end] = [text.indexOf(open), text.indexOf(close)]
    if (start < 0 || end < start) throw new Error(`The guide has no markers for ${name}.`)
    return `${text.slice(0, start + open.length)}${made}\n${text.slice(end)}`
  }, page)
}

// Each guide with a table in it, as it is and as it should be.
const pages = () =>
  [
    { name: 'build.md', tables: { codes: codes() } as Record<string, string> },
    { name: 'permissions.md', tables: { permissions: permissions() } },
    { name: 'older-bifrosts.md', tables: { blocks: blocksSection(frameworkCatalogue) } },
  ].map(({ name, tables }) => {
    const path = join(guides, name)
    const now = readFileSync(path, 'utf8')
    return { name, path, now, made: withTables(now, tables) }
  })

export const outOfDate = (): string[] =>
  pages().flatMap(({ name, now, made }) => (now === made ? [] : [name]))

if (import.meta.main) {
  const old = outOfDate()
  if (process.argv.includes('--check')) {
    for (const name of old) console.error(`guides/${name} is out of date. Run tools/tables.ts.`)
    process.exitCode = old.length === 0 ? 0 : 1
  } else {
    for (const { path, now, made } of pages()) if (now !== made) writeFileSync(path, made)
    console.log(old.length === 0 ? 'The guides are up to date.' : `Wrote ${old.join(' and ')}.`)
  }
}
