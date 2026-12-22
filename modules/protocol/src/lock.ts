// The wire lock, which keeps the promise that a spec edit can't break a module that's already
// installed. wire.lock.json holds, for core.json and for each capability, its revision, a SHA-256
// of everything about it a module could notice, the surface and policy a change is compared on,
// and the revision that brought each item a module can notice: each call and each of its args,
// refusal code, enum value, type field, limit and permission, and the core's codes, limits and
// buckets. A capability's surface is its calls with their permissions, args and answers, its types'
// fields, its enums and which of them are open, formats, refusal codes and permissions, its blocks,
// icons and signals, and every limit its args, answers, types and props name, with its kind and
// unit, and its policy is the rest of what a module or its user could notice: each permission's
// tier and target, each call's bucket, secret filter and fit and why any arg of it skips its
// target, and each of its own limits and buckets. The core's surface is its
// own refusal codes, the host's codes, its limits and its buckets, which hold the cap every
// module's calls run under. Wording isn't in any of it: docs, titles, refusal messages, examples
// and the sample settings only sample mode reads can change without a new revision, though the
// generated files still have to match, and nor is the order of anything a module reads by name or
// as a set, such as an enum's values.
//
// A change that narrows what a module can rely on is refused whatever else changes: a call, arg,
// answer field, type, format, enum value, permission or refusal code that goes, an arg that's
// needed now, an arg or a field of a type only args take that takes less than it did, an arg whose
// target goes, is null or names another permission, whatever reason it gives, a changed pattern or
// default, an answer or a field of any other type of another shape, down to the value of a limit
// it names, a new value in a closed enum an answer can give, an open enum that closes, a block, an
// icon or a signal that takes or hands over less (ui.ts), any change to a permission's target but a
// higher limit, a limit only the policy held that goes or allows less, read the way it means it,
// or whose kind, unit or time changes, unless it's reviewOnly, or a rate that lets a call be made
// less often, by a bucket that allows fewer calls or a call moved to such a bucket.
// In the core, a code of its own or the host's that goes, and a limit or a bucket that goes or
// allows less, are refused the same way. A change to a policy that was already there, such as a
// tier, the secret filter, a fit, a reviewOnly limit or the unit of a limit a form names, takes the
// next revision and is listed for a person to review, as is a new arg that skips a permission's
// target, with its reason.
//
// Nobody types a revision or a since: plan.ts works the next lock out from the lock at a base
// commit and the specs, and this file holds what that lock is and how a change is compared.
import { createHash } from 'node:crypto'

import { pathText, SpecError } from './check.ts'
import { size } from './emit-docs.ts'
import type { ArgModel, CapabilityModel, Form } from './model.ts'
import { capabilityModel, clientValue, isOptional, limitsIn } from './model.ts'
import type { Core, Json, Limit, Permission, Spec } from './spec.ts'
import { heldTarget } from './targets.ts'
import type { UISurface } from './ui.ts'
import {
  isBlock,
  isSignal,
  uiChanges,
  uiItems,
  uiLimits,
  uiNarrowing,
  uiSurface,
  uiWider,
  unorderedUI,
} from './ui.ts'

export const generatedBy = 'node modules/protocol/generate.ts'

// The form of wire.lock.json, the only one the generator writes or reads, as no base and no tag has
// another. A lock that says any other fails with that number rather than being misread. Once a
// release has shipped this form, a later one has to read it too, from data to data, and work its
// fingerprints out as they were, or every entry would take the next revision.
export const lockVersion = 3

export interface Lock {
  generatedBy?: string
  lockVersion: number
  core: CoreEntry
  capabilities: Record<string, LockEntry>
}

export interface LockEntry {
  revision: number
  sha256: string
  surface: Surface
  policy: Policy
  introduced: Introduced
}

export interface CoreEntry {
  revision: number
  sha256: string
  surface: CoreSurface
  introduced: CoreIntroduced
}

// A revision by name, or by an owner's name and then the item's, such as a call's args by the
// call.
type Revisions = Record<string, number>
type OwnedRevisions = Record<string, Revisions>

// The revision of its own capability that brought each item a module can notice. An item keeps
// it for good, so a field added to an old type keeps the revision that added it through every
// later change.
export interface Introduced {
  calls: Revisions
  args: OwnedRevisions
  refusals: Revisions
  enums: OwnedRevisions
  fields: OwnedRevisions
  limits: Revisions
  permissions: Revisions
  // Left out while they're empty, as the surface's are.
  blocks?: Revisions
  props?: OwnedRevisions
  choices?: OwnedRevisions
  icons?: Revisions
  signals?: Revisions
  signalKeys?: OwnedRevisions
}

// The same for the core: its own codes, the host's, its limits and its buckets.
export interface CoreIntroduced {
  refusals: Revisions
  hostRefusals: Revisions
  limits: Revisions
  buckets: Revisions
}

// A limit as core.json gives it, without what only the docs and the emitters read.
type CoreLimit = { value: number } | { range: [number, number] } | { seconds: number }

// What a change to core.json is compared on: the core's own refusal codes, the host's codes, each
// limit, and each bucket by the limits it takes from.
export interface CoreSurface {
  refusals: string[]
  hostRefusals: string[]
  limits: Record<string, CoreLimit>
  buckets: Record<string, Record<string, string>>
}

interface ArgSurface {
  form: Json
  required: boolean
  default?: Json
  target?: string
}

interface CallSurface {
  permission: string | null
  args: Record<string, ArgSurface>
  answer: Json
}

export interface Surface extends UISurface {
  calls: Record<string, CallSurface>
  types: Record<string, Record<string, Json>>
  enums: Record<string, string[]>
  formats: Record<string, string>
  refusals: string[]
  permissions: string[]
  // Each limit an arg, an answer, a type's field, a default or a format's count names, with its
  // kind and unit.
  limits: Record<string, SurfaceLimit>
  // The enums that can gain values, left out while there are none.
  openEnums?: string[]
}

const emptyCore: Core = {
  capabilities: [],
  refusalOrder: [],
  refusals: {},
  hostRefusals: [],
  limits: {},
  buckets: {},
}

// A form as the surface keeps it, with the names of its limits as they are.
function formJson(form: Form): Json {
  switch (form.kind) {
    case 'json':
    case 'bool':
    case 'string':
    case 'time':
    case 'null':
      return form.kind
    case 'format':
      return { format: form.name }
    case 'enum':
      return { enum: form.name }
    case 'type':
      return { type: form.name }
    case 'int':
      return { int: typeof form.range === 'string' ? form.range : [...form.range] }
    case 'text':
      return { text: form.limit, min: form.min, lines: form.lines }
    case 'clean':
      return { clean: form.limit, lines: form.lines, notBlank: form.notBlank }
    case 'kept':
      return { kept: form.most, trim: form.trim, lines: form.lines, ellipsis: form.ellipsis }
    case 'list':
      return { list: formJson(form.item), most: form.most ?? null, unique: form.unique ?? null }
    case 'nullable':
      return { nullable: formJson(form.inner) }
    case 'oneOf':
      return { oneOf: form.types }
    case 'map':
      return { map: { keys: form.keys, value: formJson(form.value) } }
  }
}

function argJson(arg: ArgModel): ArgSurface {
  const surface: ArgSurface = { form: formJson(arg.form), required: !isOptional(arg) }
  if (Object.hasOwn(arg, 'default')) surface.default = arg.default as Json
  if (arg.target !== undefined) surface.target = arg.target
  return surface
}

// A limit as the surface keeps it: its kind with its number or range and its unit, or a time's
// seconds and whether it's allowed or a wait, so a change of kind or unit shows in the fingerprint.
// The checker holds each form to the kind of limit it names, a value or a range, so a kind can
// only change with the forms that name it, which are compared by shape. A unit changes nothing a
// module sends or reads, as each form measures in its own way, UTF-16 units, items or whole
// numbers, and only the docs read it, so it takes a revision and a person reviews it.
export type SurfaceLimit =
  | { value: number; unit?: 'bytes' }
  | { range: [number, number]; unit?: 'bytes' }
  | { seconds: number; time: 'allowed' | 'wait' }

function surfaceLimit(limit: Limit): SurfaceLimit {
  if ('seconds' in limit) return { seconds: limit.seconds, time: limit.time }
  const unit = limit.unit === undefined ? {} : { unit: limit.unit }
  if ('range' in limit) return { range: [...limit.range], ...unit }
  return { value: limit.value, ...unit }
}

// A spec's own limit as policy keeps it: as the surface keeps a limit, whether it's only for review
// and whether the host hands it to a module, which sizes what it sends by it, so a change of any of
// them shows, and a change of value is read the way the limit means it.
export type PolicyLimit = SurfaceLimit & { reviewOnly?: true; client?: true }

function policyLimit(limit: Limit): PolicyLimit {
  return {
    ...surfaceLimit(limit),
    ...(limit.reviewOnly === true ? { reviewOnly: true } : {}),
    ...(limit.client === true ? { client: true } : {}),
  }
}

