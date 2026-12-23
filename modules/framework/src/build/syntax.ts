// The syntax guard: module.js, exactly as the build will write it, parsed the way Bifrost's host
// runs it, as a classic script, with every node held to a list of what JavaScriptCore on macOS
// 26.0 parses. Anything the list doesn't name is refused, so a form nobody has thought of yet, such
// as a node type a later parser adds, is refused rather than let through. It takes the final code
// and a parser, and knows nothing of the bundler or of the module compiler, so it checks what's
// written whichever transforms made it. Each refusal says where it is in module.js, and the build
// maps that back through the hidden source map with whereIs.
//
// The list rests on the 26.0 WebKit sources (all of ES2025's syntax on, Annex B's f() = 1 from
// ES2026, nothing else from ES2026) and a corpus of 77 forms run through this Mac's jsc with 26.0's
// flags, not on a run on 26.0 itself. Regular expression literals are compiled with Node's RegExp,
// which catches a pattern no engine takes, such as an unknown property name, but not one V8 knows
// and 26.0's JavaScriptCore doesn't, such as a Unicode property newer than 26.0's ICU, nor any
// other difference between the two engines' regular expression parsers.

import type { Finding } from '../format.ts'
import { say } from './diagnostics.ts'
import { withheldByHost } from './module-runtime.ts'

// The parser the build passes in: Oxc's parseSync, as Vite carries it.
export type Parse = (
  filename: string,
  code: string,
  options: { readonly lang: 'js'; readonly sourceType: 'script' },
) => {
  readonly program: unknown
  readonly errors: readonly {
    readonly message: string
    readonly labels?: readonly { readonly start: number }[]
  }[]
}

// What JavaScriptCore 26.0 parses, by node type as Oxc gives it, with the edition each came in.
const allowed: Readonly<Record<string, string>> = Object.freeze({
  Program: 'ES5',
  Hashbang: 'ES2023',
  ExpressionStatement: 'ES5',
  BlockStatement: 'ES5',
  EmptyStatement: 'ES5',
  DebuggerStatement: 'ES5',
  WithStatement: 'ES5, sloppy mode only',
  ReturnStatement: 'ES5',
  LabeledStatement: 'ES5',
  BreakStatement: 'ES5',
  ContinueStatement: 'ES5',
  IfStatement: 'ES5',
  SwitchStatement: 'ES5',
  SwitchCase: 'ES5',
  ThrowStatement: 'ES5',
  TryStatement: 'ES5',
  CatchClause: 'ES5, with no binding from ES2019',
  WhileStatement: 'ES5',
  DoWhileStatement: 'ES5',
  ForStatement: 'ES5',
  ForInStatement: 'ES5',
  ForOfStatement: 'ES2015, for await from ES2018',
  FunctionDeclaration: 'ES5, generators ES2015, async ES2017, async generators ES2018',
  FunctionExpression: 'ES5',
  ArrowFunctionExpression: 'ES2015',
  VariableDeclaration: 'ES5, let and const ES2015',
  VariableDeclarator: 'ES5',
  ClassDeclaration: 'ES2015',
  ClassExpression: 'ES2015',
  ClassBody: 'ES2015',
  MethodDefinition: 'ES2015',
  PropertyDefinition: 'ES2022',
  StaticBlock: 'ES2022',
  PrivateIdentifier: 'ES2022',
  Identifier: 'ES5',
  Literal: 'ES5, BigInt ES2020',
  TemplateLiteral: 'ES2015',
  TemplateElement: 'ES2015',
  TaggedTemplateExpression: 'ES2015',
  ThisExpression: 'ES5',
  Super: 'ES2015',
  ArrayExpression: 'ES5',
  ObjectExpression: 'ES5',
  Property: 'ES5',
  SpreadElement: 'ES2015',
  RestElement: 'ES2015',
  ObjectPattern: 'ES2015',
  ArrayPattern: 'ES2015',
  AssignmentPattern: 'ES2015',
  UnaryExpression: 'ES5',
  UpdateExpression: 'ES5',
  BinaryExpression: 'ES5, ** ES2016',
  LogicalExpression: 'ES5, ?? ES2020',
  AssignmentExpression: 'ES5, logical assignment ES2021',
  ConditionalExpression: 'ES5',
  CallExpression: 'ES5',
  NewExpression: 'ES5',
  MemberExpression: 'ES5',
  ChainExpression: 'ES2020',
  SequenceExpression: 'ES5',
  YieldExpression: 'ES2015',
  AwaitExpression: 'ES2017',
  MetaProperty: 'ES2015, new.target only',
  ParenthesizedExpression: 'ES5',
})

