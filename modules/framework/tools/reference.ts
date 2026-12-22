// Writes the reference `bifrost-module inspect` reads, lib/reference/reference.json, at the end of
// the package's own build: every call, permission, refusal, limit, type and signal from the specs'
// half in src/reference/generated/protocol.json, joined with every public export's signature and
// doc from the declarations the build has just written, the blocks' rules from their schema, and
// which calls each hook makes from client/access.ts. So an answer comes from what the package
// really holds, and a new export is in it without anyone listing it.
//
// It's the one file outside the module compiler that may import TypeScript, and it only
// ever runs in the build: nothing in src reaches it, and npm gets what it writes and never the tool
// (reference.test.ts, module-compiler.test.ts and test/packages.test.ts hold that).
//
// It says it's partial while anything is left out. An export with no doc comment has a null summary
// and is listed under coverage, so a reader can tell what nobody has described yet from what the
// SDK hasn't got. The guides, the recipes, the codes and the commands are kept beside it
// (src/reference/knowledge.ts).
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

import { createFileSystemLayer } from 'typescript/fs'
import type { Checker, Symbol as CompilerSymbol, Type } from 'typescript/sync'
import {
  API,
  isUnionType,
  ModuleKind,
  ModuleResolutionKind,
  SignatureKind,
  SymbolFlags,
  TypeFormatFlags,
} from 'typescript/sync'

import type { BlockRule, BlockType } from '../src/blocks/schema.ts'
import { blocks } from '../src/blocks/schema.ts'
import type { BlockAccess } from '../src/client/access.ts'
import { blockAccess, hookCalls, hooksGivenACall } from '../src/client/access.ts'
import { limits as callLimits } from '../src/client/calls.ts'
import { type Catalogue, catalogue } from '../src/client/generated/catalogue.ts'
import { limits } from '../src/client/generated/index.ts'
import type { Entry, Facts, Reference } from '../src/reference/format.ts'
import { referenceVersion } from '../src/reference/format.ts'
import { hostLimits } from '../src/testing/host.ts'

// What every kind of export has.
type Exported = Pick<Facts, 'summary' | 'detail' | 'sources'> & { readonly from: string }

export interface Source {
  // The commit it was built from, or null outside a checkout.
  readonly revision: string | null
  // Whether the checkout had changes of its own then.
  readonly dirty: boolean | null
}

// What the module host's own refusals mean, by code. Bifrost's come with a message in the specs,
// but the host words its own for a log, with nothing about what to do.
const hostRefusals: Readonly<Record<string, string>> = {
  'too-many-calls':
    `The module already has ${hostLimits.callsInFlight} calls waiting, which is the most Bifrost ` +
    'takes at once, so wait for some to come back and then ask again.',
  'call-too-large':
    "The call's args come to more than `limits.callArgsBytes`, or its answer is too long to send " +
    'to the module, so send or ask for less.',
  'bad-call':
    "The call's args aren't an object of plain JSON or are nested too deep, so send something " +
    'flatter, with nothing in it that JSON has no form for.',
  'bad-answer':
    "Bifrost had an answer that it couldn't put into JSON, which is a fault of Bifrost's rather " +
    'than of the module, so show it as a read that failed.',
}

// What it doesn't cover yet, which is nothing since the guides came in.
const missing: readonly string[] = []

// What the specs' half holds, as far as this file reads it.
interface Documented {
  readonly doc: readonly string[]
  readonly [key: string]: unknown
}
interface Operation extends Documented {
  readonly wire: string
  readonly capability: string
  readonly permission: string | null
  readonly answer: { readonly type: string }
  readonly args: readonly { readonly type: string }[]
  readonly refusals: readonly string[]
  readonly limits: readonly string[]
}
interface Protocol {
  readonly capabilities: Record<
    string,
    Documented & { operations: readonly string[]; permissions: readonly string[] }
  >
  readonly operations: Record<string, Operation>
  readonly anyCallRefusals: readonly string[]
  readonly permissions: Record<
    string,
    { title: readonly string[]; capability: string; operations: readonly string[] }
  >
  readonly refusals: Record<string, { from: string; message?: readonly string[] }>
  readonly limits: Record<string, Documented & { capability: string; says: string }>
  readonly types: Record<string, Documented & { capability: string }>
  readonly signals: Record<string, Documented & { capability: string }>
}

