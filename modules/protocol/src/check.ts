// Reads core.json and the capability specs it lists, and checks every key by hand over unknown,
// as a JSON Schema validator would be a library and still couldn't say what a reference means.
// Every problem is collected with its file and its path before loadSpecs throws, so one run shows
// them all.
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { camel, parseClient, sdkRoot } from './model.ts'
import type { PatternAtom } from './pattern.ts'
import { parsePattern } from './pattern.ts'
import type { Block, Core, Field, Prop, PropForm, Spec, Specs, ValueForm } from './spec.ts'
import { childRules, plainProps, primitives } from './spec.ts'
import { heldTarget } from './targets.ts'
import type { Forms, Way } from './values.ts'
import { codePoint, isHidden, valueProblem } from './values.ts'

export interface Problem {
  file: string
  path: string
  message: string
}

export class SpecError extends Error {
  readonly problems: Problem[]

  constructor(problems: Problem[]) {
    super(problems.map(problemLine).join('\n'))
    this.name = 'SpecError'
    this.problems = problems
  }
}

export function problemLine({ file, path, message }: Problem): string {
  return path === '' ? `${file}: ${message}` : `${file}: ${path}: ${message}`
}

type Path = readonly (string | number)[]
type Obj = Record<string, unknown>

const isObject = (value: unknown): value is Obj =>
  typeof value === 'object' && value !== null && !Array.isArray(value)
const has = (object: Obj, key: string) => Object.hasOwn(object, key)
const shown = (value: unknown) => (typeof value === 'string' ? `"${value}"` : 'this')
const isPrimitive = (name: string) => (primitives as readonly string[]).includes(name)

// A key path as JavaScript would write it, with anything outside printable ASCII escaped, so a
// look-alike name shows what it holds.
export function pathText(path: Path): string {
  let text = ''
  for (const part of path) {
    if (typeof part === 'number') text += `[${part}]`
    else if (/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(part)) text += text === '' ? part : `.${part}`
    else text += `[${quoted(part)}]`
  }
  return text
}

function quoted(text: string): string {
  return JSON.stringify(text).replace(
    /[^\x20-\x7e]/g,
    char => `\\u${char.charCodeAt(0).toString(16).toUpperCase().padStart(4, '0')}`,
  )
}

const names = {
  // Spec files, permissions and refusal codes.
  kebab: /^[a-z][a-z0-9]*(-[a-z0-9]+)*$/,
  // Formats, limits, buckets, args, fields, samples, examples, fit functions, props and signals.
  lower: /^[a-z][A-Za-z0-9]*$/,
  // Types, enums, blocks and Swift type names.
  upper: /^[A-Z][A-Za-z0-9]*$/,
  // A call's wire name, such as storage.get.
  call: /^[a-z][A-Za-z0-9]*(\.[a-z][A-Za-z0-9]*)*$/,
  enumValue: /^[A-Za-z0-9][A-Za-z0-9._-]*$/,
}

// The names the generated code gives its own values: parse's and serve's in a call, and a type's
// wire and its reading back in a type, which an arg or a field can't take.
const argNamesTaken = ['fields', 'args', 'limits', 'name', 'service', 'module']
const fieldNamesTaken = ['wire', 'fields', 'limits', 'wireKeys']
// Every JavaScript object has these, so the framework would read one a module left out as sent.
const objectNames = Object.getOwnPropertyNames(Object.prototype)

// The host refuses a call name over 64 characters before Heimdall sees it.
const callNameMost = 64
// A $repeat can repeat its string up to repeatMost times, and make up to repeatMost UTF-16 units.
const repeatMost = 100_000
const emDash = '\u2014'

// The codes an example can be refused with before Heimdall reads its args, and bad-input, whose
// args are wrong on purpose, so those are the examples whose args aren't checked against the
// call's forms.
const beforeArgs = new Set(['module-off', 'unknown-call', 'not-allowed', 'bad-input'])

// The keys a spec or core.json used to carry by hand, which the generated wire.lock.json holds
// now, so a spec that still says one is told where it went. Only some objects ever took one, so
// the message doesn't say this one did.
const lockHolds: Record<string, string> = {
  version: 'the generator keeps the revision in wire.lock.json',
  since: "the generator keeps each item's revision in wire.lock.json",
}

// One file's checks, which add their problems to the shared list.
class FileCheck {
  readonly file: string
  private readonly problems: Problem[]

  constructor(file: string, problems: Problem[]) {
    this.file = file
    this.problems = problems
  }

  fail(path: Path, message: string): void {
    this.problems.push({ file: this.file, path: pathText(path), message })
  }

  // How many problems this file has so far.
  count(): number {
    return this.problems.filter(problem => problem.file === this.file).length
  }

  // The object at path, once its unknown and missing keys are reported, or undefined when it
  // isn't an object at all.
  object(
    path: Path,
    value: unknown,
    what: string,
    keys: readonly string[],
    required: readonly string[] = [],
  ): Obj | undefined {
    if (!isObject(value)) {
      this.fail(path, `${what} needs to be an object`)
      return undefined
    }
    for (const key of Object.keys(value)) {
      if (keys.includes(key)) continue
      this.fail(
        [...path, key],
        Object.hasOwn(lockHolds, key)
          ? `isn't a key ${what} takes; ${lockHolds[key]}`
          : `isn't a key ${what} takes`,
      )
    }
    for (const key of required) {
      if (!has(value, key)) this.fail(path, `${what} needs "${key}"`)
    }
    return value
  }

  // A map's entries whose names have the right shape. An entry whose name doesn't is reported
  // and left out, and a map that's left out has no entries.
  entries(path: Path, value: unknown, what: string, shape: RegExp): [string, unknown][] {
    if (value === undefined) return []
    if (!isObject(value)) {
      this.fail(path, `needs to be an object of ${what}s by name`)
      return []
    }
    return Object.entries(value).filter(([name]) => {
      if (shape.test(name)) return true
      this.fail([...path, name], `isn't a name a ${what} can have`)
      return false
    })
  }

  string(path: Path, value: unknown): void {
    if (typeof value !== 'string' || value === '') {
      this.fail(path, "needs to be a string that isn't empty")
    }
  }

  integer(path: Path, value: unknown, min: number, max = Number.MAX_SAFE_INTEGER) {
    if (typeof value === 'number' && Number.isSafeInteger(value) && value >= min && value <= max) {
      return value
    }
    const most = max === Number.MAX_SAFE_INTEGER ? 'or more' : `to ${max}`
    this.fail(path, `needs to be a whole number from ${min} ${most}`)
    return undefined
  }

  boolean(path: Path, value: unknown): void {
    if (value !== undefined && typeof value !== 'boolean') {
      this.fail(path, 'needs to be true or false')
    }
  }

  name(path: Path, value: unknown, shape: RegExp, what: string): string | undefined {
    if (typeof value === 'string' && shape.test(value)) return value
    this.fail(path, `isn't a name a ${what} can have`)
    return undefined
  }

  // Doc text is a list of lines, as a JSON string can't wrap at the repo's 100 columns.
  doc(path: Path, value: unknown): void {
    if (
      !Array.isArray(value) ||
      !value.every(line => typeof line === 'string') ||
      value.every(line => line.trim() === '')
    ) {
      this.fail(path, 'needs to be a list of lines with some text in it')
      return
    }
    if (/\*\/|(?:^|\s)@/.test(value.join(' '))) {
      this.fail(
        path,
        "can't have */ in it, or a word that starts with @, as it goes in a doc comment",
      )
    }
  }

  date(path: Path, value: unknown): void {
    const day = typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : ''
    const real = day !== '' && !Number.isNaN(Date.parse(`${day}T00:00:00Z`))
    if (!real || new Date(`${day}T00:00:00Z`).toISOString().slice(0, 10) !== day) {
      this.fail(path, 'needs to be a day written as yyyy-mm-dd')
    }
  }
}

type LimitKind = 'value' | 'range' | 'seconds'

// What a form needs to know about a limit it names. A limit that's broken itself has no kind, so
// a form naming it isn't reported a second time.
interface LimitInfo {
  kind?: LimitKind
  value?: number
  range?: [number, number]
  time?: 'allowed' | 'wait'
}

// A name a file defines, for the check that no name is defined twice.
interface Definition {
  space: string
  what: string
  name: string
  file: string
  path: Path
}

type Define = (check: FileCheck, space: string, what: string, name: string, path: Path) => void

// What the checks inside a file can see: its own definitions, and core.json's limits and
// refusals for a spec.
interface Scope {
  check: FileCheck
  limits: Map<string, LimitInfo>
  refusals: Set<string>
  permissions: Map<string, Obj>
  formats: Set<string>
  enums: Map<string, string[]>
  openEnums: Set<string>
  manifestEnums: Set<string>
  types: Map<string, string[]>
  buckets: Set<string>
  // What the value checks read once everything above has passed.
  atoms: Map<string, PatternAtom[]>
  fields: Map<string, Record<string, Field>>
}

// What a form turned out to be, so a default, a target or a list's unique field can be checked
// against it. undefined means the form was broken and has been reported already.
type Resolved =
  | { kind: 'bool' | 'string' | 'json' | 'time' | 'null' | 'text' | 'list' | 'object' }
  | { kind: 'format'; name: string }
  | { kind: 'enum'; values: string[] }
  | { kind: 'type'; fields: string[] }
  | { kind: 'int'; range?: [number, number] }
  | { kind: 'nullable'; inner: Resolved }
  | undefined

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
type FormKey = (typeof formKeys)[number]

const formOptions: Record<FormKey, readonly string[]> = {
  format: [],
  type: [],
  int: [],
  text: ['min', 'lines'],
  clean: ['lines', 'notBlank'],
  kept: ['trim', 'lines', 'ellipsis'],
  list: ['most', 'unique'],
  nullable: [],
  oneOf: [],
  map: [],
}

// Where a form sits decides what else its object can hold: an arg also takes how it's left out
// and its target, or why it has none, and only an answer can be "null".
type Place = 'arg' | 'field' | 'answer' | 'inner'

const placeOptions: Record<Place, readonly string[]> = {
  arg: ['optional', 'default', 'target', 'whyNoTarget'],
  field: [],
  answer: [],
  inner: [],
}

const coreNeeds = ['capabilities', 'refusalOrder', 'refusals', 'hostRefusals', 'limits', 'buckets']
const coreKeys = [...coreNeeds, 'caps']
const specKeys = [
  'capability',
  'title',
  'sdk',
  'doc',
  'permissions',
  'formats',
  'enums',
  'limits',
  'buckets',
  'refusals',
  'types',
  'calls',
  'samples',
  'examples',
  'signals',
  'signalDocs',
  'signalsWithout',
  'caps',
]
// The keys only the spec named uiSpec takes, as there's one set of blocks.
const uiSpec = 'ui'
const uiKeys = ['blocks', 'icons']
const permissionKeys = ['tier', 'approved', 'title', 'target', 'swift']
const targetKeys = ['kind', 'format', 'most', 'chosenBy', 'refusal']
const callKeys = [
  'client',
  'args',
  'answer',
  'doc',
  'table',
  'sample',
  'bucket',
  'permission',
  'filterAnswer',
  'fit',
]
const typeKeys = ['fields', 'doc', 'swift', 'sample']
const exampleKeys = ['name', 'call', 'args', 'sample', 'grants', 'answer', 'refused']

