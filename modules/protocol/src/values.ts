// Checks a JSON value against a form, so a spec's sample values and its examples' args and answers
// have the shapes the spec says, and a slip in an example shows up when the spec is checked rather
// than as a puzzling failure when the examples run. It's the checker's own reading of the forms.
// The generated parse and wire code on each side, and the examples run through both, stay what
// counts.

import type { PatternAtom, RangeLimits } from './pattern.ts'
import { countRange } from './pattern.ts'
import type { Field, ValueForm } from './spec.ts'

// What a form can name: the spec's formats, enums and types, and the limits it and core.json
// have, value limits by their number and range limits by their ends.
export interface Forms {
  formats: ReadonlyMap<string, PatternAtom[]>
  enums: ReadonlyMap<string, readonly string[]>
  types: ReadonlyMap<string, Readonly<Record<string, Field>>>
  values: ReadonlyMap<string, number>
  ranges: RangeLimits
}

// read is a value Bifrost reads, an arg or a sample file's answer, which it cleans and cuts where
// the form says. given is a value Bifrost gives a module, which is already cleaned and cut.
export type Way = 'read' | 'given'

export interface ValueProblem {
  at: (string | number)[]
  message: string
}

type Obj = Record<string, unknown>

const isObject = (value: unknown): value is Obj =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

const formKeys = [
  'format',
  'type',
  'int',
  'text',
  'clean',
  'kept',
  'list',
  'nullable',
  'oneOf',
  'map',
] as const

// The most combining marks one character can carry in a text a module sends (maxMarksPerCharacter
// in Bifrost).
const marksMost = 4

// The first problem with the value, or undefined when it has the form's shape.
export function valueProblem(
  forms: Forms,
  form: ValueForm,
  value: unknown,
  way: Way,
): ValueProblem | undefined {
  return new ValueCheck(forms, way).check(form, value, [])
}

class ValueCheck {
  private readonly forms: Forms
  private readonly way: Way

  constructor(forms: Forms, way: Way) {
    this.forms = forms
    this.way = way
  }

  check(form: ValueForm, value: unknown, at: (string | number)[]): ValueProblem | undefined {
    const fail = (message: string) => ({ at, message })
    if (typeof form === 'string') return this.named(form, value, at)
    const key = formKeys.find(each => Object.hasOwn(form, each))
    const object = form as unknown as Obj
    switch (key) {
      case 'format':
        return this.named(object.format as string, value, at)
      case 'type':
        return this.named(object.type as string, value, at)
      case 'int': {
        const given = object.int
        const range = typeof given === 'string' ? this.forms.ranges.get(given) : given
        if (!Array.isArray(range)) return undefined
        if (
          !Number.isSafeInteger(value) ||
          (value as number) < range[0] ||
          (value as number) > range[1]
        ) {
          return fail(`needs to be a whole number from ${range[0]} to ${range[1]}`)
        }
        return undefined
      }
      case 'text':
        return this.text(object, value, at)
      case 'clean': {
        if (typeof value !== 'string') return fail('needs to be a string')
        const clean = cleanText(value, object.lines === true)
        const most = this.forms.values.get(object.clean as string)
        if (most !== undefined && clean.length > most) {
          return fail(`needs to be at most ${most} UTF-16 units once it's cleaned`)
        }
        if (object.notBlank === true && isBlank(clean)) return fail("can't be blank")
        return undefined
      }
      case 'kept':
        return this.kept(object, value, at)
      case 'list':
        return this.list(object, value, at)
      case 'nullable':
        return value === null ? undefined : this.check(object.nullable as ValueForm, value, at)
      case 'oneOf': {
        const names = object.oneOf as string[]
        const keys = isObject(value) ? Object.keys(value).sort().join(',') : undefined
        const type = names.find(
          name =>
            Object.keys(this.forms.types.get(name) ?? {})
              .sort()
              .join(',') === keys,
        )
        if (type === undefined) return fail(`needs to be ${names.join(' or ')}`)
        return this.named(type, value, at)
      }
      case 'map':
        return this.map(object.map as { key: string; value: ValueForm }, value, at)
      default:
        return undefined
    }
  }