// The surface a change is compared on.
export function surface(spec: Spec, core: Core = emptyCore): Surface {
  const model = capabilityModel(spec, core)
  const limits: Record<string, SurfaceLimit> = {}
  const name = (limit: string) => {
    const found = model.limits.get(limit)
    if (found !== undefined) limits[limit] = surfaceLimit(found)
  }
  const calls: Record<string, CallSurface> = {}
  for (const call of model.calls) {
    const args: Record<string, ArgSurface> = {}
    for (const arg of call.args) {
      args[arg.name] = argJson(arg)
      limitsIn(arg.form).forEach(name)
      if (typeof arg.default === 'string' && arg.form.kind === 'int') name(arg.default)
    }
    limitsIn(call.answer).forEach(name)
    calls[call.wire] = { permission: call.permission, args, answer: formJson(call.answer) }
  }
  for (const type of model.types) {
    for (const field of type.fields) limitsIn(field.form).forEach(name)
  }
  for (const pattern of Object.values(spec.formats)) {
    for (const [, limit] of pattern.matchAll(/\{([a-z][A-Za-z0-9]*)\}/g)) name(limit)
  }
  uiLimits(spec).forEach(name)
  return {
    calls,
    types: Object.fromEntries(
      model.types.map(type => [
        type.name,
        Object.fromEntries(type.fields.map(field => [field.name, formJson(field.form)])),
      ]),
    ),
    enums: { ...spec.enums },
    formats: { ...spec.formats },
    refusals: model.refusals,
    permissions: Object.keys(spec.permissions),
    limits,
    ...(spec.openEnums.length === 0 ? {} : { openEnums: [...spec.openEnums] }),
    ...uiSurface(spec),
  }
}

// What a capability decides about its calls beyond what they take and give: each permission's
// tier and its target, or null, each call's bucket, secret filter and fit, with the reason for each
// arg that skips the target of the call's permission, each of the spec's own limits, and each of
// its buckets by the limits it takes from.
export interface Policy {
  permissions: Record<string, { tier: string; target: Json }>
  calls: Record<string, CallPolicy>
  limits: Record<string, PolicyLimit>
  buckets: Record<string, Record<string, string>>
}

// whyNoTarget is only there for a call with an arg that skips its target, by the arg's name.
interface CallPolicy {
  bucket: string | null
  filterAnswer: boolean
  fit: string | null
  whyNoTarget?: Record<string, string>
}

export function policy(spec: Spec, core: Core = emptyCore): Policy {
  return {
    permissions: entries(spec.permissions, permission => ({
      tier: permission.tier,
      target: (permission.target ?? null) as unknown as Json,
    })),
    calls: Object.fromEntries(
      capabilityModel(spec, core).calls.map(call => {
        const reasons = call.args.flatMap(({ name, whyNoTarget }) =>
          whyNoTarget === undefined ? [] : [[name, whyNoTarget]],
        )
        return [
          call.wire,
          {
            bucket: call.bucket ?? null,
            filterAnswer: call.filterAnswer,
            fit: call.fit ?? null,
            ...(reasons.length === 0 ? {} : { whyNoTarget: Object.fromEntries(reasons) }),
          },
        ]
      }),
    ),
    limits: entries(spec.limits, policyLimit),
    buckets: entries(spec.buckets, bucket => ({ ...bucket }) as Record<string, string>),
  }
}

// JSON with every object's keys sorted, so the same parts always give the same text.
function canonical(value: Json): string {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`
  if (value !== null && typeof value === 'object') {
    const keys = Object.keys(value).sort()
    return `{${keys.map(key => `${JSON.stringify(key)}:${canonical(value[key])}`).join(',')}}`
  }
  return JSON.stringify(value)
}

// The SHA-256 of the spec's surface and policy, everything about it a module or its user could
// notice. Docs, titles, refusal messages, examples, client signatures, Swift names and the sample
// settings aren't in either, so rewording one never takes a revision, and nor does putting
// something in another order that nothing reads (see unordered).
export const fingerprint = (spec: Spec, core: Core = emptyCore): string =>
  contractSha({ surface: surface(spec, core), policy: policy(spec, core) })

// The same worked out from an entry's own surface and policy.
export const contractSha = ({ surface, policy }: Pick<LockEntry, 'surface' | 'policy'>): string =>
  sha256({ surface: unordered(surface), policy })

const sha256 = (parts: object): string =>
  createHash('sha256')
    .update(canonical(parts as Json))
    .digest('hex')

// Whether two entries say the same, down to the revision that brought each item.
export const sameEntry = (a: LockEntry | CoreEntry, b: LockEntry | CoreEntry): boolean =>
  canonical(a as unknown as Json) === canonical(b as unknown as Json)

// The surface as its fingerprint takes it, with each list whose order nothing reads sorted: the
// refusal codes, which the wire sends one at a time, the permissions, whose order is only the
// order an approval lists them in, as the order of the specs is, and each enum's values, which
// Swift holds as a set and the wire sends one at a time, as well as the lists in each form that
// unorderedForm sorts. canonical sorts every object's keys, so the order of the calls, their args,
// the types and their fields, the formats and the limits is out already, and an arg goes on the
// wire by its name, not its place.
function unordered(surface: Surface): Surface {
  return {
    calls: entries(surface.calls, call => ({
      ...call,
      args: entries(call.args, arg => ({ ...arg, form: unorderedForm(arg.form) })),
      answer: unorderedForm(call.answer),
    })),
    types: entries(surface.types, fields => entries(fields, unorderedForm)),
    enums: entries(surface.enums, values => [...values].sort()),
    formats: surface.formats,
    refusals: [...surface.refusals].sort(),
    permissions: [...surface.permissions].sort(),
    limits: surface.limits,
    ...(surface.openEnums === undefined ? {} : { openEnums: [...surface.openEnums].sort() }),
    ...unorderedUI(surface),
  }
}

// A form with each list in it whose order nothing reads sorted: a oneOf's types, which a reader
// tells apart by their keys, as no two have the same, and the hidden characters a text form
// allows, which Swift and the harness hold as a set. A map's key formats and a range's ends keep
// their order, as the key is the formats joined in it and a range runs from its lowest.
function unorderedForm(form: Json): Json {
  if (!isObjectJson(form)) return form
  const sorted = { ...form }
  if (Array.isArray(form.oneOf)) sorted.oneOf = [...form.oneOf].sort()
  if (Object.hasOwn(form, 'text') && typeof form.lines === 'string') {
    sorted.lines = [...form.lines].sort().join('')
  }
  if (Object.hasOwn(form, 'list')) sorted.list = unorderedForm(form.list)
  if (Object.hasOwn(form, 'nullable')) sorted.nullable = unorderedForm(form.nullable)
  if (isObjectJson(form.map)) sorted.map = { ...form.map, value: unorderedForm(form.map.value) }
  return sorted
}

const coreLimit = (limit: Limit): CoreLimit =>
  'range' in limit
    ? { range: [...limit.range] }
    : 'value' in limit
      ? { value: limit.value }
      : { seconds: limit.seconds }

const entries = <T, U>(record: Record<string, T>, each: (item: T) => U): Record<string, U> =>
  Object.fromEntries(Object.entries(record).map(([name, item]) => [name, each(item)]))

// The surface a change to core.json is compared on, which its fingerprint takes in too.
export function coreSurface(core: Core): CoreSurface {
  return {
    refusals: Object.keys(core.refusals),
    hostRefusals: [...core.hostRefusals],
    limits: entries(core.limits, coreLimit),
    buckets: entries(core.buckets, bucket => ({ ...bucket }) as Record<string, string>),
  }
}

// The SHA-256 of everything about core.json a module could notice, its surface. The order of the
// specs, of refusalOrder, of the core's own codes and of the host's, as the wire sends a code one
// at a time, the caps rows, and each refusal's message, table text, day and Swift name stay out.
export const coreFingerprint = (core: Core): string => coreSha(coreSurface(core))

// The same worked out from a core entry's own surface.
export const coreSha = (surface: CoreSurface): string =>
  sha256({
    surface: {
      ...surface,
      refusals: [...surface.refusals].sort(),
      hostRefusals: [...surface.hostRefusals].sort(),
    },
  })

export function lockText(lock: Lock): string {
  const { core, capabilities } = lock
  return `${JSON.stringify({ generatedBy, lockVersion, core, capabilities }, null, 2)}\n`
}

// An item a module can notice, by the member of Introduced or CoreIntroduced it sits under, the
// owner it sits under there, such as an arg's call, and its name.
export interface Item {
  member: string
  owner?: string
  name: string
}

// The members whose items sit under an owner: an arg under its call, an enum's value under the
// enum, a field under its type, a prop under its block, a choice's value under its block and prop,
// and a signal's key under the signal.
const ownedMembers = new Set(['args', 'enums', 'fields', 'props', 'choices', 'signalKeys'])
// The members of an entry's history that are only there when they hold something.
const optionalHistory = ['blocks', 'props', 'choices', 'icons', 'signals', 'signalKeys']

export const emptyIntroduced = (): Introduced => ({
  calls: {},
  args: {},
  refusals: {},
  enums: {},
  fields: {},
  limits: {},
  permissions: {},
})

export const emptyCoreIntroduced = (): CoreIntroduced => ({
  refusals: {},
  hostRefusals: {},
  limits: {},
  buckets: {},
})

// Every item of a capability in the order its surface has them, with limits naming each of the
// spec's own limits, as the surface only holds the ones an arg, an answer or a type names.
export function capabilityItems(surface: Surface, limits: string[]): Item[] {
  const calls = Object.entries(surface.calls)
  return [
    ...calls.map(([call]) => ({ member: 'calls', name: call })),
    ...calls.flatMap(([call, { args }]) =>
      Object.keys(args).map(arg => ({ member: 'args', owner: call, name: arg })),
    ),
    ...surface.refusals.map(code => ({ member: 'refusals', name: code })),
    ...Object.entries(surface.enums).flatMap(([name, values]) =>
      values.map(value => ({ member: 'enums', owner: name, name: value })),
    ),
    ...Object.entries(surface.types).flatMap(([type, fields]) =>
      Object.keys(fields).map(field => ({ member: 'fields', owner: type, name: field })),
    ),
    ...limits.map(limit => ({ member: 'limits', name: limit })),
    ...surface.permissions.map(id => ({ member: 'permissions', name: id })),
    ...uiItems(surface),
  ]
}

// Every item of the core: its own codes, the host's, its limits and its buckets.
export function coreItems(surface: CoreSurface): Item[] {
  return [
    ...surface.refusals.map(code => ({ member: 'refusals', name: code })),
    ...surface.hostRefusals.map(code => ({ member: 'hostRefusals', name: code })),
    ...Object.keys(surface.limits).map(limit => ({ member: 'limits', name: limit })),
    ...Object.keys(surface.buckets).map(bucket => ({ member: 'buckets', name: bucket })),
  ]
}

type History = Introduced | CoreIntroduced
type HistoryJson = Record<string, Record<string, number | Record<string, number>>>

// The revision a history gives an item, or undefined when it has none.
export function revisionOf(history: History, item: Item): number | undefined {
  const member = (history as unknown as HistoryJson)[item.member] ?? {}
  const holder = item.owner === undefined ? member : member[item.owner]
  if (typeof holder !== 'object' || !Object.hasOwn(holder, item.name)) return undefined
  const found = (holder as Record<string, unknown>)[item.name]
  return typeof found === 'number' ? found : undefined
}

// The history of the items, each with the revision since gives it. The members and owners come in
// the items' order, so the same items always write the same text.
export function historyOf<T extends History>(
  empty: T,
  items: Item[],
  since: (item: Item) => number,
): T {
  const history = empty as unknown as HistoryJson
  for (const item of items) {
    const at = since(item)
    history[item.member] ??= {}
    const member = history[item.member]
    if (item.owner === undefined) {
      member[item.name] = at
    } else {
      const holder = (member[item.owner] ?? {}) as Record<string, number>
      holder[item.name] = at
      member[item.owner] = holder
    }
  }
  return empty
}

// An item as the summary and the errors name it, such as "slack.history's arg limit".
export function itemText(item: Item): string {
  switch (item.member) {
    case 'calls':
      return `the call ${item.name}`
    case 'args':
      return `${item.owner}'s arg ${item.name}`
    case 'refusals':
      return `the refusal ${item.name}`
    case 'hostRefusals':
      return `the host's refusal ${item.name}`
    case 'enums':
      return `${item.owner}'s value ${item.name}`
    case 'fields':
      return `${item.owner}'s field ${item.name}`
    case 'limits':
      return `the limit ${item.name}`
    case 'buckets':
      return `the bucket ${item.name}`
    case 'blocks':
      return `the block ${item.name}`
    case 'props':
      return `${item.owner}'s prop ${item.name}`
    case 'choices':
      return `${item.owner}'s choice ${item.name}`
    case 'icons':
      return `the icon ${item.name}`
    case 'signals':
      return `the signal ${item.name}`
    case 'signalKeys':
      return `the signal ${item.owner}'s key ${item.name}`
    default:
      return `the permission ${item.name}`
  }
}