// A spec's file as it was read, with its check for a problem two specs make between them.
interface LoadedSpec {
  check: FileCheck
  name: string
  raw: Obj
}

// Reads root/core.json and each spec it lists from root/capabilities, and throws a SpecError with
// every problem when anything is wrong.
export function loadSpecs(root: string): Specs {
  const problems: Problem[] = []
  const coreCheck = new FileCheck('core.json', problems)
  const coreRaw = readJSON(root, coreCheck)
  if (coreRaw === undefined) throw new SpecError(problems)

  const definitions: Definition[] = []
  const define: Define = (check, space, what, name, path) =>
    definitions.push({ space, what, name, file: check.file, path })

  const core = checkCore(coreCheck, coreRaw, define)
  const loaded: LoadedSpec[] = []
  const unknownCalls: UnknownCalls = []
  core.capabilities.forEach((name, place) => {
    const file = `capabilities/${name}.json`
    if (!existsSync(join(root, file))) {
      coreCheck.fail(['capabilities', place], `there's no ${file}`)
      return
    }
    const check = new FileCheck(file, problems)
    const raw = readJSON(root, check)
    if (raw === undefined) return
    checkSpec(check, raw, name, core, define, unknownCalls)
    loaded.push({ check, name, raw })
  })

  const folder = join(root, 'capabilities')
  if (existsSync(folder)) {
    for (const entry of readdirSync(folder).sort()) {
      if (entry.endsWith('.json') && !core.capabilities.includes(entry.slice(0, -5))) {
        new FileCheck(`capabilities/${entry}`, problems).fail([], "core.json doesn't list it")
      }
    }
  }

  checkOneFormat(loaded)
  const limits = valueLimits([coreRaw, ...loaded.map(({ raw }) => raw)])
  checkEnds(loaded, limits)
  checkDefinitions(definitions, problems)
  checkRefusalOrder(coreCheck, coreRaw.refusalOrder, definitions, core.hostRefusals)
  const calls = new Set(definitions.filter(d => d.space === 'call').map(d => d.name))
  for (const { check, path, name } of unknownCalls) {
    if (calls.has(name)) check.fail(path, `"${name}" is a call a spec defines`)
  }

  if (problems.length > 0) throw new SpecError(problems)
  return { core: coreRaw as unknown as Core, specs: loaded.map(({ raw }) => fillSpec(raw, limits)) }
}

// A section a spec leaves out loads as an empty one.
function fillSpec(raw: Obj, limits: ReadonlyMap<string, number>): Spec {
  return {
    capability: raw.capability,
    ...(raw.title === undefined ? {} : { title: raw.title }),
    ...(raw.sdk === undefined ? {} : { sdk: raw.sdk }),
    doc: raw.doc,
    permissions: raw.permissions ?? {},
    formats: raw.formats ?? {},
    enums: Object.fromEntries(
      Object.entries((raw.enums ?? {}) as Obj).map(([name, each]) => [
        name,
        enumParts(each).values,
      ]),
    ),
    openEnums: Object.entries((raw.enums ?? {}) as Obj)
      .filter(([, each]) => enumParts(each).open)
      .map(([name]) => name),
    manifestEnums: Object.entries((raw.enums ?? {}) as Obj)
      .filter(([, each]) => enumParts(each).manifest)
      .map(([name]) => name),
    limits: raw.limits ?? {},
    buckets: raw.buckets ?? {},
    refusals: raw.refusals ?? {},
    types: raw.types ?? {},
    calls: raw.calls ?? {},
    samples: raw.samples ?? {},
    examples: raw.examples ?? [],
    blocks: Object.fromEntries(
      Object.entries((raw.blocks ?? {}) as Record<string, Obj>).map(([name, block]) => [
        name,
        fillBlock(block, limits),
      ]),
    ),
    icons: raw.icons ?? [],
    signals: raw.signals ?? {},
    signalDocs: raw.signalDocs ?? {},
    signalsWithout: raw.signalsWithout ?? {},
    caps: raw.caps ?? [],
  } as Spec
}

// An enum's values and its mark, from a plain list or from {"values": [...], "open": true} or
// {"values": [...], "manifest": true}.
function enumParts(raw: unknown): { values: unknown; open: boolean; manifest: boolean } {
  return isObject(raw)
    ? { values: raw.values, open: raw.open === true, manifest: raw.manifest === true }
    : { values: raw, open: false, manifest: false }
}

// A file's JSON object, with its raw text held to plain ASCII: any other character has to be a
// \u escape, so the outputs can stay ASCII and nothing hidden sits in a spec unseen.
function readJSON(root: string, check: FileCheck): Obj | undefined {
  const path = join(root, check.file)
  if (!existsSync(path)) {
    check.fail([], "isn't there")
    return undefined
  }
  const text = readFileSync(path, 'utf8')
  const outside = /[\x80-\uffff]/.exec(text)
  if (outside !== null) {
    const lines = text.slice(0, outside.index).split('\n')
    const code = (outside[0].codePointAt(0) ?? 0).toString(16).toUpperCase().padStart(4, '0')
    const column = (lines.at(-1) ?? '').length + 1
    check.fail(
      [],
      `holds U+${code} at line ${lines.length}, column ${column}, which needs ` +
        'to be written as a \\u escape',
    )
  }
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    check.fail([], `isn't JSON: ${(error as Error).message}`)
    return undefined
  }
  if (!isObject(value)) {
    check.fail([], 'needs to be a JSON object')
    return undefined
  }
  for (const path of repeatedKeys(text)) {
    check.fail(path, 'is in its object twice, and JSON.parse would keep only the last')
  }
  return value
}

// Where a key comes again in an object of JSON text that has parsed, as JSON.parse keeps only
// the last and a spec could define one name twice in one file without anything noticing. It
// walks the text once, keeping each open object's keys and each open array's place.
function repeatedKeys(text: string): Path[] {
  interface Open {
    path: Path
    keys?: Set<string>
    key?: string
    wantsKey: boolean
    place: number
  }
  const found: Path[] = []
  const open: Open[] = []
  // The path of the value that starts next, inside whatever is open.
  const next = (): Path => {
    const top = open.at(-1)
    if (top === undefined) return []
    return top.keys === undefined ? [...top.path, top.place] : [...top.path, top.key ?? '']
  }
  let at = 0
  while (at < text.length) {
    const char = text[at]
    if (char === '"') {
      let end = at + 1
      while (text[end] !== '"') end += text[end] === '\\' ? 2 : 1
      const top = open.at(-1)
      if (top?.keys !== undefined && top.wantsKey) {
        const key = JSON.parse(text.slice(at, end + 1)) as string
        if (top.keys.has(key)) found.push([...top.path, key])
        top.keys.add(key)
        top.key = key
        top.wantsKey = false
      }
      at = end + 1
      continue
    }
    if (char === '{') open.push({ path: next(), keys: new Set(), wantsKey: true, place: 0 })
    else if (char === '[') open.push({ path: next(), wantsKey: false, place: 0 })
    else if (char === '}' || char === ']') open.pop()
    else if (char === ',') {
      const top = open.at(-1)
      if (top?.keys !== undefined) top.wantsKey = true
      else if (top !== undefined) top.place += 1
    }
    at += 1
  }
  return found
}

// What a spec's checks need from core.json.
interface CoreParts {
  capabilities: string[]
  hostRefusals: string[]
  limits: Map<string, LimitInfo>
  refusals: Set<string>
}

function checkCore(check: FileCheck, core: Obj, define: Define): CoreParts {
  check.object([], core, 'core.json', coreKeys, coreNeeds)
  const capabilities = codes(check, core, 'capabilities', 'spec', (name, path) => {
    if (name === 'core') check.fail(path, `"core" is what the lock calls core.json's own entry`)
  })
  const hostRefusals = codes(check, core, 'hostRefusals', 'refusal', (code, path) => {
    define(check, 'refusal', 'refusal', code, path)
  })
  if (has(core, 'refusalOrder') && !Array.isArray(core.refusalOrder)) {
    check.fail(['refusalOrder'], 'needs to be a list of refusal codes')
  }
  const scope = emptyScope(check)
  scope.limits = checkLimits(scope, core.limits, define)
  scope.refusals = checkRefusals(scope, core.refusals, define)
  checkBuckets(scope, core.buckets, define)
  checkCaps(scope, core.caps, define)
  texts(check, core, [], () => false)
  return { capabilities, hostRefusals, limits: scope.limits, refusals: scope.refusals }
}

// A list of different kebab-case names, such as the specs core.json lists, with each new one
// handed to found along with where it is.
function codes(
  check: FileCheck,
  core: Obj,
  key: string,
  what: string,
  found: (name: string, path: Path) => void = () => {},
): string[] {
  const list: string[] = []
  const value = core[key]
  if (!Array.isArray(value)) {
    if (has(core, key)) check.fail([key], `needs to be a list of ${what} names`)
    return list
  }
  value.forEach((raw, place) => {
    const name = check.name([key, place], raw, names.kebab, what)
    if (name === undefined) return
    if (list.includes(name)) {
      check.fail([key, place], `"${name}" is listed twice`)
    } else {
      list.push(name)
      found(name, [key, place])
    }
  })
  return list
}

function emptyScope(check: FileCheck): Scope {
  return {
    check,
    limits: new Map(),
    refusals: new Set(),
    permissions: new Map(),
    formats: new Set(),
    enums: new Map(),
    openEnums: new Set(),
    manifestEnums: new Set(),
    types: new Map(),
    buckets: new Set(),
    atoms: new Map(),
    fields: new Map(),
  }
}

