// The guides the SDK ships, read from guides/ for `bifrost-module inspect guide`. A guide is a file
// of Markdown on one job an author has, which opens with its title and one short paragraph, the
// line it's listed by. Its name is its file's.
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { table } from './layout.ts'

export interface Guide {
  readonly name: string
  readonly title: string
  readonly summary: string
  // Its headings, which are what a search looks in beside those two.
  readonly sections: readonly string[]
  readonly text: string
}

// A guide the SDK got wrong, which is the SDK's fault and never the module's.
export class GuideError extends Error {
  constructor(name: string) {
    super(`The guide ${name} can't be read: it has to open with a title and a paragraph.`)
    this.name = 'GuideError'
  }
}

// Where an author starts, which is where a list of them does too.
const first = 'start'

export function readGuides(folder: string): Guide[] {
  if (!existsSync(folder)) return []
  return readdirSync(folder)
    .filter(file => file.endsWith('.md'))
    .map(file => file.slice(0, -'.md'.length))
    .sort((one, other) => Number(other === first) - Number(one === first) || (one < other ? -1 : 1))
    .map(name => {
      const text = readFileSync(join(folder, `${name}.md`), 'utf8')
      const [, title, opening] = /^# (\S.*)\n\n([^#\s][\s\S]*?)\n(?:\n|$)/.exec(text) ?? []
      if (title === undefined || opening === undefined) throw new GuideError(name)
      const sections = [...text.matchAll(/^## (.+)$/gm)].map(([, heading = '']) => heading)
      return { name, title, summary: opening.replace(/\s+/g, ' '), sections, text }
    })
}

// The guide as a terminal shows it, with its tables lined up rather than in Markdown's bars.
export function printed({ text }: Guide): string {
  return text
    .replace(/^<!--.*-->\n/gm, '')
    .replace(/(?:^\|.*\|\n)+/gm, bars => {
      const cells = bars
        .trimEnd()
        .split('\n')
        .filter(row => !/^\|(?: ?-+ ?\|)+$/.test(row))
        .map(row => row.slice(2, -2).split(' | '))
      return `${table(cells)}\n`
    })
    .trimEnd()
}