const recordOf = (value: Json | undefined, each: (item: Json) => boolean): boolean =>
  value !== undefined && isObjectJson(value) && Object.values(value).every(each)

const isStrings = (value: Json | undefined): boolean =>
  Array.isArray(value) && value.every(item => typeof item === 'string')

const isLimitValue = (value: Json): boolean =>
  typeof value === 'number' ||
  (Array.isArray(value) && value.length === 2 && value.every(end => typeof end === 'number'))

const limitKinds =
  'each {"value": n}, {"range": [a, b]} or {"seconds": n, "time": "allowed" ' +
  'or "wait"}, with its unit'

// A call's permission or null, its args, each with a form and whether it's needed, and its answer.
function isCallSurface(value: Json): boolean {
  if (!isObjectJson(value)) return false
  const { permission, args } = value
  return (
    (permission === null || typeof permission === 'string') &&
    Object.hasOwn(value, 'answer') &&
    recordOf(
      args,
      arg => isObjectJson(arg) && Object.hasOwn(arg, 'form') && typeof arg.required === 'boolean',
    )
  )
}

// What each member of a lock entry's surface has to hold for the comparison to read it, so a
// hand-edited lock is an error naming the member rather than a crash halfway through.
type Member = [(value: Json | undefined) => boolean, string]
type Members<T> = Record<keyof T, Member>

// A member that can be missing but never empty, so there's one way to write a lock.
const orLeftOut =
  (fits: (value: Json) => boolean) =>
  (value: Json | undefined): boolean =>
    value === undefined ||
    (value !== null && typeof value === 'object' && Object.keys(value).length > 0 && fits(value))

const surfaceMembers: Members<Required<Surface>> = {
  calls: [
    value => recordOf(value, isCallSurface),
    'an object of calls, each with its permission, args and answer',
  ],
  types: [value => recordOf(value, isObjectJson), 'an object of types, each an object of fields'],
  enums: [value => recordOf(value, isStrings), 'an object of enums, each a list of strings'],
  formats: [value => recordOf(value, item => typeof item === 'string'), 'an object of patterns'],
  refusals: [isStrings, 'a list of codes'],
  permissions: [isStrings, 'a list of permission ids'],
  limits: [value => recordOf(value, isSurfaceLimit), `an object of limits, ${limitKinds}`],
  openEnums: [orLeftOut(isStrings), 'a list of enum names, or left out'],
  blocks: [
    orLeftOut(value => recordOf(value, isBlock)),
    'an object of blocks, each with its props, required, exactlyOne and children, or left out',
  ],
  icons: [orLeftOut(isStrings), 'a list of icon names, or left out'],
  signals: [
    orLeftOut(value => recordOf(value, isSignal)),
    'an object of signals, each with its value, or left out',
  ],
}

// One of {"value": n}, {"range": [a, b]} or {"seconds": n}, with nothing else in it.
const isCoreLimit = (value: Json): boolean => {
  if (!isObjectJson(value) || Object.keys(value).length !== 1) return false
  const [kind, number] = Object.entries(value)[0]
  return kind === 'range'
    ? Array.isArray(number) && isLimitValue(number)
    : (kind === 'value' || kind === 'seconds') && typeof number === 'number'
}

// A target as policy holds it, with at least its kind and how many it allows, or null.
const isTarget = (value: Json): boolean =>
  value === null ||
  (isObjectJson(value) && typeof value.kind === 'string' && Number.isSafeInteger(value.most))

const policyMembers: Members<Policy> = {
  permissions: [
    value =>
      recordOf(
        value,
        item =>
          isObjectJson(item) &&
          typeof item.tier === 'string' &&
          Object.hasOwn(item, 'target') &&
          isTarget(item.target),
      ),
    'an object of permissions, each with its tier and its target or null',
  ],
  calls: [
    value =>
      recordOf(
        value,
        item =>
          isObjectJson(item) &&
          (item.bucket === null || typeof item.bucket === 'string') &&
          typeof item.filterAnswer === 'boolean' &&
          (item.fit === null || typeof item.fit === 'string') &&
          (item.whyNoTarget === undefined ||
            recordOf(item.whyNoTarget, reason => typeof reason === 'string')),
      ),
    'an object of calls, each with its bucket, secret filter and fit, and the reason for each ' +
      'arg that skips its target',
  ],
  limits: [
    value => recordOf(value, isPolicyLimit),
    `an object of limits, ${limitKinds}, reviewOnly and client`,
  ],
  buckets: [
    value => recordOf(value, bucket => recordOf(bucket, item => typeof item === 'string')),
    'an object of buckets, each naming the limits it takes from',
  ],
}

// A limit as surfaceLimit keeps it, or policyLimit when it can say reviewOnly and client, with
// nothing else in it.
function isLimit(value: Json, canReview: boolean): boolean {
  if (!isObjectJson(value)) return false
  const { unit, reviewOnly, client, time } = value
  if ([reviewOnly, client].some(mark => mark !== undefined && mark !== true)) return false
  const review = canReview ? ['reviewOnly', 'client'] : []
  if (Object.hasOwn(value, 'seconds')) {
    return (
      typeof value.seconds === 'number' &&
      (time === 'allowed' || time === 'wait') &&
      Object.keys(value).every(key => ['seconds', 'time', ...review].includes(key))
    )
  }
  const kind = Object.hasOwn(value, 'range') ? 'range' : 'value'
  const number = value[kind]
  return (
    (kind === 'range'
      ? Array.isArray(number) && isLimitValue(number)
      : typeof number === 'number') &&
    (unit === undefined || unit === 'bytes') &&
    Object.keys(value).every(key => [kind, 'unit', ...review].includes(key))
  )
}

const isSurfaceLimit = (value: Json): boolean => isLimit(value, false)
const isPolicyLimit = (value: Json): boolean => isLimit(value, true)