  private named(name: string, value: unknown, at: (string | number)[]) {
    const fail = (message: string) => ({ at, message })
    switch (name) {
      case 'json':
        return undefined
      case 'null':
        return value === null ? undefined : fail('needs to be null')
      case 'bool':
        return typeof value === 'boolean' ? undefined : fail('needs to be true or false')
      case 'string':
        return typeof value === 'string' ? undefined : fail('needs to be a string')
      case 'time':
        return Number.isSafeInteger(value) && (value as number) >= 0
          ? undefined
          : fail('needs to be a time, in whole milliseconds since 1970')
    }
    const atoms = this.forms.formats.get(name)
    if (atoms !== undefined) {
      return typeof value === 'string' && matches(atoms, this.forms.ranges, value)
        ? undefined
        : fail(`needs to be a string of the format "${name}"`)
    }
    const values = this.forms.enums.get(name)
    if (values !== undefined) {
      return typeof value === 'string' && values.includes(value)
        ? undefined
        : fail(`needs to be one of ${name}'s values`)
    }
    const fields = this.forms.types.get(name)
    if (fields === undefined) return undefined
    if (!isObject(value)) return fail(`needs to be a ${name} object`)
    const extra = Object.keys(value).find(key => !Object.hasOwn(fields, key))
    if (extra !== undefined) return { at: [...at, extra], message: `isn't a field of ${name}` }
    for (const [field, form] of Object.entries(fields)) {
      if (!Object.hasOwn(value, field)) return fail(`needs "${field}", a field of ${name}`)
      const problem = this.check(form, value[field], [...at, field])
      if (problem !== undefined) return problem
    }
    return undefined
  }

  // Text a call sends is refused rather than cleaned, so it's checked the same either way.
  private text(form: Obj, value: unknown, at: (string | number)[]) {
    const fail = (message: string) => ({ at, message })
    if (typeof value !== 'string') return fail('needs to be a string')
    const min = typeof form.min === 'number' ? form.min : 1
    const max = this.forms.values.get(form.text as string)
    if (value.length < min || (max !== undefined && value.length > max)) {
      return fail(`needs to be ${min} to ${max ?? 'any number of'} UTF-16 units long`)
    }
    const allowed = typeof form.lines === 'string' ? form.lines : ''
    const hidden = [...value].find(char => isHidden(code(char)) && !allowed.includes(char))
    if (hidden !== undefined) return fail(`holds ${codePoint(hidden)}, which this text can't hold`)
    if (hasStackedMarks(value)) return fail(`piles more than ${marksMost} marks on a character`)
    return undefined
  }

  // Text Bifrost hands out. A value it reads is cleaned, trimmed and cut, so it only has to be a
  // string that isn't then empty when it's trimmed. A value it gives has been through that
  // already.
  private kept(form: Obj, value: unknown, at: (string | number)[]) {
    const fail = (message: string) => ({ at, message })
    if (typeof value !== 'string') return fail('needs to be a string')
    const lines = form.lines === true
    if (this.way === 'read') {
      return form.trim === true && trimmed(cleanText(value, lines)) === ''
        ? fail("can't be blank")
        : undefined
    }
    const most = form.kept as number
    if (value.length > most) return fail(`needs to be at most ${most} UTF-16 units`)
    if (cleanText(value, lines) !== value) return fail('needs to be cleaned already')
    if (form.trim === true && (value === '' || trimmed(value) !== value)) {
      return fail('needs to be trimmed already, and not empty')
    }
    return undefined
  }

  private list(form: Obj, value: unknown, at: (string | number)[]) {
    if (!Array.isArray(value)) return { at, message: 'needs to be a list' }
    const most = typeof form.most === 'string' ? this.forms.values.get(form.most) : form.most
    if (typeof most === 'number' && value.length > most) {
      return { at, message: `can hold at most ${most} items` }
    }
    for (const [place, item] of value.entries()) {
      const problem = this.check(form.list as ValueForm, item, [...at, place])
      if (problem !== undefined) return problem
    }
    if (typeof form.unique !== 'string') return undefined
    const field = form.unique
    const seen = new Map<string, number>()
    for (const [place, item] of value.entries()) {
      const key = JSON.stringify((item as Obj)[field])
      const earlier = seen.get(key)
      if (earlier !== undefined) {
        return { at: [...at, place], message: `has the same ${field} as item ${earlier}` }
      }
      seen.set(key, place)
    }
    return undefined
  }

