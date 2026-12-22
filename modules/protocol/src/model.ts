// A checked spec read into the shape the emitters and the wire lock work from: every form
// resolved to what it is, each call's permission, client signature and Swift case settled, and
// names worked out once. It assumes loadSpecs has passed the spec, so it trusts what it reads.
import type { Lock } from './lock.ts'
import type { Released } from './released.ts'
import { shippedBy } from './released.ts'
import type { Arg, Call, Core, Field, Json, Limit, Spec, Specs, ValueForm } from './spec.ts'

// What a form is, with every name it uses resolved.
export type Form =
  | { kind: 'json' | 'bool' | 'string' | 'time' | 'null' }
  | { kind: 'format'; name: string }
  | { kind: 'enum'; name: string }
  | { kind: 'type'; name: string }
  | { kind: 'int'; range: readonly [number, number] | string }
  | { kind: 'text'; limit: string; min: number; lines: string }
  | { kind: 'clean'; limit: string; lines: boolean; notBlank: boolean }
  | { kind: 'kept'; most: number; trim: boolean; lines: boolean; ellipsis: boolean }
  | { kind: 'list'; item: Form; most?: number | string; unique?: string }
  | { kind: 'nullable'; inner: Form }
  | { kind: 'oneOf'; types: string[] }
  | { kind: 'map'; keys: string[]; value: Form }

export interface ArgModel {
  name: string
  form: Form
  // A default as the spec gives it, where an int's can name a value limit.
  default?: Json
  optional: boolean
  target?: string
  whyNoTarget?: string
}

// A call's TypeScript signature: name(arg, arg, { arg, arg }).
export interface ClientSignature {
  name: string
  positional: string[]
  options?: string[]
}

export interface CallModel {
  wire: string
  client: ClientSignature
  args: ArgModel[]
  answer: Form
  permission: string | null
  bucket?: string
  filterAnswer: boolean
  fit?: string
  sample?: { shape?: Form; custom: boolean; at?: string }
  doc: string[]
}

export interface TypeModel {
  name: string
  swift: string
  fields: { name: string; form: Form }[]
  // The value of a later field that a sample file leaves out, by its name.
  sample: Record<string, Json>
  doc: string[]
}

export interface CapabilityModel {
  spec: Spec
  core: Core
  // The spec's name in Pascal case for Swift and camel case for TypeScript.
  pascal: string
  camel: string
  calls: CallModel[]
  types: TypeModel[]
  // Every limit the spec can name: core.json's and its own.
  limits: Map<string, Limit>
  // The spec's own refusals in core.json's order, then any it leaves out in the spec's order.
  refusals: string[]
}

export function capabilityModel(spec: Spec, core: Core): CapabilityModel {
  const limits = new Map<string, Limit>([
    ...Object.entries(core.limits),
    ...Object.entries(spec.limits),
  ])
  const only = Object.keys(spec.permissions)
  const calls = Object.entries(spec.calls).map(([wire, call]) => callModel(spec, wire, call, only))
  const types = Object.entries(spec.types).map(([name, type]) => ({
    name,
    swift: type.swift ?? name,
    fields: Object.entries(type.fields).map(([field, form]) => ({
      name: field,
      form: resolve(spec, form),
    })),
    sample: type.sample ?? {},
    doc: type.doc ?? [],
  }))
  const own = Object.keys(spec.refusals)
  const ordered = core.refusalOrder.filter(code => own.includes(code))
  return {
    spec,
    core,
    pascal: pascal(spec.capability),
    camel: camel(spec.capability),
    calls,
    types,
    limits,
    refusals: [...ordered, ...own.filter(code => !ordered.includes(code))],
  }
}

// Whether a capability has a service in Swift. One with no calls and no permissions, such as ui,
// has nothing for a service to answer or a user to take away, and its limits are Heimdall's own
// (ModuleLimits) rather than caps on a call (CallLimits).
export const hasService = (spec: Spec) =>
  Object.keys(spec.calls).length > 0 || Object.keys(spec.permissions).length > 0