const coreMembers: Members<CoreSurface> = {
  refusals: [isStrings, 'a list of codes'],
  hostRefusals: [isStrings, 'a list of codes'],
  limits: [
    value => recordOf(value, isCoreLimit),
    'an object of limits, each {"value": n}, {"range": [a, b]} or {"seconds": n}',
  ],
  buckets: [
    value => recordOf(value, bucket => recordOf(bucket, item => typeof item === 'string')),
    'an object of buckets, each naming the limits it takes from',
  ],
}

type Path = (string | number)[]
type Fail = (path: Path, message: string) => never

const failIn =
  (file: string): Fail =>
  (path, message) => {
    throw new SpecError([{ file, path: pathText(path), message }])
  }

// Reads a wire.lock.json, the checkout's or a base's as file names it, or throws a SpecError
// saying what's wrong with it. A lock that's missing or broken is never read as empty, as that
// would let any change to a spec through.
export function readLock(text: string, file = 'wire.lock.json'): Lock {
  const fail: Fail = failIn(file)
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    return fail([], `isn't JSON: ${(error as Error).message}`)
  }
  const capabilities = isObjectJson(value as Json) ? (value as Lock).capabilities : undefined
  if (!isObjectJson(capabilities as unknown as Json)) {
    return fail([], 'needs to be an object with the capabilities it locks')
  }
  const lock = value as Lock
  checkForm(lock.lockVersion, file)
  return {
    generatedBy: lock.generatedBy,
    lockVersion: lock.lockVersion,
    core: coreEntryOf(lock.core, ['core'], file),
    capabilities: Object.fromEntries(
      Object.entries(lock.capabilities).map(([name, raw]) => [
        name,
        entryOf(raw, ['capabilities', name], file),
      ]),
    ),
  }
}

// Reads one capability's entry on its own, from a file that says which form of the lock it's in, or
// throws a SpecError as readLock does.
export function readEntry(value: unknown, version: number, file: string): LockEntry {
  checkForm(version, file)
  return entryOf(value, ['entry'], file)
}

// The same for the core's entry.
export function readCoreEntry(value: unknown, version: number, file: string): CoreEntry {
  checkForm(version, file)
  return coreEntryOf(value, ['entry'], file)
}

function coreEntryOf(raw: unknown, path: Path, file: string): CoreEntry {
  checkEntry(
    path,
    raw as Json,
    failIn(file),
    [['surface', coreMembers]],
    Object.keys(emptyCoreIntroduced()),
    [],
    core => coreItems((core as unknown as CoreEntry).surface),
  )
  return raw as CoreEntry
}

function checkForm(version: unknown, file: string): void {
  if (version === lockVersion) return
  failIn(file)(
    ['lockVersion'],
    `needs to be ${lockVersion}, the form of the lock this generator reads`,
  )
}

function entryOf(raw: unknown, path: Path, file: string): LockEntry {
  checkEntry(
    path,
    raw as Json,
    failIn(file),
    [
      ['surface', surfaceMembers],
      ['policy', policyMembers],
    ],
    Object.keys(emptyIntroduced()),
    optionalHistory,
    entry => {
      const { surface, policy } = entry as unknown as LockEntry
      return capabilityItems(surface, Object.keys(policy.limits))
    },
  )
  return raw as LockEntry
}

// Checks an entry's revision and fingerprint, each of its parts with each member as the part's
// members say, such as its surface, and the history of its items under the names in history, and
// any of later that it has, which has to give each item the entry has a revision from 1 to the
// entry's, and nothing else. items gives those items from the entry.
function checkEntry(
  path: Path,
  raw: Json,
  fail: Fail,
  parts: [string, Record<string, Member>][],
  history: string[],
  later: string[],
  items: (entry: Json) => Item[],
): void {
  if (!isObjectJson(raw)) fail(path, 'needs to be an object')
  const { revision, sha256 } = raw
  if (typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision < 1) {
    fail([...path, 'revision'], 'needs to be a whole number from 1')
  }
  if (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(sha256)) {
    fail([...path, 'sha256'], 'needs to be a SHA-256 in lower-case hex')
  }
  for (const [name, members] of parts) {
    const part = raw[name]
    if (!isObjectJson(part)) fail([...path, name], 'needs to be an object')
    for (const [member, [fits, what]] of Object.entries<Member>(members)) {
      if (!fits(part[member])) fail([...path, name, member], `needs to be ${what}`)
    }
  }

  const at = [...path, 'introduced']
  const given = raw.introduced
  if (!isObjectJson(given)) fail(at, 'needs to be an object')
  const isRevision = (value: Json) =>
    Number.isSafeInteger(value) && (value as number) >= 1 && (value as number) <= revision
  const there = [...history, ...later.filter(member => Object.hasOwn(given, member))]
  for (const member of there) {
    const owned = ownedMembers.has(member)
    const fits = owned
      ? recordOf(given[member], owner => recordOf(owner, isRevision))
      : recordOf(given[member], isRevision)
    if (!fits) {
      fail(
        [...at, member],
        `needs to be an object of revisions from 1 to ${revision}` +
          (owned ? ", under the name of each item's owner" : ''),
      )
    }
  }
  for (const extra of Object.keys(given).filter(key => !there.includes(key))) {
    fail([...at, extra], "isn't a member the history has")
  }
  const expected = items(raw)
  for (const item of expected) {
    if (revisionOf(given as unknown as History, item) === undefined) {
      fail([...at, item.member], `has no revision for ${itemText(item)}, which the entry has`)
    }
  }
  const keys = new Set(expected.map(itemKey))
  for (const member of there) {
    const extra = itemsIn(member, given[member] as { [key: string]: Json }).find(
      item => !keys.has(itemKey(item)),
    )
    if (extra !== undefined) {
      fail(
        [...at, member],
        `has a revision for ${itemText(extra)}, which the entry doesn't ` + 'have',
      )
    }
  }
}

const itemKey = (item: Item) => JSON.stringify([item.member, item.owner ?? null, item.name])

// The items a member of a history names.
function itemsIn(member: string, given: { [key: string]: Json }): Item[] {
  if (!ownedMembers.has(member)) return Object.keys(given).map(name => ({ member, name }))
  return Object.entries(given).flatMap(([owner, names]) =>
    Object.keys(names as { [key: string]: Json }).map(name => ({ member, owner, name })),
  )
}

// What the core's surface now takes away from the old: a code of its own or the host's that
// goes, or a limit or a bucket that goes or allows less than it did.
export function coreNarrowing(old: CoreSurface, now: CoreSurface): string[] {
  const lines: string[] = []
  for (const code of old.refusals.filter(each => !now.refusals.includes(each))) {
    lines.push(`the refusal ${code} is gone`)
  }
  for (const code of old.hostRefusals.filter(each => !now.hostRefusals.includes(each))) {
    lines.push(`the host's refusal ${code} is gone`)
  }
  for (const [name, was] of Object.entries(old.limits)) {
    const is = now.limits[name]
    if (is === undefined) lines.push(`the limit ${name} is gone`)
    else if (!allowsAsMuch(was, is)) lines.push(`the limit ${name} allows less than it did`)
  }
  for (const [name, was] of Object.entries(old.buckets)) {
    const is = now.buckets[name]
    if (is === undefined) {
      lines.push(`the bucket ${name} is gone`)
      continue
    }
    // Each limit the bucket takes from, by what it's for, read from its own side, so a bucket
    // that names another limit, or refills another way, is still compared by value.
    const parts = new Set([...Object.keys(was), ...Object.keys(is)])
    const keeps = [...parts].every(part => {
      const before = Object.hasOwn(was, part) ? old.limits[was[part]] : undefined
      const after = Object.hasOwn(is, part) ? now.limits[is[part]] : undefined
      return before !== undefined && after !== undefined && allowsAsMuch(before, after)
    })
    if (!keeps) lines.push(`the bucket ${name} allows less than it did`)
  }
  return lines
}

// True when the new limit allows at least what the old one did: a value as high, a range as
// wide, and a wait in seconds as short, as the core's only waits are its buckets' refills.
function allowsAsMuch(was: CoreLimit, is: CoreLimit): boolean {
  if ('value' in was) return 'value' in is && is.value >= was.value
  if ('range' in was) {
    return 'range' in is && is.range[0] <= was.range[0] && is.range[1] >= was.range[1]
  }
  return 'seconds' in is && is.seconds <= was.seconds
}

// Everything the new contract of a capability takes away from the old one. The plan asks it of the
// base, whose contract nobody may have yet, and of each contract a release shipped.
export function entryNarrowing(
  old: Pick<LockEntry, 'surface' | 'policy'>,
  now: Pick<LockEntry, 'surface' | 'policy'>,
): string[] {
  return [
    ...narrowing(old.surface, now.surface),
    ...targetNarrowing(old.policy, now.policy),
    ...rateNarrowing(old.policy, now.policy),
    ...limitNarrowing(old.surface, old.policy, now.policy),
    ...clientNarrowing(old.surface, old.policy, now.policy),
  ]
}

