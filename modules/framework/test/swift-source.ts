// Reads values out of Bifrost's Swift source as text, so a test can hold the framework's copy of a
// Heimdall rule to the Swift without the value typed in twice. It knows only the Swift those files
// use for their values: let lines, numbers, strings with Unicode escapes, arrays and sets,
// dictionaries, closed ranges, products, calls with labels, enum cases and the fields of a few
// known values. Anything else throws with
// the file and the line it couldn't read, so a reformat of the Swift fails the test loudly rather
// than leaving it checking nothing.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

const REPO = join(import.meta.dirname, '..', '..', '..')
const SOURCES = 'Packages/Bifrost/Sources'

export interface SwiftFile {
  // The path from the top of the repo, which every error names.
  readonly name: string
  readonly text: string
}

// A file below Packages/Bifrost/Sources, such as 'Heimdall/Model/Blocks.swift'.
export function readSwift(path: string): SwiftFile {
  const name = `${SOURCES}/${path}`
  return { name, text: readFileSync(join(REPO, name), 'utf8') }
}

// Some Swift that isn't on disk, for a test of the reader itself.
export function swiftFile(name: string, text: string): SwiftFile {
  return { name, text }
}

function fail(file: SwiftFile, line: number, what: string): never {
  throw new Error(`${file.name}:${line}: couldn't read ${what}`)
}

function lineAt(file: SwiftFile, offset: number): number {
  return file.text.slice(0, offset).split('\n').length
}

// A closed range such as 1...64.
export class SwiftRange {
  readonly lowerBound: number
  readonly upperBound: number
  constructor(lowerBound: number, upperBound: number) {
    this.lowerBound = lowerBound
    this.upperBound = upperBound
  }
}

export interface SwiftArgument {
  readonly label: string | null
  readonly value: SwiftValue
}

// An enum case such as .icon, or one with arguments such as .text(max: 200, lines: false).
export class SwiftCase {
  readonly name: string
  // null when the case is named with no arguments.
  readonly args: readonly SwiftArgument[] | null
  readonly line: number
  constructor(name: string, args: readonly SwiftArgument[] | null, line: number) {
    this.name = name
    this.args = args
    this.line = line
  }
}

// A type's initialiser, such as BlockSchema(...) or ModuleLimits(...).
export class SwiftCall {
  readonly name: string
  readonly args: readonly SwiftArgument[]
  readonly line: number
  constructor(name: string, args: readonly SwiftArgument[], line: number) {
    this.name = name
    this.args = args
    this.line = line
  }
}

export class SwiftDictionary {
  readonly entries: ReadonlyMap<string, SwiftValue>
  constructor(entries: ReadonlyMap<string, SwiftValue>) {
    this.entries = entries
  }
}

// A value whose fields an expression can read, such as limits.shortText, once readFields has made
// it from a call.
export class SwiftFields {
  readonly fields: ReadonlyMap<string, SwiftValue>
  constructor(fields: ReadonlyMap<string, SwiftValue>) {
    this.fields = fields
  }
}

export type SwiftValue =
  | number
  | string
  | boolean
  | readonly SwiftValue[]
  | SwiftRange
  | SwiftCase
  | SwiftCall
  | SwiftDictionary
  | SwiftFields

type SwiftFunction = (args: readonly SwiftArgument[], line: number) => SwiftValue

// Stands for a type whose members are enum cases, so PropType.text(...) reads as .text(...).
export const enumType = Symbol('enumType')

type Named = SwiftValue | SwiftFunction | typeof enumType

// The names an expression can use besides true, false, Int(...) and Int32.max, which it always can.
export type Environment = Readonly<Record<string, Named>>

const int32 = new SwiftFields(new Map([['max', 2_147_483_647]]))

function lookUp(environment: Environment, name: string): Named | undefined {
  if (Object.hasOwn(environment, name)) return environment[name]
  return name === 'Int32' ? int32 : undefined
}

interface Token {
  readonly kind: 'number' | 'string' | 'name' | 'mark'
  readonly text: string
  readonly value: number | string
  readonly line: number
}

