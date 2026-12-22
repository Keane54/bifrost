// Finds the entry a name means, however it's written: its id, another name it goes by, either
// without bifrost. in front or with the () of a call after it, and then any of those whatever its
// capitals. More than one id back means the name is ambiguous, and none that nothing has it.
import type { Knowledge } from './knowledge.ts'

type Names = Pick<Knowledge, 'entries' | 'aliases'>

const clean = (name: string) => name.trim().replace(/\(.*\)?$/, '')

// Each way an id is written without what says its kind, such as history for bifrost.slack.history,
// is an alias in the reference already, so only the entries kept beside it add theirs here.
function named(id: string): string[] {
  return /^(?:recipe|boundary|command)\./.test(id) ? [id, id.slice(id.indexOf('.') + 1)] : [id]
}

export function resolve(asked: string, { entries, aliases }: Names): readonly string[] {
  const name = clean(asked)
  for (const each of [name, `bifrost.${name}`]) {
    if (Object.hasOwn(entries, each)) return [each]
    if (Object.hasOwn(aliases, each)) return aliases[each] ?? []
  }
  const folded = name.toLowerCase()
  const same = (each: string) => {
    const lower = each.toLowerCase()
    return lower === folded || lower === `bifrost.${folded}`
  }
  const ids = Object.keys(entries)
    .filter(id => !id.startsWith('runtime.'))
    .filter(id => named(id).some(same))
  const others = Object.entries(aliases).flatMap(([alias, found]) => (same(alias) ? found : []))
  return [...new Set([...ids, ...others])].sort()
}

// How many letters apart two names are, for the ones closest to a name nothing has.
export function distance(one: string, other: string): number {
  let row = Array.from({ length: other.length + 1 }, (_, index) => index)
  for (const [at, letter] of [...one].entries()) {
    const next = [at + 1]
    for (const [index, against] of [...other].entries()) {
      const swapped = (row[index] ?? 0) + (letter === against ? 0 : 1)
      next.push(Math.min(swapped, (row[index + 1] ?? 0) + 1, (next[index] ?? 0) + 1))
    }
    row = next
  }
  return row.at(-1) ?? 0
}