// What the new surface takes away from the old.
function narrowing(old: Surface, now: Surface): string[] {
  const lines: string[] = []
  const gone = <T>(from: Record<string, T> | string[], to: Record<string, T> | string[]) =>
    (Array.isArray(from) ? from : Object.keys(from)).filter(
      key => !(Array.isArray(to) ? to.includes(key) : Object.hasOwn(to, key)),
    )

  for (const call of gone(old.calls, now.calls)) lines.push(`the call ${call} is gone`)
  for (const type of gone(old.types, now.types)) lines.push(`the type ${type} is gone`)
  for (const format of gone(old.formats, now.formats)) lines.push(`the format ${format} is gone`)
  for (const code of gone(old.refusals, now.refusals)) lines.push(`the refusal ${code} is gone`)
  for (const id of gone(old.permissions, now.permissions)) {
    lines.push(`the permission ${id} is gone`)
  }
  for (const [name, values] of Object.entries(old.enums)) {
    const kept = now.enums[name]
    if (kept === undefined) lines.push(`the enum ${name} is gone`)
    else
      for (const value of values.filter(each => !kept.includes(each))) {
        lines.push(`the enum ${name} lost the value ${value}`)
      }
  }
  for (const [format, pattern] of Object.entries(old.formats)) {
    const kept = now.formats[format]
    if (kept !== undefined && resolvePattern(kept, now) !== resolvePattern(pattern, old)) {
      lines.push(`the format ${format}'s pattern changed`)
    }
  }
  // An installed module may handle each value an answer's enum had and nothing else, so an enum
  // an answer can give, directly or through a type, a list or a map, keeps the values it had and
  // gains none, unless it was open, which told a module to expect one it doesn't know. One an arg
  // takes gains none either, as a Bifrost from before the value turns down a call that sends it and
  // a module can't ask which values one takes. No arg takes an open one (check.ts).
  const wasOpen = old.openEnums ?? []
  for (const name of gone(wasOpen, now.openEnums ?? [])) {
    if (Object.hasOwn(now.enums, name)) lines.push(`the enum ${name} was open and is closed now`)
  }
  const gained = (name: string) =>
    (now.enums[name] ?? []).filter(value => !(old.enums[name] ?? []).includes(value))
  const answered = [...reached(old, answers(old)).enums].filter(name => !wasOpen.includes(name))
  for (const name of answered) {
    for (const value of gained(name)) {
      lines.push(
        `the enum ${name} gained the value ${value}, which an answer can give, so an ` +
          "installed module could meet a value it doesn't know",
      )
    }
  }
  const sent = reached(old, argForms(old)).enums
  for (const name of [...sent].filter(each => ![...wasOpen, ...answered].includes(each))) {
    for (const value of gained(name)) {
      lines.push(
        `the enum ${name} gained the value ${value}, which an arg takes, so an older Bifrost ` +
          'would turn down a call that sends it. Add an optional arg for it instead, as a module ' +
          'can ask for that',
      )
    }
  }

  // A type an arg takes can't gain a field either, as a module that sends one without it would
  // be refused. A type only args take can take more than it did in a field, but never less,
  // while any other type keeps each field's shape and the value of each limit it names, as a
  // module reads it.
  const argTypes = reached(now, argForms(now)).types
  const answerTypes = reached(now, answers(now)).types
  for (const [type, fields] of Object.entries(old.types)) {
    const kept = now.types[type]
    if (kept === undefined) continue
    for (const field of gone(fields, kept)) lines.push(`${type}'s field ${field} is gone`)
    const argsOnly = argTypes.has(type) && !answerTypes.has(type)
    for (const [field, form] of Object.entries(fields)) {
      if (!Object.hasOwn(kept, field)) continue
      if (argsOnly && !widens(form, old, kept[field], now)) {
        lines.push(`${type}'s field ${field} takes less than it did`)
      } else if (!argsOnly && !sameShape(form, old, kept[field], now)) {
        lines.push(`${type}'s field ${field} has another shape now`)
      }
    }
    if (argTypes.has(type)) {
      for (const field of gone(kept, fields)) {
        lines.push(`${type}'s new field ${field} would refuse what modules send without it`)
      }
    }
  }

  for (const [call, before] of Object.entries(old.calls)) {
    const after = now.calls[call]
    if (after === undefined) continue
    if (before.permission !== after.permission) {
      lines.push(
        `${call} needs ${after.permission ?? 'no permission'} now, not ` +
          `${before.permission ?? 'none'}`,
      )
    }
    if (!sameShape(before.answer, old, after.answer, now)) {
      lines.push(`${call}'s answer has another shape now`)
    }
    for (const arg of gone(before.args, after.args)) lines.push(`${call}'s arg ${arg} is gone`)
    for (const [arg, was] of Object.entries(after.args)) {
      const had = before.args[arg]
      if (had === undefined) {
        if (was.required) lines.push(`${call}'s new arg ${arg} is needed, so old calls fail`)
        continue
      }
      lines.push(...argNarrowing(`${call}'s arg ${arg}`, had, was, old, now))
    }
  }
  lines.push(...uiNarrowing(old, now, valuesOf(old, now)))
  return lines
}

// The value of a limit a block's text names, on each side.
const valuesOf = (old: Surface, now: Surface) => ({
  was: (limit: string) => valueIn(limit, old),
  is: (limit: string) => valueIn(limit, now),
})

// What the new policy does to grants already saved: a permission's target that allows fewer than
// it did, as saved grants can hold more, and any other change to what a target is, how it's
// chosen or what it refuses with, or a permission that gains or loses one, as each changes what a
// saved grant means. Only a higher limit leaves them as they were. Each needs a migration for
// saved grants, which is a change of its own.
function targetNarrowing(old: Policy, now: Policy): string[] {
  const lines: string[] = []
  const migration = 'saved grants need a migration'
  for (const [id, was] of Object.entries(old.permissions)) {
    const is = now.permissions[id]
    if (is === undefined) continue
    if (was.target === null || is.target === null) {
      if (was.target !== is.target) {
        const change = is.target === null ? 'lost its target' : 'gained a target'
        lines.push(`the permission ${id} ${change}; ${migration}`)
      }
      continue
    }
    const before = was.target as { [key: string]: Json }
    const after = is.target as { [key: string]: Json }
    const keys = [...new Set([...Object.keys(before), ...Object.keys(after)])].filter(
      key => key !== 'most' && canonical(before[key] ?? null) !== canonical(after[key] ?? null),
    )
    if (keys.length > 0) {
      lines.push(`the permission ${id}'s target changed its ${keys.join(' and ')}; ${migration}`)
    }
    const least = targetOf(was.target)
    const most = targetOf(is.target)
    if (least !== undefined && most !== undefined && most.most < least.most) {
      lines.push(
        `the permission ${id}'s target went down from ${least.most} to ${most.most} ` +
          `${most.kind}; ${migration}`,
      )
    }
  }
  return lines
}

const targetOf = (target: Json): { kind: string; most: number } | undefined =>
  isObjectJson(target) ? { kind: String(target.kind), most: Number(target.most) } : undefined

// What the new policy takes away from how often a call can be made: a bucket that allows fewer
// calls than it did, by a smaller burst or a slower refill, a call that takes from a bucket
// allowing fewer than the one it had, or from one where it had none of its own, and calls that
// share a bucket now where they didn't, as each then gets less of it. Each bucket's limits are
// read from its own side, so one that names another limit is still compared by value, and a refill
// of another kind counts as fewer, as it can't be shown to allow as many.
function rateNarrowing(old: Policy, now: Policy): string[] {
  const lines: string[] = []
  for (const name of Object.keys(old.buckets)) {
    const was = rateOf(old, name)
    const is = rateOf(now, name)
    if (was === undefined || is === undefined) continue
    for (const cut of fewerCalls(was, is)) lines.push(cutText(`${name}.`, cut))
  }
  for (const [call, was] of Object.entries(old.calls)) {
    const is = now.calls[call]
    if (is === undefined || is.bucket === null || is.bucket === was.bucket) continue
    const before = rateOf(old, was.bucket)
    const after = rateOf(now, is.bucket)
    if (after === undefined) continue
    if (before === undefined) {
      lines.push(`${call}.bucket changed from none to ${is.bucket}`)
      continue
    }
    const cuts = fewerCalls(before, after).map(cut => cutText('', cut))
    if (cuts.length > 0) {
      lines.push(
        `${call}.bucket changed from ${was.bucket} to ${is.bucket}, where ` + cuts.join(' and '),
      )
    }
  }
  for (const name of Object.keys(now.buckets)) {
    const sharing = Object.entries(now.calls)
      .filter(([call, is]) => is.bucket === name && Object.hasOwn(old.calls, call))
      .map(([call]) => call)
    if (new Set(sharing.map(call => old.calls[call].bucket)).size > 1) {
      lines.push(`${sharing.join(' and ')} now share ${name}`)
    }
  }
  return lines
}

// A name with an apostrophe and s, or only an apostrophe after an s, as in "the bucket sets'".
const possessive = (name: string) => (name.endsWith('s') ? `${name}'` : `${name}'s`)

// A bucket by the values it takes: its burst, and its tokens back a second or the seconds until
// one comes back.
interface Rate {
  burst: number
  perSecond?: number
  refillEvery?: number
}

function rateOf(policy: Policy, name: string | null): Rate | undefined {
  const bucket = name === null ? undefined : policy.buckets[name]
  if (bucket === undefined) return undefined
  const value = (limit: string | undefined) => {
    const found = limit === undefined ? undefined : policy.limits[limit]
    return found === undefined
      ? undefined
      : 'value' in found
        ? found.value
        : 'seconds' in found
          ? found.seconds
          : undefined
  }
  return {
    burst: value(bucket.burst) ?? 0,
    perSecond: value(bucket.perSecond),
    refillEvery: value(bucket.refillEvery),
  }
}