// The package's entry points, by the prefix their exports' ids have. An export of the SDK itself
// goes by its own name, as it's what a module's code imports.
const entryPoints = [
  { prefix: '', path: '' },
  { prefix: 'testing.', path: '/testing' },
  { prefix: 'build.', path: '/build' },
  { prefix: 'release.', path: '/release' },
]

const sources = 'modules/framework/src'
const specs = 'modules/protocol/capabilities'

// Where the package is being built from, or nothing outside a checkout.
export function sourceOf(root: string): Source {
  const git = (...args: string[]) =>
    execFileSync('git', ['-C', root, ...args], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim()
  try {
    return { revision: git('rev-parse', 'HEAD'), dirty: git('status', '--porcelain') !== '' }
  } catch {
    return { revision: null, dirty: null }
  }
}

// The reference of the framework at root, whose lib/ has to be built. manifest is its package.json.
export function readReference(
  root: string,
  manifest: { name: string; version: string },
  source: Source,
): Reference {
  const protocol: Protocol = JSON.parse(
    readFileSync(join(root, 'src', 'reference', 'generated', 'protocol.json'), 'utf8'),
  )
  const book = new Book()
  addSpecs(book, protocol)
  const api = new API({ cwd: root })
  try {
    new Declarations(root, manifest.name, api, book, protocol).add()
  } finally {
    api.close()
  }
  const { entries, aliases } = book.finish()
  const undescribed = Object.keys(entries).filter(id => entries[id]?.summary === null)
  // Every copy in the repo is 0.0.0, and only the Release workflow writes a real version in, which
  // leaves its checkout changed, so whether one was dirty only says something about a local build.
  const local = manifest.version === '0.0.0'
  return {
    referenceVersion,
    sdk: {
      package: manifest.name,
      version: manifest.version,
      framework: Math.max(...Object.keys(catalogue.baselines).map(Number)),
      catalogueVersion: catalogue.catalogueVersion,
      build: local ? 'local' : 'release',
      verified: false,
      revision: source.revision,
      ...(local ? { dirty: source.dirty } : {}),
    },
    coverage: {
      partial: missing.length > 0 || undescribed.length > 0,
      missing,
      undescribed,
    },
    anyCallRefusals: protocol.anyCallRefusals,
    entries,
    aliases,
  }
}

// The file's text, with anything outside ASCII as an escape.
export const referenceText = (reference: Reference): string =>
  `${JSON.stringify(reference, null, 1)}\n`.replace(
    /[\x7f-\uffff]/g,
    unit => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`,
  )

// The entries as they're gathered, with the other names each goes by.
class Book {
  readonly #entries = new Map<string, Facts>()
  readonly #links = new Map<string, Set<string>>()
  readonly #names = new Map<string, Set<string>>()

  add(id: string, entry: Facts, names: readonly string[] = []): void {
    if (this.has(id)) throw new Error(`The reference has two entries called ${id}.`)
    this.#entries.set(id, entry)
    for (const name of names) this.name(name, id)
  }

  // Gives an entry that's there what a second place knows of it.
  extend(id: string, more: { readonly [key: string]: unknown }): void {
    const entry = this.#entries.get(id)
    if (entry === undefined) throw new Error(`The reference has no ${id}.`)
    this.#entries.set(id, { ...entry, ...more })
  }

  has(id: string): boolean {
    return this.#entries.has(id)
  }

  name(name: string, id: string): void {
    const ids = this.#names.get(name) ?? new Set()
    this.#names.set(name, ids.add(id))
  }

  // A link goes both ways, so a permission leads to its hooks as a hook does to its permission.
  link(from: string, to: string): void {
    for (const [one, other] of [
      [from, to],
      [to, from],
    ] as const) {
      const links = this.#links.get(one) ?? new Set()
      this.#links.set(one, links.add(other))
    }
  }

  finish(): Pick<Reference, 'entries' | 'aliases'> {
    // A function leads to each type it takes or gives, as runModule does to what a run has.
    for (const [id, { signature }] of this.#entries) {
      for (const [name] of String(signature ?? '').matchAll(/\b[A-Z]\w*/g)) {
        if (this.has(`type.${name}`)) this.link(id, `type.${name}`)
      }
    }
    const entries: Record<string, Entry> = {}
    for (const [id, entry] of sorted(this.#entries)) {
      const related = [...(this.#links.get(id) ?? [])].filter(each => each !== id && this.has(each))
      const { kind, summary, detail, ...rest } = entry
      const said = detail === undefined ? { summary } : { summary, detail }
      entries[id] = { kind, ...said, ...rest, related: related.sort(), sources: entry.sources }
    }
    const aliases: Record<string, readonly string[]> = {}
    for (const [name, ids] of sorted(this.#names)) {
      if (!this.has(name)) aliases[name] = [...ids].sort()
    }
    return { entries, aliases }
  }
}

// In plain code-unit order, which no locale changes.
const sorted = <T>(map: ReadonlyMap<string, T>): [string, T][] =>
  [...map].sort(([a], [b]) => (a < b ? -1 : 1))

// A doc on one line, whatever lines it was written on.
const flat = (text: string) => text.replace(/\s+/g, ' ').trim()

// A doc as its first sentence and the rest, each paragraph on one line. An example can end in a
// question mark, so what's in backticks never ends a sentence.
function told(lines: readonly string[]): { summary: string | null; detail?: string } {
  const [text = '', ...others] = lines
    .join(' ')
    .split(/\n[ \t]*\n/)
    .map(flat)
    .filter(Boolean)
  if (text === '') return { summary: null }
  const [, first = text, rest = ''] =
    /^((?:`[^`]*`|[^`])*?[.!?])\s+(?=[A-Z`])(.*)$/.exec(text) ?? []
  const detail = [rest, ...others].filter(Boolean).join('\n\n')
  return detail === '' ? { summary: first } : { summary: first, detail }
}

// Every type of the specs a TypeScript type names.
const typesNamed = (type: string, protocol: Protocol) =>
  [...type.matchAll(/\b[A-Z]\w*/g)]
    .map(([name]) => name)
    .filter(name => Object.hasOwn(protocol.types, name))

function addSpecs(book: Book, protocol: Protocol): void {
  const spec = (capability: string) => [`${specs}/${capability}.json`]
  for (const [name, { doc, ...rest }] of Object.entries(protocol.capabilities)) {
    const id = `capability.${name}`
    book.add(id, { kind: 'capability', ...told(doc), ...rest, sources: spec(name) }, [name])
    for (const path of rest.operations) book.link(id, path)
    for (const permission of rest.permissions) book.link(id, `permission.${permission}`)
  }
  for (const [path, { doc, ...rest }] of Object.entries(protocol.operations)) {
    // Its wire name, and its path less bifrost and less its group.
    const names = [rest.wire, path.replace(/^bifrost\./, ''), path.replace(/^.*\./, '')]
    book.add(path, { kind: 'call', ...told(doc), ...rest, sources: spec(rest.capability) }, names)
    if (rest.permission !== null) book.link(path, `permission.${rest.permission}`)
    for (const code of rest.refusals) book.link(path, `refusal.${code}`)
    for (const limit of rest.limits) book.link(path, `limit.${limit}`)
    for (const { type } of [rest.answer, ...rest.args]) {
      for (const name of typesNamed(type, protocol)) book.link(path, `type.${name}`)
    }
  }
  for (const [name, { title, ...rest }] of Object.entries(protocol.permissions)) {
    const entry = { kind: 'permission', summary: title.join(' '), ...rest }
    book.add(`permission.${name}`, { ...entry, sources: spec(rest.capability) }, [name])
  }
  for (const [code, { message, ...rest }] of Object.entries(protocol.refusals)) {
    const summary = message?.join(' ') ?? hostRefusals[code]
    if (summary === undefined) throw new Error(`Nothing says what the host's ${code} means.`)
    const own = rest.from !== 'core' && rest.from !== 'host'
    const from = own ? spec(rest.from) : ['modules/protocol/core.json']
    const { from: givenBy, ...others } = rest
    book.add(`refusal.${code}`, { kind: 'refusal', summary, givenBy, ...others, sources: from }, [
      code,
    ])
  }
  for (const [name, { doc, ...rest }] of Object.entries(protocol.limits)) {
    // Most limits have no doc, as their value says all there is.
    const said = doc.length === 0 ? { summary: rest.says } : told(doc)
    const entry = { kind: 'limit', ...said, ...rest, sources: spec(rest.capability) }
    book.add(`limit.${name}`, entry, [name, `limits.${name}`])
  }
  // The one limit that's the module host's rather than a capability's, so no spec has it.
  const { callArgsBytes } = callLimits
  const room = `${callArgsBytes / 1024} KiB`
  book.add(
    'limit.callArgsBytes',
    {
      kind: 'limit',
      summary: `${room}, the most one call's args take as JSON, in UTF-8 bytes.`,
      value: callArgsBytes,
      sources: ['modules/framework/src/client/calls.ts'],
    },
    ['callArgsBytes', 'limits.callArgsBytes'],
  )
  for (const [name, { doc, ...rest }] of Object.entries(protocol.types)) {
    const entry = { kind: 'type', ...told(doc), ...rest, sources: spec(rest.capability) }
    book.add(`type.${name}`, entry, [name])
  }
  for (const [name, { doc, ...rest }] of Object.entries(protocol.signals)) {
    const entry = { kind: 'signal', ...told(doc), ...rest, sources: spec(rest.capability) }
    book.add(`signal.${name}`, entry, [name])
  }
}

const whole = TypeFormatFlags.NoTruncation

// The revision of ui each block, prop, choice and icon came with, for the ones that came after its
// first, by a path such as Card.motto. It's undefined while there are none.
const { later }: Catalogue = catalogue

// The choices of a prop, or the icons, that came later, each with its revision.
function laterUnder(path: string): { readonly [value: string]: number } | undefined {
  const under = Object.entries(later ?? {}).flatMap(([each, since]) =>
    each.startsWith(`${path}.`) ? [[each.slice(path.length + 1), since] as const] : [],
  )
  return under.length === 0 ? undefined : Object.fromEntries(under)
}

// What the built declarations say of each public export.
class Declarations {
  readonly #root: string
  readonly #package: string
  readonly #book: Book
  readonly #protocol: Protocol
  readonly #api: API
  // Each source file by its path in lib/, in lower case and with no extension, as the compiler
  // folds the case of a path on a disk that does.
  readonly #files: ReadonlyMap<string, string>
  // Each export by where it's declared and its name, so one of two entry points is one entry.
  readonly #seen = new Set<string>()

  constructor(root: string, name: string, api: API, book: Book, protocol: Protocol) {
    this.#root = realpathSync(root)
    this.#package = name
    this.#api = api
    this.#book = book
    this.#protocol = protocol
    this.#files = new Map(
      readdirSync(join(root, 'src'), { recursive: true })
        .map(path => String(path).replaceAll('\\', '/'))
        .filter(path => path.endsWith('.ts'))
        .map(path => [path.replace(/\.ts$/, '').toLowerCase(), path]),
    )
  }

  add(): void {
    const files = entryPoints.map(({ path }) => join(this.#root, 'lib', path, 'index.d.ts'))
    const snapshot = this.#api.createSnapshot({
      ...(later === undefined ? {} : { fileSystem: createFileSystemLayer([this.#sureOfAll()]) }),
      createPrograms: [
        {
          rootFiles: files,
          compilerOptions: {
            strict: true,
            noEmit: true,
            skipLibCheck: true,
            module: ModuleKind.NodeNext,
            moduleResolution: ModuleResolutionKind.NodeNext,
            types: [],
          },
        },
      ],
    })
    try {
      const [program] = snapshot.operation.createdPrograms
      const project = program && snapshot.getProject(program.id)
      if (project === undefined) throw new Error('TypeScript made no program of lib/.')
      const { checker } = project
      entryPoints.forEach(({ prefix, path }, place) => {
        const file = checker.getSymbolOfSourceFile(files[place] ?? '')
        if (file === undefined) {
          throw new Error(`${files[place]} isn't there, so run pnpm build first.`)
        }
        const from = `${this.#package}${path}`
        for (const each of checker.getExportsOfModule(file)) {
          const symbol =
            (each.flags & SymbolFlags.Alias) === 0 ? each : checker.getAliasedSymbol(each)
          this.#export(checker, each.name, symbol, prefix, from)
        }
      })
    } finally {
      snapshot.dispose()
    }
  }

  // The one declaration the blocks' types go by, for a module that's sure of every revision, so a
  // later prop reads as what it takes and not as what an editor says of it until then. It's the
  // declaration the module compiler writes for a module's own minimum.
  #sureOfAll(): [string, string] {
    const path = join(this.#root, 'lib', 'client', 'module-client.d.ts')
    const revisions = Array.from({ length: catalogue.capabilities.ui.revision }, (_, at) => at + 1)
    const text = readFileSync(path, 'utf8')
    const sure = text.replace(/(type GuaranteedUI = )[^;]+;/, `$1${revisions.join(' | ')};`)
    if (sure === text) throw new Error(`${path} doesn't declare GuaranteedUI.`)
    return [path, sure]
  }

  #export(
    checker: Checker,
    name: string,
    symbol: CompilerSymbol,
    prefix: string,
    from: string,
  ): void {
    const source = this.#sourceOf(symbol)
    const key = `${source}#${symbol.name}`
    if (this.#seen.has(key)) return
    this.#seen.add(key)
    const base = {
      ...told([checker.getDocumentationCommentOfSymbol(symbol)]),
      from,
      sources: [source],
    }
    const names = prefix === '' ? [] : [name]
    if ((symbol.flags & (SymbolFlags.Interface | SymbolFlags.TypeAlias)) !== 0) {
      this.#type(checker, name, symbol, base)
      return
    }
    const id = `${prefix}${name}`
    const type = checker.getTypeOfSymbol(symbol)
    if (prefix === '' && Object.hasOwn(blocks, name)) {
      this.#block(checker, name as BlockType, type, base)
    } else if (Object.hasOwn(hookCalls, name)) {
      this.#hook(checker, name as keyof typeof hookCalls, type, base)
    } else if (hooksGivenACall.some(each => each === name)) {
      const signature = this.#signature(checker, name, type)
      this.#book.add(name, { kind: 'hook', ...base, signature, givenCall: true })
    } else if ((symbol.flags & SymbolFlags.Class) !== 0) {
      const made = checker.getDeclaredTypeOfSymbol(symbol)
      const fields = this.#fields(checker, made)
      this.#book.add(id, { kind: 'class', ...base, fields }, names)
    } else if (id === 'bifrost') {
      this.#book.add(id, { kind: 'value', ...base })
      this.#calls(checker, id, type, base)
    } else {
      const signature = this.#signature(checker, name, type)
      const said =
        signature === undefined
          ? { kind: 'value', type: checker.typeToString(type, undefined, whole) }
          : { kind: 'function', signature }
      this.#book.add(id, { ...base, ...said }, names)
    }
  }

  // Everything a module finds on bifrost: the specs' calls, which get their signatures here, and
  // what the client itself puts beside them.
  #calls(checker: Checker, path: string, type: Type, base: Exported): void {
    for (const property of checker.getPropertiesOfType(type)) {
      const id = `${path}.${property.name}`
      const held = checker.getNonNullableType(checker.getTypeOfSymbol(property))
      const signature = this.#signature(checker, property.name, held)
      if (this.#book.has(id)) {
        this.#book.extend(id, { from: base.from, signature })
      } else if (signature !== undefined) {
        const doc = told([checker.getDocumentationCommentOfSymbol(property)])
        const { from, sources: files } = base
        this.#book.add(id, { kind: 'function', ...doc, from, signature, sources: files })
        this.#book.name(property.name, id)
        this.#book.link(id, path)
      } else {
        this.#calls(checker, id, held, base)
      }
    }
  }

  #hook(checker: Checker, name: keyof typeof hookCalls, type: Type, base: Exported): void {
    const calls: readonly string[] = hookCalls[name]
    const needed = calls.flatMap(path => this.#protocol.operations[path]?.permission ?? [])
    const permissions = [...new Set(needed)]
    const signature = this.#signature(checker, name, type)
    this.#book.add(name, { kind: 'hook', ...base, signature, calls, permissions })
    for (const path of calls) this.#book.link(name, path)
    for (const permission of permissions) this.#book.link(name, `permission.${permission}`)
    for (const each of typesNamed(signature ?? '', this.#protocol)) {
      this.#book.link(name, `type.${each}`)
    }
  }

  #block(checker: Checker, name: BlockType, type: Type, base: Exported): void {
    const rule: BlockRule = blocks[name]
    const access: readonly BlockAccess[] = blockAccess[name] ?? []
    const [signature] = checker.getSignaturesOfType(type, SignatureKind.Call)
    const [given] = signature?.getParameters() ?? []
    const taken = given === undefined ? [] : this.#members(checker, checker.getTypeOfSymbol(given))
    const props = Object.entries(rule.props).map(([prop, held]) => {
      const found = taken.filter(each => each.name === prop)
      const types = found.map(each => checker.getNonNullableType(checker.getTypeOfSymbol(each)))
      const texts = new Set(types.map(each => checker.typeToString(each, undefined, whole)))
      const doc = found.map(each => checker.getDocumentationCommentOfSymbol(each)).find(Boolean)
      const needs = access.find(each => each.prop === prop)
      const since = later?.[`${name}.${prop}`]
      const choices = laterUnder(`${name}.${prop}`)
      return [
        prop,
        {
          type: [...texts].filter(text => text !== 'never').join(' | '),
          required: rule.required.includes(prop),
          // A text's rule names its limit, and a reader wants the number.
          rule: 'limit' in held ? { ...held, max: limits[held.limit] } : held,
          ...(doc === undefined ? {} : { doc: flat(doc) }),
          ...(needs === undefined ? {} : { permission: needs.permission }),
          ...(since === undefined ? {} : { since }),
          ...(choices === undefined ? {} : { choicesSince: choices }),
        },
      ]
    })
    this.#book.add(name, {
      kind: 'block',
      ...base,
      // Its rules and its words are the spec's.
      sources: [`${specs}/ui.json`],
      props: Object.fromEntries(props),
      ...(rule.exactlyOne === undefined ? {} : { exactlyOne: rule.exactlyOne }),
      children: rule.children,
      ...this.#sinceOf(name),
      // The ones it needs whatever its props are. A prop that brings a need of its own says so.
      permissions: access.flatMap(each => (each.prop === undefined ? [each.permission] : [])),
    })
    this.#book.name(`${name}Props`, name)
    if (laterUnder(name) !== undefined) this.#book.link(name, 'ifSupported')
    for (const { permission } of access) this.#book.link(name, `permission.${permission}`)
  }

  // A block that's always been there says nothing of when it came, as every Bifrost with modules
  // has it. Children are a prop to the catalogue and a row of their own here.
  #sinceOf(name: BlockType): object {
    const [since, childrenSince] = [later?.[name], later?.[`${name}.children`]]
    return {
      ...(since === undefined ? {} : { capability: 'ui', since }),
      ...(childrenSince === undefined ? {} : { childrenSince }),
    }
  }

  // A type of the specs is there already with the revision of each field, so all it takes from its
  // declaration is that a module can import it, and a block's props are the block's own entry.
  #type(checker: Checker, name: string, symbol: CompilerSymbol, base: Exported): void {
    if (Object.hasOwn(blocks, name.replace(/Props$/, '')) && name.endsWith('Props')) return
    const id = `type.${name}`
    if (this.#book.has(id)) {
      this.#book.extend(id, { from: base.from })
      return
    }
    const type = checker.getDeclaredTypeOfSymbol(symbol)
    const shape =
      (symbol.flags & SymbolFlags.Interface) !== 0
        ? { fields: this.#fields(checker, type) }
        : { definition: this.#definition(checker, type) }
    const icons = name === 'IconName' ? laterUnder('icons') : undefined
    const since = icons === undefined ? {} : { choicesSince: icons }
    this.#book.add(id, { kind: 'type', ...base, ...shape, ...since }, [name])
  }

  // What an alias stands for, with the names a keyof comes to rather than the keyof itself, as the
  // reader hasn't got the other type in front of them.
  #definition(checker: Checker, type: Type): string {
    const text = checker.typeToString(type, undefined, whole | TypeFormatFlags.InTypeAlias)
    if (!text.startsWith('keyof ') || !isUnionType(type)) return text
    return type
      .getTypes()
      .map(each => checker.typeToString(each, undefined, whole))
      .join(' | ')
  }

  // The fields the package itself gives a type, so an error class doesn't list what it has from
  // Error. A class with members of its own to keep has them in its declaration as one #private.
  #fields(checker: Checker, type: Type): object[] {
    const own = checker
      .getPropertiesOfType(type)
      .filter(each => !each.name.startsWith('#') && this.#fileOf(each) !== undefined)
    return own.map(property => {
      const doc = checker.getDocumentationCommentOfSymbol(property)
      return {
        name: property.name,
        type: checker.typeToString(checker.getTypeOfSymbol(property), undefined, whole),
        optional: (property.flags & SymbolFlags.Optional) !== 0,
        ...(doc === '' ? {} : { doc: flat(doc) }),
      }
    })
  }

  // The properties of a type, or of every type it's one of.
  #members(checker: Checker, type: Type): CompilerSymbol[] {
    const each = isUnionType(type) ? type.getTypes() : [type]
    return each.flatMap(one => [...checker.getPropertiesOfType(one)])
  }

  // The call as a reader would write it, with every overload on a line of its own.
  #signature(checker: Checker, name: string, type: Type): string | undefined {
    const signatures = checker.getSignaturesOfType(type, SignatureKind.Call)
    if (signatures.length === 0) return undefined
    return signatures
      .map(each => `${name}${checker.signatureToString(each, undefined, whole)}`)
      .join('\n')
  }

  // The source file a symbol is declared in, or nothing when it isn't the package's own.
  #fileOf(symbol: CompilerSymbol): string | undefined {
    const path = symbol.declarations[0]?.path.replaceAll('\\', '/') ?? ''
    const lib = `${this.#root.replaceAll('\\', '/')}/lib/`.toLowerCase()
    if (!path.toLowerCase().startsWith(lib)) return undefined
    return this.#files.get(
      path
        .slice(lib.length)
        .replace(/\.d\.ts$/, '')
        .toLowerCase(),
    )
  }

  #sourceOf(symbol: CompilerSymbol): string {
    const file = this.#fileOf(symbol)
    if (file === undefined) throw new Error(`No source file declares ${symbol.name}.`)
    return `${sources}/${file}`
  }
}

if (import.meta.main) {
  const root = resolve(import.meta.dirname, '..')
  const manifest = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'))
  const folder = join(root, 'lib', 'reference')
  mkdirSync(folder, { recursive: true })
  const text = referenceText(readReference(root, manifest, sourceOf(root)))
  writeFileSync(join(folder, 'reference.json'), text)
}