function checkLimits(scope: Scope, value: unknown, define: Define): Map<string, LimitInfo> {
  const { check } = scope
  const limits = new Map<string, LimitInfo>()
  for (const [name, raw] of check.entries(['limits'], value, 'limit', names.lower)) {
    const path = ['limits', name]
    define(check, 'limit', 'limit', name, path)
    const info: LimitInfo = {}
    limits.set(name, info)
    const kinds = (['value', 'range', 'seconds'] as const).filter(
      kind => isObject(raw) && has(raw, kind),
    )
    if (kinds.length !== 1) {
      check.fail(path, 'a limit needs exactly one of "value", "range" or "seconds"')
      continue
    }
    const kind = kinds[0]
    const options =
      kind === 'seconds'
        ? ['time', 'client', 'doc', 'reviewOnly']
        : ['client', 'unit', 'doc', 'reviewOnly', 'manifest']
    const limit = check.object(
      path,
      raw,
      `a ${kind} limit`,
      [kind, ...options],
      kind === 'seconds' ? [kind, 'time'] : [kind],
    )
    if (limit === undefined) continue
    check.boolean([...path, 'client'], limit.client)
    if (has(limit, 'doc')) check.doc([...path, 'doc'], limit.doc)
    if (has(limit, 'unit') && limit.unit !== 'bytes') {
      check.fail([...path, 'unit'], 'can only be "bytes"')
    }
    // Leaving it out is how a limit says modules count on it, so it's only ever true.
    if (has(limit, 'reviewOnly') && limit.reviewOnly !== true) {
      check.fail([...path, 'reviewOnly'], 'can only be true, or left out')
    } else if (has(limit, 'reviewOnly') && limit.client === true) {
      check.fail(
        [...path, 'reviewOnly'],
        "can't go with client, as a module that can read a limit counts on it",
      )
    }
    if (has(limit, 'manifest') && limit.manifest !== true && limit.manifest !== 'length') {
      check.fail([...path, 'manifest'], 'can only be true or "length", or left out')
    }
    if (kind === 'seconds' && has(limit, 'time')) {
      if (limit.time === 'allowed' || limit.time === 'wait') info.time = limit.time
      else check.fail([...path, 'time'], 'needs to be "allowed" or "wait"')
    }
    const range = limit.range
    if (kind !== 'range') {
      const number = check.integer([...path, kind], limit[kind], kind === 'seconds' ? 1 : 0)
      if (number !== undefined) Object.assign(info, { kind, value: number })
    } else if (
      Array.isArray(range) &&
      range.length === 2 &&
      range.every(end => Number.isSafeInteger(end) && end >= 0) &&
      range[0] <= range[1]
    ) {
      Object.assign(info, { kind, range: [range[0], range[1]] })
    } else {
      check.fail([...path, 'range'], 'needs to be [lowest, highest], whole numbers from 0')
    }
  }
  return limits
}

function checkRefusals(scope: Scope, value: unknown, define: Define): Set<string> {
  const { check } = scope
  const refusals = new Set<string>()
  for (const [code, raw] of check.entries(['refusals'], value, 'refusal', names.kebab)) {
    const path = ['refusals', code]
    refusals.add(code)
    define(check, 'refusal', 'refusal', code, path)
    const keys = ['approved', 'message', 'swift', 'table']
    const refusal = check.object(path, raw, 'a refusal', keys, ['approved', 'message'])
    if (refusal === undefined) continue
    swiftCase(check, path, code, refusal, 'refusalCase', "refusal's Swift case", define)
    check.date([...path, 'approved'], refusal.approved)
    check.string([...path, 'message'], refusal.message)
    // The docs' refusal table shows the table text where there is one, and the message otherwise,
    // so a message the table shows is held to what a cell can hold.
    if (has(refusal, 'table')) {
      cellText(check, [...path, 'table'], refusal.table)
    } else if (typeof refusal.message === 'string') {
      shownText(
        check,
        [...path, 'message'],
        refusal.message,
        ', so give the refusal a "table" text',
      )
    }
  }
  return refusals
}

// The Swift case a permission or refusal gets is its id in camel case, unless it gives a "swift"
// name, as llm-jobs does to keep today's jobs. Two can't share one, as ModulePermission and
// CallRefusal each have only one case of a name.
function swiftCase(
  check: FileCheck,
  path: Path,
  id: string,
  raw: Obj,
  space: string,
  what: string,
  define: Define,
): void {
  if (!has(raw, 'swift')) {
    define(check, space, what, camel(id), path)
    return
  }
  const name = check.name([...path, 'swift'], raw.swift, names.lower, what)
  if (name !== undefined) define(check, space, what, name, [...path, 'swift'])
}

function checkBuckets(scope: Scope, value: unknown, define: Define): void {
  const { check } = scope
  for (const [name, raw] of check.entries(['buckets'], value, 'bucket', names.lower)) {
    const path = ['buckets', name]
    scope.buckets.add(name)
    define(check, 'bucket', 'bucket', name, path)
    const keys = ['burst', 'perSecond', 'refillEvery']
    const bucket = check.object(path, raw, 'a bucket', keys, ['burst'])
    if (bucket === undefined) continue
    limitNamed(scope, [...path, 'burst'], bucket.burst, 'value')
    if (has(bucket, 'perSecond') === has(bucket, 'refillEvery')) {
      check.fail(path, 'a bucket needs exactly one of "perSecond" or "refillEvery"')
    } else if (has(bucket, 'perSecond')) {
      limitNamed(scope, [...path, 'perSecond'], bucket.perSecond, 'value')
    } else {
      const refill = limitNamed(scope, [...path, 'refillEvery'], bucket.refillEvery, 'seconds')
      if (refill?.time === 'allowed') {
        check.fail(
          [...path, 'refillEvery'],
          `"${bucket.refillEvery}" is an "allowed" time, ` +
            'where a refill is how long a call waits for its next token, so it needs "wait"',
        )
      }
    }
  }
}

function limitNamed(scope: Scope, path: Path, value: unknown, kind: LimitKind) {
  const limit = typeof value === 'string' ? scope.limits.get(value) : undefined
  if (limit === undefined) {
    scope.check.fail(path, `${shown(value)} isn't a limit of this spec or core.json`)
    return undefined
  }
  if (limit.kind !== undefined && limit.kind !== kind) {
    scope.check.fail(path, `"${value}" is a ${limit.kind} limit, where a ${kind} one is needed`)
    return undefined
  }
  return limit
}

// The rows the docs' Call caps table shows for a spec, or for core.json: each a cap and its value,
// where {limitName} stands for a limit of the spec or core.json, so the docs can't drift from it.
// No two files give a cap of the same name, as the table would then show it twice.
function checkCaps(scope: Scope, rows: unknown, define: Define): void {
  const { check } = scope
  if (rows === undefined) return
  if (!Array.isArray(rows)) {
    check.fail(['caps'], 'needs to be a list of rows, each [cap, value]')
    return
  }
  rows.forEach((row: unknown, place) => {
    const path = ['caps', place]
    if (!Array.isArray(row) || row.length !== 2) {
      check.fail(path, 'needs to be a cap and its value, as [cap, value]')
      return
    }
    const [cap, value] = row as unknown[]
    check.string([...path, 0], cap)
    if (typeof cap === 'string' && cap !== '') {
      cellText(check, [...path, 0], cap)
      define(check, 'cap', 'cap', cap, [...path, 0])
    }
    const text = cellText(check, [...path, 1], value)
    if (text === undefined) return
    for (const [, name] of text.matchAll(/\{([^{}]*)\}/g)) {
      if (!scope.limits.has(name)) {
        check.fail([...path, 1], `"{${name}}" isn't a limit of this spec or core.json`)
      }
    }
    if (/[{}]/.test(text.replace(/\{[^{}]*\}/g, ''))) {
      check.fail([...path, 1], 'can only hold { and } around the name of a limit')
    }
  })
}

// Text the docs show in a table cell as it is: a string, or a list of lines they join with a
// space, as a cell can be longer than a line of the spec. A | would end the cell, and anything
// outside ASCII would be the one character in the generated tables that isn't, so neither can be
// in it.
function cellText(check: FileCheck, path: Path, value: unknown): string | undefined {
  const lines = Array.isArray(value) && value.length > 0 ? value : [value]
  if (!lines.every(line => typeof line === 'string' && line !== '')) {
    check.fail(path, "needs to be a string that isn't empty, or a list of them")
    return undefined
  }
  const text = lines.join(' ')
  shownText(check, path, text)
  return text
}

// Text the docs' tables show, which can't hold a | or anything outside ASCII. A \u escape in the
// spec's raw text can still give a character outside it, so this reads the text it gives. A
// hidden character or an em dash is left to the check on every text, which reports it already.
// hint ends the message where there's another way to say it.
function shownText(check: FileCheck, path: Path, text: string, hint = ''): void {
  noBar(check, path, text)
  const outside = [...text].find(char => {
    const point = char.codePointAt(0) ?? 0
    return point > 0x7f && point !== 0x2014 && !isHidden(point)
  })
  if (outside !== undefined) {
    check.fail(path, `holds ${codePoint(outside)}, where the docs need plain ASCII${hint}`)
  }
}

// An Args cell written by hand names each of the call's args in backticks and no other, so it
// can't drift from the args the call takes. A value in backticks, such as `null`, isn't a name.
function argsNamed(check: FileCheck, path: Path, text: string, args: string[]): void {
  const named = [...text.matchAll(/`([A-Za-z_$][\w$]*)`/g)]
    .map(([, name]) => name)
    .filter(name => !['null', 'true', 'false'].includes(name))
  for (const name of new Set(named)) {
    if (!args.includes(name)) {
      check.fail(path, `names \`${name}\`, which isn't an arg of this call`)
    }
  }
  for (const arg of args) {
    if (!named.includes(arg)) check.fail(path, `leaves out \`${arg}\`, an arg of this call`)
  }
}

function noBar(check: FileCheck, path: Path, value: unknown): void {
  if (typeof value === 'string' && value.includes('|')) {
    check.fail(path, "holds a |, which would end its cell in the docs' table")
  }
}

type UnknownCalls = { check: FileCheck; path: Path; name: string }[]