// One way a rate allows fewer calls than it did: a smaller burst or perSecond, a longer
// refillEvery, by the spec key, with the old and new values as a line shows them, or a refill of
// the other kind, which can't be shown to allow as many.
interface Cut {
  part: 'burst' | 'perSecond' | 'refillEvery' | 'kind'
  way: 'increased' | 'decreased' | 'changed'
  was: string
  is: string
}

// How the new rate allows fewer calls than the old, if it does.
function fewerCalls(was: Rate, is: Rate): Cut[] {
  const cuts: Cut[] = []
  if (is.burst < was.burst) {
    cuts.push({ part: 'burst', way: 'decreased', was: `${was.burst}`, is: `${is.burst}` })
  }
  if (was.perSecond !== undefined && is.perSecond !== undefined) {
    if (is.perSecond < was.perSecond) {
      cuts.push({
        part: 'perSecond',
        way: 'decreased',
        was: `${was.perSecond}`,
        is: `${is.perSecond}`,
      })
    }
  } else if (was.refillEvery !== undefined && is.refillEvery !== undefined) {
    if (is.refillEvery > was.refillEvery) {
      cuts.push({
        part: 'refillEvery',
        way: 'increased',
        was: secondsText(was.refillEvery),
        is: secondsText(is.refillEvery),
      })
    }
  } else {
    const kind = (rate: Rate) => (rate.perSecond === undefined ? 'refillEvery' : 'perSecond')
    cuts.push({ part: 'kind', way: 'changed', was: kind(was), is: kind(is) })
  }
  return cuts
}

// The spec's own limits that only the base's policy held: none an arg, answer, type or format of
// the base named, which are the surface's to compare, and none a bucket of the base took from,
// which are rateNarrowing's. It goes by the base alone, so a change that cuts a limit and, in the
// same go, has a new arg or bucket name it is still held to what the limit promised.
function policyOnlyLimits(oldSurface: Surface, old: Policy): string[] {
  const rates = Object.values(old.buckets).flatMap(bucket => Object.values(bucket))
  const named = new Set([...Object.keys(oldSurface.limits), ...rates])
  return Object.keys(old.limits).filter(name => !named.has(name))
}

// What the new policy takes away through its own limits, other than those only for review: one
// that's gone, which a rename is too, as nothing maps the old name to the new; one that allows
// less than it did, read the way it means it, so a lower value, a narrower range at either end,
// a shorter time allowed or a longer wait; and one whose kind, unit or time changed, or that's
// only for review now, as installed modules can't count on it the same way. A narrower range also
// refuses a saved manifest or setting with a value outside it. One that allows more takes the
// next revision and needs nothing else.
function limitNarrowing(oldSurface: Surface, old: Policy, now: Policy): string[] {
  const lines: string[] = []
  for (const name of policyOnlyLimits(oldSurface, old)) {
    const was = old.limits[name]
    const is = now.limits[name]
    if (was.reviewOnly === true) continue
    const limit = `the limit ${name}`
    if (is === undefined) {
      lines.push(`${limit} is gone`)
    } else if (is.reviewOnly === true) {
      lines.push(`${limit} became reviewOnly`)
    } else if (kindText(is) !== kindText(was)) {
      lines.push(`${limit} changed from ${kindText(was)} to ${kindText(is)}`)
    } else if ('value' in was && 'value' in is && is.value < was.value) {
      lines.push(`${limit} went down from ${limitText(was)} to ${limitText(is)}`)
    } else if (
      'range' in was &&
      'range' in is &&
      (is.range[0] > was.range[0] || is.range[1] < was.range[1])
    ) {
      lines.push(
        `${limit} narrowed from ${limitText(was)} to ${limitText(is)}; saved values ` +
          'outside it stop loading',
      )
    } else if (
      'seconds' in was &&
      'seconds' in is &&
      (was.time === 'allowed' ? is.seconds < was.seconds : is.seconds > was.seconds)
    ) {
      const way = was.time === 'allowed' ? 'down' : 'up'
      lines.push(`${limit} went ${way} from ${limitText(was)} to ${limitText(is)}`)
    }
  }
  return lines
}

// What the new policy takes away from the limits the host hands a module, which sizes what it sends
// by them: one a module can't read any more, or one that's lower, as a module built for the old
// value would send too much. A limit only the policy held has limitNarrowing's line when it goes or
// drops.
function clientNarrowing(oldSurface: Surface, old: Policy, now: Policy): string[] {
  const ownLine = new Set(policyOnlyLimits(oldSurface, old))
  return Object.entries(old.limits).flatMap(([name, was]) => {
    if (was.client !== true) return []
    const is = now.limits[name]
    const lines: string[] = []
    const readable = is === undefined ? ownLine.has(name) : is.client === true
    if (!readable) lines.push(`a module can't read the limit ${name} any more`)
    if (is !== undefined && !ownLine.has(name) && clientValue(is) < clientValue(was)) {
      lines.push(`the limit ${name} went down from ${limitText(was)} to ${limitText(is)}`)
    }
    return lines
  })
}

// Each enum that's open now and was closed. A module built when it was closed knew every value it
// could meet, so a release that shipped it closed keeps it closed.
export const openedEnums = (old: Surface, now: Surface): string[] =>
  (now.openEnums ?? [])
    .filter(name => Object.hasOwn(old.enums, name) && !(old.openEnums ?? []).includes(name))
    .map(
      name => `the enum ${name} is open now, so an answer can give a value a module doesn't know`,
    )

// A limit's kind, with its unit or whether it's a time allowed or a wait, as a refusal names it.
const kindText = (limit: PolicyLimit): string => {
  if ('seconds' in limit) return limit.time === 'allowed' ? 'a time allowed' : 'a wait'
  const unit = limit.unit === undefined ? '' : ` in ${limit.unit}`
  return 'range' in limit ? `a range${unit}` : `a value${unit}`
}

// A limit's value as every line shows it: seconds as 6s, a size the way the docs write it, with
// its exact bytes when it isn't a round unit, a range with an en dash, and a unit only where the
// limit has one.
export function limitText(limit: SurfaceLimit | CoreLimit): string {
  if ('seconds' in limit) return secondsText(limit.seconds)
  const each = (number: number) =>
    'unit' in limit && limit.unit === 'bytes' ? size(number) : String(number)
  return 'range' in limit
    ? `${each(limit.range[0])}\u2013${each(limit.range[1])}`
    : each(limit.value)
}

const secondsText = (seconds: number) => `${seconds}s`

// A cut to a rate as a line says it, after the bucket's name and a dot when the line is about the
// bucket itself.
const cutText = (owner: string, cut: Cut): string =>
  `${owner}${cut.part === 'kind' ? 'refill' : cut.part} ${cut.way} from ${cut.was} to ${cut.is}`

// The changes to policy that was already there, which take the next revision like any other but
// can change what a user allowed or what a call does without changing what a module sends or
// reads, so a person reviews each: an enum that's open now, a permission's tier, a call's secret
// filter and fit, and a change to a limit only its policy holds that's only for review, its removal
// included. Targets are
// targetNarrowing's and the other limits limitNarrowing's, which refuse any change that takes
// something away, and rates and buckets are rateNarrowing's, so one that only allows more needs
// no review. A new unit on a limit the surface names is reviewed too, as only the docs read it but
// it says what the limit counts.
export function policyChanges(
  oldSurface: Surface,
  old: Policy,
  nowSurface: Surface,
  now: Policy,
): string[] {
  // A module that knew every value has to expect others now. It's allowed under review while no
  // release has shipped the enum closed.
  const lines = openedEnums(oldSurface, nowSurface)
  const unitOf = (limit: SurfaceLimit) => ('seconds' in limit ? undefined : limit.unit) ?? 'none'
  for (const [id, was] of Object.entries(old.permissions)) {
    const is = now.permissions[id]
    if (is !== undefined && is.tier !== was.tier) {
      lines.push(`the permission ${id}'s tier went from ${was.tier} to ${is.tier}`)
    }
  }
  for (const [call, was] of Object.entries(old.calls)) {
    const is = now.calls[call]
    if (is === undefined) continue
    if (is.filterAnswer !== was.filterAnswer) {
      lines.push(
        `${call}'s answer ${is.filterAnswer ? 'goes through' : 'skips'} the secret ` + 'filter now',
      )
    }
    if (is.fit !== was.fit) {
      lines.push(
        `${call}'s answer is cut to fit by ${is.fit ?? 'nothing'} now, not ` +
          `${was.fit ?? 'nothing'}`,
      )
    }
  }
  for (const [name, was] of Object.entries(oldSurface.limits)) {
    const is = nowSurface.limits[name]
    if (is !== undefined && unitOf(is) !== unitOf(was)) {
      lines.push(`the limit ${possessive(name)} unit went from ${unitOf(was)} to ${unitOf(is)}`)
    }
  }
  for (const name of policyOnlyLimits(oldSurface, old)) {
    const was = old.limits[name]
    const is = now.limits[name]
    if (was.reviewOnly !== true) continue
    if (is === undefined) lines.push(`the limit ${name} is gone`)
    else if (canonical(is) !== canonical(was)) {
      const parts = [
        ...(limitText(is) === limitText(was)
          ? []
          : [`went from ${limitText(was)} to ${limitText(is)}`]),
        ...(kindText(is) === kindText(was) ? [] : [`is ${kindText(is)} now`]),
        ...(is.reviewOnly === true ? [] : ['is something installed modules count on now']),
      ]
      lines.push(`the limit ${name} ${parts.join(', and ')}`)
    }
  }
  return lines
}