// The most UTF-16 units of a value an open enum gives, as the samples of both sides read one, where
// any string on one line from 1 to it is a value.
export const openEnumMost = 40

// The limits a module sizes what it sends by, which the inventory hands it.
export const clientLimits = (spec: Spec): [string, Limit][] =>
  Object.entries(spec.limits).filter(([, limit]) => limit.client === true)

// A limit as the client has it: a range as its highest and a time in milliseconds.
export function clientValue(limit: Limit): number {
  if ('value' in limit) return limit.value
  return 'range' in limit ? limit.range[1] : limit.seconds * 1_000
}

export function models(specs: Specs): CapabilityModel[] {
  return specs.specs.map(spec => capabilityModel(spec, specs.core))
}

function callModel(spec: Spec, wire: string, call: Call, permissions: string[]): CallModel {
  const client = parseClient(call.client)
  if (typeof client === 'string') throw new Error(`${wire}: ${client}`)
  const sample = call.sample
  return {
    wire,
    client,
    args: Object.entries(call.args).map(([name, arg]) => argModel(spec, name, arg)),
    answer: resolve(spec, call.answer),
    permission: call.permission === undefined ? (permissions[0] ?? null) : call.permission,
    bucket: call.bucket,
    filterAnswer: call.filterAnswer !== false,
    fit: call.fit,
    sample:
      sample === undefined
        ? undefined
        : {
            shape: sample.shape === undefined ? undefined : resolve(spec, sample.shape),
            custom: sample.custom === true,
            at: sample.at,
          },
    doc: call.doc,
  }
}

function argModel(spec: Spec, name: string, arg: Arg): ArgModel {
  if (typeof arg === 'string') return { name, form: resolve(spec, arg), optional: false }
  const model: ArgModel = { name, form: resolve(spec, arg), optional: arg.optional === true }
  if (Object.hasOwn(arg, 'default')) model.default = arg.default
  if (typeof arg.target === 'string') model.target = arg.target
  if (arg.whyNoTarget !== undefined) model.whyNoTarget = [arg.whyNoTarget].flat().join(' ')
  return model
}

// The shape of the host inventory, which HostInventory.schema in Swift holds too. Never raise it,
// add keys to the inventory instead: an SDK takes a schema it doesn't know for no inventory at all,
// so every module built with today's would drop to the framework baseline for good.
export const inventorySchema = 1

export interface InventoryModel {
  schema: number
  capabilities: {
    [name: string]: {
      revision: number
      calls: { [wire: string]: string[] }
      limits: { [name: string]: number }
    }
  }
}

// What a build made from these specs implements for modules, which its code line hands every module
// as __bifrostEnvironment.inventory: each capability in core.json's order at the revision the lock
// gives it, with each call's wire name and the arg keys Bifrost takes for it, sorted as the line
// sorts them, and each limit a module sizes what it sends by, in the units the client uses. An SDK
// from before the limits skips them, so they leave the schema as it was. HostInventory.current in
// Swift, the catalogue and the harness all hold this one value, made from the same models as
// ModuleCall's names.
export function inventory(specs: Specs, lock: Lock): InventoryModel {
  const capabilities: InventoryModel['capabilities'] = {}
  for (const model of models(specs)) {
    const name = model.spec.capability
    capabilities[name] = {
      revision: lock.capabilities[name].revision,
      calls: Object.fromEntries(
        model.calls.map(call => [call.wire, call.args.map(arg => arg.name).sort()]),
      ),
      limits: Object.fromEntries(
        clientLimits(model.spec).map(([limit, value]) => [limit, clientValue(value)]),
      ),
    }
  }
  return { schema: inventorySchema, capabilities }
}

