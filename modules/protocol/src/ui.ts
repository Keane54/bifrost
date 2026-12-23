// What the lock keeps of ui.json's blocks and the icons they can name, and of the signals any
// spec has. They change under the same rules as a call. A tree a module drew before has to pass
// still, so a prop can only take more than it did, and a signal can only hand a module more.
import type { Json, Prop, SignalForm, Spec } from './spec.ts'

type Obj = { [key: string]: Json }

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
// nothing. Whether a text is cut to fit and whether a handler is given a string aren't on the wire,
// but a module relies on both, so they're kept too, without the name of the handler's argument.
function propJson({ form, gives, ...prop }: Prop): Json {
  const cut = prop.cut === true
  if (form === 'handler' && gives !== undefined) return { handler: 'string' }
  if (typeof form === 'string') return form
  if ('text' in form) return { text: form.text, lines: form.lines === true, cut }
  if ('line' in form) return { line: form.line, cut }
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
            Object.entries(block.props).map(([name, prop]) => [name, propJson(prop)]),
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
    case 'handler':
      return value === 'string' && Object.keys(form).length === 1
    case 'text':
      return (
        typeof value === 'string' &&
        typeof form.lines === 'boolean' &&
        typeof form.cut === 'boolean'
      )
    case 'line':
      return isRange(value) && typeof form.cut === 'boolean'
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
  const [gave, gives] = [before, after].map(isGiven)
  if (gave !== undefined && gives !== undefined) {
    if (gave === gives) return []
    return [
      gives
        ? 'gives its handler a value now, where an older Bifrost gives it nothing'
        : 'gives its handler nothing now, where it gave it a value',
    ]
  }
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
  const lines = takesAll ? [] : ['takes less than it did']
  if (is.cut === was.cut) return lines
  return [
    ...lines,
    is.cut === true
      ? 'is cut to fit now, so a module can lose some of it and not hear, add a new prop instead'
      : "isn't cut to fit now, so one that's too long is refused",
  ]
}

// Whether a handler is given a value, or undefined for a prop that isn't one.
function isGiven(form: Json): boolean | undefined {
  if (form === 'handler') return false
  return isObj(form) && Object.hasOwn(form, 'handler') ? true : undefined
}

// What a block that shipped takes or lets go now, where the build has no way to tell a module that
// an older Bifrost doesn't. A new block, prop, choice or icon has a type that says when it came,
// but a number is a number whatever its range, and there's nothing to ask about a prop that isn't
// given. So these are never let in, whatever else ui can gain. moved says whether a cap a module
// can read went from the one value to the other, as a range that ends at it goes up with it.
export function uiLoosened(
  old: UISurface,
  now: UISurface,
  most: Sides,
  moved: (from: number, to: number) => boolean,
): string[] {
  const lines: string[] = []
  for (const [name, was] of Object.entries(old.blocks ?? {})) {
    const is = now.blocks?.[name]
    if (is === undefined) continue
    for (const [prop, before] of Object.entries(was.props)) {
      const after = is.props[prop]
      if (after === undefined || !takesMore(before, after, most)) continue
      const [from, to] = [rangeOf(before), rangeOf(after)]
      if (from !== undefined && to?.[0] === from[0] && moved(from[1], to[1])) continue
      lines.push(
        `${name}'s prop ${prop} takes more than it did, and a build can't warn an author that ` +
          'an older Bifrost refuses the new values. Add a new prop for it instead',
      )
    }
    for (const prop of was.required.filter(each => !is.required.includes(each))) {
      if (!Object.hasOwn(is.props, prop)) continue
      lines.push(
        `${name}'s prop ${prop} can be left out now, and a module has no way to ask whether an ` +
          'older Bifrost lets it. Leave it in required, or make another block',
      )
    }
    if (was.exactlyOne.length === 0) continue
    const either = was.exactlyOne.join(' or ')
    const others = is.exactlyOne.filter(each => !was.exactlyOne.includes(each))
    const says = [
      ...(is.exactlyOne.length === 0 ? [`${name} doesn't need one of ${either} now`] : []),
      ...others.map(prop => `${name} takes ${prop} in place of ${either} now`),
    ]
    lines.push(
      ...says.map(
        line =>
          `${line}, and a module has no way to ask whether an older Bifrost does. Leave ` +
          'exactlyOne as it was, or make another block',
      ),
    )
  }
  return lines
}

// Whether a prop that was already there takes more than it did. A choice's values are items of
// their own, so one it gained isn't this.
const takesMore = (before: Json, after: Json, most: Sides): boolean =>
  JSON.stringify(after) !== JSON.stringify(before) &&
  choicesOf(before) === undefined &&
  propCuts(before, after, most).length === 0

// The ends of a prop that's a line, a number or a list of options.
function rangeOf(form: Json): readonly [number, number] | undefined {
  const [value] = isObj(form) ? Object.values(form) : []
  return value !== undefined && isRange(value) ? (value as [number, number]) : undefined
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
  return Object.entries(old.blocks ?? {}).flatMap(([name, { props }]) =>
    Object.entries(props).flatMap(([prop, was]) => {
      const is = now.blocks?.[name]?.props[prop]
      if (is === undefined || !takesMore(was, is, most)) return []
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