const SKIP = /(?:[ \t\r\n]+|\/\/[^\n]*|\/\*[\s\S]*?\*\/)+/y
const HEX = /0x[0-9A-Fa-f_]+/y
const DECIMAL = /[0-9][0-9_]*/y
const NAME = /[A-Za-z_][A-Za-z0-9_]*/y
// A string on one line whose only escapes are Unicode ones such as \u{200B}. Any other escape or
// an interpolation is more than any reader needs.
const STRING = /"((?:[^"\\\n]|\\u\{[0-9A-Fa-f]{1,6}\})*)"/y
const UNICODE_ESCAPE = /\\u\{([0-9A-Fa-f]+)\}/g
const MARK = /\.\.\.|\.\.<|->|[^\sA-Za-z0-9_"]/y

function match(pattern: RegExp, text: string, offset: number): RegExpExecArray | null {
  pattern.lastIndex = offset
  return pattern.exec(text)
}

// Reads tokens one at a time from an offset in a file, skipping spaces and comments, so it never
// looks at the parts of a file no reader asked for.
class Tokens {
  readonly file: SwiftFile
  private offset: number
  private line: number
  private readonly ahead: Token[] = []
  // The line of the last token taken, for an error about what comes after it.
  last: number

  constructor(file: SwiftFile, offset: number) {
    this.file = file
    this.offset = offset
    this.line = lineAt(file, offset)
    this.last = this.line
  }

  peek(index = 0): Token | null {
    while (this.ahead.length <= index) {
      const token = this.read()
      if (token === null) return null
      this.ahead.push(token)
    }
    return this.ahead[index] ?? null
  }

  next(what: string): Token {
    const token = this.peek()
    if (token === null) return fail(this.file, this.line, `${what} before the end of the file`)
    this.ahead.shift()
    this.last = token.line
    return token
  }

  expect(text: string): Token {
    const token = this.next(`"${text}"`)
    if (token.text !== text) fail(this.file, token.line, `"${token.text}" where "${text}" goes`)
    return token
  }

  isNext(text: string): boolean {
    return this.peek()?.text === text
  }

  private read(): Token | null {
    const text = this.file.text
    const skipped = match(SKIP, text, this.offset)?.[0] ?? ''
    this.line += skipped.split('\n').length - 1
    this.offset += skipped.length
    if (this.offset >= text.length) return null
    const line = this.line
    const hex = match(HEX, text, this.offset)?.[0]
    const decimal = match(DECIMAL, text, this.offset)?.[0]
    const name = match(NAME, text, this.offset)?.[0]
    const string = match(STRING, text, this.offset)
    const mark = match(MARK, text, this.offset)?.[0]
    let token: Token
    if (hex !== undefined) {
      const value = parseInt(hex.slice(2).replaceAll('_', ''), 16)
      token = { kind: 'number', text: hex, value, line }
    } else if (decimal !== undefined) {
      token = { kind: 'number', text: decimal, value: Number(decimal.replaceAll('_', '')), line }
    } else if (name !== undefined) {
      token = { kind: 'name', text: name, value: name, line }
    } else if (string !== null) {
      const value = (string[1] ?? '').replace(UNICODE_ESCAPE, (_, hex: string) =>
        String.fromCodePoint(parseInt(hex, 16)),
      )
      token = { kind: 'string', text: string[0], value, line }
    } else if (mark !== undefined) {
      token = { kind: 'mark', text: mark, value: mark, line }
    } else {
      return fail(this.file, line, 'a string with an escape or on more than one line')
    }
    this.offset += token.text.length
    return token
  }
}

// One expression, such as 4 * 1_048_576, .int(1...limits.fieldMax) or a dictionary of them.
function expression(tokens: Tokens, environment: Environment): SwiftValue {
  const start = product(tokens, environment)
  if (!tokens.isNext('...')) return start
  const line = tokens.next('a range').line
  const end = product(tokens, environment)
  if (typeof start !== 'number' || typeof end !== 'number') {
    fail(tokens.file, line, "a range whose ends aren't both whole numbers")
  }
  return new SwiftRange(start, end)
}

function product(tokens: Tokens, environment: Environment): SwiftValue {
  let value = postfix(tokens, environment)
  while (tokens.isNext('*')) {
    const line = tokens.next('a product').line
    const right = postfix(tokens, environment)
    if (typeof value !== 'number' || typeof right !== 'number') {
      fail(tokens.file, line, 'a product of anything but numbers')
    }
    value *= right
  }
  return value
}

function postfix(tokens: Tokens, environment: Environment): SwiftValue {
  let value = primary(tokens, environment)
  for (;;) {
    const token = tokens.peek()
    if (token?.text === '.') {
      tokens.next('a member')
      value = member(tokens.file, value, tokens.next('a member'))
    } else if (token?.text === '(' && token.line === tokens.last) {
      const line = tokens.next('a call').line
      value = call(tokens.file, value, args(tokens, environment), line)
    } else {
      break
    }
  }
  if (typeof value === 'function' || value === enumType) {
    return fail(tokens.file, tokens.last, 'a type where a value goes')
  }
  return value
}

function member(file: SwiftFile, base: Named, name: Token): Named {
  if (name.kind !== 'name') return fail(file, name.line, `the member ".${name.text}"`)
  if (base === enumType) return new SwiftCase(name.text, null, name.line)
  if (base instanceof SwiftFields) {
    const field = base.fields.get(name.text)
    if (field !== undefined) return field
  }
  if (base instanceof SwiftRange && name.text === 'lowerBound') return base.lowerBound
  if (base instanceof SwiftRange && name.text === 'upperBound') return base.upperBound
  return fail(file, name.line, `the member ".${name.text}"`)
}

function call(file: SwiftFile, base: Named, list: SwiftArgument[], line: number): Named {
  if (typeof base === 'function') return base(list, line)
  if (base instanceof SwiftCase && base.args === null) return new SwiftCase(base.name, list, line)
  return fail(file, line, "a call of something that isn't a case or a type")
}

function args(tokens: Tokens, environment: Environment): SwiftArgument[] {
  const list: SwiftArgument[] = []
  while (!tokens.isNext(')')) {
    let label: string | null = null
    if (tokens.peek()?.kind === 'name' && tokens.peek(1)?.text === ':') {
      label = tokens.next('a label').text
      tokens.expect(':')
    }
    list.push({ label, value: expression(tokens, environment) })
    if (!tokens.isNext(',')) break
    tokens.next('a comma')
  }
  tokens.expect(')')
  return list
}

function primary(tokens: Tokens, environment: Environment): Named {
  const token = tokens.next('a value')
  if (token.kind === 'number' || token.kind === 'string') return token.value
  if (token.text === 'true' || token.text === 'false') return token.text === 'true'
  if (token.text === '.') {
    const name = tokens.next('a case')
    if (name.kind !== 'name') return fail(tokens.file, name.line, `the case ".${name.text}"`)
    return new SwiftCase(name.text, null, name.line)
  }
  if (token.text === '[') return collection(tokens, environment)
  if (token.kind === 'name') {
    const known = lookUp(environment, token.text)
    if (known !== undefined) return known
    if (token.text === 'Int') return intOf(tokens.file)
    if (/^[A-Z]/.test(token.text) && tokens.isNext('(')) {
      return (list: readonly SwiftArgument[], line: number) => new SwiftCall(token.text, list, line)
    }
  }
  return fail(tokens.file, token.line, `"${token.text}"`)
}

function intOf(file: SwiftFile): SwiftFunction {
  return (list, line) => {
    const only = list[0]
    if (list.length !== 1 || only?.label !== null || typeof only.value !== 'number') {
      return fail(file, line, 'an Int(...) of anything but one whole number')
    }
    return only.value
  }
}

// An array such as ["a", "b"], a dictionary such as ["gap": gap], or [:] for an empty one.
function collection(tokens: Tokens, environment: Environment): SwiftValue {
  if (tokens.isNext(':')) {
    tokens.next('an empty dictionary')
    tokens.expect(']')
    return new SwiftDictionary(new Map())
  }
  const items: SwiftValue[] = []
  const entries = new Map<string, SwiftValue>()
  while (!tokens.isNext(']')) {
    const line = tokens.peek()?.line ?? tokens.last
    const value = expression(tokens, environment)
    if (tokens.isNext(':')) {
      tokens.next('a key')
      if (typeof value !== 'string' || entries.has(value) || items.length > 0) {
        fail(tokens.file, line, 'a dictionary key')
      }
      entries.set(value, expression(tokens, environment))
    } else {
      if (entries.size > 0) fail(tokens.file, line, 'a dictionary entry with no key')
      items.push(value)
    }
    if (!tokens.isNext(',')) break
    tokens.next('a comma')
  }
  tokens.expect(']')
  return entries.size > 0 ? new SwiftDictionary(entries) : items
}

// An expression with nothing else after it on its last line, so a value the reader only half
// understood fails rather than being cut short.
function wholeExpression(tokens: Tokens, environment: Environment): SwiftValue {
  const value = expression(tokens, environment)
  const after = tokens.peek()
  if (after !== null && after.line === tokens.last && after.text !== '}') {
    fail(tokens.file, after.line, `"${after.text}" after the value`)
  }
  return value
}

// Where the one let with this name starts its value, and its line.
function locateLet(file: SwiftFile, name: string): { offset: number; line: number } {
  const modifiers = '(?:(?:package|public|private|fileprivate|internal|static)[ \\t]+)*'
  const pattern = new RegExp(`^[ \\t]*${modifiers}let[ \\t]+${name}\\b[^=\\n]*=`, 'gm')
  const found = [...file.text.matchAll(pattern)]
  const first = found[0]
  if (first === undefined) throw new Error(`${file.name}: couldn't find a let named ${name}`)
  const lines = found.map(each => lineAt(file, each.index))
  if (found.length > 1) throw new Error(`${file.name}:${lines.join(',')}: more than one ${name}`)
  return { offset: first.index + first[0].length, line: lines[0] ?? 0 }
}

// The value of the one let with this name in the file, such as wireIDs or callsInFlight.
export function findLet(file: SwiftFile, name: string, environment: Environment = {}): SwiftValue {
  return wholeExpression(new Tokens(file, locateLet(file, name).offset), environment)
}

// The matches of a pattern in one part of a file, from where start first appears to where end
// next appears after it, such as one function or one case of a switch, for a rule that's code
// rather than a value. It throws with the file and line when it can't find that part. Pass what,
// a few words for what the pattern finds, when it has to match at least once, and it throws then
// too if nothing matches. The pattern needs the g flag.
export function matchesBetween(
  file: SwiftFile,
  start: string,
  end: string,
  pattern: RegExp,
  what?: string,
): RegExpExecArray[] {
  const from = file.text.indexOf(start)
  if (from < 0) throw new Error(`${file.name}: couldn't find ${start}`)
  const to = file.text.indexOf(end, from + start.length)
  if (to < 0) fail(file, lineAt(file, from), `where ${start} ends`)
  const found = [...file.text.slice(from, to).matchAll(pattern)]
  if (what !== undefined && found.length === 0) fail(file, lineAt(file, from), what)
  return found
}

// The text each case gives in a switch of strings, such as ManifestRefusal.text, between where
// start first appears and where end next appears after it. A text can go over more than one line
// joined with +, an interpolation such as \(id) comes back as {id}, an escaped quote as a quote,
// and a Unicode escape such as \u{2013} as its character. A case with a text this can't read, such
// as one with any other escape, is left out, so the test that compares the texts fails.
export function readCaseTexts(file: SwiftFile, start: string, end: string): Map<string, string> {
  const piece = String.raw`"((?:[^"\\\n]|\\"|\\\(\w+\)|\\u\{[0-9A-Fa-f]{1,6}\})*)"`
  const joined = String.raw`((?:${piece}\s*\+?\s*)+)`
  const pattern = new RegExp(String.raw`case \.(\w+)(?:\(let \w+\))?:\s*${joined}`, 'g')
  const texts = new Map<string, string>()
  for (const found of matchesBetween(file, start, end, pattern, 'any case with a text')) {
    const pieces = [...(found[2] ?? '').matchAll(new RegExp(piece, 'g'))].map(each => each[1])
    const character = (_: string, hex: string) => String.fromCodePoint(parseInt(hex, 16))
    const text = pieces
      .join('')
      .replace(/\\\((\w+)\)/g, '{$1}')
      .replace(/\\u\{([0-9A-Fa-f]+)\}/g, character)
      .replace(/\\"/g, '"')
    texts.set(found[1] ?? '', text)
  }
  return texts
}

// The strings of an array or set literal, such as ModuleIcons.names, with any names it uses from
// the environment, as SampleData.callKeys uses sessionsList and the rest.
export function readStrings(
  file: SwiftFile,
  name: string,
  environment: Environment = {},
): string[] {
  const value = findLet(file, name, environment)
  const { line } = locateLet(file, name)
  if (!Array.isArray(value)) return fail(file, line, `${name} as a list of strings`)
  return value.map(item => (typeof item === 'string' ? item : fail(file, line, `${name}'s items`)))
}

// The named fields of a let made by a call, such as ModuleLimits.standard, which is
// ModuleLimits(nodes: 5_000, ...).
export function readFields(
  file: SwiftFile,
  name: string,
  environment: Environment = {},
): SwiftFields {
  const value = findLet(file, name, environment)
  if (!(value instanceof SwiftCall)) return fail(file, locateLet(file, name).line, name)
  const fields = new Map<string, SwiftValue>()
  for (const { label, value: field } of value.args) {
    if (label === null || fields.has(label)) fail(file, value.line, `the fields of ${value.name}`)
    fields.set(label, field)
  }
  return new SwiftFields(fields)
}

// The cases of an enum, with the raw value when there is one and the name when there isn't, as
// Swift gives a String enum. A line holds one case, or a list of them with no raw values, such as
// case opus, sonnet, haiku. The cases end at the first line that isn't one.
export function readCases(file: SwiftFile, enumName: string): { name: string; value: string }[] {
  const lines = file.text.split('\n')
  const opening = new RegExp(`\\benum ${enumName}\\b[^{]*\\{\\s*$`)
  const start = lines.findIndex(line => opening.test(line))
  if (start < 0) throw new Error(`${file.name}: couldn't find the enum ${enumName}`)
  const cases: { name: string; value: string }[] = []
  for (let index = start + 1; index < lines.length; index++) {
    const line = (lines[index] ?? '').trim()
    if (line === '' || line.startsWith('//')) continue
    if (!line.startsWith('case ')) break
    const list = /^case (\w+(?:, \w+)+)$/.exec(line)
    if (list !== null) {
      for (const name of (list[1] ?? '').split(', ')) cases.push({ name, value: name })
      continue
    }
    const found = /^case (\w+)(?: = "([^"\\]*)")?$/.exec(line)
    if (found === null) return fail(file, index + 1, `the case "${line}"`)
    const name = found[1] ?? ''
    cases.push({ name, value: found[2] ?? name })
  }
  if (cases.length === 0) fail(file, start + 1, `any case of ${enumName}`)
  return cases
}

// The values a function's switch answers true for, such as isUnsafeInText's, each as a range
// from and to, both included. The switch has one case that's true and a default that's false.
export function readTrueCases(file: SwiftFile, functionName: string): [number, number][] {
  const start = file.text.search(new RegExp(`\\bfunc ${functionName}\\(`))
  if (start < 0) throw new Error(`${file.name}: couldn't find the function ${functionName}`)
  const tokens = new Tokens(file, start)
  while (!tokens.isNext('switch')) tokens.next('a switch')
  while (!tokens.isNext('{')) tokens.next('a switch')
  tokens.expect('{')
  tokens.expect('case')
  const ranges: [number, number][] = []
  for (;;) {
    const line = tokens.peek()?.line ?? tokens.last
    const value = expression(tokens, {})
    if (typeof value === 'number') ranges.push([value, value])
    else if (value instanceof SwiftRange) ranges.push([value.lowerBound, value.upperBound])
    else fail(file, line, "a case that isn't a number or a range")
    if (tokens.isNext(':')) break
    tokens.expect(',')
  }
  for (const text of [':', 'true', 'default', ':', 'false', '}']) tokens.expect(text)
  return ranges
}

// The rule of one prop, in the shape PropRule in src/blocks/schema.ts has.
export type SwiftPropRule =
  | { kind: 'text'; max: number; lines: boolean }
  | { kind: 'line' | 'int' | 'options'; min: number; max: number }
  | { kind: 'choice'; values: string[] }
  | { kind: 'icon' | 'bool' | 'handler' | 'cards' | 'link' | 'slackRef' }

export interface SwiftBlockRule {
  readonly props: Record<string, SwiftPropRule>
  // Both sorted, as the Swift keeps them in a Set, and exactlyOne empty when it's left out.
  readonly required: string[]
  readonly exactlyOne: string[]
  readonly children: string
}

const RANGED = ['line', 'int', 'options'] as const
const PLAIN = ['icon', 'bool', 'handler', 'cards', 'link', 'slackRef'] as const

function propRule(file: SwiftFile, value: SwiftValue, line: number): SwiftPropRule {
  if (!(value instanceof SwiftCase)) return fail(file, line, "a prop type that isn't a case")
  const list = value.args ?? []
  const only = list.length === 1 && list[0]?.label === null ? list[0].value : undefined
  const ranged = RANGED.find(kind => kind === value.name)
  const plain = PLAIN.find(kind => kind === value.name)
  if (value.name === 'text' && list.length === 2) {
    const max = list.find(item => item.label === 'max')?.value
    const lines = list.find(item => item.label === 'lines')?.value
    if (typeof max === 'number' && typeof lines === 'boolean') return { kind: 'text', max, lines }
  } else if (ranged !== undefined && only instanceof SwiftRange) {
    return { kind: ranged, min: only.lowerBound, max: only.upperBound }
  } else if (value.name === 'choice' && Array.isArray(only)) {
    const values = only.filter(item => typeof item === 'string')
    if (values.length === only.length) return { kind: 'choice', values }
  } else if (plain !== undefined && value.args === null) {
    return { kind: plain }
  }
  return fail(file, value.line, `the prop type .${value.name}`)
}

function blockRule(file: SwiftFile, value: SwiftValue, line: number): SwiftBlockRule {
  if (!(value instanceof SwiftCall) || value.name !== 'BlockSchema') {
    return fail(file, line, "a case that isn't one BlockSchema(...)")
  }
  const [props, ...rest] = value.args
  if (props === undefined || props.label !== null || !(props.value instanceof SwiftDictionary)) {
    return fail(file, value.line, 'the props of a BlockSchema')
  }
  const rules: Record<string, SwiftPropRule> = {}
  for (const [key, type] of props.value.entries) rules[key] = propRule(file, type, value.line)
  let required: string[] = []
  let exactlyOne: string[] = []
  let children: string | null = null
  for (const { label, value: field } of rest) {
    if (label === 'required' && Array.isArray(field)) {
      required = field.map(item => String(item)).sort()
    } else if (label === 'exactlyOne' && Array.isArray(field)) {
      exactlyOne = field.map(item => String(item)).sort()
    } else if (label === 'children' && field instanceof SwiftCase && field.args === null) {
      children = field.name
    } else {
      fail(file, value.line, `the ${label ?? 'unlabelled'} argument of a BlockSchema`)
    }
  }
  if (children === null) return fail(file, value.line, 'a BlockSchema with no children rule')
  return { props: rules, required, exactlyOne, children }
}

// What BlockSchema.of gives for each BlockKind case, by the case's name. It reads the lets at the
// top of of(_:limits:) first, such as short and gap, and then each case of its switch, with
// limits, wireIDs and CallLimits from the environment.
export function readBlockSchemas(
  file: SwiftFile,
  environment: Environment,
): Map<string, SwiftBlockRule> {
  const start = file.text.search(/\bstatic func of\(/)
  if (start < 0) throw new Error(`${file.name}: couldn't find BlockSchema.of`)
  const tokens = new Tokens(file, start)
  while (!tokens.isNext('{')) tokens.next('the body of BlockSchema.of')
  tokens.expect('{')
  const names: Record<string, Named> = { ...environment }
  while (tokens.isNext('let')) {
    tokens.expect('let')
    const name = tokens.next('a name')
    tokens.expect('=')
    names[name.text] = wholeExpression(tokens, names)
  }
  for (const text of ['return', 'switch', 'kind', '{']) tokens.expect(text)
  const schemas = new Map<string, SwiftBlockRule>()
  while (tokens.isNext('case')) {
    tokens.expect('case')
    tokens.expect('.')
    const kind = tokens.next('a block kind')
    tokens.expect(':')
    if (schemas.has(kind.text)) fail(file, kind.line, `.${kind.text} a second time`)
    const line = tokens.peek()?.line ?? kind.line
    schemas.set(kind.text, blockRule(file, wholeExpression(tokens, names), line))
  }
  tokens.expect('}')
  return schemas
}
