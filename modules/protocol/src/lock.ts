// The wire lock, which keeps the promise that a spec edit can't break a module that's already
// installed. wire.lock.json holds, for core.json and for each capability, its revision, a SHA-256
// of everything about it a module could notice, the surface and policy a change is compared on,
// and the revision that brought each item a module can notice: each call and each of its args,
// refusal code, enum value, type field, limit and permission, and the core's codes, limits and
// buckets. A capability's surface is its calls with their permissions, args and answers, its types'
// fields, its enums, formats, refusal codes and permissions, and the value of every limit its
// args, answers and types name, and its policy is the rest of what a module or its user could
// notice: each permission's tier and target, each call's bucket, secret filter and fit, and each
// of its own limits and buckets. The core's surface is its own refusal codes, the host's codes,
// its limits and its buckets, which hold the cap every module's calls run under. Wording isn't in
// any of it: docs, titles, refusal messages, examples and the sample settings only sample mode
// reads can change without a new revision, though the generated files still have to match.
//
// A change that narrows what a module can rely on is refused whatever else changes: a call, arg,
// answer field, type, format, enum value, permission or refusal code that goes, an arg that's
// needed now, an arg or a field of a type only args take that takes less than it did, a changed
// pattern or default, an answer or a field of any other type of another shape, down to the value
// of a limit it names, a new value in an enum an answer can give, a permission's target that
// allows fewer than it did, which saved grants could already hold, or a rate that lets a call be
// made less often, by a bucket that allows fewer calls or a call moved to such a bucket. In the
// core, a code of its own or the host's that goes, and a limit or a bucket that goes or allows
// less, are refused the same way. A change to a policy that was already there, such as a tier,
// the secret filter, a fit or a cap no arg or bucket names, takes the next revision and is listed
// for a person to review.
//
// Nobody types a revision or a since: plan.ts works the next lock out from the lock at a base
// commit and the specs, and this file holds what that lock is and how a change is compared.
import { createHash } from 'node:crypto'

import { pathText, SpecError } from './check.ts'
import { capabilityModel, isOptional, limitsIn, typesIn } from './model.ts'
import type { ArgModel, CapabilityModel, Form } from './model.ts'
import type { Core, Json, Limit, Spec } from './spec.ts'

export const generatedBy = 'node modules/protocol/generate.ts'

// The form of wire.lock.json this generator writes and reads. It goes up when the lock holds
// something an older generator would misread, so a base in another form fails plainly. Form 2
// took the revisions and the history of each item out of the specs and into the lock, with each
// capability's policy beside its surface. A change to what the fingerprint covers needs a new form
// too, as an old lock's fingerprints would make every capability look changed.
export const lockVersion = 2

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