function checkSpec(
  check: FileCheck,
  spec: Obj,
  name: string,
  core: CoreParts,
  define: Define,
  unknownCalls: UnknownCalls,
): void {
  const before = check.count()
  const keys = name === uiSpec ? [...specKeys, ...uiKeys] : specKeys
  check.object([], spec, 'a spec', keys, ['capability', 'doc'])
  if (has(spec, 'capability') && spec.capability !== name) {
    check.fail(['capability'], `needs to be "${name}", the spec's file name`)
  }
  if (has(spec, 'title')) check.string(['title'], spec.title)
  // Each call's path on bifrost, its spec's sdk and its client name, is the catalogue's name for
  // it, so no two calls, and no call and another spec's sdk, can share one.
  let group: string | undefined = sdkRoot
  if (has(spec, 'sdk')) {
    if (typeof spec.sdk === 'string' && /^bifrost(\.[a-z][A-Za-z0-9]*)?$/.test(spec.sdk)) {
      group = spec.sdk
      if (group !== sdkRoot) define(check, 'sdkPath', 'path on bifrost', group, ['sdk'])
    } else {
      group = undefined
      check.fail(
        ['sdk'],
        'needs to be bifrost, or bifrost and one more name, such as ' + 'bifrost.slack',
      )
    }
  }
  const scope = emptyScope(check)
  if (has(spec, 'doc')) check.doc(['doc'], spec.doc)
  scope.limits = new Map([...core.limits, ...checkLimits(scope, spec.limits, define)])
  scope.refusals = new Set([...core.refusals, ...checkRefusals(scope, spec.refusals, define)])
  checkCaps(scope, spec.caps, define)
  forms(scope, spec, define)
  if (name === uiSpec) checkUI(scope, spec)
  checkSignals(check, spec, define)

  const permissions = check.entries(['permissions'], spec.permissions, 'permission', names.kebab)
  for (const [id, raw] of permissions) {
    const path = ['permissions', id]
    define(check, 'permission', 'permission', id, path)
    const required = ['tier', 'approved', 'title']
    const permission = check.object(path, raw, 'a permission', permissionKeys, required)
    if (permission === undefined) continue
    scope.permissions.set(id, permission)
    swiftCase(check, path, id, permission, 'permissionCase', "permission's Swift case", define)
    if (permission.tier !== 'standard' && permission.tier !== 'permissive') {
      check.fail([...path, 'tier'], 'needs to be "standard" or "permissive"')
    }
    check.date([...path, 'approved'], permission.approved)
    check.string([...path, 'title'], permission.title)
    if (has(permission, 'target')) checkTarget(scope, [...path, 'target'], permission.target)
  }

  checkBuckets(scope, spec.buckets, define)

  const calls = check.entries(['calls'], spec.calls, 'call', names.call)
  const sampleKeys = new Set<string>()
  const clientNames = new Map<string, string>()
  for (const [callName, raw] of calls) {
    const path = ['calls', callName]
    define(check, 'call', 'call', callName, path)
    if (callName.length > callNameMost) {
      check.fail(path, `a call's name can't be over ${callNameMost} characters`)
    }
    const key = checkCall(scope, path, callName, raw)
    if (key !== undefined) sampleKeys.add(key)
    // Each call's client name is its function and its Swift case, so no two can share one.
    const client = isObject(raw) && typeof raw.client === 'string' ? parseClient(raw.client) : ''
    if (typeof client === 'string') continue
    const other = clientNames.get(client.name)
    if (other !== undefined) {
      check.fail([...path, 'client'], `"${client.name}" is already the client name of "${other}"`)
      continue
    }
    clientNames.set(client.name, callName)
    if (group !== undefined) {
      define(check, 'sdkPath', 'path on bifrost', `${group}.${client.name}`, [...path, 'client'])
    }
  }

  // A target only holds a call's args to it through its format, so one with none would leave every
  // call that needs the permission unchecked.
  for (const [id, { target }] of scope.permissions) {
    const needed = calls.some(
      ([, call]) =>
        isObject(call) &&
        (has(call, 'permission') ? call.permission === id : scope.permissions.size === 1),
    )
    if (needed && isObject(target) && !has(target, 'format')) {
      check.fail(
        ['permissions', id, 'target'],
        "needs a format, as calls need this permission and it's how the checker finds the args " +
          'to hold to it',
      )
    }
  }

  checkArgTexts(scope, spec.calls)
  checkAnswerMosts(scope, spec.calls)

  const sampleNames = new Set<string>()
  for (const [sample, raw] of check.entries(['samples'], spec.samples, 'sample', names.lower)) {
    sampleNames.add(sample)
    if (!isObject(raw)) {
      check.fail(['samples', sample], 'needs to be an object of sample values by call')
      continue
    }
    for (const [key, value] of Object.entries(raw)) {
      const path = ['samples', sample, key]
      if (!sampleKeys.has(key)) {
        check.fail(path, 'isn\'t a call of this spec with a sample, or the "at" of one')
      }
      noRepeats(check, path, value)
    }
  }

  const callNames = new Set(calls.map(([callName]) => callName))
  checkExamples(scope, spec.examples, callNames, sampleNames, unknownCalls)

  texts(
    check,
    spec,
    [],
    path =>
      path[0] === 'samples' ||
      (path[0] === 'examples' &&
        path.length === 3 &&
        (path[2] === 'args' || path[2] === 'answer' || path[2] === 'call')) ||
      (path[0] === 'calls' && path.length === 5 && path[2] === 'args' && path[4] === 'default'),
  )

  // The values are only read against their forms once the forms themselves have passed, so a
  // broken form isn't reported a second time through every value that uses it.
  if (check.count() === before) checkValues(scope, spec)
}

// Heimdall refuses what a module sends rather than cutting it, so kept text, which Bifrost cuts to
// fit, can't be in an arg or in any type an arg reaches, through lists, nullables, maps and the
// fields of each type. Nor can an open enum, whose reader takes values this build doesn't know.
function checkArgTexts(scope: Scope, calls: unknown): void {
  if (!isObject(calls)) return
  const reached = new Set<string>()
  const visit = (form: unknown, path: Path): void => {
    if (typeof form === 'string') {
      if (scope.fields.has(form)) reach(form)
      if (scope.openEnums.has(form)) {
        scope.check.fail(path, `"${form}" is open, so it can only be in what Bifrost answers`)
      }
      return
    }
    if (!isObject(form)) return
    if (has(form, 'kept')) {
      scope.check.fail(path, "kept text is cut to fit, so it can't be in what a module sends")
    }
    if (has(form, 'type')) visit(form.type, path)
    if (has(form, 'list')) visit(form.list, [...path, 'list'])
    if (has(form, 'nullable')) visit(form.nullable, [...path, 'nullable'])
    if (isObject(form.map)) visit(form.map.value, [...path, 'map', 'value'])
  }
  const reach = (type: string): void => {
    if (reached.has(type)) return
    reached.add(type)
    for (const [field, form] of Object.entries(scope.fields.get(type) ?? {})) {
      visit(form, ['types', type, 'fields', field])
    }
  }
  for (const [name, call] of Object.entries(calls)) {
    if (!isObject(call) || !isObject(call.args)) continue
    for (const [arg, form] of Object.entries(call.args)) visit(form, ['calls', name, 'args', arg])
  }
}

// Nothing cuts a list an answer gives to its most, as only a fit cuts an answer, so a most with no
// fit would publish a cap Bifrost doesn't keep. Without one, a list anywhere in the answer, through
// nullables, maps and the fields of each type, can't say most.
function checkAnswerMosts(scope: Scope, calls: unknown): void {
  if (!isObject(calls)) return
  for (const [name, call] of Object.entries(calls)) {
    if (!isObject(call) || has(call, 'fit')) continue
    const reached = new Set<string>()
    const visit = (form: unknown, path: Path): void => {
      if (typeof form === 'string') {
        const fields = scope.fields.get(form)
        if (fields === undefined || reached.has(form)) return
        reached.add(form)
        for (const [field, each] of Object.entries(fields)) {
          visit(each, ['types', form, 'fields', field])
        }
        return
      }
      if (!isObject(form)) return
      if (has(form, 'list') && has(form, 'most')) {
        scope.check.fail(
          [...path, 'most'],
          `nothing cuts ${name}'s answer to it, so put it in the sample's shape, or give the ` +
            'call a fit that cuts the list',
        )
      }
      if (has(form, 'type')) visit(form.type, path)
      if (has(form, 'list')) visit(form.list, [...path, 'list'])
      if (has(form, 'nullable')) visit(form.nullable, [...path, 'nullable'])
      if (isObject(form.map)) visit(form.map.value, [...path, 'map', 'value'])
      if (Array.isArray(form.oneOf)) {
        for (const [index, each] of form.oneOf.entries()) visit(each, [...path, 'oneOf', index])
      }
    }
    visit(call.answer, ['calls', name, 'answer'])
  }
}

// Checks each sample value against its call's sample shape, and each example's answer against
// its call's answer. An example's args are checked against the call's args unless it's refused
// before Heimdall reads them, or with bad-input, as those args are wrong on purpose.
function checkValues(scope: Scope, spec: Obj): void {
  const { check } = scope
  const forms: Forms = {
    formats: scope.atoms,
    enums: scope.enums,
    types: scope.fields,
    values: new Map(
      [...scope.limits].flatMap(([name, limit]) =>
        limit.value === undefined ? [] : [[name, limit.value] as const],
      ),
    ),
    ranges: rangeLimits(scope),
  }
  const report = (path: Path, form: ValueForm, value: unknown, way: Way) => {
    const problem = valueProblem(forms, form, value, way)
    if (problem !== undefined) check.fail([...path, ...problem.at], problem.message)
  }
  const calls = (spec.calls ?? {}) as Record<string, Obj>
  for (const [sample, values] of Object.entries((spec.samples ?? {}) as Record<string, Obj>)) {
    for (const [key, value] of Object.entries(values)) {
      for (const call of Object.values(calls)) {
        const shape = (call.sample as Obj | undefined)?.shape as ValueForm | undefined
        const at = (call.sample as Obj | undefined)?.at
        if (shape !== undefined && (at === key || calls[key] === call)) {
          report(['samples', sample, key], shape, value, 'read')
        }
      }
    }
  }
  for (const [name, type] of Object.entries((spec.types ?? {}) as Record<string, Obj>)) {
    for (const [field, value] of Object.entries((type.sample ?? {}) as Obj)) {
      const form = scope.fields.get(name)?.[field]
      if (form !== undefined) {
        report(['types', name, 'sample', field], form as ValueForm, value, 'read')
      }
    }
  }
  // A default is read as if the module had sent it, so it has to pass its arg's form. An int's can
  // name a value limit.
  for (const [name, call] of Object.entries(calls)) {
    for (const [arg, form] of Object.entries(call.args as Record<string, unknown>)) {
      if (!isObject(form) || !has(form, 'default')) continue
      const given = form.default
      const value = typeof given === 'string' && has(form, 'int') ? forms.values.get(given) : given
      report(['calls', name, 'args', arg, 'default'], form as unknown as ValueForm, value, 'read')
    }
  }
  for (const [place, example] of ((spec.examples ?? []) as Obj[]).entries()) {
    const call = calls[example.call as string]
    if (call === undefined) continue
    const path = ['examples', place]
    if (has(example, 'answer')) {
      report([...path, 'answer'], call.answer as ValueForm, expanded(example.answer), 'given')
    }
    if (has(example, 'refused') && beforeArgs.has(example.refused as string)) continue
    const args = expanded(example.args) as Obj
    const argForms = call.args as Record<string, ValueForm & Obj>
    for (const key of Object.keys(args)) {
      if (!has(argForms, key)) check.fail([...path, 'args', key], "isn't an arg of the call")
    }
    for (const [arg, form] of Object.entries(argForms)) {
      if (has(args, arg)) {
        report([...path, 'args', arg], form, args[arg], 'read')
      } else if (!(isObject(form) && (has(form, 'default') || form.optional === true))) {
        check.fail([...path, 'args'], `needs "${arg}", as the call has no default for it`)
      }
    }
  }
}

// The value with each {"$repeat": s, "times": n} spelt out as the string it stands for.
function expanded(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(expanded)
  if (!isObject(value)) return value
  if (has(value, '$repeat')) return String(value.$repeat).repeat(value.times as number)
  return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, expanded(item)]))
}

// The range limits a pattern's count or an int can name, with their ends.
function rangeLimits(scope: Scope): Map<string, [number, number]> {
  return new Map(
    [...scope.limits].flatMap(([name, limit]) =>
      limit.range === undefined ? [] : [[name, limit.range] as const],
    ),
  )
}

