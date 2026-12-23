// The text of an entry's card for `bifrost-module inspect`: what it is, how it's called, what it
// needs, and what that means for the module it was asked in. The short card keeps to what someone
// needs to use it, and --full adds the rest of what the reference has. Every kind goes through the
// same rows, so a field one kind gains shows up without a card of its own.
import { drawingRemedy } from '../build/diagnostics.ts'
import type { SampleShape } from '../build/sample-shape.ts'
import { sampleSays } from '../build/sample-shape.ts'
import type { CallFacts, Module, PermissionFact } from './context.ts'
import type { Entry } from './format.ts'
import type { Knowledge } from './knowledge.ts'
import type { Row } from './layout.ts'
import { ascii, listed, rows, wrap } from './layout.ts'

export interface Asked {
  readonly id: string
  readonly entry: Entry
  readonly full: boolean
  readonly module: Module
  readonly calls: readonly CallFacts[]
  readonly permissions: readonly PermissionFact[]
}

type Fields = Readonly<Record<string, unknown>>

const strings = (value: unknown): readonly string[] =>
  Array.isArray(value) ? value.filter(each => typeof each === 'string') : []
const records = (value: unknown): readonly Fields[] => (Array.isArray(value) ? value : [])
const isRecord = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

export function titleOf(capability: unknown, knowledge: Knowledge): string {
  const found = knowledge.catalogue.capabilities.find(each => each.name === capability)
  return found?.title ?? String(capability)
}