// The flags a regular expression literal can have on 26.0.
const regexpFlags = new Set('dgimsuvy')

// The codes the guard refuses with. Each form JavaScriptCore 26.0 can't run, or the host can't, is
// BF-SYN-001 with its own name, and the others say what they can in words, with the rest of what
// was found in their fields.
export const syntaxCodes = Object.freeze({
  // A named form: decorators, auto-accessors, using and await using, import.defer(),
  // import.source(), import.meta or an import() the bundler couldn't resolve.
  form: 'BF-SYN-001',
  // A regular expression literal Node's RegExp refuses, or one with a flag 26.0 hasn't got.
  regexp: 'BF-SYN-002',
  // A node type the list doesn't name and that has no name of its own here.
  node: 'BF-SYN-003',
  // module.js doesn't parse as a classic script.
  parse: 'BF-SYN-004',
  // A dependency's code that uses something the module host keeps from a module, such as process,
  // which is a warning, as that code may never run.
  host: 'BF-SYN-005',
})

// The sentence for a form, as the approved one for using declarations reads.
export const cantRun = (form: string): string => say('BF-SYN-001', 'form', { form })

// The names of the forms the guard and the build refuse.
export const forms = Object.freeze({
  Decorator: 'decorators',
  AccessorProperty: 'auto-accessors',
  using: "'using' declarations",
  'await using': "'await using' declarations",
  defer: 'import.defer()',
  source: 'import.source()',
  meta: 'import.meta',
  import: 'import()',
  // A static import defer, which the bundler makes eager rather than leaving in module.js.
  staticDefer: 'import defer',
})

// One thing the guard refuses, at a UTF-16 offset in module.js, as Oxc and source maps count.
export interface SyntaxRefusal {
  readonly code: string
  readonly offset: number
  readonly message: string
  // What was found: the node type, and for some the form, the declaration's kind, or the
  // pattern, flags and Node's reason for a regular expression, or the parser's for a parse error.
  readonly fields: Readonly<Record<string, string>>
}

// Everything in the code that JavaScriptCore 26.0 can't parse or the host can't run, in the order
// it comes in the code.
export function checkSyntax(code: string, parse: Parse): SyntaxRefusal[] {
  return readSyntax(code, parse).refusals
}

// The same, with the names in the code that the module host hasn't got (hostNames), so the build
// parses module.js once for both.
export function readSyntax(
  code: string,
  parse: Parse,
): { readonly refusals: SyntaxRefusal[]; readonly names: HostNames } {
  const parsed = parse('module.js', code, { lang: 'js', sourceType: 'script' })
  return { refusals: refusalsOf(parsed), names: hostNames(parsed.program) }
}