// The framework baseline, by each capability's revision: what every Bifrost a module can run on
// has, so a call or arg at or below it is always there, and anything newer is only there when the
// host's inventory lists it. A capability it leaves out has nothing in it yet.
export type Baseline = { readonly [capability: string]: number }

// The baseline until the release table records one: each capability at the lock's revision, as
// no release with the module host has shipped yet, so nothing is above it.
export function lockBaseline(lock: Lock): Baseline {
  return Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, entry]) => [name, entry.revision]),
  )
}

// The calls as the baseline had them, which the SDK assumes for a host that sends no inventory:
// each capability the baseline has, at its baseline revision, with only the calls and arg keys that
// revision already had, in the inventory's own order. Its limits are baselineLimits.
export function baselineInventory(specs: Specs, lock: Lock, baseline: Baseline): Baselines {
  const capabilities: Baselines = {}
  for (const model of models(specs)) {
    const name = model.spec.capability
    const revision = baseline[name]
    if (revision === undefined) continue
    const { introduced } = lock.capabilities[name]
    const calls: { [wire: string]: string[] } = {}
    for (const call of model.calls) {
      if (introduced.calls[call.wire] > revision) continue
      calls[call.wire] = call.args
        .map(arg => arg.name)
        .filter(arg => introduced.args[call.wire][arg] <= revision)
        .sort()
    }
    capabilities[name] = { revision, calls }
  }
  return capabilities
}

interface Baselines {
  [name: string]: { revision: number; calls: { [wire: string]: string[] } }
}

// Each limit a client can read, with its capability and its value at the baseline's revision, or
// none for one that came after the baseline. The value is the one the release with that revision
// shipped, as the spec's can be higher by now, or the spec's own until a release has it.
export function baselineLimits(
  specs: Specs,
  lock: Lock,
  baseline: Baseline,
  released: Released,
): { name: string; capability: string; value?: number }[] {
  return specs.specs.flatMap(spec => {
    const { capability } = spec
    const { limits } = lock.capabilities[capability].introduced
    const revision = baseline[capability] ?? 0
    const shipped = shippedBy(released, capability).find(each => each.revision === revision)
    return clientLimits(spec).map(([name, now]) => {
      if (shipped === undefined) {
        return limits[name] > revision
          ? { name, capability }
          : { name, capability, value: clientValue(now) }
      }
      const limit = shipped.entry.policy.limits[name]
      return limit?.client === true
        ? { name, capability, value: clientValue(limit) }
        : { name, capability }
    })
  })
}

// The wire names of a capability's calls that came after the baseline, which a client only hands
// out when the host has them.
export function aboveBaseline(model: CapabilityModel, lock: Lock, baseline: Baseline): Set<string> {
  const name = model.spec.capability
  const revision = baseline[name] ?? 0
  const { introduced } = lock.capabilities[name]
  return new Set(
    model.calls.map(call => call.wire).filter(wire => introduced.calls[wire] > revision),
  )
}

// An arg that came after its call, with the revision that brought it, and whether it's still
// above the framework baseline, so a host that has the call may not take it.
export interface LaterArg {
  name: string
  since: number
  gated: boolean
}

// Each of a capability's calls that has later args, by wire name, with those args in the order the
// client takes them. withOptions can name every one of them, whatever the baseline, so a guard a
// module wrote stays valid once the baseline has the arg, and only the gated ones, still above the
// baseline, are left out of the call's type until withOptions says the host takes them. An arg
// that came with its call is there whenever the call is, so it never counts.
export function laterArgs(
  model: CapabilityModel,
  lock: Lock,
  baseline: Baseline,
): Map<string, LaterArg[]> {
  const name = model.spec.capability
  const revision = baseline[name] ?? 0
  const { introduced } = lock.capabilities[name]
  const later = new Map<string, LaterArg[]>()
  for (const call of model.calls) {
    const since = introduced.calls[call.wire]
    const args = clientOrder(call)
      .map(arg => ({ name: arg.name, since: introduced.args[call.wire][arg.name] }))
      .filter(arg => arg.since > since)
      .map(arg => ({ ...arg, gated: arg.since > revision }))
    if (args.length > 0) later.set(call.wire, args)
  }
  return later
}