// Formats, enums and types share one set of names, as a bare string can be any of them, and every
// name is read before any form is checked, so a type can use one defined after it.
function forms(scope: Scope, spec: Obj, define: Define): void {
  const { check } = scope
  const ranges = rangeLimits(scope)
  for (const [format, pattern] of check.entries(['formats'], spec.formats, 'format', names.lower)) {
    const path = ['formats', format]
    scope.formats.add(format)
    define(check, 'form', 'format', format, path)
    if (isPrimitive(format) || format === 'null') {
      check.fail(path, `"${format}" is a primitive, so a format can't take it`)
    }
    const read = typeof pattern === 'string' ? parsePattern(pattern, ranges) : undefined
    if (read === undefined) check.fail(path, 'needs to be a pattern')
    else if ('problem' in read) check.fail(path, `isn't in the safe grammar: ${read.problem}`)
    else scope.atoms.set(format, read.atoms)
  }

  for (const [enumName, raw] of check.entries(['enums'], spec.enums, 'enum', names.upper)) {
    const path = ['enums', enumName]
    define(check, 'form', 'enum', enumName, path)
    let values = raw
    if (isObject(raw)) {
      const mark = has(raw, 'manifest') ? 'manifest' : 'open'
      const what = mark === 'open' ? 'an open enum' : "a manifest's enum"
      check.object(path, raw, what, ['values', mark], ['values', mark])
      if (has(raw, mark) && raw[mark] !== true) {
        check.fail([...path, mark], 'can only be true, as a plain list is a closed enum')
      }
      values = raw.values
      if (mark === 'open') scope.openEnums.add(enumName)
      else scope.manifestEnums.add(enumName)
    }
    const list: unknown[] = Array.isArray(values) ? values : []
    scope.enums.set(
      enumName,
      list.filter(value => typeof value === 'string'),
    )
    // A manifest's enum is a Swift enum of its own, so each value has to be able to name a case.
    const caseNames = scope.manifestEnums.has(enumName)
    const pattern = caseNames ? names.lower : names.enumValue
    const good = (value: unknown) => typeof value === 'string' && pattern.test(value)
    if (list.length === 0 || !list.every(good) || new Set(list).size !== list.length) {
      check.fail(
        path,
        caseNames
          ? 'needs to be a list of different values, each a name in lower camel case'
          : 'needs to be a list of different values, each of letters, digits, ., _ and -',
      )
    }
  }

  const types = check.entries(['types'], spec.types, 'type', names.upper)
  for (const [typeName, raw] of types) {
    const fields = isObject(raw) && isObject(raw.fields) ? raw.fields : {}
    scope.types.set(typeName, Object.keys(fields))
    scope.fields.set(typeName, fields as Record<string, Field>)
    define(check, 'form', 'type', typeName, ['types', typeName])
  }
  for (const [typeName, raw] of types) {
    const path = ['types', typeName]
    const type = check.object(path, raw, 'a type', typeKeys, ['fields'])
    if (type === undefined) continue
    if (has(type, 'doc')) check.doc([...path, 'doc'], type.doc)
    if (has(type, 'swift')) {
      const swift = check.name([...path, 'swift'], type.swift, names.upper, 'Swift type')
      if (swift !== undefined) define(check, 'swift', 'Swift type', swift, [...path, 'swift'])
    }
    if (isObject(type.fields) && Object.keys(type.fields).length === 0) {
      check.fail([...path, 'fields'], 'a type needs at least one field')
    }
    const fields = check.entries([...path, 'fields'], type.fields, 'field', names.lower)
    for (const [field, form] of fields) {
      if (fieldNamesTaken.includes(field)) {
        check.fail(
          [...path, 'fields', field],
          `a field can't be called "${field}", as the ` +
            'code generated for its type uses that name itself',
        )
      }
      checkForm(scope, [...path, 'fields', field], form, 'field')
    }
    if (!has(type, 'sample')) continue
    for (const [field] of check.entries([...path, 'sample'], type.sample, 'field', names.lower)) {
      if (fields.some(([known]) => known === field)) continue
      check.fail([...path, 'sample', field], "isn't a field of the type")
    }
  }
}

// The building blocks and icons of ui.json.
function checkUI(scope: Scope, spec: Obj): void {
  const { check } = scope
  if (has(spec, 'icons')) nameList(check, ['icons'], spec.icons, 1)
  for (const [name, raw] of check.entries(['blocks'], spec.blocks, 'block', names.upper)) {
    const path = ['blocks', name]
    const needed = ['doc', 'props', 'required', 'children']
    const block = check.object(path, raw, 'a block', [...needed, 'exactlyOne'], needed)
    if (block === undefined) continue
    if (has(block, 'doc')) check.doc([...path, 'doc'], block.doc)
    const props = check.entries([...path, 'props'], block.props, 'prop', names.lower)
    for (const [prop, form] of props) {
      const at = [...path, 'props', prop]
      if (prop === 'children') check.fail(at, 'children is what the block holds, so say it there')
      checkProp(scope, at, form)
    }
    const known = new Set(props.map(([prop]) => prop))
    for (const [key, least] of [
      ['required', 0],
      ['exactlyOne', 2],
    ] as const) {
      if (!has(block, key)) continue
      const listed = nameList(check, [...path, key], block[key], least)
      listed.forEach((prop, place) => {
        if (!known.has(prop)) {
          check.fail([...path, key, place], `"${prop}" isn't a prop of the block`)
        }
      })
    }
    if (!(childRules as readonly unknown[]).includes(block.children)) {
      check.fail([...path, 'children'], 'needs to be "none", "text" or "blocks"')
    }
  }
}

// A signal's name, or a signal's and one of its keys', such as update.slack.
const signalOrKey = /^[a-z][A-Za-z0-9]*(\.[a-z][A-Za-z0-9]*)?$/

// The signals a spec's capability sends. A module hears one by its name alone, so a name is only
// ever one spec's.
function checkSignals(check: FileCheck, spec: Obj, define: Define): void {
  for (const [name, form] of check.entries(['signals'], spec.signals, 'signal', names.lower)) {
    define(check, 'signal', 'signal', name, ['signals', name])
    checkSignal(check, ['signals', name], form)
  }
  for (const [name, doc] of check.entries(['signalDocs'], spec.signalDocs, 'signal', names.lower)) {
    const path = ['signalDocs', name]
    if (!isObject(spec.signals) || !has(spec.signals, name)) {
      check.fail(path, `"${name}" isn't one of the signals`)
    }
    check.doc(path, doc)
  }
  for (const [name, doc] of check.entries(
    ['signalsWithout'],
    spec.signalsWithout,
    'signal',
    signalOrKey,
  )) {
    const path = ['signalsWithout', name]
    const [signal, key] = name.split('.')
    const form = isObject(spec.signals) && has(spec.signals, signal) ? spec.signals[signal] : null
    if (form === null || (key !== undefined && !(isObject(form) && has(form, key)))) {
      check.fail(path, `"${name}" isn't one of the signals or a signal's key`)
    }
    check.doc(path, doc)
  }
}

// A list of at least so many different names, each as an enum's value can be.
function nameList(check: FileCheck, path: Path, value: unknown, least: number): string[] {
  const good = (each: unknown) => typeof each === 'string' && names.enumValue.test(each)
  if (
    !Array.isArray(value) ||
    value.length < least ||
    !value.every(good) ||
    new Set(value).size !== value.length
  ) {
    const most = least === 0 ? '' : `, ${least} or more`
    check.fail(path, `needs to be a list of different names${most}`)
    return []
  }
  return value
}

const propKinds = ['text', 'line', 'int', 'choice', 'options']

// A prop is the bare name of a kind that has nothing to say, or an object with the kind as one key
// and what else there is beside it: its doc, whether a text is cut, and lines.
function checkProp(scope: Scope, path: Path, form: unknown): void {
  const { check } = scope
  if ((plainProps as readonly unknown[]).includes(form)) return
  const kind = isObject(form) ? kindOf(form) : undefined
  if (!isObject(form) || kind === undefined) {
    const plain = plainProps.map(each => `"${each}"`).join(', ')
    const listed = [...propKinds, ...plainProps].map(each => `"${each}"`).join(', ')
    check.fail(path, `needs to be one of ${plain}, or an object with one of ${listed}`)
    return
  }
  const at = [...path, kind]
  const isText = kind === 'text' || kind === 'line'
  const own = kind === 'text' ? ['lines', 'cut'] : isText ? ['cut'] : []
  check.object(path, form, `a ${kind} prop`, [kind, ...own, 'doc'])
  if (has(form, 'doc')) check.doc([...path, 'doc'], form.doc)
  for (const key of own) {
    if (has(form, key) && form[key] !== true) {
      check.fail([...path, key], 'can only be true, or left out')
    }
  }
  if (kind === 'text') {
    limitNamed(scope, at, form.text, 'value')
  } else if (kind === 'choice') {
    nameList(check, at, form.choice, 1)
  } else if (kind === 'handler') {
    if (form.handler !== true) check.name(at, form.handler, names.lower, 'handler argument')
  } else if (propKinds.includes(kind)) {
    const ends = form[kind]
    const isEnd = (end: unknown) => Number.isSafeInteger(end) && (end as number) >= 0
    // A line's limit needs a name, as the renderer cuts to the one the Bifrost it runs on has.
    const last = Array.isArray(ends) ? ends[1] : undefined
    const good =
      Array.isArray(ends) &&
      ends.length === 2 &&
      isEnd(ends[0]) &&
      ((kind !== 'options' && typeof last === 'string') || (kind !== 'line' && isEnd(last))) &&
      !(ends[0] > ends[1])
    if (!good) check.fail(at, `needs to be ${rangeText[kind]}`)
  } else if (form[kind] !== true) {
    check.fail(at, 'can only be true')
  }
}

const rangeText: Record<string, string> = {
  line: '[lowest, the name of a limit], where the lowest is a whole number from 0',
  int: "[lowest, highest], whole numbers from 0, or a limit's name for the highest",
  options: '[lowest, highest], whole numbers from 0',
}

// The one kind an object says a prop is.
function kindOf(form: Obj): string | undefined {
  const kinds = [...propKinds, ...plainProps].filter(kind => has(form, kind))
  return kinds.length === 1 ? kinds[0] : undefined
}

// A range can end at another spec's limit, as a DiscussButton's title does at discuss.json's, so
// the names are looked up once every spec is read.
function checkEnds(specs: LoadedSpec[], limits: ReadonlyMap<string, number>): void {
  for (const { check, raw } of specs) {
    if (!isObject(raw.blocks)) continue
    for (const [name, block] of Object.entries(raw.blocks)) {
      if (!isObject(block) || !isObject(block.props)) continue
      for (const [prop, form] of Object.entries(block.props)) {
        const kind = isObject(form) ? kindOf(form) : undefined
        if (!isObject(form) || (kind !== 'line' && kind !== 'int') || !Array.isArray(form[kind])) {
          continue
        }
        const [low, end] = form[kind] as unknown[]
        if (typeof end !== 'string') continue
        const path = ['blocks', name, 'props', prop, kind]
        const most = limits.get(end)
        if (most === undefined) check.fail([...path, 1], `"${end}" isn't a value limit of any spec`)
        else if ((low as number) > most) check.fail(path, `starts above "${end}", which is ${most}`)
      }
    }
  }
}

