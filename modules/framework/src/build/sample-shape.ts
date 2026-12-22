// What a call's sample looks like, in the words its card and a refused sample-data.json both use:
// the key it goes under, its shape where the spec gives one, and an example that passes.
import type { Json } from '../client/calls.ts'

export interface SampleShape {
  readonly under: string
  readonly takes?: string
  readonly example: Json
  // What goes at each place of the answer, in words, where the spec gives it a shape. A place is
  // where it is from the answer: [] for an item of a list, {} for what's under a key of a map and
  // {key} for that key, and .name for a field.
  readonly expects?: { readonly [place: string]: string }
}

export function sampleSays({ under, takes, example }: SampleShape): string {
  const what = takes === undefined ? 'a value' : `${takes},`
  return `${under} takes ${what} such as ${spaced(example)}`
}

// JSON on one line, spaced as people write it so there's somewhere to wrap it.
function spaced(value: Json): string {
  if (Array.isArray(value)) return `[${value.map(spaced).join(', ')}]`
  if (typeof value !== 'object' || value === null) return JSON.stringify(value)
  const fields = Object.entries(value).map(
    ([key, each]) => `${JSON.stringify(key)}: ${spaced(each)}`,
  )
  return fields.length === 0 ? '{}' : `{ ${fields.join(', ')} }`
}