// The revision of ui the first framework's baseline had, which is on every Bifrost a module was ever
// built for, so only what came after it was ever later. A baseline without ui has its first one, as
// no Bifrost draws a module with less.
export const firstUI = (baselines: Readonly<Record<string, Baseline>>): number =>
  Math.min(...Object.values(baselines).map(each => each.ui ?? 1))

// Each block, prop, choice and icon that came after the revision of ui given, with the revision
// that brought it, by a path of its own: Card, Card.title, Badge.tone.accent and icons.check. A
// prop that came with its block is there whenever the block is, and so is a choice that came with
// its prop, so neither counts. What a block holds, when it once held nothing, is a prop of it
// called children, as it is to React. The signals aren't here, as a module hears those rather than
// drawing them.
export type LaterUI = ReadonlyMap<string, number>

export function laterUI(lock: Lock, first: number): LaterUI {
  if (!Object.hasOwn(lock.capabilities, 'ui')) return new Map()
  const { blocks = {}, props = {}, choices = {}, icons = {} } = lock.capabilities.ui.introduced
  const all: [string, number, number][] = [
    ...Object.entries(blocks).map(([name, at]) => [name, at, 1] as [string, number, number]),
    ...Object.entries(props).flatMap(([block, each]) =>
      Object.entries(each).map(
        ([prop, at]) => [`${block}.${prop}`, at, blocks[block]] as [string, number, number],
      ),
    ),
    ...Object.entries(choices).flatMap(([owner, each]) => {
      const [block, prop] = owner.split('.')
      return Object.entries(each).map(
        ([value, at]) => [`${owner}.${value}`, at, props[block][prop]] as [string, number, number],
      )
    }),
    ...Object.entries(icons).map(
      ([name, at]) => [`icons.${name}`, at, 1] as [string, number, number],
    ),
  ]
  const later = all.filter(([, at, own]) => at > Math.max(own, first))
  return new Map(later.map(([path, at]) => [path, at]))
}

// Each type's fields that came after the type did, by the type's name, with the revision that
// brought each, so a host or a sample file that has the type may not have them. They're all of them
// whatever the framework baseline is, as an author's sample file stays as old as it was. A type an
// arg takes has none, as a module has to send every field there.
export type LaterFields = ReadonlyMap<string, ReadonlyMap<string, number>>

export function laterFields(model: CapabilityModel, lock: Lock): LaterFields {
  const { introduced } = lock.capabilities[model.spec.capability]
  const sent = reachedTypes(
    model,
    model.calls.flatMap(call => call.args.map(arg => arg.form)),
  )
  const later = new Map<string, ReadonlyMap<string, number>>()
  for (const type of model.types) {
    const since = introduced.fields[type.name]
    if (since === undefined || sent.has(type.name)) continue
    const first = Math.min(...Object.values(since))
    const fields = type.fields
      .map(field => [field.name, since[field.name]] as const)
      .filter(([, brought]) => brought > first)
    if (fields.length > 0) later.set(type.name, new Map(fields))
  }
  return later
}

// The types a sample file gives in place of a real answer, which are the ones a call's sample shape
// names, however deep. One an arg takes too, or that a oneOf tells apart by its keys, isn't among
// them, as those are only ever read exactly.
export function sampleTypes(model: CapabilityModel): Set<string> {
  const { calls } = model
  const exact = reachedTypes(
    model,
    calls.flatMap(call => [
      ...call.args.map(arg => arg.form),
      ...(call.answer.kind === 'oneOf' ? [call.answer] : []),
    ]),
  )
  const shapes = calls.flatMap(call => (call.sample?.shape ? [call.sample.shape] : []))
  return new Set([...reachedTypes(model, shapes)].filter(name => !exact.has(name)))
}

