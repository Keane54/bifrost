// The blocks' props by name, for an author who knows the prop and not the block, or who has the
// name another kit gives it.
import type { Knowledge } from './knowledge.ts'
import { distance } from './lookup.ts'

export interface PropOn {
  readonly id: string
  readonly prop: Readonly<Record<string, unknown>>
}

// What other kits call the props the blocks have, and the ones that only make sense on a page.
const elsewhere: Readonly<Record<string, string>> = {
  onclick: 'onPress',
  ontap: 'onPress',
  onselect: 'onChange',
  oninput: 'onChange',
  onvaluechange: 'onChange',
  onchangetext: 'onChange',
  ontoggle: 'onChange',
  onenter: 'onSubmit',
  color: 'tone',
  variant: 'tone',
  spacing: 'gap',
  items: 'options',
  subtitle: 'detail',
  description: 'detail',
  maxlines: 'lines',
}
const styling = ['classname', 'class', 'css', 'sx', 'theme', 'width', 'height', 'padding', 'margin']

export type PropAnswer =
  | { readonly found: true; readonly name: string; readonly on: readonly PropOn[] }
  | {
      readonly found: false
      readonly styling: boolean
      readonly nearest?: { readonly name: string; readonly on: readonly PropOn[] }
    }

// The prop a name means, the nearest there is, or nothing when it isn't a prop's name at all.
export function propNamed(asked: string, { entries }: Knowledge): PropAnswer | undefined {
  if (!/^[A-Za-z]+$/.test(asked)) return undefined
  const on = new Map<string, PropOn[]>()
  for (const [id, { kind, props }] of Object.entries(entries)) {
    if (kind !== 'block') continue
    for (const [name, prop] of Object.entries(props as Record<string, PropOn['prop']>)) {
      on.set(name, [...(on.get(name) ?? []), { id, prop }])
    }
  }
  const names = [...on.keys()].sort()
  const folded = asked.toLowerCase()
  const name = names.find(each => each.toLowerCase() === folded)
  if (name !== undefined) return { found: true, name, on: on.get(name) ?? [] }
  if (styling.includes(folded)) return { found: false, styling: true }
  const off = (each: string) => distance(each.toLowerCase(), folded)
  const [close] = names
    .filter(each => off(each) <= 1 || (each.length > 4 && folded.startsWith(each.toLowerCase())))
    .sort((one, other) => off(one) - off(other))
  const nearest = (Object.hasOwn(elsewhere, folded) ? elsewhere[folded] : undefined) ?? close
  // A handler's name is always a prop's, even with nothing near it.
  if (nearest === undefined) {
    return /^on[A-Z]/.test(asked) ? { found: false, styling: false } : undefined
  }
  return { found: false, styling: false, nearest: { name: nearest, on: on.get(nearest) ?? [] } }
}