  private map(form: { key: string; value: ValueForm }, value: unknown, at: (string | number)[]) {
    if (!isObject(value)) return { at, message: 'needs to be an object' }
    const formats = form.key.split('/')
    for (const [key, item] of Object.entries(value)) {
      const parts = key.split('/')
      const good =
        parts.length === formats.length &&
        parts.every((part, place) => {
          const atoms = this.forms.formats.get(formats[place])
          return atoms === undefined || matches(atoms, this.forms.ranges, part)
        })
      if (!good) return { at: [...at, key], message: `isn't a key of the form "${form.key}"` }
      const problem = this.check(form.value, item, [...at, key])
      if (problem !== undefined) return problem
    }
    return undefined
  }
}

// True when the text wholly matches the atoms. Each atom takes as many characters as it can,
// which is the only way such a pattern can match, as the grammar refuses one with two ways. It
// reads UTF-16 units, and every atom is ASCII, so a unit outside ASCII never matches, just as a
// byte outside ASCII never does in Swift.
export function matches(atoms: PatternAtom[], limits: RangeLimits, text: string): boolean {
  let at = 0
  for (const atom of atoms) {
    const [min, max] = countRange(atom.count, limits)
    let taken = 0
    while (taken < max && at < text.length && inRanges(atom.ranges, text.charCodeAt(at))) {
      at += 1
      taken += 1
    }
    if (taken < min) return false
  }
  return at === text.length
}

const inRanges = (ranges: [number, number][], unit: number) =>
  ranges.some(([low, high]) => unit >= low && unit <= high)

// The characters Bifrost refuses in any text a module sends and takes out of any text it hands
// one (isUnsafeInText in BifrostSessions' Rules.swift): C0 with the tab and LF, DEL and C1, the
// line and paragraph separators, the bidi controls and marks, and the default-ignorable
// characters that show nothing.
export const hiddenRanges: readonly (readonly [number, number])[] = [
  [0x00, 0x1f],
  [0x7f, 0x9f],
  [0x00ad, 0x00ad],
  [0x034f, 0x034f],
  [0x061c, 0x061c],
  [0x115f, 0x1160],
  [0x17b4, 0x17b5],
  [0x180e, 0x180e],
  [0x200b, 0x200b],
  [0x200e, 0x200f],
  [0x2028, 0x2029],
  [0x202a, 0x202e],
  [0x2060, 0x206f],
  [0x3164, 0x3164],
  [0xfeff, 0xfeff],
  [0xffa0, 0xffa0],
  [0xfff9, 0xfffb],
  [0x1bca0, 0x1bca3],
  [0x1d173, 0x1d17a],
  [0xe0000, 0xe007f],
]

export const isHidden = (point: number) =>
  hiddenRanges.some(([low, high]) => point >= low && point <= high)

const code = (char: string) => char.codePointAt(0) ?? 0

export const codePoint = (char: string) =>
  `U+${code(char).toString(16).toUpperCase().padStart(4, '0')}`

// The text with every hidden character taken out, apart from the tab and LF with lines, as
// Bifrost's cleanText leaves it.
function cleanText(text: string, lines: boolean): string {
  let kept = ''
  for (const char of text) {
    if (!isHidden(code(char)) || (lines && (char === '\n' || char === '\t'))) kept += char
  }
  return kept
}

const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
const marks = /[\p{Mn}\p{Me}]/gu
const blank = /^[\p{White_Space}\p{Default_Ignorable_Code_Point}]*$/u
const startsWithSpace = /^\p{White_Space}/u

function hasStackedMarks(text: string): boolean {
  for (const { segment } of characters.segment(text)) {
    if ((segment.match(marks)?.length ?? 0) > marksMost) return true
  }
  return false
}

function isBlank(text: string): boolean {
  return blank.test(text)
}

// The text without the characters at either end whose first scalar is white space, as Swift's
// trimmed() leaves it.
function trimmed(text: string): string {
  const parts = Array.from(characters.segment(text), part => part.segment)
  let start = 0
  let end = parts.length
  while (start < end && startsWithSpace.test(parts[start] ?? '')) start += 1
  while (end > start && startsWithSpace.test(parts[end - 1] ?? '')) end -= 1
  return parts.slice(start, end).join('')
}