// The types the forms name, and the ones their fields do.
function reachedTypes(model: CapabilityModel, forms: Form[]): Set<string> {
  const found = new Set<string>()
  const visit = (form: Form) => {
    for (const name of typesIn(form).filter(each => !found.has(each))) {
      found.add(name)
      for (const field of model.types.find(type => type.name === name)?.fields ?? []) {
        visit(field.form)
      }
    }
  }
  forms.forEach(visit)
  return found
}

// A type's doc, or where it comes from when its spec gives it none: the calls that answer it, and
// otherwise the types it's part of and the calls that take it.
export function typeDoc(model: CapabilityModel, type: TypeModel): string[] {
  if (type.doc.length > 0) return type.doc
  const holds = (form: Form) => typesIn(form).includes(type.name)
  const answered = model.calls.filter(call => holds(call.answer))
  if (answered.length > 0) {
    return [`What ${spoken(answered.map(call => sdkPath(model.spec, call)))} answers.`]
  }
  const parts = model.types.filter(each => each.fields.some(field => holds(field.form)))
  const taken = model.calls.filter(call => call.args.some(arg => holds(arg.form)))
  const names = [
    ...parts.map(each => each.name),
    ...taken.map(call => `what ${sdkPath(model.spec, call)} takes`),
  ]
  return names.length === 0 ? [] : [`Part of ${spoken(names)}.`]
}

// What an enum says about itself: the fields and args that hold it, and whether it can grow.
export function enumDoc(model: CapabilityModel, name: string): string[] {
  const holders = [
    ...model.types.flatMap(type =>
      type.fields
        .filter(field => enumsIn(field.form).includes(name))
        .map(field => `${type.name}.${field.name}`),
    ),
    ...model.calls.flatMap(call => [
      ...call.args
        .filter(arg => enumsIn(arg.form).includes(name))
        .map(arg => `${sdkPath(model.spec, call)}'s ${arg.name}`),
      ...(enumsIn(call.answer).includes(name) ? [`${sdkPath(model.spec, call)}'s answer`] : []),
    ]),
  ]
  return [
    ...(holders.length === 0 ? [] : [`What ${spoken(holders)} can be.`]),
    ...(model.spec.openEnums.includes(name)
      ? ["It can gain values, so handle one that isn't here."]
      : []),
  ]
}

// Names as a sentence has them: "a", "a and b" or "a, b and c".
export function spoken(names: readonly string[]): string {
  if (names.length < 2) return names.join('')
  return `${names.slice(0, -1).join(', ')} and ${names.at(-1)}`
}

// Where bifrost hands a capability's calls when its spec has no sdk: straight on bifrost.
export const sdkRoot = 'bifrost'

// A call's path on bifrost, which the SDK's catalogue lists it by, such as bifrost.slack.history.
export const sdkPath = (spec: Spec, call: CallModel) => `${spec.sdk ?? sdkRoot}.${call.client.name}`

// An arg that can be left out, with a default or without.
export const isOptional = (arg: ArgModel) => arg.optional || Object.hasOwn(arg, 'default')