function refusalsOf(parsed: ReturnType<Parse>): SyntaxRefusal[] {
  const refusals: SyntaxRefusal[] = parsed.errors.map(error => ({
    code: syntaxCodes.parse,
    offset: error.labels?.[0]?.start ?? 0,
    message: say(syntaxCodes.parse, 'parse', { reason: error.message }),
    fields: { reason: error.message },
  }))
  const named = (offset: number, node: string, form: string) =>
    refusals.push({
      code: syntaxCodes.form,
      offset,
      message: cantRun(form),
      fields: { node, form },
    })
  // A stack rather than recursion, as a long chain such as a + b + c + ... nests as deep as it's
  // long, and minified code can hold one thousands of terms deep.
  const stack: unknown[] = [parsed.program]
  while (stack.length > 0) {
    const value = stack.pop()
    if (typeof value !== 'object' || value === null) continue
    if (Array.isArray(value)) {
      // One at a time, as spreading a statement list tens of thousands long overflows the stack.
      for (const each of value) stack.push(each)
      continue
    }
    const node = value as Record<string, unknown>
    for (const [key, child] of Object.entries(node)) {
      if (key !== 'type' && typeof child === 'object') stack.push(child)
    }
    if (typeof node.type !== 'string') continue
    const type = node.type
    const offset = typeof node.start === 'number' ? node.start : 0
    if (type === 'Decorator' || type === 'AccessorProperty') {
      named(offset, type, forms[type])
    } else if (type === 'ImportExpression') {
      // An import() isn't on the list: one the bundler resolved is gone from module.js, and one
      // it couldn't would need a module loader, which the host hasn't got.
      const phase = node.phase === 'defer' || node.phase === 'source' ? node.phase : 'import'
      named(offset, type, forms[phase])
    } else if (allowed[type] === undefined) {
      const message = say(syntaxCodes.node, 'syntax', { node: type })
      refusals.push({ code: syntaxCodes.node, offset, message, fields: { node: type } })
    } else if (type === 'VariableDeclaration') {
      const kind = String(node.kind)
      if (kind === 'using' || kind === 'await using') named(offset, type, forms[kind])
      else if (kind !== 'var' && kind !== 'let' && kind !== 'const') {
        const message = say(syntaxCodes.node, 'form', { form: `'${kind}' declarations` })
        refusals.push({ code: syntaxCodes.node, offset, message, fields: { node: type, kind } })
      }
    } else if (type === 'MetaProperty') {
      const meta = (node.meta as { name?: unknown } | undefined)?.name
      if (meta !== 'new') named(offset, type, forms.meta)
    } else if (type === 'Literal' && typeof node.regex === 'object' && node.regex !== null) {
      const refused = regexpRefusal(node.regex as { pattern?: unknown; flags?: unknown })
      if (refused !== null) {
        refusals.push({ code: syntaxCodes.regexp, offset, ...refused })
      }
    }
  }
  // A form a classic script can't hold at all, such as import.meta, is a parse error as well as
  // the form, and the form's name says more, so the parse error at the same place goes.
  const formsAt = new Set(refusals.filter(each => each.code === syntaxCodes.form).map(at))
  return refusals
    .filter(each => each.code !== syntaxCodes.parse || !formsAt.has(at(each)))
    .sort((one, other) => one.offset - other.offset)
}

const at = (refusal: SyntaxRefusal) => refusal.offset

// A name the module host keeps from a module, and where it is in module.js.
export interface HostName {
  readonly name: string
  readonly offset: number
}

// The names in module.js that the module host keeps from a module (withheldByHost), in the order
// they come: each place one is used, and each place typeof asks whether it's there.
export interface HostNames {
  readonly used: readonly HostName[]
  readonly tested: readonly HostName[]
}

const withheld = new Set(withheldByHost)