export interface Surface {
  calls: Record<string, CallSurface>
  types: Record<string, Record<string, Json>>
  enums: Record<string, string[]>
  formats: Record<string, string>
  refusals: string[]
  permissions: string[]
  // Each limit an arg, an answer, a type's field, a default or a format's count names: a number,
  // or a range's ends.
  limits: Record<string, number | [number, number]>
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

const limitJson = (limit: Limit): number | [number, number] =>
  'range' in limit ? [...limit.range] : 'value' in limit ? limit.value : limit.seconds

// A spec's own limit as policy keeps it: its kind with its number or range, its unit, whether a
// time is allowed or a wait, and whether it's only for review, so a change of any of them shows,
// and a change of value is read the way the limit means it.
export type PolicyLimit =
  | { value: number; unit?: 'bytes'; reviewOnly?: true }
  | { range: [number, number]; unit?: 'bytes'; reviewOnly?: true }
  | { seconds: number; time: 'allowed' | 'wait'; reviewOnly?: true }

function policyLimit(limit: Limit): PolicyLimit {
  const reviewOnly = limit.reviewOnly === true ? { reviewOnly: true as const } : {}
  if ('seconds' in limit) return { seconds: limit.seconds, time: limit.time, ...reviewOnly }
  const unit = limit.unit === undefined ? {} : { unit: limit.unit }
  if ('range' in limit) return { range: [...limit.range], ...unit, ...reviewOnly }
  return { value: limit.value, ...unit, ...reviewOnly }
}

// The surface a change is compared on.
export function surface(spec: Spec, core: Core = emptyCore): Surface {
  const model = capabilityModel(spec, core)
  const limits: Record<string, number | [number, number]> = {}
  const name = (limit: string) => {
    const found = model.limits.get(limit)
    if (found !== undefined) limits[limit] = limitJson(found)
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
  return {
    calls,
    types: Object.fromEntries(model.types.map(type => [
      type.name,
      Object.fromEntries(type.fields.map(field => [field.name, formJson(field.form)])),
    ])),
    enums: { ...spec.enums },
    formats: { ...spec.formats },
    refusals: model.refusals,
    permissions: Object.keys(spec.permissions),
    limits,
  }
}

// What a capability decides about its calls beyond what they take and give: each permission's
// tier and its target, or null, each call's bucket, secret filter and fit, each of the spec's own
// limits, and each of its buckets by the limits it takes from.
export interface Policy {
  permissions: Record<string, { tier: string; target: Json }>
  calls: Record<string, { bucket: string | null; filterAnswer: boolean; fit: string | null }>
  limits: Record<string, PolicyLimit>
  buckets: Record<string, Record<string, string>>
}

export function policy(spec: Spec, core: Core = emptyCore): Policy {
  return {
    permissions: entries(spec.permissions, permission =>
      ({ tier: permission.tier, target: (permission.target ?? null) as unknown as Json })),
    calls: Object.fromEntries(capabilityModel(spec, core).calls.map(call => [call.wire, {
      bucket: call.bucket ?? null,
      filterAnswer: call.filterAnswer,
      fit: call.fit ?? null,
    }])),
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
// settings aren't in either, so rewording one never takes a revision.
export function fingerprint(spec: Spec, core: Core = emptyCore): string {
  const parts = { surface: surface(spec, core), policy: policy(spec, core) }
  return createHash('sha256').update(canonical(parts as unknown as Json)).digest('hex')
}

const coreLimit = (limit: Limit): CoreLimit =>
  'range' in limit ? { range: [...limit.range] } :
    'value' in limit ? { value: limit.value } : { seconds: limit.seconds }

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
// specs and of the refusal codes, which the specs' own entries and the docs cover, the caps rows,
// and each refusal's message, table text, day and Swift name stay out.
export function coreFingerprint(core: Core): string {
  const parts = { surface: coreSurface(core) }
  return createHash('sha256').update(canonical(parts as unknown as Json)).digest('hex')
}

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
// enum and a field under its type.
const ownedMembers = new Set(['args', 'enums', 'fields'])

export const emptyIntroduced = (): Introduced =>
  ({ calls: {}, args: {}, refusals: {}, enums: {}, fields: {}, limits: {}, permissions: {} })

export const emptyCoreIntroduced = (): CoreIntroduced =>
  ({ refusals: {}, hostRefusals: {}, limits: {}, buckets: {} })

// Every item of a capability in the order its surface has them, with limits naming each of the
// spec's own limits, as the surface only holds the ones an arg, an answer or a type names.
export function capabilityItems(surface: Surface, limits: string[]): Item[] {
  const calls = Object.entries(surface.calls)
  return [
    ...calls.map(([call]) => ({ member: 'calls', name: call })),
    ...calls.flatMap(([call, { args }]) =>
      Object.keys(args).map(arg => ({ member: 'args', owner: call, name: arg }))),
    ...surface.refusals.map(code => ({ member: 'refusals', name: code })),
    ...Object.entries(surface.enums).flatMap(([name, values]) =>
      values.map(value => ({ member: 'enums', owner: name, name: value }))),
    ...Object.entries(surface.types).flatMap(([type, fields]) =>
      Object.keys(fields).map(field => ({ member: 'fields', owner: type, name: field }))),
    ...limits.map(limit => ({ member: 'limits', name: limit })),
    ...surface.permissions.map(id => ({ member: 'permissions', name: id })),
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

// The history of the items, each with the revision base gives it, or revision when base has none,
// which makes the item new at that revision. The members and owners come in the items' order, so
// the same items always write the same text.
export function historyOf<T extends History>(empty: T, items: Item[], base: T | undefined,
  revision: number): T {
  const history = empty as unknown as HistoryJson
  for (const item of items) {
    const at = (base === undefined ? undefined : revisionOf(base, item)) ?? revision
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
    default:
      return `the permission ${item.name}`
  }
}

const recordOf = (value: Json | undefined, each: (item: Json) => boolean): boolean =>
  value !== undefined && isObjectJson(value) && Object.values(value).every(each)

const isStrings = (value: Json | undefined): boolean =>
  Array.isArray(value) && value.every(item => typeof item === 'string')

const isLimitValue = (value: Json): boolean => typeof value === 'number' ||
  (Array.isArray(value) && value.length === 2 && value.every(end => typeof end === 'number'))

// A call's permission or null, its args, each with a form and whether it's needed, and its answer.
function isCallSurface(value: Json): boolean {
  if (!isObjectJson(value)) return false
  const { permission, args } = value
  return (permission === null || typeof permission === 'string') &&
    Object.hasOwn(value, 'answer') &&
    recordOf(args, arg => isObjectJson(arg) && Object.hasOwn(arg, 'form') &&
      typeof arg.required === 'boolean')
}

// What each member of a lock entry's surface has to hold for the comparison to read it, so a
// hand-edited lock is an error naming the member rather than a crash halfway through.
type Member = [(value: Json | undefined) => boolean, string]
type Members<T> = Record<keyof T, Member>

const surfaceMembers: Members<Surface> = {
  calls: [value => recordOf(value, isCallSurface),
    'an object of calls, each with its permission, args and answer'],
  types: [value => recordOf(value, isObjectJson), 'an object of types, each an object of fields'],
  enums: [value => recordOf(value, isStrings), 'an object of enums, each a list of strings'],
  formats: [value => recordOf(value, item => typeof item === 'string'), 'an object of patterns'],
  refusals: [isStrings, 'a list of codes'],
  permissions: [isStrings, 'a list of permission ids'],
  limits: [value => recordOf(value, isLimitValue),
    'an object of limits, each a number or a range\'s ends'],
}

// One of {"value": n}, {"range": [a, b]} or {"seconds": n}, with nothing else in it.
const isCoreLimit = (value: Json): boolean => {
  if (!isObjectJson(value) || Object.keys(value).length !== 1) return false
  const [kind, number] = Object.entries(value)[0]
  return kind === 'range' ? Array.isArray(number) && isLimitValue(number)
    : (kind === 'value' || kind === 'seconds') && typeof number === 'number'
}

// A target as policy holds it, with at least its kind and how many it allows, or null.
const isTarget = (value: Json): boolean => value === null ||
  (isObjectJson(value) && typeof value.kind === 'string' && Number.isSafeInteger(value.most))

const policyMembers: Members<Policy> = {
  permissions: [value => recordOf(value, item => isObjectJson(item) &&
    typeof item.tier === 'string' && Object.hasOwn(item, 'target') && isTarget(item.target)),
  'an object of permissions, each with its tier and its target or null'],
  calls: [value => recordOf(value, item => isObjectJson(item) &&
    (item.bucket === null || typeof item.bucket === 'string') &&
    typeof item.filterAnswer === 'boolean' && (item.fit === null || typeof item.fit === 'string')),
  'an object of calls, each with its bucket, secret filter and fit'],
  limits: [value => recordOf(value, isPolicyLimit), 'an object of limits, each {"value": n}, ' +
    '{"range": [a, b]} or {"seconds": n, "time": "allowed" or "wait"}, with its unit and ' +
    'reviewOnly'],
  buckets: [value => recordOf(value, bucket => recordOf(bucket, item => typeof item === 'string')),
    'an object of buckets, each naming the limits it takes from'],
}

// A limit as policyLimit keeps it, with nothing else in it.
function isPolicyLimit(value: Json): boolean {
  if (!isObjectJson(value)) return false
  const { unit, reviewOnly, time } = value
  if (reviewOnly !== undefined && reviewOnly !== true) return false
  if (Object.hasOwn(value, 'seconds')) {
    return typeof value.seconds === 'number' && (time === 'allowed' || time === 'wait') &&
      Object.keys(value).every(key => ['seconds', 'time', 'reviewOnly'].includes(key))
  }
  const kind = Object.hasOwn(value, 'range') ? 'range' : 'value'
  const number = value[kind]
  return (kind === 'range' ? Array.isArray(number) && isLimitValue(number)
    : typeof number === 'number') && (unit === undefined || unit === 'bytes') &&
    Object.keys(value).every(key => [kind, 'unit', 'reviewOnly'].includes(key))
}

const coreMembers: Members<CoreSurface> = {
  refusals: [isStrings, 'a list of codes'],
  hostRefusals: [isStrings, 'a list of codes'],
  limits: [value => recordOf(value, isCoreLimit),
    'an object of limits, each {"value": n}, {"range": [a, b]} or {"seconds": n}'],
  buckets: [value => recordOf(value, bucket => recordOf(bucket, item => typeof item === 'string')),
    'an object of buckets, each naming the limits it takes from'],
}

// Reads a wire.lock.json, the checkout's or a base's as file names it, or throws a SpecError
// saying what's wrong with it. A lock that's missing or broken is never read as empty, as that
// would let any change to a spec through.
export function readLock(text: string, file = 'wire.lock.json'): Lock {
  const fail = (path: (string | number)[], message: string): never => {
    throw new SpecError([{ file, path: pathText(path), message }])
  }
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
  if (lock.lockVersion !== lockVersion) {
    fail(['lockVersion'], `needs to be ${lockVersion}, the only form of the lock this generator ` +
      'reads')
  }
  // An entry's revision and fingerprint, each of its parts with each member as the part's members
  // say, such as its surface, and the history of its items under the names in history, which has
  // to give each item the entry has a revision from 1 to the entry's, and nothing else. items
  // gives those items from the entry.
  const entry = <T>(path: string[], raw: unknown, parts: [string, Record<string, Member>][],
    history: string[], items: (entry: T) => Item[]) => {
    const fields = raw as Partial<LockEntry>
    if (!isObjectJson(raw as Json)) fail(path, 'needs to be an object')
    if (!Number.isSafeInteger(fields.revision) || (fields.revision ?? 0) < 1) {
      fail([...path, 'revision'], 'needs to be a whole number from 1')
    }
    if (typeof fields.sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(fields.sha256)) {
      fail([...path, 'sha256'], 'needs to be a SHA-256 in lower-case hex')
    }
    for (const [name, members] of parts) {
      const part = (raw as { [key: string]: Json })[name]
      if (!isObjectJson(part)) fail([...path, name], 'needs to be an object')
      for (const [member, [fits, what]] of Object.entries<Member>(members)) {
        if (!fits((part as { [key: string]: Json })[member])) {
          fail([...path, name, member], `needs to be ${what}`)
        }
      }
    }

    const revision = fields.revision as number
    const at = [...path, 'introduced']
    const given = fields.introduced as unknown as Json
    if (!isObjectJson(given)) return fail(at, 'needs to be an object')
    const isRevision = (value: Json) =>
      Number.isSafeInteger(value) && (value as number) >= 1 && (value as number) <= revision
    for (const member of history) {
      const owned = ownedMembers.has(member)
      const fits = owned ? recordOf(given[member], owner => recordOf(owner, isRevision))
        : recordOf(given[member], isRevision)
      if (!fits) {
        fail([...at, member], `needs to be an object of revisions from 1 to ${revision}` +
          (owned ? ', under the name of each item\'s owner' : ''))
      }
    }
    for (const extra of Object.keys(given).filter(key => !history.includes(key))) {
      fail([...at, extra], 'isn\'t a member the history has')
    }
    const expected = items(raw as T)
    for (const item of expected) {
      if (revisionOf(given as unknown as History, item) === undefined) {
        fail([...at, item.member], `has no revision for ${itemText(item)}, which the entry has`)
      }
    }
    const keys = new Set(expected.map(itemKey))
    for (const member of history) {
      const extra = itemsIn(member, given[member] as { [key: string]: Json })
        .find(item => !keys.has(itemKey(item)))
      if (extra !== undefined) {
        fail([...at, member], `has a revision for ${itemText(extra)}, which the entry doesn't ` +
          'have')
      }
    }
    return undefined
  }
  entry(['core'], lock.core, [['surface', coreMembers]], Object.keys(emptyCoreIntroduced()),
    (core: CoreEntry) => coreItems(core.surface))
  for (const [name, raw] of Object.entries(lock.capabilities)) {
    entry(['capabilities', name], raw, [['surface', surfaceMembers], ['policy', policyMembers]],
      Object.keys(emptyIntroduced()),
      (capability: LockEntry) => capabilityItems(capability.surface,
        Object.keys(capability.policy.limits)))
  }
  return {
    generatedBy: lock.generatedBy,
    lockVersion: lock.lockVersion,
    core: lock.core,
    capabilities: lock.capabilities,
  }
}

const itemKey = (item: Item) => JSON.stringify([item.member, item.owner ?? null, item.name])

// The items a member of a history names.
function itemsIn(member: string, given: { [key: string]: Json }): Item[] {
  if (!ownedMembers.has(member)) return Object.keys(given).map(name => ({ member, name }))
  return Object.entries(given).flatMap(([owner, names]) =>
    Object.keys(names as { [key: string]: Json }).map(name => ({ member, owner, name })))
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

// What the new surface takes away from the old.
export function narrowing(old: Surface, now: Surface, model: CapabilityModel): string[] {
  const lines: string[] = []
  const gone = <T>(from: Record<string, T> | string[], to: Record<string, T> | string[]) =>
    (Array.isArray(from) ? from : Object.keys(from)).filter(key =>
      !(Array.isArray(to) ? to.includes(key) : Object.hasOwn(to, key)))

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
    else for (const value of values.filter(each => !kept.includes(each))) {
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
  // gains none. One only args take can take more, as every old call still sends a value it knows.
  for (const name of answerEnums(old)) {
    const known = old.enums[name] ?? []
    for (const value of (now.enums[name] ?? []).filter(each => !known.includes(each))) {
      lines.push(`the enum ${name} gained the value ${value}, which an answer can give, so an ` +
        'installed module could meet a value it doesn\'t know')
    }
  }

  // A type an arg takes can't gain a field either, as a module that sends one without it would
  // be refused. A type only args take can take more than it did in a field, but never less,
  // while any other type keeps each field's shape and the value of each limit it names, as a
  // module reads it.
  const argTypes = new Set(model.calls.flatMap(call =>
    call.args.flatMap(arg => reachable(typesIn(arg.form), model))))
  const answerTypes = new Set(model.calls.flatMap(call =>
    reachable(typesIn(call.answer), model)))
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
      lines.push(`${call} needs ${after.permission ?? 'no permission'} now, not ` +
        `${before.permission ?? 'none'}`)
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
  return lines
}

// What the new policy does to grants already saved: a permission's target that allows fewer than
// it did, as saved grants can hold more, and any other change to what a target is, how it's
// chosen or what it refuses with, or a permission that gains or loses one, as each changes what a
// saved grant means. Only a higher limit leaves them as they were. Each needs a migration for
// saved grants, which is a change of its own.
export function targetNarrowing(old: Policy, now: Policy): string[] {
  const lines: string[] = []
  const migration = 'needs a migration for saved grants, which is a change of its own'
  for (const [id, was] of Object.entries(old.permissions)) {
    const is = now.permissions[id]
    if (is === undefined) continue
    if (was.target === null || is.target === null) {
      if (was.target !== is.target) {
        lines.push(`the permission ${id} has ${is.target === null ? 'no target' : 'a target'} ` +
          `now, which changes what saved grants hold, so it ${migration}`)
      }
      continue
    }
    const before = was.target as { [key: string]: Json }
    const after = is.target as { [key: string]: Json }
    const keys = [...new Set([...Object.keys(before), ...Object.keys(after)])].filter(key =>
      key !== 'most' && canonical(before[key] ?? null) !== canonical(after[key] ?? null))
    if (keys.length > 0) {
      lines.push(`the permission ${id}'s target has another ${keys.join(' and ')} now, which ` +
        `changes what saved grants hold, so it ${migration}`)
    }
    const least = targetOf(was.target)
    const most = targetOf(is.target)
    if (least !== undefined && most !== undefined && most.most < least.most) {
      lines.push(`the permission ${id}'s target allows ${most.most} ${most.kind} now, not ` +
        `${least.most}, but saved grants can hold more: a lower limit ${migration}`)
    }
  }
  return lines
}

const targetOf = (target: Json): { kind: string; most: number } | undefined =>
  (isObjectJson(target) ? { kind: String(target.kind), most: Number(target.most) } : undefined)

// What the new policy takes away from how often a call can be made: a bucket that allows fewer
// calls than it did, by a smaller burst or a slower refill, a call that takes from a bucket
// allowing fewer than the one it had, or from one where it had none of its own, and calls that
// share a bucket now where they didn't, as each then gets less of it. Each bucket's limits are
// read from its own side, so one that names another limit is still compared by value, and a refill
// of another kind counts as fewer, as it can't be shown to allow as many.
export function rateNarrowing(old: Policy, now: Policy): string[] {
  const lines: string[] = []
  for (const name of Object.keys(old.buckets)) {
    const was = rateOf(old, name)
    const is = rateOf(now, name)
    if (was === undefined || is === undefined) continue
    const fewer = fewerCalls(was, is)
    if (fewer.length > 0) {
      lines.push(`the bucket ${name} allows fewer calls than it did, with ${fewer.join(' and ')}`)
    }
  }
  for (const [call, was] of Object.entries(old.calls)) {
    const is = now.calls[call]
    if (is === undefined || is.bucket === null || is.bucket === was.bucket) continue
    const before = rateOf(old, was.bucket)
    const after = rateOf(now, is.bucket)
    if (after === undefined) continue
    if (before === undefined) {
      lines.push(`${call} takes from the bucket ${is.bucket} now, where it had none of its own, ` +
        'so it can be made less often')
      continue
    }
    const fewer = fewerCalls(before, after)
    if (fewer.length > 0) {
      lines.push(`${call} takes from the bucket ${is.bucket} now, which allows fewer calls than ` +
        `${was.bucket} did, with ${fewer.join(' and ')}`)
    }
  }
  for (const name of Object.keys(now.buckets)) {
    const sharing = Object.entries(now.calls)
      .filter(([call, is]) => is.bucket === name && Object.hasOwn(old.calls, call))
      .map(([call]) => call)
    if (new Set(sharing.map(call => old.calls[call].bucket)).size > 1) {
      lines.push(`${sharing.join(' and ')} share the bucket ${name} now, where they didn't, so ` +
        'each can be made less often')
    }
  }
  return lines
}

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
    return found === undefined ? undefined
      : 'value' in found ? found.value : 'seconds' in found ? found.seconds : undefined
  }
  return {
    burst: value(bucket.burst) ?? 0,
    perSecond: value(bucket.perSecond),
    refillEvery: value(bucket.refillEvery),
  }
}

// How the new rate allows fewer calls than the old, as the parts of a line, or none.
function fewerCalls(was: Rate, is: Rate): string[] {
  const parts: string[] = []
  if (is.burst < was.burst) parts.push(`a burst of ${is.burst}, not ${was.burst}`)
  if (was.perSecond !== undefined && is.perSecond !== undefined) {
    if (is.perSecond < was.perSecond) {
      parts.push(`${is.perSecond} back a second, not ${was.perSecond}`)
    }
  } else if (was.refillEvery !== undefined && is.refillEvery !== undefined) {
    if (is.refillEvery > was.refillEvery) {
      parts.push(`one back every ${is.refillEvery} s, not every ${was.refillEvery} s`)
    }
  } else {
    parts.push('a refill of another kind')
  }
  return parts
}

// The spec's own limits that only its policy holds: none an arg, answer, type or format names,
// which are the surface's to compare, and none a bucket takes from, which are rateNarrowing's.
function policyOnlyLimits(oldSurface: Surface, old: Policy, nowSurface: Surface,
  now: Policy): string[] {
  const rates = [...Object.values(old.buckets), ...Object.values(now.buckets)]
    .flatMap(bucket => Object.values(bucket))
  const named = new Set([...Object.keys(oldSurface.limits), ...Object.keys(nowSurface.limits),
    ...rates])
  return Object.keys(old.limits).filter(name => !named.has(name))
}

// What the new policy takes away through its own limits, other than those only for review: one
// that allows less than it did, read the way it means it, so a lower value, a narrower range at
// either end, a shorter time allowed or a longer wait, and one whose kind, unit or time
// changed, or that's only for review now, as installed modules can't count on it the same way. A
// narrower range also refuses a saved manifest or setting with a value outside it, so it stops
// loading. One that allows more takes the next revision and needs nothing else.
export function limitNarrowing(oldSurface: Surface, old: Policy, nowSurface: Surface,
  now: Policy): string[] {
  const lines: string[] = []
  for (const name of policyOnlyLimits(oldSurface, old, nowSurface, now)) {
    const was = old.limits[name]
    const is = now.limits[name]
    if (is === undefined || was.reviewOnly === true) continue
    if (is.reviewOnly === true) {
      lines.push(`the limit ${name} is only for review now, so a later change could take away ` +
        'what installed modules count on')
    } else if (kindText(is) !== kindText(was)) {
      lines.push(`the limit ${name} is ${kindText(is)} now, not ${kindText(was)}, so installed ` +
        'modules can\'t count on it the same way')
    } else if ('value' in was && 'value' in is && is.value < was.value) {
      lines.push(`the limit ${name} allows ${limitText(is)} now, not ${limitText(was)}`)
    } else if ('range' in was && 'range' in is &&
      (is.range[0] > was.range[0] || is.range[1] < was.range[1])) {
      lines.push(`the limit ${name} takes ${limitText(is)} now, not ${limitText(was)}, so a ` +
        'saved manifest or setting outside it would stop loading')
    } else if ('seconds' in was && 'seconds' in is &&
      (was.time === 'allowed' ? is.seconds < was.seconds : is.seconds > was.seconds)) {
      lines.push(was.time === 'allowed'
        ? `the limit ${name} allows ${limitText(is)} now, not ${limitText(was)}`
        : `the limit ${name} makes a module wait ${limitText(is)} now, not ${limitText(was)}`)
    }
  }
  return lines
}

// A limit's kind, with its unit or whether it's a time allowed or a wait, as a refusal names it.
const kindText = (limit: PolicyLimit): string => {
  if ('seconds' in limit) return limit.time === 'allowed' ? 'a time allowed' : 'a wait'
  const unit = limit.unit === undefined ? '' : ` in ${limit.unit}`
  return 'range' in limit ? `a range${unit}` : `a value${unit}`
}

// A limit's value, with its unit.
const limitText = (limit: PolicyLimit): string => {
  if ('seconds' in limit) return `${limit.seconds} s`
  const unit = limit.unit === undefined ? '' : ` ${limit.unit}`
  return 'range' in limit ? `${limit.range[0]} to ${limit.range[1]}${unit}`
    : `${limit.value}${unit}`
}

// The changes to policy that was already there, which take the next revision like any other but
// can change what a user allowed or what a call does without changing what a module sends or
// reads, so a person reviews each: a permission's tier, a call's secret filter and fit, and a
// change to a limit only its policy holds that's only for review, or that's gone. Targets are
// targetNarrowing's and the other limits limitNarrowing's, which refuse any change that takes
// something away, and rates and buckets are rateNarrowing's, so one that only allows more needs
// no review.
export function policyChanges(oldSurface: Surface, old: Policy, nowSurface: Surface,
  now: Policy): string[] {
  const lines: string[] = []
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
      lines.push(`${call}'s answer ${is.filterAnswer ? 'goes through' : 'skips'} the secret ` +
        'filter now')
    }
    if (is.fit !== was.fit) {
      lines.push(`${call}'s answer is cut to fit by ${is.fit ?? 'nothing'} now, not ` +
        `${was.fit ?? 'nothing'}`)
    }
  }
  for (const name of policyOnlyLimits(oldSurface, old, nowSurface, now)) {
    const was = old.limits[name]
    const is = now.limits[name]
    if (is === undefined) lines.push(`the limit ${name} is gone`)
    else if (was.reviewOnly === true && canonical(is) !== canonical(was)) {
      const parts = [
        ...(limitText(is) === limitText(was) ? []
          : [`went from ${limitText(was)} to ${limitText(is)}`]),
        ...(kindText(is) === kindText(was) ? [] : [`is ${kindText(is)} now`]),
        ...(is.reviewOnly === true ? [] : ['is something installed modules count on now']),
      ]
      lines.push(`the limit ${name} ${parts.join(', and ')}`)
    }
  }
  return lines
}

// The enums an answer can give, through the fields of its types, lists, nullables, maps and
// oneOfs, as the surface has them.
function answerEnums(surface: Surface): Set<string> {
  const found = new Set<string>()
  const seen = new Set<string>()
  const type = (name: Json) => {
    if (typeof name !== 'string' || seen.has(name)) return
    seen.add(name)
    Object.values(surface.types[name] ?? {}).forEach(visit)
  }
  const visit = (form: Json): void => {
    if (!isObjectJson(form)) return
    if (typeof form.enum === 'string') found.add(form.enum)
    if (Object.hasOwn(form, 'type')) type(form.type)
    if (Array.isArray(form.oneOf)) form.oneOf.forEach(type)
    if (Object.hasOwn(form, 'list')) visit(form.list)
    if (Object.hasOwn(form, 'nullable')) visit(form.nullable)
    if (isObjectJson(form.map)) visit(form.map.value)
  }
  Object.values(surface.calls).forEach(call => visit(call.answer))
  return found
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
  if (Object.hasOwn(before, 'default') && !after.required &&
    canonical(resolveDefault(before, old)) !== canonical(resolveDefault(after, now))) {
    lines.push(`${what} has another default`)
  }
  if (after.target !== undefined && after.target !== before.target) {
    lines.push(`${what} has to be one of ${after.target}'s chosen targets now`)
  }
  if (!widens(before.form, old, after.form, now)) lines.push(`${what} takes less than it did`)
  return lines
}

const resolveDefault = (arg: ArgSurface, surface: Surface): Json => {
  const given = arg.default ?? null
  if (typeof given === 'string' && isObjectJson(arg.form) && Object.hasOwn(arg.form, 'int')) {
    return surface.limits[given] ?? given
  }
  return given
}

const isObjectJson = (value: Json): value is { [key: string]: Json } =>
  value !== null && typeof value === 'object' && !Array.isArray(value)

// A number limit or literal as a number, or a range limit or literal as its ends.
function resolved(value: Json, surface: Surface): Json {
  return typeof value === 'string' ? surface.limits[value] ?? value : value
}

// A pattern with each count that names a limit spelt as that limit's range.
function resolvePattern(pattern: string, surface: Surface): string {
  return pattern.replace(/\{([a-z][A-Za-z0-9]*)\}/g, (whole, limit: string) => {
    const range = surface.limits[limit]
    return Array.isArray(range) ? `{${range[0]},${range[1]}}` : whole
  })
}

// True when the two forms are the same, down to the value of each limit they name.
function sameShape(before: Json, old: Surface, after: Json, now: Surface): boolean {
  return canonical(before) === canonical(after) &&
    canonical(limitValues(before, old)) === canonical(limitValues(after, now))
}

// True when the new form takes everything the old one did, reading limits from each surface.
function widens(before: Json, old: Surface, after: Json, now: Surface): boolean {
  if (sameShape(before, old, after, now)) return true
  // Any JSON takes everything, and any string takes every string a narrower form did.
  if (after === 'json') return true
  const textual = ['format', 'enum', 'text', 'clean', 'kept']
  if (after === 'string' && (before === 'string' ||
    (isObjectJson(before) && textual.some(key => Object.hasOwn(before, key))))) {
    return true
  }
  if (!isObjectJson(before) || !isObjectJson(after)) return false
  if (Object.hasOwn(after, 'nullable') && !Object.hasOwn(before, 'nullable')) {
    return widens(before, old, after.nullable, now)
  }
  if (Object.hasOwn(before, 'nullable') && Object.hasOwn(after, 'nullable')) {
    return widens(before.nullable, old, after.nullable, now)
  }
  const number = (value: Json, surface: Surface) => resolved(value, surface)
  if (Object.hasOwn(before, 'int') && Object.hasOwn(after, 'int')) {
    const was = number(before.int, old)
    const is = number(after.int, now)
    return Array.isArray(was) && Array.isArray(is) &&
      (is[0] as number) <= (was[0] as number) && (is[1] as number) >= (was[1] as number)
  }
  if (Object.hasOwn(before, 'text') && Object.hasOwn(after, 'text')) {
    const was = number(before.text, old)
    const is = number(after.text, now)
    const lines = String(before.lines)
    return typeof was === 'number' && typeof is === 'number' && is >= was &&
      (after.min as number) <= (before.min as number) &&
      [...lines].every(char => String(after.lines).includes(char))
  }
  if (Object.hasOwn(before, 'clean') && Object.hasOwn(after, 'clean')) {
    const was = number(before.clean, old)
    const is = number(after.clean, now)
    return typeof was === 'number' && typeof is === 'number' && is >= was &&
      before.lines === after.lines && (before.notBlank === true || after.notBlank !== true)
  }
  if (Object.hasOwn(before, 'list') && Object.hasOwn(after, 'list')) {
    const was = before.most === null ? null : number(before.most, old)
    const is = after.most === null ? null : number(after.most, now)
    const most = is === null || (was !== null && (is as number) >= (was as number))
    const unique = after.unique === null || after.unique === before.unique
    return most && unique && widens(before.list, old, after.list, now)
  }
  return false
}

// The values of the limits a form names, so two forms that name the same limit still differ
// when the limit does.
function limitValues(form: Json, surface: Surface): Json {
  if (typeof form === 'string') return surface.limits[form] ?? null
  if (Array.isArray(form)) return form.map(item => limitValues(item, surface))
  if (isObjectJson(form)) {
    return Object.fromEntries(Object.entries(form).map(([key, item]) =>
      [key, limitValues(item, surface)]))
  }
  return null
}

// The types reachable from these, through the fields of each.
function reachable(names: string[], model: CapabilityModel): string[] {
  const seen = new Set<string>()
  const visit = (name: string) => {
    if (seen.has(name)) return
    seen.add(name)
    const type = model.types.find(each => each.name === name)
    for (const field of type?.fields ?? []) typesIn(field.form).forEach(visit)
  }
  names.forEach(visit)
  return [...seen]
}