// The form a spec's value form is, with names resolved against the spec.
export function resolve(spec: Spec, form: ValueForm | Field | Arg): Form {
  if (typeof form === 'string') return named(spec, form)
  const object = form as unknown as Record<string, unknown>
  if ('format' in object) return { kind: 'format', name: object.format as string }
  if ('type' in object) return named(spec, object.type as string)
  if ('int' in object) return { kind: 'int', range: object.int as [number, number] | string }
  if ('text' in object) {
    return {
      kind: 'text',
      limit: object.text as string,
      min: typeof object.min === 'number' ? object.min : 1,
      lines: typeof object.lines === 'string' ? object.lines : '',
    }
  }
  if ('clean' in object) {
    return {
      kind: 'clean',
      limit: object.clean as string,
      lines: object.lines === true,
      notBlank: object.notBlank === true,
    }
  }
  if ('kept' in object) {
    return {
      kind: 'kept',
      most: object.kept as number,
      trim: object.trim === true,
      lines: object.lines === true,
      ellipsis: object.ellipsis === true,
    }
  }
  if ('list' in object) {
    const list: Form = { kind: 'list', item: resolve(spec, object.list as ValueForm) }
    if (object.most !== undefined) list.most = object.most as number | string
    if (object.unique !== undefined) list.unique = object.unique as string
    return list
  }
  if ('nullable' in object) {
    return { kind: 'nullable', inner: resolve(spec, object.nullable as ValueForm) }
  }
  if ('oneOf' in object) return { kind: 'oneOf', types: object.oneOf as string[] }
  const map = object.map as { key: string; value: ValueForm }
  return { kind: 'map', keys: map.key.split('/'), value: resolve(spec, map.value) }
}

function named(spec: Spec, name: string): Form {
  switch (name) {
    case 'json':
    case 'bool':
    case 'string':
    case 'time':
    case 'null':
      return { kind: name }
  }
  if (Object.hasOwn(spec.formats, name)) return { kind: 'format', name }
  if (Object.hasOwn(spec.enums, name)) return { kind: 'enum', name }
  return { kind: 'type', name }
}

// Reads a call's client signature, name(arg, arg, { arg, arg }), or says what's wrong with it.
// Spaces can go anywhere between the parts.
export function parseClient(client: string): ClientSignature | string {
  const whole = /^\s*([a-z][A-Za-z0-9]*)\s*\(([^()]*)\)\s*$/.exec(client)
  if (whole === null) return 'needs to be a name and its args, such as history(channel, { limit })'
  const [, name, inside] = whole
  const signature: ClientSignature = { name, positional: [] }
  const group = /^(.*?)\{([^{}]*)\}\s*$/.exec(inside)
  const plain = group === null ? inside : group[1].replace(/,\s*$/, '')
  const names = (text: string) => text.split(',').map(part => part.trim())
  const ident = /^[a-z][A-Za-z0-9]*$/
  if (plain.trim() !== '') {
    signature.positional = names(plain)
    if (!signature.positional.every(part => ident.test(part))) {
      return 'its args need to be names with commas between, and any { } group last'
    }
  }
  if (group !== null) {
    if (group[1].trim() !== '' && !/,\s*$/.test(group[1])) {
      return 'its { } group needs a comma before it'
    }
    signature.options = names(group[2])
    if (!signature.options.every(part => ident.test(part))) {
      return 'its { } group needs to hold names with commas between'
    }
  }
  return signature
}

// Every arg of a call in the order its client signature takes them.
export const clientOrder = (call: CallModel) =>
  [...call.client.positional, ...(call.client.options ?? [])].map(
    name => call.args.find(arg => arg.name === name) as ArgModel,
  )

export function pascal(name: string): string {
  return name
    .split(/[-.]/)
    .map(part => part.charAt(0).toUpperCase() + part.slice(1))
    .join('')
}

export function camel(name: string): string {
  const whole = pascal(name)
  return whole.charAt(0).toLowerCase() + whole.slice(1)
}

// The ModulePermission case of one of the spec's permissions: its "swift" name, or its id in camel
// case.
export function permissionCase(spec: Spec, id: string): string {
  return spec.permissions[id]?.swift ?? camel(id)
}

// The CallRefusal case of a refusal the spec or core.json defines, named the same way.
export function refusalCase(spec: Spec, core: Core, code: string): string {
  return (spec.refusals[code] ?? core.refusals[code])?.swift ?? camel(code)
}