// Each way a call takes something an older Bifrost turns down or reads differently, with nothing
// a module could ask to find out: an arg, or a field only args have, that takes more than it did,
// unless that's by a limit the module reads, an arg that can be left out now, and one that already
// could and has a default now. Each is allowed, and a person looks at it.
export function widerCalls(old: Surface, now: Surface, policy: Policy): string[] {
  const read = Object.entries(old.limits).filter(([name]) => policy.limits[name]?.client === true)
  const held = { ...now, limits: { ...now.limits, ...Object.fromEntries(read) } }
  const takesMore = (before: Json, after: Json) =>
    widens(before, old, after, held) && !sameShape(before, old, after, held)
  const more = 'takes more than it did, so an older Bifrost turns down a call that uses it'
  const lines: string[] = []
  for (const [call, { args }] of Object.entries(old.calls)) {
    for (const [name, was] of Object.entries(args)) {
      const is = now.calls[call]?.args[name]
      if (is === undefined) continue
      const arg = `${call}'s arg ${name}`
      if (takesMore(was.form, is.form)) lines.push(`${arg} ${more}`)
      if (was.required && !is.required) lines.push(`${arg} can be left out now`)
      else if (!was.required && !Object.hasOwn(was, 'default') && Object.hasOwn(is, 'default')) {
        lines.push(`${arg} has a default now`)
      }
    }
  }
  for (const type of reached(old, argForms(old)).types) {
    for (const [field, was] of Object.entries(old.types[type] ?? {})) {
      const is = now.types[type]?.[field]
      if (is !== undefined && takesMore(was, is)) {
        lines.push(`${type}'s field ${field} ${more}`)
      }
    }
  }
  return lines
}

// Each cap a manifest is held to that's higher than it was, and each minimum that's lower: the
// limits marked manifest and the targets a manifest names. A Bifrost with the old cap takes a
// module over it for malformed unless its requires names a revision that Bifrost hasn't got, so a
// person checks the module's build says so, and that there is one, as requires can't name the core.
// One with the old minimum takes a module under it for malformed whatever it requires.
export function manifestCapsMoved(
  name: string,
  old: { limits: Record<string, CoreLimit>; permissions?: Policy['permissions'] },
  now: { limits: Record<string, Limit>; permissions?: Record<string, Permission> },
): string[] {
  const top = (limit: CoreLimit) =>
    'range' in limit ? limit.range[1] : 'value' in limit ? limit.value : limit.seconds
  const least = (limit: CoreLimit) => ('range' in limit ? limit.range[0] : 0)
  const moved = (when: (was: CoreLimit, is: CoreLimit) => boolean) =>
    Object.entries(now.limits).flatMap(([limit, is]) => {
      const was = old.limits[limit]
      return is.manifest === true && was !== undefined && when(was, is)
        ? [`${limit} went from ${limitText(was)} to ${limitText(is)}`]
        : []
    })
  const higher = moved((was, is) => top(is) > top(was))
  const lower = moved((was, is) => least(is) < least(was))
  for (const [id, { target }] of Object.entries(now.permissions ?? {})) {
    const was = targetOf(old.permissions?.[id]?.target ?? null)
    if (target?.chosenBy === 'manifest' && was !== undefined && target.most > was.most) {
      higher.push(`${id}'s ${target.kind} went from ${was.most} to ${target.most}`)
    }
  }
  const needs =
    name === 'core'
      ? ", and some capability has to take a new revision with it, as requires can't name core"
      : ''
  return [
    ...higher.map(line => `a manifest can hold more: ${line}${needs}`),
    ...lower.map(
      line =>
        `a manifest can go lower: ${line}, and every older Bifrost calls that malformed, ` +
        'whatever the module requires',
    ),
  ]
}

// Each arg that skips a permission's target, with the reason the spec gives, where the base
// doesn't have the same reason for it already, and whether its call goes without the permission as
// well, as then nothing the user chose stands in its way. It's listed for a new call and a new
// capability too, as nothing but a person can tell whether the reason holds.
export function skippedTargets(
  old: Policy | undefined,
  spec: Spec,
  now: Policy,
  model: CapabilityModel,
) {
  const permissions = new Map(Object.entries(spec.permissions))
  const types = new Map(Object.entries(spec.types).map(([name, type]) => [name, type.fields]))
  const needs = new Map(model.calls.map(call => [call.wire, call.permission]))
  return Object.entries(now.calls).flatMap(([call, { whyNoTarget = {} }]) =>
    Object.entries(whyNoTarget)
      .filter(([arg, reason]) => old?.calls[call]?.whyNoTarget?.[arg] !== reason)
      .map(([arg, reason]) => {
        const needed = needs.get(call)
        const held = heldTarget(permissions, types, needed, spec.calls[call].args[arg])
        const skipped = held?.permission
        const without = skipped === needed ? '' : `, and its call doesn't need ${skipped}`
        return `${call}'s arg ${arg} skips ${skipped}'s target${without}: ${reason}`
      }),
  )
}

// One limit that's there before and after, as the revision summary says what became of it: a
// value or a time that's higher or lower, or a range that's wider or narrower. A limit whose kind
// changed, or whose unit alone did, has a line of its own elsewhere, so it has none here.
function limitChange(
  label: string,
  was: SurfaceLimit | CoreLimit,
  is: SurfaceLimit | CoreLimit,
): string | undefined {
  let way: string | undefined
  if ('value' in was && 'value' in is && was.value !== is.value) {
    way = is.value > was.value ? 'increased' : 'decreased'
  } else if ('seconds' in was && 'seconds' in is && was.seconds !== is.seconds) {
    way = is.seconds > was.seconds ? 'increased' : 'decreased'
  } else if ('range' in was && 'range' in is && canonical(was.range) !== canonical(is.range)) {
    way = is.range[0] <= was.range[0] && is.range[1] >= was.range[1] ? 'expanded' : 'narrowed'
  }
  return way === undefined
    ? undefined
    : `${label} ${way} from ${limitText(was)} to ${limitText(is)}`
}

// What the core's change did, for the revision summary: each limit that moved.
export function coreChanges(old: CoreSurface, now: CoreSurface): string[] {
  return Object.entries(old.limits).flatMap(([name, was]) => {
    const line = name in now.limits ? limitChange(name, was, now.limits[name]) : undefined
    return line === undefined ? [] : [line]
  })
}

// What a change did to a capability that's already there, for the revision summary, where the data
// being compared says it directly: a limit that went up, down, wider or narrower, a rate that
// moved a part, a target that allows more, or an arg or a field that takes more. Limits that
// only a bucket takes from are the rate's, and ones only for review are listed under review.
// Anything else has no line, so the summary falls back to a general one.
export function changes(
  oldSurface: Surface,
  old: Policy,
  nowSurface: Surface,
  now: Policy,
): string[] {
  const lines: string[] = []
  const rated = new Set(
    [old, now].flatMap(each =>
      Object.values(each.buckets).flatMap(bucket => Object.values(bucket)),
    ),
  )
  const limitOf = (surface: Surface, policy: Policy, name: string): PolicyLimit | undefined =>
    policy.limits[name] ?? surface.limits[name]
  for (const name of new Set([...Object.keys(oldSurface.limits), ...Object.keys(old.limits)])) {
    const was = limitOf(oldSurface, old, name)
    const is = limitOf(nowSurface, now, name)
    if (
      was === undefined ||
      is === undefined ||
      rated.has(name) ||
      was.reviewOnly === true ||
      is.reviewOnly === true
    )
      continue
    const line = limitChange(name, was, is)
    if (line !== undefined) lines.push(line)
  }

  for (const name of Object.keys(old.buckets)) {
    const was = rateOf(old, name)
    const is = rateOf(now, name)
    if (was === undefined || is === undefined) continue
    for (const part of ['burst', 'perSecond', 'refillEvery'] as const) {
      const before = was[part]
      const after = is[part]
      if (before === undefined || after === undefined || before === after) continue
      const text = (number: number) => (part === 'refillEvery' ? secondsText(number) : `${number}`)
      lines.push(
        `${name}.${part} ${after > before ? 'increased' : 'decreased'} from ` +
          `${text(before)} to ${text(after)}`,
      )
    }
  }

  for (const [id, was] of Object.entries(old.permissions)) {
    const least = targetOf(was.target)
    const most = targetOf(now.permissions[id]?.target ?? null)
    if (least !== undefined && most !== undefined && most.most !== least.most) {
      lines.push(
        `${id}.target.most ${most.most > least.most ? 'increased' : 'decreased'} from ` +
          `${least.most} to ${most.most}`,
      )
    }
  }

  // A form that only names a limit that moved is the limit's line, so these are the ones whose
  // own shape changed.
  const takesMore = (before: Json, after: Json) =>
    canonical(unorderedForm(before)) !== canonical(unorderedForm(after)) &&
    widens(before, oldSurface, after, nowSurface)
  for (const [call, before] of Object.entries(oldSurface.calls)) {
    for (const [arg, was] of Object.entries(before.args)) {
      const is = nowSurface.calls[call]?.args[arg]
      if (is !== undefined && takesMore(was.form, is.form)) {
        lines.push(`${call}'s arg ${arg} takes more than it did`)
      }
    }
  }
  for (const [type, fields] of Object.entries(oldSurface.types)) {
    for (const [field, was] of Object.entries(fields)) {
      const is = nowSurface.types[type]?.[field]
      if (is !== undefined && takesMore(was, is)) {
        lines.push(`${type}'s field ${field} takes more than it did`)
      }
    }
  }
  lines.push(...uiChanges(oldSurface, nowSurface, valuesOf(oldSurface, nowSurface)))
  return lines
}

