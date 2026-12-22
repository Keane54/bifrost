// What the lock keeps of ui.json's blocks and the icons they can name, and of the signals any
// spec has. They change under the same rules as a call. A tree a module drew before has to pass
// still, so a prop can only take more than it did, and a signal can only hand a module more.
import type { Json, PropForm, SignalForm, Spec } from './spec.ts'

type Obj = { [key: string]: Json }

// Whether ui can have anything new once a release has shipped it. A module says which revision of
// ui it needs, but its build can't tell yet which revision a block, a prop or a value it draws with
// came in, so a module could use a new one and be handed to a Bifrost that refuses its tree. Before
// this can be true, the props need types that carry a revision, ModuleCompiler has to check a
// module at the revision it guarantees and at each later one, and an author needs blockAt to ask
// what a Bifrost has. The README says so to whoever is refused, under "What ui needs before it can
// grow".
export const uiCanGrow: boolean = false

export interface BlockSurface {
  props: Record<string, Json>
  required: string[]
  exactlyOne: string[]
  children: string
}

// The members a surface has only when they aren't empty, so only ui's entry says anything of them.
export interface UISurface {
  blocks?: Record<string, BlockSurface>
  icons?: string[]
  signals?: Record<string, Json>
}

// A form with its kind's name as its one key, so two forms are the same kind when their first keys
// are. A range has its numbers and not the name of the limit it ends at, so naming one changes
// nothing.
function propJson(form: PropForm): Json {
  if (typeof form === 'string') return form
  if ('text' in form) return { text: form.text, lines: form.lines === true }
  if ('line' in form) return { line: form.line }
  return 'int' in form ? { int: form.int } : { ...form }
}

const signalJson = (form: SignalForm): Json => form as Json

const isEmpty = (value: object) => Object.keys(value).length === 0

export function uiSurface(spec: Spec): UISurface {
  const surface: UISurface = {}
  if (!isEmpty(spec.blocks)) {
    surface.blocks = Object.fromEntries(
      Object.entries(spec.blocks).map(([name, block]) => [
        name,
        {
          props: Object.fromEntries(
            Object.entries(block.props).map(([prop, { form }]) => [prop, propJson(form)]),
          ),
          required: [...block.required],
          exactlyOne: [...(block.exactlyOne ?? [])],
          children: block.children,
        },
      ]),
    )
  }
  if (spec.icons.length > 0) surface.icons = [...spec.icons]
  if (!isEmpty(spec.signals)) {
    surface.signals = Object.fromEntries(
      Object.entries(spec.signals).map(([name, form]) => [name, signalJson(form)]),
    )
  }
  return surface
}

// The value limits the blocks' text props name.
export const uiLimits = (spec: Spec): string[] =>
  Object.values(spec.blocks).flatMap(block =>
    Object.values(block.props).flatMap(({ form }) =>
      typeof form === 'object' && 'text' in form ? [form.text] : [],
    ),
  )

// The surface as a fingerprint takes it, with each list whose order nothing reads sorted: the
// icons, a choice's values and a block's required and exactlyOne props.
export function unorderedUI({ blocks, icons, signals }: UISurface): UISurface {
  const sorted: UISurface = {}
  if (blocks !== undefined) {
    sorted.blocks = Object.fromEntries(
      Object.entries(blocks).map(([name, block]) => [
        name,
        {
          ...block,
          props: Object.fromEntries(
            Object.entries(block.props).map(([prop, form]) => {
              const choices = choicesOf(form)
              return [prop, choices === undefined ? form : { choice: [...choices].sort() }]
            }),
          ),
          required: [...block.required].sort(),
          exactlyOne: [...block.exactlyOne].sort(),
        },
      ]),
    )
  }
  if (icons !== undefined) sorted.icons = [...icons].sort()
  if (signals !== undefined) sorted.signals = signals
  return sorted
}

const isObj = (value: Json | undefined): value is Obj =>
  value !== undefined && value !== null && typeof value === 'object' && !Array.isArray(value)

const choicesOf = (form: Json | undefined): string[] | undefined =>
  isObj(form) && Array.isArray(form.choice) ? (form.choice as string[]) : undefined

// A signal's keys, when its value is an object of them rather than one value or a list.
const keysOf = (form: Json | undefined): Obj | undefined =>
  isObj(form) && !Object.hasOwn(form, 'list') ? form : undefined