// Every refusal core.json and the specs define, in core.json's refusalOrder, with any it leaves out
// after it in the specs' order, each with its Swift case and message.
export function refusalList(specs: Specs): { code: string; swift: string; message: string }[] {
  const defined = new Map<string, { swift: string; message: string }>()
  for (const [code, refusal] of Object.entries(specs.core.refusals)) {
    defined.set(code, { swift: refusal.swift ?? camel(code), message: refusal.message })
  }
  for (const spec of specs.specs) {
    for (const [code, refusal] of Object.entries(spec.refusals)) {
      defined.set(code, { swift: refusalCase(spec, specs.core, code), message: refusal.message })
    }
  }
  const ordered = specs.core.refusalOrder.filter(code => defined.has(code))
  const codes = [...ordered, ...[...defined.keys()].filter(code => !ordered.includes(code))]
  return codes.map(code => ({ code, ...(defined.get(code) as { swift: string; message: string }) }))
}

// Every permission of every spec, in core.json's order of the specs, with its Swift case.
export function permissionList(
  specs: Specs,
): { id: string; swift: string; tier: string; title: string }[] {
  return specs.specs.flatMap(spec =>
    Object.entries(spec.permissions).map(([id, permission]) => ({
      id,
      swift: permissionCase(spec, id),
      tier: permission.tier,
      title: permission.title,
    })),
  )
}

// Where a call's answer sits in sample-data.json: at the top of the file under its sample's at,
// under calls by its wire name, or nowhere. The file holds a call's answer when its sample has a
// shape, or when it's custom and one of the spec's samples gives it a value, as llm.job's does. A
// custom sample that none gives a value, such as notify's, which only logs, reads nothing from
// the file, so Bifrost refuses that call's name there as a key it doesn't know.
export function sampleKey(
  spec: Spec,
  call: CallModel,
): { at: string } | { call: string } | undefined {
  const sample = call.sample
  if (sample === undefined) return undefined
  if (sample.at !== undefined) return { at: sample.at }
  const given = Object.values(spec.samples).some(values => Object.hasOwn(values, call.wire))
  return sample.shape !== undefined || given ? { call: call.wire } : undefined
}

// The types a form uses, directly or through a list, nullable, map or oneOf.
export function typesIn(form: Form): string[] {
  switch (form.kind) {
    case 'type':
      return [form.name]
    case 'oneOf':
      return form.types
    case 'list':
      return typesIn(form.item)
    case 'nullable':
      return typesIn(form.inner)
    case 'map':
      return typesIn(form.value)
    default:
      return []
  }
}

// The enums a form uses, the way typesIn reads its types.
function enumsIn(form: Form): string[] {
  switch (form.kind) {
    case 'enum':
      return [form.name]
    case 'list':
      return enumsIn(form.item)
    case 'nullable':
      return enumsIn(form.inner)
    case 'map':
      return enumsIn(form.value)
    default:
      return []
  }
}

// True when the form holds kept text, which Bifrost cleans and cuts, directly or through a list,
// a nullable or a map, but not inside another type, whose own reader says so.
export function hasKeptText(form: Form): boolean {
  switch (form.kind) {
    case 'kept':
      return true
    case 'list':
      return hasKeptText(form.item)
    case 'nullable':
      return hasKeptText(form.inner)
    case 'map':
      return hasKeptText(form.value)
    default:
      return false
  }
}

// The limits a form names.
export function limitsIn(form: Form): string[] {
  switch (form.kind) {
    case 'int':
      return typeof form.range === 'string' ? [form.range] : []
    case 'text':
    case 'clean':
      return [form.limit]
    case 'list':
      return [...(typeof form.most === 'string' ? [form.most] : []), ...limitsIn(form.item)]
    case 'nullable':
      return limitsIn(form.inner)
    case 'map':
      return limitsIn(form.value)
    default:
      return []
  }
}

// The name of a call's answer when it's a oneOf, which has no name in the spec: its case in Pascal
// case with Answer after it, as llm.job's JobAnswer.
export const oneOfName = (call: CallModel) =>
  `${call.client.name.charAt(0).toUpperCase()}${call.client.name.slice(1)}Answer`