// Every value limit of core.json and the specs by its name, which no two of them share.
function valueLimits(files: Obj[]): Map<string, number> {
  return new Map(
    files.flatMap(file =>
      Object.entries(isObject(file.limits) ? file.limits : {}).flatMap(([name, limit]) =>
        isObject(limit) && typeof limit.value === 'number' ? [[name, limit.value] as const] : [],
      ),
    ),
  )
}

// A block as the rest of the generator reads it.
function fillBlock(raw: Obj, limits: ReadonlyMap<string, number>): Block {
  const props = Object.entries(raw.props as Obj).map(([name, form]) => [name, propOf(form, limits)])
  return { ...raw, props: Object.fromEntries(props) } as unknown as Block
}

function propOf(raw: unknown, limits: ReadonlyMap<string, number>): Prop {
  if (!isObject(raw)) return { form: raw as PropForm }
  const { doc, cut, ...form } = raw
  const kind = kindOf(raw) as string
  const beside = {
    ...(doc === undefined ? {} : { doc }),
    ...(cut === undefined ? {} : { cut }),
    ...(typeof form.handler === 'string' ? { gives: form.handler } : {}),
  }
  if (!propKinds.includes(kind)) return { form: kind as PropForm, ...beside } as Prop
  if (kind !== 'line' && kind !== 'int') return { form, ...beside } as unknown as Prop
  const [low, end] = form[kind] as unknown[]
  const range = typeof end === 'string' ? { [kind]: [low, limits.get(end)], end } : form
  return { form: range, ...beside } as unknown as Prop
}

const isStringList = (form: unknown) => isObject(form) && form.list === 'string'

// A signal's value: "null", "string", {"list": "string"}, or an object of keys.
function checkSignal(check: FileCheck, path: Path, form: unknown): void {
  if (form === 'null' || form === 'string') return
  if (isObject(form) && has(form, 'list')) {
    check.object(path, form, 'a list', ['list'])
    if (!isStringList(form)) check.fail([...path, 'list'], 'can only be "string"')
    return
  }
  if (!isObject(form) || Object.keys(form).length === 0) {
    check.fail(path, 'needs to be "null", "string", {"list": "string"} or an object of keys')
    return
  }
  for (const [key, inner] of check.entries(path, form, 'key', names.lower)) {
    const at = [...path, key]
    if (key === 'only' || key === 'optional') {
      check.fail(at, `a key can't be called "${key}", which says what a key holds`)
      continue
    }
    if (inner === 'string') continue
    const only = isObject(inner) && inner.only === true && !has(inner, 'list')
    if (!isObject(inner) || (!only && (has(inner, 'only') || !isStringList(inner)))) {
      check.fail(at, 'needs to be "string", {"list": "string"} or {"only": true}')
      continue
    }
    check.object(at, inner, 'a key', [only ? 'only' : 'list', 'optional'])
    if (has(inner, 'optional') && inner.optional !== true) {
      check.fail([...at, 'optional'], 'can only be true, or left out')
    }
  }
}

function checkTarget(scope: Scope, path: Path, raw: unknown): void {
  const { check } = scope
  const required = ['kind', 'most', 'chosenBy']
  const target = check.object(path, raw, 'a target', targetKeys, required)
  if (target === undefined) return
  if (target.kind !== 'channels' && target.kind !== 'hosts') {
    check.fail([...path, 'kind'], 'needs to be "channels" or "hosts"')
  }
  if (target.chosenBy !== 'picker' && target.chosenBy !== 'manifest') {
    check.fail([...path, 'chosenBy'], 'needs to be "picker" or "manifest"')
  }
  check.integer([...path, 'most'], target.most, 1)
  if (has(target, 'format') && !scope.formats.has(target.format as string)) {
    check.fail([...path, 'format'], `${shown(target.format)} isn't a format of this spec`)
  }
  if (has(target, 'refusal') && !scope.refusals.has(target.refusal as string)) {
    check.fail(
      [...path, 'refusal'],
      `${shown(target.refusal)} isn't a refusal of this spec or core.json`,
    )
  }
}

// An arg is held to a target by its format's name, so a second format with the same pattern, in any
// spec, would let a call take what a permission targets with nothing asking for its target.
function checkOneFormat(specs: LoadedSpec[]): void {
  const entries = (value: unknown) => (isObject(value) ? Object.entries(value) : [])
  for (const { name, raw } of specs) {
    for (const [id, permission] of entries(raw.permissions)) {
      const target = isObject(permission) ? permission.target : undefined
      const format = isObject(target) ? target.format : undefined
      const pattern = entries(raw.formats).find(([own]) => own === format)?.[1]
      if (typeof pattern !== 'string') continue
      for (const { check, name: other, raw: spec } of specs) {
        for (const [second, its] of entries(spec.formats)) {
          if (its !== pattern || (other === name && second === format)) continue
          check.fail(
            ['formats', second],
            other === name
              ? `has the pattern of "${format}", which "${id}" targets, so use that one`
              : `has the pattern of "${format}" in ${name}.json, which "${id}" targets there and ` +
                  'nothing checks here, so take it in a call of that spec',
          )
        }
      }
    }
  }
}

// Checks a call, and gives the key its sample takes in a sample set when it has a sample.
function checkCall(scope: Scope, path: Path, name: string, raw: unknown): string | undefined {
  const { check } = scope
  const required = ['client', 'args', 'answer', 'doc', 'table']
  const call = check.object(path, raw, 'a call', callKeys, required)
  if (call === undefined) return undefined
  if (has(call, 'client')) check.string([...path, 'client'], call.client)
  if (typeof call.client === 'string' && call.client !== '' && isObject(call.args)) {
    checkClient(check, [...path, 'client'], call.client, call.args)
  }
  for (const [arg, form] of check.entries([...path, 'args'], call.args, 'arg', names.lower)) {
    if (argNamesTaken.includes(arg)) {
      check.fail(
        [...path, 'args', arg],
        `an arg can't be called "${arg}", as the code ` +
          'generated for the call uses that name itself',
      )
    } else if (objectNames.includes(arg)) {
      check.fail(
        [...path, 'args', arg],
        `an arg can't be called "${arg}", as every JavaScript ` +
          'object has it, so the framework would take a call that leaves it out as sending it',
      )
    }
    checkForm(scope, [...path, 'args', arg], form, 'arg')
  }
  checkCallTargets(scope, path, call)
  if (has(call, 'answer')) checkForm(scope, [...path, 'answer'], call.answer, 'answer')
  if (has(call, 'doc')) check.doc([...path, 'doc'], call.doc)
  if (has(call, 'table')) {
    const table = check.object(
      [...path, 'table'],
      call.table,
      'a table',
      ['answer', 'args'],
      ['answer'],
    )
    if (table !== undefined && has(table, 'answer')) {
      cellText(check, [...path, 'table', 'answer'], table.answer)
    }
    if (table !== undefined && has(table, 'args')) {
      const text = cellText(check, [...path, 'table', 'args'], table.args)
      if (text !== undefined && isObject(call.args)) {
        argsNamed(check, [...path, 'table', 'args'], text, Object.keys(call.args))
      }
    }
  }
  if (has(call, 'bucket') && !scope.buckets.has(call.bucket as string)) {
    check.fail([...path, 'bucket'], `${shown(call.bucket)} isn't a bucket of this spec`)
  }
  // A call that needs no permission says so with null, so a spec that lost its permissions by
  // mistake can't make its calls open. Only in a spec with one can a call leave it out to take it.
  if (has(call, 'permission')) {
    if (call.permission !== null && !scope.permissions.has(call.permission as string)) {
      check.fail(
        [...path, 'permission'],
        `${shown(call.permission)} isn't a permission of this spec`,
      )
    }
  } else if (scope.permissions.size === 0) {
    check.fail(path, 'a call needs "permission": null in a spec with no permissions')
  } else if (scope.permissions.size > 1) {
    check.fail(path, 'a call needs "permission" in a spec with more than one')
  }
  if (has(call, 'filterAnswer')) {
    if (call.filterAnswer !== false) {
      check.fail([...path, 'filterAnswer'], 'can only be false')
    } else if (name !== 'storage.get') {
      check.fail([...path, 'filterAnswer'], 'only storage.get can skip the secret filter')
    }
  }
  if (has(call, 'fit')) check.name([...path, 'fit'], call.fit, names.lower, 'fit function')

  if (!has(call, 'sample')) return undefined
  const at = [...path, 'sample']
  const sample = check.object(at, call.sample, 'a sample', ['shape', 'custom', 'at'])
  if (sample === undefined) return undefined
  check.boolean([...at, 'custom'], sample.custom)
  if (has(sample, 'shape')) checkForm(scope, [...at, 'shape'], sample.shape, 'inner')
  else if (sample.custom !== true) check.fail(at, "a sample needs a shape unless it's custom")
  if (!has(sample, 'at')) return name
  if (sample.at === 'storage') return sample.at
  check.fail(
    [...at, 'at'],
    'can only be "storage", the one other place sample-data.json holds ' + 'a sample',
  )
  return undefined
}

// What to do about an arg that holds what a permission targets and says nothing: whole when it's
// the format itself, and unneeded when its call doesn't need that permission.
function untargeted(whole: boolean, unneeded: boolean, permission: string, format: string): string {
  const targets = `"${format}", which "${permission}" targets`
  const needs = `"permission": "${permission}"`
  if (!whole) {
    const own = `holds a ${targets} and can only check as an arg of its own`
    const move = unneeded ? ` in a call with ${needs}, so make it that` : ', so make it one'
    return `${own}${move}, or, if it never had a target, say "target": null with a "whyNoTarget"`
  }
  return unneeded
    ? `is a ${targets}, so the call needs ${needs} and the arg "target": "${permission}", or, if ` +
        'it never had a target, the arg "target": null with a "whyNoTarget"'
    : `is a ${targets}, so it needs "target": "${permission}", or, if it never had one, ` +
        '"target": null with a "whyNoTarget"'
}

// Holds a call's args to what the spec's permissions target. The router checks the one arg with a
// target against what the user chose, so an arg that holds what a permission targets and says
// nothing about it would let a module name one the user didn't choose, all the more in a call that
// doesn't need that permission. It either says its target or, with "target": null, why the call is
// safe without. A target has to be the permission the call needs, as the router keeps what the user
// chose when they turn the permission off, and only a call that needs it then stops. Only the
// format's name shows that an arg holds one, so an id taken as plain text gets past this.
function checkCallTargets(scope: Scope, path: Path, call: Obj): void {
  const { check } = scope
  const args = isObject(call.args) ? Object.entries(call.args) : []
  const targeted = args.filter(([, form]) => isObject(form) && typeof form.target === 'string')
  if (targeted.length > 1) check.fail([...path, 'args'], 'only one arg of a call can have a target')
  const id = has(call, 'permission')
    ? call.permission
    : scope.permissions.size === 1
      ? [...scope.permissions.keys()][0]
      : undefined
  // A call that doesn't say what it needs, or needs a permission that isn't there, is a problem of
  // its own, so its args aren't held to what it needs.
  const known = id === null || scope.permissions.has(id as string)
  for (const [arg, form] of args) {
    const at = [...path, 'args', arg]
    const held = heldTarget(scope.permissions, scope.fields, id, form)
    if (isObject(form) && has(form, 'target')) {
      if (form.target === null && held === undefined) {
        check.fail(
          [...at, 'target'],
          'can only be null for an arg that holds a format a permission of this spec targets',
        )
      } else if (known && form.target !== id && scope.permissions.has(form.target as string)) {
        let message = 'needs to be the permission the call needs'
        if (held?.permission === id) {
          message =
            `is "${form.target}", but the call needs "${id}", whose choices are the ones to ` +
            'check'
        } else if (held?.permission === form.target) {
          message =
            `is "${form.target}", which the call doesn't need, so it would run with ` +
            `"${form.target}" off: say "permission": "${form.target}", or, if the arg never had ` +
            'a target, "target": null with a "whyNoTarget"'
        }
        check.fail([...at, 'target'], message)
      }
      continue
    }
    if (held === undefined) continue
    const { permission, format } = held
    const whole = form === format || (isObject(form) && (form.format ?? form.type) === format)
    check.fail(at, untargeted(whole, known && permission !== id, permission, format))
  }
}