// Each item of the surface a module can notice: a block, each of its props and each value a
// choice has, under the block and the prop as Badge.tone, an icon, a signal and each of its keys.
export function uiItems(surface: UISurface): { member: string; owner?: string; name: string }[] {
  const blocks = Object.entries(surface.blocks ?? {})
  const signals = Object.entries(surface.signals ?? {})
  return [
    ...blocks.map(([name]) => ({ member: 'blocks', name })),
    ...blocks.flatMap(([owner, { props }]) =>
      Object.keys(props).map(name => ({ member: 'props', owner, name })),
    ),
    ...blocks.flatMap(([block, { props }]) =>
      Object.entries(props).flatMap(([prop, form]) =>
        (choicesOf(form) ?? []).map(name => ({
          member: 'choices',
          owner: `${block}.${prop}`,
          name,
        })),
      ),
    ),
    ...(surface.icons ?? []).map(name => ({ member: 'icons', name })),
    ...signals.map(([name]) => ({ member: 'signals', name })),
    ...signals.flatMap(([owner, form]) =>
      Object.keys(keysOf(form) ?? {}).map(name => ({ member: 'signalKeys', owner, name })),
    ),
  ]
}

const isStrings = (value: Json | undefined): value is string[] =>
  Array.isArray(value) && value.every(item => typeof item === 'string')

const isRange = (value: Json): boolean =>
  Array.isArray(value) && value.length === 2 && value.every(end => typeof end === 'number')

function isProp(form: Json): boolean {
  if (typeof form === 'string') return true
  if (!isObj(form)) return false
  const [kind, value] = Object.entries(form)[0] ?? []
  switch (kind) {
    case 'text':
      return typeof value === 'string' && typeof form.lines === 'boolean'
    case 'choice':
      return isStrings(value)
    default:
      return value !== undefined && Object.keys(form).length === 1 && isRange(value)
  }
}

// Whether a lock's blocks and signals have the shape the comparison reads.
export const isBlock = (value: Json): boolean =>
  isObj(value) &&
  isObj(value.props) &&
  Object.values(value.props).every(isProp) &&
  isStrings(value.required) &&
  isStrings(value.exactlyOne) &&
  typeof value.children === 'string'

export const isSignal = (value: Json): boolean =>
  typeof value === 'string' ||
  (isObj(value) && Object.values(value).every(key => typeof key === 'string' || isObj(key)))

// How one prop's form compares with the one it had. most gives the value of a text prop's limit
// on each side.
interface Sides {
  was: (limit: string) => number | undefined
  is: (limit: string) => number | undefined
}

// What the new form of a prop takes away from the old: nothing, or what a line says of it.
function propCuts(before: Json, after: Json, most: Sides): string[] {
  if (typeof before === 'string' || typeof after === 'string') {
    return before === after ? [] : ['has another type now']
  }
  const was = before as Obj
  const is = after as Obj
  const [kind] = Object.keys(was)
  if (!Object.hasOwn(is, kind)) return ['has another type now']
  if (kind === 'choice') {
    const kept = is.choice as string[]
    return (was.choice as string[])
      .filter(value => !kept.includes(value))
      .map(value => `lost the choice ${value}`)
  }
  let takesAll: boolean
  if (kind === 'text') {
    const old = most.was(was.text as string)
    const now = most.is(is.text as string)
    takesAll =
      old !== undefined && now !== undefined && now >= old && (is.lines || !was.lines) === true
  } else {
    const [low, high] = was[kind] as [number, number]
    const [least, highest] = is[kind] as [number, number]
    takesAll = least <= low && highest >= high
  }
  return takesAll ? [] : ['takes less than it did']
}