// Reads them off the syntax tree. A name counts only where it's read as a global, so not as a
// property, a key or a label, and not when anything in the code declares it. That last one takes
// no account of scope, which can only miss a use, and the minifier renames locals anyway.
export function hostNames(program: unknown): HostNames {
  type Node = Record<string, unknown>
  const isNode = (value: unknown): value is Node => typeof value === 'object' && value !== null
  const used: HostName[] = []
  const tested: HostName[] = []
  const declared = new Set<string>()
  // Identifiers that name something else, or that are already counted.
  const passed = new Set<unknown>()
  const declare = (pattern: unknown): void => {
    if (!isNode(pattern)) return
    if (Array.isArray(pattern)) pattern.forEach(declare)
    else if (pattern.type === 'Identifier') {
      declared.add(String(pattern.name))
      passed.add(pattern)
    } else if (pattern.type === 'ObjectPattern') declare(pattern.properties)
    else if (pattern.type === 'ArrayPattern') declare(pattern.elements)
    else if (pattern.type === 'Property') declare(pattern.value)
    else if (pattern.type === 'AssignmentPattern') declare(pattern.left)
    else if (pattern.type === 'RestElement') declare(pattern.argument)
  }
  // The withheld name an expression reads: a global's own, or one of a global's members, such as
  // console.table.
  const nameOf = (node: unknown): string | null => {
    if (!isNode(node)) return null
    if (node.type === 'Identifier')
      return withheld.has(String(node.name)) ? String(node.name) : null
    if (node.type !== 'MemberExpression' || node.computed === true) return null
    const { object, property } = node
    if (!isNode(object) || !isNode(property) || object.type !== 'Identifier') return null
    const name = `${object.name}.${property.name}`
    return withheld.has(name) ? name : null
  }
  // A stack, as refusalsOf has, and for the same reason. A node comes off it before its children.
  const stack: unknown[] = [program]
  while (stack.length > 0) {
    const node = stack.pop()
    if (!isNode(node)) continue
    if (Array.isArray(node)) {
      for (const each of node) stack.push(each)
      continue
    }
    const type = String(node.type)
    if (type === 'UnaryExpression' && node.operator === 'typeof') {
      const name = nameOf(node.argument)
      if (name !== null) {
        tested.push({ name, offset: Number(node.start) })
        passed.add(node.argument)
      }
    } else if (type === 'MemberExpression') {
      if (node.computed !== true) passed.add(node.property)
    } else if (/^(?:Property|MethodDefinition|PropertyDefinition|AccessorProperty)$/.test(type)) {
      if (node.computed !== true) passed.add(node.key)
    } else if (/^(?:Labeled|Break|Continue)Statement$/.test(type)) {
      passed.add(node.label)
    } else if (type === 'VariableDeclarator' || /^Class(?:Declaration|Expression)$/.test(type)) {
      declare(node.id)
    } else if (/Function/.test(type)) {
      declare(node.id)
      declare(node.params)
    } else if (type === 'CatchClause') {
      declare(node.param)
    }
    const name = passed.has(node) ? null : nameOf(node)
    if (name !== null) used.push({ name, offset: Number(node.start) })
    for (const [key, child] of Object.entries(node)) {
      if (key !== 'type' && typeof child === 'object') stack.push(child)
    }
  }
  // A member's global is its first part, which is what a declaration would hide.
  const free = (each: HostName) => !declared.has(each.name.split('.')[0] ?? '')
  const inOrder = (names: HostName[]) =>
    names.filter(free).sort((one, other) => one.offset - other.offset)
  return { used: inOrder(used), tested: inOrder(tested) }
}

// Why a regular expression literal can't run on 26.0, or null when it can as far as Node can say.
function regexpRefusal(regex: {
  pattern?: unknown
  flags?: unknown
}): Pick<SyntaxRefusal, 'message' | 'fields'> | null {
  const pattern = String(regex.pattern ?? '')
  const flags = String(regex.flags ?? '')
  const fields = { node: 'Literal', pattern, flags }
  const unknown = [...flags].find(flag => !regexpFlags.has(flag))
  if (unknown !== undefined) {
    const message = say(syntaxCodes.regexp, 'flag', { flag: unknown })
    return { message, fields: { ...fields, reason: 'flags' } }
  }
  try {
    new RegExp(pattern, flags)
    return null
  } catch (error) {
    const reason = error instanceof Error ? error.message : String(error)
    return { message: say(syntaxCodes.regexp, 'pattern', {}), fields: { ...fields, reason } }
  }
}