// A call's client signature, name(arg, arg, { arg, arg }), names every arg once. An arg that's
// needed can't come after one that can be left out, as a TypeScript parameter can't, and the
// { } group goes last.
function checkClient(check: FileCheck, path: Path, client: string, args: Obj): void {
  const signature = parseClient(client)
  if (typeof signature === 'string') {
    check.fail(path, signature)
    return
  }
  const named = [...signature.positional, ...(signature.options ?? [])]
  const seen = new Set<string>()
  for (const name of named) {
    if (seen.has(name)) check.fail(path, `names "${name}" twice`)
    else if (!has(args, name)) check.fail(path, `"${name}" isn't an arg of the call`)
    seen.add(name)
  }
  for (const arg of Object.keys(args)) {
    if (!seen.has(arg)) check.fail(path, `leaves out the arg "${arg}"`)
  }
  const canBeLeftOut = (name: string) => {
    const arg = args[name]
    return isObject(arg) && (has(arg, 'default') || arg.optional === true)
  }
  let optional: string | undefined
  for (const name of signature.positional) {
    if (optional !== undefined && has(args, name) && !canBeLeftOut(name)) {
      check.fail(
        path,
        `"${name}" is needed, so it can't come after "${optional}", which can be ` + 'left out',
      )
    }
    if (canBeLeftOut(name)) optional ??= name
  }
}

// Checks a form and says what it turned out to be.
function checkForm(scope: Scope, path: Path, value: unknown, place: Place): Resolved {
  const { check } = scope
  if (typeof value === 'string') return named(scope, path, value, place === 'answer')
  if (!isObject(value)) {
    check.fail(path, 'needs to be a name or a form object')
    return undefined
  }
  const present = formKeys.filter(key => has(value, key))
  if (present.length !== 1) {
    const listed = (present.length === 0 ? formKeys : present).map(key => `"${key}"`)
    check.fail(
      path,
      present.length === 0
        ? `a form needs one of ${listed.join(', ')}`
        : `a form can't be ${listed.join(' and ')} at once`,
    )
    return undefined
  }
  const form = present[0]
  if (form === 'oneOf' && place !== 'answer') {
    check.fail(path, "a oneOf can only be a call's whole answer")
    return undefined
  }
  const keys = [form, ...formOptions[form], ...placeOptions[place]]
  check.object(path, value, `${form === 'int' ? 'an' : 'a'} ${form} form`, keys)
  const resolved = formOf(scope, path, form, value)
  if (place === 'arg') argOptions(scope, path, value, resolved)
  return resolved
}

function named(scope: Scope, path: Path, name: string, canBeNull: boolean): Resolved {
  if (name === 'null' && canBeNull) return { kind: 'null' }
  if (isPrimitive(name)) return { kind: name as 'bool' | 'string' | 'json' | 'time' }
  if (scope.formats.has(name)) return { kind: 'format', name }
  const values = scope.enums.get(name)
  if (scope.manifestEnums.has(name)) {
    scope.check.fail(path, `"${name}" is a manifest's, so no call can send or answer it`)
    return undefined
  }
  if (values !== undefined) return { kind: 'enum', values }
  const fields = scope.types.get(name)
  if (fields !== undefined) return { kind: 'type', fields }
  const what = canBeNull ? '"null", a primitive' : 'a primitive'
  scope.check.fail(path, `"${name}" isn't ${what} or a format, enum or type of this spec`)
  return undefined
}

function formOf(scope: Scope, path: Path, form: FormKey, value: Obj): Resolved {
  const { check } = scope
  const at = [...path, form]
  const inner = value[form]
  switch (form) {
    case 'format':
      if (typeof inner === 'string' && scope.formats.has(inner)) {
        return { kind: 'format', name: inner }
      }
      check.fail(at, `${shown(inner)} isn't a format of this spec`)
      return undefined
    case 'type':
      if (typeof inner === 'string') return named(scope, at, inner, false)
      check.fail(at, 'needs to name a primitive, a format, an enum or a type')
      return undefined
    case 'int':
      return intForm(scope, at, inner)
    case 'text': {
      const limit = limitNamed(scope, at, inner, 'value')
      if (has(value, 'min')) check.integer([...path, 'min'], value.min, 0, limit?.value)
      const lines = value.lines
      if (
        has(value, 'lines') &&
        (typeof lines !== 'string' ||
          lines === '' ||
          ![...lines].every(char => char === '\n' || char === '\t') ||
          new Set(lines).size !== lines.length)
      ) {
        check.fail(
          [...path, 'lines'],
          'needs to hold the hidden characters the text can have, ' + 'from "\\n" and "\\t"',
        )
      }
      return { kind: 'text' }
    }
    case 'clean':
      limitNamed(scope, at, inner, 'value')
      check.boolean([...path, 'lines'], value.lines)
      check.boolean([...path, 'notBlank'], value.notBlank)
      return { kind: 'text' }
    case 'kept':
      check.integer(at, inner, 1)
      for (const option of ['trim', 'lines', 'ellipsis']) {
        check.boolean([...path, option], value[option])
      }
      return { kind: 'text' }
    case 'list': {
      const item = checkForm(scope, at, inner, 'inner')
      if (typeof value.most === 'string') limitNamed(scope, [...path, 'most'], value.most, 'value')
      else if (has(value, 'most')) check.integer([...path, 'most'], value.most, 1)
      const unique = value.unique
      const fields = item?.kind === 'type' ? item.fields : []
      if (has(value, 'unique') && !fields.includes(unique as string)) {
        check.fail([...path, 'unique'], `${shown(unique)} isn't a field of the list's type`)
      }
      return { kind: 'list' }
    }
    case 'nullable': {
      const resolved = checkForm(scope, at, inner, 'inner')
      if (resolved?.kind === 'nullable' || resolved?.kind === 'json') {
        check.fail(at, 'can already be null')
      }
      return { kind: 'nullable', inner: resolved }
    }
    case 'oneOf':
      oneOf(scope, at, inner)
      return { kind: 'object' }
    case 'map': {
      const map = check.object(at, inner, 'a map', ['key', 'value'], ['key', 'value'])
      if (map === undefined) return undefined
      const parts = typeof map.key === 'string' ? map.key.split('/') : []
      if (parts.length === 0 || parts.length > 2 || !parts.every(part => scope.formats.has(part))) {
        check.fail([...at, 'key'], 'needs to name a format of this spec, or two joined with "/"')
      }
      if (has(map, 'value')) checkForm(scope, [...at, 'value'], map.value, 'inner')
      return { kind: 'object' }
    }
  }
}

function intForm(scope: Scope, path: Path, value: unknown): Resolved {
  if (typeof value === 'string') {
    return { kind: 'int', range: limitNamed(scope, path, value, 'range')?.range }
  }
  if (
    Array.isArray(value) &&
    value.length === 2 &&
    value.every(end => Number.isSafeInteger(end)) &&
    value[0] <= value[1]
  ) {
    return { kind: 'int', range: [value[0], value[1]] }
  }
  scope.check.fail(path, 'needs to be [lowest, highest] or the name of a range limit')
  return undefined
}

// The types of a oneOf have to differ in their keys, as that's how a reader tells them apart.
function oneOf(scope: Scope, path: Path, value: unknown): void {
  const { check } = scope
  if (!Array.isArray(value) || value.length < 2 || new Set(value).size !== value.length) {
    check.fail(path, 'needs to be a list of two or more different types')
    return
  }
  const seen = new Map<string, string>()
  value.forEach((name, place) => {
    const fields = typeof name === 'string' ? scope.types.get(name) : undefined
    if (fields === undefined) {
      check.fail([...path, place], `${shown(name)} isn't a type of this spec`)
      return
    }
    const keys = [...fields].sort().join(',')
    const same = seen.get(keys)
    if (same !== undefined) check.fail([...path, place], `has the same keys as "${same}"`)
    seen.set(keys, name)
  })
}

function argOptions(scope: Scope, path: Path, value: Obj, form: Resolved): void {
  const { check } = scope
  // A list a module sends has a limit of its own, rather than leaning on the host's cap on args.
  const list = isObject(value.nullable) ? value.nullable : value
  if (has(list, 'list') && !has(list, 'most')) check.fail(path, 'a list an arg takes needs "most"')
  check.boolean([...path, 'optional'], value.optional)
  if (value.optional === true && form?.kind === 'nullable') {
    check.fail(path, 'an arg can\'t be optional and nullable at once, so give it "default": null')
  }
  if (has(value, 'default')) {
    if (has(value, 'optional')) check.fail(path, 'an arg with a default is already optional')
    const problem = noRepeats(check, [...path, 'default'], value.default)
      ? undefined
      : defaultProblem(scope, value.default, form)
    if (problem !== undefined) check.fail([...path, 'default'], problem)
  }
  if (value.target === null) {
    const why = ([] as unknown[]).concat(value.whyNoTarget)
    if (!has(value, 'whyNoTarget')) {
      check.fail(
        path,
        '"target": null needs a "whyNoTarget" beside it, saying why the call is safe without',
      )
    } else if (!why.every(line => typeof line === 'string' && line.trim() !== '') || !why.length) {
      check.fail([...path, 'whyNoTarget'], 'needs to say why the call is safe without the target')
    }
    return
  }
  if (has(value, 'whyNoTarget')) {
    check.fail([...path, 'whyNoTarget'], 'only goes beside "target": null')
  }
  if (!has(value, 'target')) return
  if (value.optional === true) {
    check.fail(
      path,
      "an arg with a target can't be optional, as nothing checks a call that leaves it out",
    )
  }
  const id = value.target
  const permission = typeof id === 'string' ? scope.permissions.get(id) : undefined
  if (permission === undefined) {
    check.fail([...path, 'target'], `${shown(id)} isn't a permission of this spec`)
    return
  }
  const target = permission.target
  if (!isObject(target)) {
    check.fail([...path, 'target'], `"${id}" has no target`)
    return
  }
  if (typeof target.refusal !== 'string') {
    check.fail([...path, 'target'], `"${id}"'s target needs a refusal for a call outside it`)
  }
  const format = target.format
  const broken = form === undefined
  if (typeof format === 'string' && !broken && (form.kind !== 'format' || form.name !== format)) {
    check.fail(path, `an arg with "${id}" as its target needs to be its format, "${format}"`)
  }
}

