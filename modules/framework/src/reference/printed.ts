// What `bifrost-module` prints, for `inspect` to explain: an entry for each BF code, from the
// registry the build takes its words from, one for each command, from the table the parser reads,
// and which entry a pasted line of output is about.
import { type DiagnosticInfo, diagnostics } from '../build/diagnostics.ts'
import { commands, usageFor } from '../commands.ts'
import type { Entry } from './format.ts'

type Entries = Readonly<Record<string, Entry>>

const codes = Object.entries(diagnostics) as readonly [string, DiagnosticInfo][]

// The codes and the commands a text names, as the ids of their entries.
function namedIn(text: string): readonly string[] {
  const ids = codes.map(([code]) => code).filter(code => text.includes(code))
  const run = commands.filter(({ name }) => text.includes(`bifrost-module ${name}`))
  return [...ids, ...run.map(({ name }) => `command.${name}`)]
}

export const diagnosticEntries: Entries = Object.fromEntries(
  codes.map(([code, { about, blocks, says, remedies = {}, instead }]) => [
    code,
    {
      kind: 'diagnostic',
      summary: about,
      blocks,
      says: Object.values(says),
      remedies: Object.values(remedies),
      instead,
      related: namedIn(instead),
      sources: ['modules/framework/src/build/diagnostics.ts'],
    },
  ]),
)

export const commandEntries: Entries = Object.fromEntries(
  commands.map(command => [
    `command.${command.name}`,
    {
      kind: 'command',
      summary: command.says,
      signature: usageFor(command).replace('Usage: ', ''),
      options: command.options.map(({ name, value, says }) => ({
        name: value === undefined ? name : `${name} ${value}`,
        says,
      })),
      ...(command.more === undefined ? {} : { detail: command.more }),
      related: [],
      sources: ['modules/framework/src/commands.ts'],
    },
  ]),
)

// On one line, and with an ellipsis as the dots inspect shows it as.
const flat = (text: string) => text.replaceAll('\u2026', '...').replace(/\s+/g, ' ').trim()

interface Sentence {
  readonly code: string
  readonly pattern: RegExp
  // How much of it is its own words rather than what it was about.
  readonly own: number
}

// Every sentence the build has for a code, as a pattern with anything where a {name} was. The ones
// with the most words of their own come first, so a sentence that's all one gap, near enough, only
// matches when nothing says more.
const sentences: readonly Sentence[] = codes
  .flatMap(([code, { says, remedies = {} }]) =>
    [...Object.values(says), ...Object.values(remedies)].map(text => {
      const parts = flat(text).split(/\{\w+\}/)
      const pattern = new RegExp(parts.map(RegExp.escape).join('.+?'))
      return { code, pattern, own: parts.join('').length }
    }),
  )
  .sort((one, other) => other.own - one.own)

// The entries a pasted piece of a command's output is about: whatever codes it gives, or failing
// that the code whose sentence it has, or the refusal whose words it has.
export function pasted(text: string, entries: Entries): readonly string[] {
  const given = text.toUpperCase().match(/\bBF-[A-Z]{3}-\d{3}\b/g) ?? []
  const known = [...new Set(given)].filter(code => Object.hasOwn(diagnosticEntries, code))
  if (known.length > 0) return known
  const line = flat(text)
  if (!line.includes(' ')) return []
  const sentence = sentences.find(({ pattern }) => pattern.test(line))
  if (sentence !== undefined) return [sentence.code]
  const refusal = Object.keys(entries).find(id => {
    const { kind, summary } = entries[id] as Entry
    return kind === 'refusal' && summary !== null && line.includes(flat(summary))
  })
  return refusal === undefined ? [] : [refusal]
}