// An entry's summary, or for one nobody has described yet, that its docs are to come and what's
// known without them. short is the form a list has, one phrase to a line.
export function summaryOf(entry: Entry, short = false): string {
  // An example goes after a colon, and a list has no room for one.
  if (entry.summary !== null) return short ? entry.summary.replace(/: `.*$/, '.') : entry.summary
  const still = short ? 'Docs still to come.' : 'Its docs are still to come.'
  const it = (verb: string) => (short ? `${verb[0]?.toUpperCase()}${verb.slice(1)}` : `It ${verb}`)
  if (entry.kind === 'hook') {
    const calls = strings(entry.calls)
    if (calls.length === 0) return `${still} ${it('makes no calls and needs no permission.')}`
    const needs = strings(entry.permissions)
    const them = calls.length === 1 ? 'needs' : 'need'
    const which = needs.length === 0 ? `${them} no permission` : `${them} ${listed(needs)}`
    return `${still} ${it(`calls ${listed(calls)}, which ${which}.`)}`
  }
  if (entry.kind === 'block' && isRecord(entry.props)) {
    const props = Object.keys(entry.props)
    const taken = props.length === 0 ? 'no props of its own' : listed(props)
    return `${still} ${it(`takes ${taken}.`)}`
  }
  return still
}

// The bounds on a value, as a phrase after its type.
function bounds(field: Fields): string[] {
  const { min, max } = field
  const said: string[] = []
  if (typeof min === 'number' && typeof max === 'number') said.push(`${min} to ${max}`)
  else if (typeof max === 'number') said.push(`up to ${max}`)
  return said
}

function argRow(arg: Fields, since: unknown): string {
  const { name, type, pattern, target, optional, default: standard } = arg
  const said = [String(type), ...bounds(arg)]
  if (typeof pattern === 'string') said.push(pattern)
  if (typeof target === 'string') said.push(`one ${target} covers`)
  if (standard !== undefined) said.push(`${JSON.stringify(standard)} when it's left out`)
  else if (optional === true) said.push('can be left out')
  if (arg.since !== since) said.push(`since revision ${String(arg.since)}`)
  return `${String(name)}: ${said.join(', ')}`
}

// The names that came later than the rest, each with the revision to ask for, such as "festive
// since Blocks 3".
const sinceEach = (since: unknown, title: string) =>
  isRecord(since) ? Object.entries(since).map(([name, at]) => `${name} since ${title} ${at}`) : []

// title is what a revision is of, for a prop or a choice that came later than its block.
export function propRow(name: string, prop: Fields, title: string): string {
  const rule = isRecord(prop.rule) ? prop.rule : {}
  const said = [String(prop.type), ...bounds(rule)]
  if (rule.lines === false || rule.kind === 'line') said.push('one line')
  if (prop.required === true) said.push('required')
  if (typeof prop.permission === 'string') said.push(`needs ${prop.permission}`)
  if (typeof prop.since === 'number') said.push(`since ${title} ${prop.since}`)
  said.push(...sinceEach(prop.choicesSince, title))
  return `${name}: ${said.join(', ')}${noted(prop)}`
}

// What a prop's or a field's own doc says, after its type.
const noted = ({ doc }: Fields) => (typeof doc === 'string' ? `. ${doc}` : '')

export function fieldRow(field: Fields, full = true): string {
  const values = strings(field.values)
  const which = values.length === 0 ? '' : `, ${listed(values, 'or')}`
  const name = `${String(field.name)}${field.optional === true ? '?' : ''}`
  const said = [String(field.type), ...bounds(field)]
  if (typeof field.unit === 'string') said.push(field.unit)
  return `${name}: ${said.join(', ')}${which}${full ? noted(field) : ''}`
}

function targetText(target: Fields): string {
  const { kind, most, chosenBy } = target
  const who = chosenBy === 'manifest' ? 'named in bifrost-module.json' : 'chosen by the user'
  return `up to ${String(most)} ${String(kind)}, ${who}`
}

// The facts of one permission in the module, as a sentence or two.
function permissionText({ id, prop, declared, optional }: PermissionFact): string {
  if (declared === false) {
    const add = `dd ${id} to bifrost-module.json.`
    return prop === undefined ? `A${add}` : `To use ${prop}, a${add}`
  }
  if (optional === true) {
    return (
      `${id} is optional in bifrost-module.json, so the module also runs without it and has to ` +
      'handle a refusal.'
    )
  }
  const why = prop === undefined ? '' : `, which ${prop} needs`
  return `bifrost-module.json asks for ${id}${why}.`
}

// Whether every Bifrost the module runs on has the call, and the two ways in when some don't.
function availabilityText(facts: CallFacts, { knowledge, module }: Context): string[] {
  const { availability, operation, support } = facts
  if (availability === undefined || !module.available) return []
  const entry = knowledge.entries[operation]
  const title = titleOf(entry?.capability, knowledge)
  const { minimumRevision, minimumSource, guaranteedByMinimum } = availability
  const setBy = knowledge.catalogue.permissions.find(
    each => each.capability === entry?.capability && each.introduced === minimumRevision,
  )
  const from = {
    baseline: 'the baseline',
    permission: setBy?.id ?? 'a permission',
    requires: 'requires',
  }[minimumSource]
  const minimum = `minimum ${title} ${minimumRevision}, from ${from}`
  if (guaranteedByMinimum) return [`Every Bifrost this module runs on has it (${minimum}).`]
  const name = operation.split('.').at(-1)
  return [
    `Not every Bifrost this module runs on has it (${minimum}).`,
    entry?.kind === 'block'
      ? drawingRemedy('block', { block: operation })
      : `Test for it first: const ${name} = ${operation}, then if (${name}) call ${name}.`,
    raising(String(entry?.capability), support.since).says,
  ]
}

// The other way in to a call some Bifrosts lack, as the command to run and what to know first.
export function raising(capability: string, revision: number): { run: string; says: string } {
  const run = `bifrost-module fix --require ${capability}@${revision} --dry-run`
  const says =
    `Or raise the minimum: ${run}. That stops the module on an older Bifrost, so ask the user ` +
    'first.'
  return { run, says }
}

interface Context {
  readonly module: Module
  readonly knowledge: Knowledge
}

function moduleRows(asked: Asked, knowledge: Knowledge): Row[] {
  const { module, calls, permissions } = asked
  if (calls.length === 0 && permissions.length === 0) return []
  if (!module.available) {
    // With no manifest at all, as anywhere outside a module, it says what one would add.
    const adds = module.missing ? " In a module's folder this says what's missing from it." : ''
    return [['Module', `${module.reason}${adds}`]]
  }
  const each = calls.map(call => availabilityText(call, { module, knowledge }))
  // Calls that all come to the same say it once.
  const same = new Set(each.map(lines => lines.join(' '))).size === 1
  const said = same
    ? (each[0] ?? [])
    : each.flatMap((lines, at) => lines.map(line => `${calls[at]?.operation}: ${line}`))
  const needed = [...new Set(permissions.map(permissionText))]
  const channels = permissions.some(({ id }) => id === 'slack-read')
  const which = channels ? ', and for which channels,' : ''
  const grant =
    permissions.length === 0
      ? []
      : [`Whether the user allows it${which} is only known when the module runs.`]
  return [['Module', [...said, ...needed, ...grant]]]
}

// What a BF code does to the build that finds it.
const stops: Readonly<Record<string, string>> = {
  always: 'stops the build',
  'unless-allowed': 'stops the build, unless it has --allow-unchecked',
  never: 'a warning, so the build goes on',
}

// A sentence of the build's with <name> where it puts what it's about.
const slotted = (sentence: string) =>
  sentence.replace(/\{(\w+)\}/g, '<$1>').replaceAll('\u2026', '...')

export function card(asked: Asked, knowledge: Knowledge): string {
  const { id, entry, full } = asked
  const { kind, since, capability, tier } = entry
  const told = [id, kind]
  if (kind === 'diagnostic') told.push(stops[String(entry.blocks)] ?? '')
  if (typeof tier === 'string') told.push(tier)
  if (typeof since === 'number' && kind !== 'refusal') {
    told.push(`since ${titleOf(capability, knowledge)} ${since}`)
  }
  const head = [told.join('  ')]
  for (const signature of String(entry.signature ?? '').split('\n')) {
    if (signature !== '') head.push(wrap(signature, '    ', '  '))
  }
  head.push(wrap(summaryOf(entry), '  '))
  // A call's args and refusals have rows of their own, so the rest of its doc can wait for --full.
  // Anything else's doc is how to use it.
  if (full || kind !== 'call') {
    for (const part of (entry.detail ?? '').split('\n\n').filter(Boolean)) {
      head.push('', wrap(part, '  '))
    }
  }

  const blocks = titleOf('ui', knowledge)
  const all: Row[] = []
  const put = (label: string, value: string | readonly string[]) => {
    if (value.length > 0) all.push([label, value])
  }
  put('Says', strings(entry.says).map(slotted))
  put('Adds', strings(entry.remedies).map(slotted))
  if (kind === 'diagnostic') put('To do', String(entry.instead))
  put(
    'Options',
    records(entry.options).map(({ name, says }) => `${name}  ${says}`),
  )
  const needs = kind === 'call' ? strings([entry.permission]) : strings(entry.permissions)
  if (kind !== 'capability') put('Needs', needs.join('  '))
  put(
    'Args',
    records(entry.args).map(arg => argRow(arg, since)),
  )
  if (isRecord(entry.answer)) put('Returns', String(entry.answer.type))
  if (isRecord(entry.props)) {
    const props = Object.entries(entry.props)
    put(
      'Props',
      props.map(([name, prop]) => propRow(name, isRecord(prop) ? prop : {}, blocks)),
    )
  }
  const one = strings(entry.exactlyOne)
  if (one.length > 0) put('', `Exactly one of ${listed(one)}.`)
  if (typeof entry.children === 'string') {
    const since =
      entry.childrenSince === undefined ? '' : `, since ${blocks} ${entry.childrenSince}`
    put('Children', `${entry.children}${since}`)
  }
  const fields = records(entry.fields)
  const some = full ? fields : fields.slice(0, 12)
  const more = fields.length - some.length
  put('Fields', [
    ...some.map(field => fieldRow(field, full)),
    ...(more > 0 ? [`and ${more} more with --full`] : []),
  ])
  const definition = strings([entry.definition ?? entry.type]).join('')
  const cut = !full && definition.length > 300
  put('Type', cut ? `${definition.slice(0, 280)} ... the rest with --full` : definition)
  put('Later', sinceEach(entry.choicesSince, blocks).join('  '))
  put('One of', strings(entry.oneOf).join('  '))
  if (isRecord(entry.target)) put('Target', targetText(entry.target))
  if (kind === 'permission') put('Unlocks', strings(entry.operations).join('  '))
  if (kind === 'refusal') put('Given by', givenBy(entry, knowledge))
  put('Calls', strings(entry.calls).join('  '))
  if (entry.givenCall === true)
    put('Calls', 'the one you give it, and it needs what that call needs')
  if (kind === 'limit') put('Value', String(entry.value))
  if (isRecord(entry.sample)) {
    const shape = entry.sample as unknown as SampleShape
    put('Sample', `In sample-data.json, ${sampleSays(shape)}`)
  }
  const own = [...strings(entry.refusals), ...strings(entry.capabilityRefusals)]
  if (!full) put('Refusals', own.join('  '))
  else {
    put(
      'Refusals',
      own.map(code => `${code}: ${knowledge.entries[`refusal.${code}`]?.summary}`),
    )
    if (kind === 'call') put('Any call', knowledge.anyCallRefusals.join('  '))
    put('Import', entry.from ?? '')
    put('Source', entry.sources)
  }
  // The short card leaves out what a row above has, and the limits, which are in Args and Props.
  const above = new Set([...needs.map(each => `permission.${each}`), ...strings(entry.calls)])
  const others = entry.related.filter(
    each => !above.has(each) && !/^(?:limit|refusal)\./.test(each),
  )
  const related = full ? entry.related : others.slice(0, 8)
  put('Related', related.join('  '))
  all.push(...moduleRows(asked, knowledge))
  const parts = [head.join('\n'), ...(all.length === 0 ? [] : [rows(all)])]
  if (!full) parts.push(`More: bifrost-module inspect ${id} --full`)
  return ascii(parts.join('\n\n'))
}

function givenBy(entry: Entry, knowledge: Knowledge): string {
  if (entry.givenBy === 'core' || entry.givenBy === 'host') return 'any call'
  return `${titleOf(entry.givenBy, knowledge)} calls`
}

// The answer for something a module can't have: what's so, what to do instead and where it's
// settled.
export function refusalCard(entry: Entry, id: string, full: boolean): string {
  const all: Row[] = []
  if (typeof entry.instead === 'string') all.push(['Instead', entry.instead])
  if (entry.related.length > 0) all.push(['Related', entry.related.join('  ')])
  // Where it's settled is in Bifrost's repo, which most authors haven't got, so only --full has it.
  const settled = isRecord(entry.settled) ? entry.settled : undefined
  if (full && settled) all.push(['Settled', `${String(settled.path)}, ${String(settled.heading)}`])
  const more = !full && settled ? `\n\nMore: bifrost-module inspect ${id} --full` : ''
  const says = [entry.summary, entry.detail].filter(Boolean).join(' ')
  return ascii(`${wrap(says, '')}\n\n${rows(all)}${more}`)
}