// A source map, as Rolldown gives the hidden one, with its sources as full paths.
export interface SourceMap {
  readonly sources: readonly string[]
  readonly mappings: string
}

// A place in a source file, with line and column counted from 1.
export interface Place {
  readonly file: string
  readonly line: number
  readonly column: number
}

// Where an offset in module.js came from, through the map: the source file and the place in it the
// mapping at or before the offset names, or the place in module.js itself when no mapping names a
// source there, as for the bundler's own wrapper.
export function whereIs(code: string, map: SourceMap | null, offset: number): Place {
  return placesIn(code, map)(offset)
}

// The same for as many offsets as there are, reading the map once.
export function placesIn(code: string, map: SourceMap | null): (offset: number) => Place {
  const mapped = map === null ? [] : mappingsOf(map)
  const starts = [0]
  for (const { index } of code.matchAll(/\n/g)) starts.push(index + 1)
  return offset => {
    const line = starts.findLastIndex(start => start <= offset)
    const column = offset - (starts[line] ?? 0)
    const inModule = { file: 'module.js', line: line + 1, column: column + 1 }
    return placeAt(mapped[line], column) ?? inModule
  }
}

// The place in a source the map gives for a line and a column of the code it maps, both counted
// from 0: the mapping at or before the column, or null when none there names a source.
export function sourcePlace(map: SourceMap, line: number, column: number): Place | null {
  return placeAt(mappingsOf(map)[line], column)
}

// One of a map's segments: the column it starts at in the code it maps, and the place it names.
interface Mapping {
  readonly column: number
  readonly place: Place | null
}

const placeAt = (line: readonly Mapping[] = [], column: number): Place | null =>
  line.findLast(each => each.column <= column)?.place ?? null

// Every segment of the map, by the line of the code it maps.
function mappingsOf(map: SourceMap): Mapping[][] {
  let source = 0
  let line = 0
  let column = 0
  return map.mappings.split(';').map(segments => {
    let generated = 0
    return segments.split(',').flatMap(segment => {
      if (segment === '') return []
      const [delta = 0, sourceDelta, lineDelta = 0, columnDelta = 0] = decodeSegment(segment)
      generated += delta
      if (sourceDelta === undefined) return [{ column: generated, place: null }]
      source += sourceDelta
      line += lineDelta
      column += columnDelta
      const file = map.sources[source]
      const place = file === undefined ? null : { file, line: line + 1, column: column + 1 }
      return [{ column: generated, place }]
    })
  })
}

const base64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

// One segment of a map's mappings, Base64 VLQ, which fails on a character that isn't Base64 rather
// than reading it as 0. analyze's estimates (sizes.ts) read the map with it too.
export function decodeSegment(segment: string): number[] {
  const values: number[] = []
  let value = 0
  let shift = 0
  for (const character of segment) {
    const digit = base64.indexOf(character)
    if (digit < 0) throw new Error(`The source map has ${JSON.stringify(character)} in a mapping.`)
    value += (digit & 31) * 2 ** shift
    if (digit & 32) {
      shift += 5
    } else {
      values.push(value % 2 === 1 ? -(value - 1) / 2 : value / 2)
      value = 0
      shift = 0
    }
  }
  return values
}

// A refusal as a finding at the place given, with the package that owns the file when it's a
// dependency's, so an author knows whose code it is.
export function syntaxFinding(
  refusal: SyntaxRefusal,
  place: { readonly file: string; readonly line: number; readonly column: number },
  owner: { readonly name: string; readonly version: string | null } | null,
): Finding {
  return {
    code: refusal.code,
    file: place.file,
    line: place.line,
    column: place.column,
    message: refusal.message,
    ...refusal.fields,
    ...(owner === null ? {} : { package: owner.name, version: owner.version }),
  }
}