// What's wrong with a default for its form, if anything. An int's default can name a value
// limit, so it can't drift from the limit the framework shows.
function defaultProblem(scope: Scope, value: unknown, form: Resolved): string | undefined {
  if (form === undefined) return undefined
  switch (form.kind) {
    case 'json':
      return undefined
    case 'bool':
      return typeof value === 'boolean' ? undefined : 'needs to be true or false'
    case 'time':
      return Number.isSafeInteger(value) ? undefined : 'needs to be a whole number'
    case 'string':
    case 'format':
    case 'text':
      return typeof value === 'string' ? undefined : 'needs to be a string'
    case 'enum':
      return form.values.includes(value as string) ? undefined : 'needs to be a value of the enum'
    case 'type':
    case 'object':
      return isObject(value) ? undefined : 'needs to be an object'
    case 'list':
      return Array.isArray(value) ? undefined : 'needs to be a list'
    case 'nullable':
      return value === null ? undefined : defaultProblem(scope, value, form.inner)
    case 'null':
      return "can't be given"
    case 'int':
      return intDefaultProblem(scope, value, form.range)
  }
}

function intDefaultProblem(scope: Scope, value: unknown, range?: [number, number]) {
  let number = value
  if (typeof value === 'string') {
    const limit = scope.limits.get(value)
    if (limit === undefined || (limit.kind !== undefined && limit.kind !== 'value')) {
      return `"${value}" isn't a value limit of this spec or core.json`
    }
    if (limit.value === undefined) return undefined
    number = limit.value
  }
  if (typeof number !== 'number' || !Number.isSafeInteger(number)) {
    return 'needs to be a whole number or the name of a value limit'
  }
  if (range !== undefined && (number < range[0] || number > range[1])) {
    return `needs to be in the arg's range, ${range[0]} to ${range[1]}`
  }
  return undefined
}

function checkExamples(
  scope: Scope,
  value: unknown,
  calls: Set<string>,
  samples: Set<string>,
  unknownCalls: UnknownCalls,
): void {
  const { check } = scope
  if (value !== undefined && !Array.isArray(value)) {
    check.fail(['examples'], 'needs to be a list of examples')
    return
  }
  const list: unknown[] = Array.isArray(value) ? value : []
  const answered = new Set<string>()
  const refused = new Set<string>()
  const exampleNames = new Set<string>()
  for (const [place, raw] of list.entries()) {
    const path = ['examples', place]
    const example = check.object(path, raw, 'an example', exampleKeys, ['call', 'args'])
    if (example === undefined) continue
    if (has(example, 'name')) {
      const name = check.name([...path, 'name'], example.name, names.lower, 'example')
      if (name !== undefined && exampleNames.has(name)) {
        check.fail([...path, 'name'], `"${name}" names another example already`)
      }
      if (name !== undefined) exampleNames.add(name)
    }
    const answers = has(example, 'answer')
    if (answers === has(example, 'refused')) {
      check.fail(path, 'an example needs exactly one of "answer" or "refused"')
    }
    const code = example.refused
    if (has(example, 'refused') && !scope.refusals.has(code as string)) {
      check.fail([...path, 'refused'], `${shown(code)} isn't a refusal of this spec or core.json`)
    }
    const call = example.call
    if (typeof call !== 'string') {
      check.fail([...path, 'call'], "needs to be a call's name")
    } else if (code === 'unknown-call') {
      // A look-alike name is the point of such an example, so it can name any call that no spec
      // defines.
      if (calls.has(call)) check.fail([...path, 'call'], `"${call}" is a call of this spec`)
      else unknownCalls.push({ check, path: [...path, 'call'], name: call })
    } else if (!calls.has(call)) {
      check.fail(
        [...path, 'call'],
        `${shown(call)} isn't a call of this spec, and only an ` +
          'unknown-call example can name one',
      )
    } else if (answers) {
      answered.add(call)
    } else if (has(example, 'refused')) {
      refused.add(call)
    }
    const args = example.args
    if (isObject(args) && !has(args, '$repeat')) repeats(check, [...path, 'args'], args)
    else if (has(example, 'args')) check.fail([...path, 'args'], 'needs to be an object')
    if (answers) repeats(check, [...path, 'answer'], example.answer)
    if (has(example, 'sample') && !samples.has(example.sample as string)) {
      check.fail([...path, 'sample'], `${shown(example.sample)} isn't a sample of this spec`)
    }
    if (has(example, 'grants')) grants(scope, [...path, 'grants'], example.grants)
  }
  for (const call of calls) {
    if (!answered.has(call)) check.fail(['calls', call], 'a call needs an example that answers')
    if (!refused.has(call)) check.fail(['calls', call], "a call needs an example that's refused")
  }
}

function grants(scope: Scope, path: Path, value: unknown): void {
  if (!Array.isArray(value) || new Set(value).size !== value.length) {
    scope.check.fail(path, 'needs to be a list of different permissions')
    return
  }
  value.forEach((id, place) => {
    if (!scope.permissions.has(id as string)) {
      scope.check.fail([...path, place], `${shown(id)} isn't a permission of this spec`)
    }
  })
}

// Inside an example's args and answer, {"$repeat": s, "times": n} stands for s repeated n times,
// as a long string wouldn't fit on a line of the spec.
function repeats(check: FileCheck, path: Path, value: unknown): void {
  if (Array.isArray(value)) {
    value.forEach((item, place) => {
      repeats(check, [...path, place], item)
    })
  } else if (isObject(value) && has(value, '$repeat')) {
    check.object(path, value, 'a $repeat', ['$repeat', 'times'], ['times'])
    check.string([...path, '$repeat'], value.$repeat)
    const times = check.integer([...path, 'times'], value.times, 1, repeatMost)
    const repeated = typeof value.$repeat === 'string' ? value.$repeat.length : 0
    if (times !== undefined && repeated * times > repeatMost) {
      check.fail(path, `a $repeat can make at most ${repeatMost} UTF-16 units`)
    }
  } else if (isObject(value)) {
    for (const [key, item] of Object.entries(value)) repeats(check, [...path, key], item)
  }
}

// Reports each $repeat outside an example, and says whether there was one.
function noRepeats(check: FileCheck, path: Path, value: unknown): boolean {
  if (isObject(value) && has(value, '$repeat')) {
    check.fail(path, "a $repeat can only go in an example's args or answer")
    return true
  }
  const items: [string | number, unknown][] = Array.isArray(value)
    ? [...value.entries()]
    : isObject(value)
      ? Object.entries(value)
      : []
  return items.map(([key, item]) => noRepeats(check, [...path, key], item)).includes(true)
}

// No text in a spec, and no key, holds an em dash or a hidden or bidi character (isUnsafeInText
// in Bifrost), apart from the values a module sends or gets, which can hold anything, and a text
// form's lines, which name the LF and tab it takes. The raw text is ASCII already, so this is
// what a \u escape could still slip in, such as U+202E turning the rest of a title around.
function texts(check: FileCheck, value: unknown, path: Path, skip: (path: Path) => boolean) {
  if (skip(path)) return
  if (typeof value === 'string') {
    textProblem(check, path, value, path.at(-1) === 'lines', '')
  } else if (Array.isArray(value)) {
    value.forEach((item, place) => {
      texts(check, item, [...path, place], skip)
    })
  } else if (isObject(value)) {
    for (const [key, item] of Object.entries(value)) {
      if (skip([...path, key])) continue
      textProblem(check, [...path, key], key, false, 'its name ')
      texts(check, item, [...path, key], skip)
    }
  }
}

function textProblem(check: FileCheck, path: Path, text: string, lines: boolean, what: string) {
  if (text.includes(emDash)) check.fail(path, `${what}holds an em dash, which no text here uses`)
  const hidden = [...text].find(
    char => isHidden(char.codePointAt(0) ?? 0) && !(lines && (char === '\n' || char === '\t')),
  )
  if (hidden !== undefined) {
    check.fail(
      path,
      `${what}holds ${codePoint(hidden)}, a hidden or bidi character, which no ` +
        'text here can hold',
    )
  }
}

// Each name is defined once across core.json and the specs: a format, enum or type (one set of
// names, as a bare string can be any of them), a limit, a refusal, a permission, a call or a
// bucket. A type's Swift name can't be another type's or enum's name, or another Swift name, and
// a permission's or refusal's Swift case can't be another's case, whether it's a "swift" name or
// the id in camel case, as two ids such as a-1b and a1b both give a1b. The same id twice is
// reported as a permission or a refusal already, so its case isn't reported again.
function checkDefinitions(definitions: Definition[], problems: Problem[]): void {
  const isCase = (definition: Definition) =>
    definition.space === 'permissionCase' || definition.space === 'refusalCase'
  const isNamed = (definition: Definition) => definition.path.at(-1) === 'swift'
  const first = new Map<string, Definition>()
  const forms = new Map<string, Definition>()
  for (const definition of definitions) {
    if (definition.space === 'form' && !forms.has(definition.name)) {
      forms.set(definition.name, definition)
    }
  }
  const owner = (definition: Definition) =>
    [definition.file, ...definition.path.slice(0, 2)].join('\u0000')
  for (const definition of definitions) {
    const key = `${definition.space}\u0000${definition.name}`
    let earlier = first.get(key)
    if (earlier === undefined && definition.space === 'swift') {
      const form = forms.get(definition.name)
      if (form !== undefined && owner(form) !== owner(definition)) earlier = form
    }
    if (earlier === undefined) {
      first.set(key, definition)
      continue
    }
    const sameID =
      !isNamed(definition) && !isNamed(earlier) && definition.path.at(-1) === earlier.path.at(-1)
    if (isCase(definition) && sameID) continue
    const article = /^[aeiou]/i.test(earlier.what) ? 'an' : 'a'
    new FileCheck(definition.file, problems).fail(
      definition.path,
      `"${definition.name}" is already ${article} ${earlier.what} in ${earlier.file}`,
    )
  }
}

// refusalOrder names refusals Heimdall gives, each once.
function checkRefusalOrder(
  check: FileCheck,
  order: unknown,
  definitions: Definition[],
  hostRefusals: string[],
): void {
  if (!Array.isArray(order)) return
  const defined = new Set(definitions.filter(d => d.space === 'refusal').map(d => d.name))
  const seen = new Set<unknown>()
  order.forEach((code, place) => {
    const path = ['refusalOrder', place]
    if (hostRefusals.includes(code)) {
      check.fail(path, `"${code}" is the host's, and Heimdall never gives it`)
    } else if (typeof code !== 'string' || !defined.has(code)) {
      check.fail(path, `${shown(code)} isn't a refusal core.json or a spec defines`)
    }
    if (seen.has(code)) check.fail(path, `${shown(code)} is listed twice`)
    seen.add(code)
  })
}