const answers = (surface: Surface): Json[] => Object.values(surface.calls).map(call => call.answer)

const argForms = (surface: Surface): Json[] =>
  Object.values(surface.calls).flatMap(call => Object.values(call.args).map(arg => arg.form))

// Each thing ui has now that the contract a release shipped hasn't, or that allows more than it
// did, which can't come in while uiCanGrow is false. What a change takes away is entryNarrowing's.
export function uiGrowth(
  old: Pick<LockEntry, 'surface' | 'policy'>,
  now: Pick<LockEntry, 'surface' | 'policy'>,
): string[] {
  const itemsOf = (entry: typeof old) =>
    capabilityItems(entry.surface, Object.keys(entry.policy.limits))
  const had = new Set(itemsOf(old).map(itemKey))
  return [
    ...itemsOf(now)
      .filter(item => !had.has(itemKey(item)))
      .map(item => `${itemText(item)} is new`),
    ...changes(old.surface, old.policy, now.surface, now.policy).filter(
      line => !/ (decreased|narrowed) from /.test(line),
    ),
    ...uiWider(old.surface, now.surface),
  ].map(
    line =>
      `${line}, but ui can't grow once it's shipped until a build can tell which Bifrosts have ` +
      "what's new",
  )
}

// The types and the enums the forms use, through the fields of each type, lists, nullables, maps
// and oneOfs, as the surface has them.
function reached(surface: Surface, forms: Json[]): { types: Set<string>; enums: Set<string> } {
  const types = new Set<string>()
  const enums = new Set<string>()
  const type = (name: Json) => {
    if (typeof name !== 'string' || types.has(name)) return
    types.add(name)
    Object.values(surface.types[name] ?? {}).forEach(visit)
  }
  const visit = (form: Json): void => {
    if (!isObjectJson(form)) return
    if (typeof form.enum === 'string') enums.add(form.enum)
    if (Object.hasOwn(form, 'type')) type(form.type)
    if (Array.isArray(form.oneOf)) form.oneOf.forEach(type)
    if (Object.hasOwn(form, 'list')) visit(form.list)
    if (Object.hasOwn(form, 'nullable')) visit(form.nullable)
    if (isObjectJson(form.map)) visit(form.map.value)
  }
  forms.forEach(visit)
  return { types, enums }
}

function argNarrowing(
  what: string,
  before: ArgSurface,
  after: ArgSurface,
  old: Surface,
  now: Surface,
): string[] {
  const lines: string[] = []
  if (after.required && !before.required) {
    lines.push(`${what} is needed now, where it could be left out`)
  }
  // An arg that's needed now has lost its default too, which the line above already says.
  if (
    Object.hasOwn(before, 'default') &&
    !after.required &&
    canonical(resolveDefault(before, old)) !== canonical(resolveDefault(after, now))
  ) {
    lines.push(`${what} has another default`)
  }
  // The router only checks a call's target where the arg says it has one, so taking it away, or
  // checking it against what the user chose for something else, would let every module past what
  // the user allowed. No reason in the spec makes that all right for an arg that had one.
  if (before.target === undefined && after.target !== undefined) {
    lines.push(`${what} has to be one of ${after.target}'s chosen targets now`)
  } else if (after.target === undefined && before.target !== undefined) {
    lines.push(`${what} lost its target, ${before.target}, which can't be taken away`)
  } else if (before.target !== after.target) {
    lines.push(`${what}'s target moved from ${before.target} to ${after.target}`)
  }
  if (!widens(before.form, old, after.form, now)) lines.push(`${what} takes less than it did`)
  return lines
}

const resolveDefault = (arg: ArgSurface, surface: Surface): Json => {
  const given = arg.default ?? null
  if (typeof given === 'string' && isObjectJson(arg.form) && Object.hasOwn(arg.form, 'int')) {
    return valueIn(given, surface) ?? given
  }
  return given
}

const isObjectJson = (value: Json): value is { [key: string]: Json } =>
  value !== null && typeof value === 'object' && !Array.isArray(value)

// A literal number, or the number of the value limit it names in surface, or undefined when it
// names a limit of another kind, which can't be compared with a number.
function valueIn(value: Json, surface: Surface): number | undefined {
  if (typeof value === 'number') return value
  const limit = typeof value === 'string' ? surface.limits[value] : undefined
  return limit !== undefined && 'value' in limit ? limit.value : undefined
}

// A literal range, or the ends of the range limit it names in surface, or undefined when it names
// a limit of another kind.
function rangeIn(value: Json, surface: Surface): [number, number] | undefined {
  if (Array.isArray(value)) return isLimitValue(value) ? (value as [number, number]) : undefined
  const limit = typeof value === 'string' ? surface.limits[value] : undefined
  return limit !== undefined && 'range' in limit ? limit.range : undefined
}

// A pattern with each count that names a limit spelt as that limit's range.
function resolvePattern(pattern: string, surface: Surface): string {
  return pattern.replace(/\{([a-z][A-Za-z0-9]*)\}/g, (whole, limit: string) => {
    const range = rangeIn(limit, surface)
    return range === undefined ? whole : `{${range[0]},${range[1]}}`
  })
}

// True when the two forms are the same, apart from the order of a list nothing reads in order,
// down to the kind and value of each limit they name.
function sameShape(before: Json, old: Surface, after: Json, now: Surface): boolean {
  const was = unorderedForm(before)
  const is = unorderedForm(after)
  return (
    canonical(was) === canonical(is) &&
    canonical(limitValues(was, old)) === canonical(limitValues(is, now))
  )
}

// True when the new form takes everything the old one did, reading limits from each surface.
function widens(before: Json, old: Surface, after: Json, now: Surface): boolean {
  if (sameShape(before, old, after, now)) return true
  // Any JSON takes everything, and any string takes every string a narrower form did.
  if (after === 'json') return true
  const textual = ['format', 'enum', 'text', 'clean', 'kept']
  if (
    after === 'string' &&
    (before === 'string' ||
      (isObjectJson(before) && textual.some(key => Object.hasOwn(before, key))))
  ) {
    return true
  }
  if (!isObjectJson(before) || !isObjectJson(after)) return false
  if (Object.hasOwn(after, 'nullable') && !Object.hasOwn(before, 'nullable')) {
    return widens(before, old, after.nullable, now)
  }
  if (Object.hasOwn(before, 'nullable') && Object.hasOwn(after, 'nullable')) {
    return widens(before.nullable, old, after.nullable, now)
  }
  if (Object.hasOwn(before, 'int') && Object.hasOwn(after, 'int')) {
    const was = rangeIn(before.int, old)
    const is = rangeIn(after.int, now)
    return was !== undefined && is !== undefined && is[0] <= was[0] && is[1] >= was[1]
  }
  if (Object.hasOwn(before, 'text') && Object.hasOwn(after, 'text')) {
    const was = valueIn(before.text, old)
    const is = valueIn(after.text, now)
    const lines = String(before.lines)
    return (
      was !== undefined &&
      is !== undefined &&
      is >= was &&
      (after.min as number) <= (before.min as number) &&
      [...lines].every(char => String(after.lines).includes(char))
    )
  }
  if (Object.hasOwn(before, 'clean') && Object.hasOwn(after, 'clean')) {
    const was = valueIn(before.clean, old)
    const is = valueIn(after.clean, now)
    return (
      was !== undefined &&
      is !== undefined &&
      is >= was &&
      before.lines === after.lines &&
      (before.notBlank === true || after.notBlank !== true)
    )
  }
  if (Object.hasOwn(before, 'list') && Object.hasOwn(after, 'list')) {
    const was = before.most === null ? null : valueIn(before.most, old)
    const is = after.most === null ? null : valueIn(after.most, now)
    const most = is === null || (was !== null && was !== undefined && is !== undefined && is >= was)
    const unique = after.unique === null || after.unique === before.unique
    return most && unique && widens(before.list, old, after.list, now)
  }
  return false
}

// The limits a form names, each by its kind and value, so two forms that name the same limit
// still differ when its kind or value does. The unit is left out, as no form measures by it.
function limitValues(form: Json, surface: Surface): Json {
  if (typeof form === 'string') {
    const limit = surface.limits[form]
    if (limit === undefined) return null
    const shape = { ...limit } as { [key: string]: Json }
    delete shape.unit
    return shape
  }
  if (Array.isArray(form)) return form.map(item => limitValues(item, surface))
  if (isObjectJson(form)) {
    return Object.fromEntries(
      Object.entries(form).map(([key, item]) => [key, limitValues(item, surface)]),
    )
  }
  return null
}