// What the new blocks, icons and signals take away from the old ones.
export function uiNarrowing(old: UISurface, now: UISurface, most: Sides): string[] {
  const lines: string[] = []
  const icons = now.icons ?? []
  for (const [name, was] of Object.entries(old.blocks ?? {})) {
    const is = now.blocks?.[name]
    if (is === undefined) {
      lines.push(`the block ${name} is gone`)
      continue
    }
    for (const [prop, form] of Object.entries(was.props)) {
      const what = `${name}'s prop ${prop}`
      if (!Object.hasOwn(is.props, prop)) lines.push(`${what} is gone`)
      else lines.push(...propCuts(form, is.props[prop], most).map(cut => `${what} ${cut}`))
    }
    for (const prop of is.required.filter(each => !was.required.includes(each))) {
      lines.push(`${name}'s prop ${prop} is needed now, so what modules draw without it fails`)
    }
    // With none before, a module could draw the block with any of the props or none. With some, it
    // drew it with one of them, which still has to be enough on its own.
    const kept = was.exactlyOne.length > 0 && was.exactlyOne.every(p => is.exactlyOne.includes(p))
    if (is.exactlyOne.length > 0 && !kept) {
      lines.push(`${name} needs exactly one of ${is.exactlyOne.join(' or ')} now`)
    }
    if (is.children !== was.children && was.children !== 'none') {
      lines.push(`${name} held ${was.children} and holds ${is.children} now`)
    }
  }
  for (const icon of (old.icons ?? []).filter(each => !icons.includes(each))) {
    lines.push(`the icon ${icon} is gone`)
  }
  for (const [name, was] of Object.entries(old.signals ?? {})) {
    const is = now.signals?.[name]
    if (is === undefined) {
      lines.push(`the signal ${name} is gone`)
      continue
    }
    const before = keysOf(was)
    const after = keysOf(is)
    if (before === undefined || after === undefined) {
      if (JSON.stringify(was) !== JSON.stringify(is)) {
        lines.push(`the signal ${name} has another value now`)
      }
      continue
    }
    for (const [key, form] of Object.entries(before)) {
      const what = `the signal ${name}'s key ${key}`
      if (!Object.hasOwn(after, key)) lines.push(`${what} is gone`)
      else if (keyKind(form) !== keyKind(after[key])) lines.push(`${what} has another type now`)
      else if (isOptionalKey(after[key]) && !isOptionalKey(form)) {
        lines.push(`${what} can be left out now, where it was always there`)
      } else if (isOptionalKey(form) && !isOptionalKey(after[key])) {
        lines.push(`${what} is always there now, where an older Bifrost leaves it out`)
      }
    }
  }
  return lines
}

const isOptionalKey = (form: Json) => isObj(form) && form.optional === true
const keyKind = (form: Json) =>
  typeof form === 'string' ? form : isObj(form) && Object.hasOwn(form, 'list') ? 'list' : 'only'

// Each prop whose own form takes more than it did, for the revision summary. A value a choice gains
// has a line of its own as a new item, and so has a limit that moved.
export function uiChanges(old: UISurface, now: UISurface, most: Sides): string[] {
  const text = JSON.stringify
  return Object.entries(old.blocks ?? {}).flatMap(([name, { props }]) =>
    Object.entries(props).flatMap(([prop, was]) => {
      const is = now.blocks?.[name]?.props[prop]
      const same = is === undefined || text(is) === text(was) || choicesOf(was) !== undefined
      if (same || propCuts(was, is, most).length > 0) return []
      return [`${name}'s prop ${prop} takes more than it did`]
    }),
  )
}

// Each key a signal that was already there has now and hadn't. Every module that listens for the
// signal hears it, one built before the key too, so a person looks at whether it's still about the
// same thing.
export function newSignalKeys(old: UISurface, now: UISurface): string[] {
  return Object.entries(old.signals ?? {}).flatMap(([name, was]) => {
    const before = keysOf(was)
    if (before === undefined) return []
    return Object.keys(keysOf(now.signals?.[name] ?? null) ?? {})
      .filter(key => !Object.hasOwn(before, key))
      .map(
        key =>
          `the signal ${name}'s key ${key} is new, and every module that listens for ${name} ` +
          'hears it, so it has to be about the same thing',
      )
  })
}

// Each block that asks less of a module than it did, where no line about a new item or a prop says
// so: a prop that can be left out now, a choice between props that's gone or has another way out,
// or children where it had none.
export function uiWider(old: UISurface, now: UISurface): string[] {
  return Object.entries(old.blocks ?? {}).flatMap(([name, was]) => {
    const is = now.blocks?.[name]
    if (is === undefined) return []
    const wider =
      was.required.some(prop => !is.required.includes(prop)) ||
      (was.exactlyOne.length > 0 &&
        (is.exactlyOne.length === 0 || is.exactlyOne.some(p => !was.exactlyOne.includes(p)))) ||
      (was.children === 'none' && is.children !== 'none')
    return wider ? [`${name} allows more than it did`] : []
  })
}
