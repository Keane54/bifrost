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
// How a change to it is compared is in compare.ts.
//
// Nobody types a revision or a since: plan.ts works the next lock out from the lock at a base
// commit and the specs, and this file holds what that lock is.
import { createHash } from 'node:crypto'

import { pathText, SpecError } from './check.ts'
import type { ArgModel, Form } from './model.ts'
import { capabilityModel, isOptional, limitsIn } from './model.ts'
import type { Core, Json, Limit, ManifestMark, Spec } from './spec.ts'
import type { UISurface } from './ui.ts'
import { isBlock, isSignal, uiItems, uiLimits, uiSurface, unorderedUI } from './ui.ts'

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
export type CoreLimit = ({ value: number } | { range: [number, number] } | { seconds: number }) & {
  manifest?: ManifestMark
}

// What a change to core.json is compared on: the core's own refusal codes, the host's codes, each
// limit, with whether it's a cap a manifest is held to, and each bucket by the limits it takes
// from.
export interface CoreSurface {
  refusals: string[]
  hostRefusals: string[]
  limits: Record<string, CoreLimit>
  buckets: Record<string, Record<string, string>>
}

export interface ArgSurface {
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

// A spec's own limit as policy keeps it: as the surface keeps a limit, whether it's only for
// review, whether the host hands it to a module, which sizes what it sends by it, and whether it's
// a cap a manifest is held to, so a change of any of them shows, and a change of value is read the
// way the limit means it.
export type PolicyLimit = SurfaceLimit & {
  reviewOnly?: true
  client?: true
  manifest?: ManifestMark
}

function policyLimit(limit: Limit): PolicyLimit {
  return {
    ...surfaceLimit(limit),
    ...(limit.reviewOnly === true ? { reviewOnly: true } : {}),
    ...(limit.client === true ? { client: true } : {}),
    ...(limit.manifest === undefined ? {} : { manifest: limit.manifest }),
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
// its buckets by the limits it takes from, with the enums a manifest's keys take.
export interface Policy {
  permissions: Record<string, { tier: string; target: Json }>
  calls: Record<string, CallPolicy>
  limits: Record<string, PolicyLimit>
  buckets: Record<string, Record<string, string>>
  // The enums a manifest's keys take, left out while there are none, so taking the mark away and
  // adding a value together is still listed for review.
  manifestEnums?: string[]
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
    ...(spec.manifestEnums.length === 0 ? {} : { manifestEnums: [...spec.manifestEnums] }),
  }
}

// JSON with every object's keys sorted, so the same parts always give the same text.
export function canonical(value: Json): string {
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
export function unorderedForm(form: Json): Json {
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

const coreLimit = (limit: Limit): CoreLimit => ({
  ...('range' in limit
    ? { range: [...limit.range] as [number, number] }
    : 'value' in limit
      ? { value: limit.value }
      : { seconds: limit.seconds }),
  ...(limit.manifest === undefined ? {} : { manifest: limit.manifest }),
})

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

// What a block holds, for each block that came to hold something it hadn't: a prop called children,
// which is what an author gives it. came says which those are. A block that always held something,
// or nothing, has no item for it, as its children came with it.
export const childrenItems = (surface: Surface, came: (block: string) => boolean): Item[] =>
  Object.entries(surface.blocks ?? {})
    .filter(([name, { children }]) => children !== 'none' && came(name))
    .map(([owner]) => ({ member: 'props', owner, name: 'children' }))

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

export const isLimitValue = (value: Json): boolean =>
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

// A limit's manifest mark, or none.
const isManifestMark = (mark: Json | undefined): boolean =>
  mark === undefined || mark === true || mark === 'length'

// One of {"value": n}, {"range": [a, b]} or {"seconds": n}, with its manifest mark when it has one
// and nothing else in it.
const isCoreLimit = (value: Json): boolean => {
  if (!isObjectJson(value)) return false
  const { manifest, ...limit } = value
  if (!isManifestMark(manifest)) return false
  if (Object.keys(limit).length !== 1) return false
  const [kind, number] = Object.entries(limit)[0]
  return kind === 'range'
    ? Array.isArray(number) && isLimitValue(number)
    : (kind === 'value' || kind === 'seconds') && typeof number === 'number'
}

// A target as policy holds it, with at least its kind and how many it allows, or null.
const isTarget = (value: Json): boolean =>
  value === null ||
  (isObjectJson(value) && typeof value.kind === 'string' && Number.isSafeInteger(value.most))

const policyMembers: Members<Required<Policy>> = {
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
    `an object of limits, ${limitKinds}, reviewOnly, client and manifest`,
  ],
  buckets: [
    value => recordOf(value, bucket => recordOf(bucket, item => typeof item === 'string')),
    'an object of buckets, each naming the limits it takes from',
  ],
  manifestEnums: [orLeftOut(isStrings), "a list of a manifest's enums, or left out"],
}

// A limit as surfaceLimit keeps it, or policyLimit when it can say reviewOnly, client and manifest,
// with nothing else in it.
function isLimit(value: Json, canReview: boolean): boolean {
  if (!isObjectJson(value)) return false
  const { unit, reviewOnly, client, manifest, time } = value
  if ([reviewOnly, client].some(mark => mark !== undefined && mark !== true)) return false
  if (!isManifestMark(manifest)) return false
  const review = canReview ? ['reviewOnly', 'client', 'manifest'] : []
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
      const { surface, policy, introduced } = entry as unknown as LockEntry
      return [
        ...capabilityItems(surface, Object.keys(policy.limits)),
        ...childrenItems(surface, name => introduced.props?.[name]?.children !== undefined),
      ]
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

export const itemKey = (item: Item) => JSON.stringify([item.member, item.owner ?? null, item.name])

// The items a member of a history names.
function itemsIn(member: string, given: { [key: string]: Json }): Item[] {
  if (!ownedMembers.has(member)) return Object.keys(given).map(name => ({ member, name }))
  return Object.entries(given).flatMap(([owner, names]) =>
    Object.keys(names as { [key: string]: Json }).map(name => ({ member, owner, name })),
  )
}

export const isObjectJson = (value: Json): value is { [key: string]: Json } =>
  value !== null && typeof value === 'object' && !Array.isArray(value)
