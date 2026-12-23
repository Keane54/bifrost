// Where a refused answer in sample-data.json is wrong, and what goes there. The generated check
// only says whether it takes an answer, so this puts one piece of the refused answer at a time
// into the call's own example, which passes, and asks it again: the piece that stops the example
// passing is the one at fault. That way nothing here has rules of its own, and what goes at each
// place is in the generated sampleShapes too. testing/check-answer.ts finds what's wrong with a
// test's answer the same way, in words of its own. When no piece is wrong by itself, as in a list
// that has the same channel twice, it's whatever holds them.
import type { SampleShape } from './sample-shape.ts'

export interface Place {
  // The path of the key at fault from the top of the file, such as calls["slack.channels"][0].id.
  readonly path: string
  // What goes there, in words, such as a Slack channel ID.
  readonly expected: string
}

type Fields = Readonly<Record<string, unknown>>
type Takes = (value: unknown) => boolean

export const isObject = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// A key of the author's in a path, quoted as JSON has it, with anything outside ASCII as an escape,
// as it goes to a terminal, and cut to the longest a refusal shows.
export const keyed = (key: string, most: number): string =>
  `[${JSON.stringify(key.slice(0, most)).replace(
    /[^ -~]/g,
    unit => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`,
  )}]`

export function placeIn(
  value: unknown,
  { under, example, expects }: SampleShape,
  takes: Takes,
  longestKey: number,
): Place | undefined {
  if (expects === undefined) return undefined
  const fieldsAt = (place: string) =>
    Object.keys(expects)
      .filter(each => each.startsWith(`${place}.`))
      .map(each => each.slice(place.length + 1))
      .filter(each => !/[.[{]/.test(each))

  const find = (
    value: unknown,
    good: unknown,
    place: string,
    path: string,
    takes: Takes,
  ): Place => {
    const here = { path, expected: expects[place] ?? '' }
    if (Array.isArray(value) && Array.isArray(good)) {
      const at = value.findIndex(each => !takes([each]))
      if (at < 0) return here
      return find(value[at], good[0], `${place}[]`, `${path}[${at}]`, each => takes([each]))
    }
    if (!isObject(value) || !isObject(good)) return here
    const [first] = Object.entries(good)
    if (Object.hasOwn(expects, `${place}{}`) && first !== undefined) {
      const [goodKey, goodItem] = first
      for (const [name, each] of Object.entries(value)) {
        const inside = `${path}${keyed(name, longestKey)}`
        if (!takes({ [name]: goodItem })) {
          return { path: inside, expected: expects[`${place}{key}`] ?? '' }
        }
        const under = (item: unknown) => takes({ [goodKey]: item })
        if (!under(each)) return find(each, goodItem, `${place}{}`, inside, under)
      }
      return here
    }
    const names = fieldsAt(place)
    // A key the answer hasn't got, or one it can't do without, is the object's fault.
    if (Object.keys(value).some(name => !names.includes(name))) return here
    const missing = names.filter(name => !Object.hasOwn(value, name))
    const without = (gone: string) =>
      Object.fromEntries(Object.entries(good).filter(([name]) => name !== gone))
    if (missing.some(name => !takes(without(name)))) return here
    for (const name of names.filter(name => Object.hasOwn(value, name))) {
      const inside = `${place}.${name}`
      const within = (each: unknown) => takes({ ...good, [name]: each })
      if (within(value[name])) continue
      return find(
        value[name],
        likely(good, name, fieldsAt(inside)),
        inside,
        `${path}.${name}`,
        within,
      )
    }
    return here
  }
  return find(value, example, '', under, takes)
}

// The example's value for a field, or when that's null, a neighbour's with the same fields, as the
// weekly window's is the shape of the five hour one.
function likely(good: Fields, name: string, fields: readonly string[]): unknown {
  if (good[name] !== null || fields.length === 0) return good[name]
  return Object.values(good).find(
    each => isObject(each) && Object.keys(each).join() === fields.join(),
  )
}
