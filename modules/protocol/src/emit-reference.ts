// Writes the half of the SDK's reference that the specs hold, as JSON that tools/reference.ts in
// the framework joins with what it reads from the built declarations: each call by its path on
// bifrost, with the revision that brought it, its permission, its args and what they take, what it
// answers, the codes it can be refused with and the limits its args name, then each capability,
// permission, refusal, limit, type and signal. A field or an arg that came after what it's part of
// says so, as an older Bifrost may not have it. Nothing here is typed in a second time: it's the
// models the client is made from, and the revisions are the lock's.
//
// Text is a list of lines, as the specs' own docs are, because a JSON string can't wrap at the
// repo's 100 columns. Whoever reads them joins them with a space.
import { limitText } from './emit-docs.ts'
import { laterSignals, signalDoc } from './emit-signals.ts'
import { sampleEntry, timeUnit, tsType } from './emit-ts.ts'
import { reflow } from './layout.ts'
import type { Lock } from './lock.ts'
import { generatedBy } from './lock.ts'
import type { ArgModel, Baseline, CallModel, CapabilityModel, Form, LaterFields } from './model.ts'
import {
  clientLimits,
  clientOrder,
  clientValue,
  enumDoc,
  isOptional,
  laterFields,
  limitsIn,
  models,
  oneOfName,
  sdkPath,
  typeDoc,
} from './model.ts'
import type { CapRow, Json, Limit, Refusal, SignalForm, Specs } from './spec.ts'

// The form of this file, which goes up when a reader of an older one would misread it.
export const protocolReferenceVersion = 1

type Obj = { [key: string]: Json }

// How wide a line of text can be, which leaves room for the deepest indent it's written at.
const textRoom = 80

const text = (lines: readonly string[]): string[] => reflow(lines, textRoom)

// baseline is the oldest Bifrost there is, so what came after it says so.
export function protocolReference(specs: Specs, lock: Lock, baseline: Baseline): Obj {
  const capabilities: Obj = {}
  const operations: Obj = {}
  const permissions: Obj = {}
  const refusals: Obj = {}
  const limits: Obj = {}
  const types: Obj = {}
  const signals: Obj = {}
  for (const code of specs.core.hostRefusals) {
    refusals[code] = { from: 'host', since: lock.core.introduced.hostRefusals[code] }
  }
  for (const [code, refusal] of Object.entries(specs.core.refusals)) {
    refusals[code] = { from: 'core', since: lock.core.introduced.refusals[code], ...said(refusal) }
  }
  for (const model of models(specs)) {
    const { spec } = model
    const name = spec.capability
    const { revision, introduced } = lock.capabilities[name]
    const later = laterFields(model, lock)
    capabilities[name] = {
      title: spec.title ?? name,
      revision,
      doc: text(spec.doc),
      operations: model.calls.map(call => sdkPath(spec, call)),
      permissions: Object.keys(spec.permissions),
      caps: (spec.caps ?? []).map(row => capText(row, model.limits)),
    }
    for (const call of model.calls) {
      operations[sdkPath(spec, call)] = {
        wire: call.wire,
        capability: name,
        since: introduced.calls[call.wire],
        permission: call.permission,
        doc: text(call.doc),
        args: clientOrder(call).map(arg =>
          argEntry(model, call, arg, introduced.args[call.wire][arg.name], introduced.calls),
        ),
        answer: { type: tsType(call.answer, call), ...rules(model, call.answer) },
        ...ownRefusals(model, call),
        limits: named(call, model),
        sample: sampleEntry(model, call),
      }
    }
    for (const [id, permission] of Object.entries(spec.permissions)) {
      const { target } = permission
      permissions[id] = {
        capability: name,
        since: introduced.permissions[id],
        tier: permission.tier,
        title: text([permission.title]),
        target:
          target === undefined
            ? null
            : { kind: target.kind, most: target.most, chosenBy: target.chosenBy },
        operations: model.calls
          .filter(call => call.permission === id)
          .map(call => sdkPath(spec, call)),
      }
    }
    for (const code of model.refusals) {
      if (!Object.hasOwn(spec.refusals, code)) continue
      refusals[code] = {
        from: name,
        since: introduced.refusals[code],
        ...said(spec.refusals[code]),
      }
    }
    for (const [limit, value] of clientLimits(spec)) {
      limits[limit] = {
        capability: name,
        since: introduced.limits[limit],
        value: clientValue(value),
        says: limitText(value),
        doc: text(value.doc ?? []),
      }
    }
    Object.assign(types, typeEntries(model, introduced, later))
    const laterSignal = laterSignals(spec, lock, baseline)
    for (const [signal, form] of Object.entries(spec.signals)) {
      signals[signal] = {
        capability: name,
        since: introduced.signals?.[signal] ?? 1,
        value: signalValue(signal, form, laterSignal),
        doc: text(signalDoc(spec, signal, laterSignal)),
      }
    }
  }
  return {
    generatedBy,
    protocolReferenceVersion,
    capabilities,
    operations,
    anyCallRefusals: anyCall(specs),
    permissions,
    refusals,
    limits,
    types,
    signals,
  }
}

// What a signal hands a module, as its spec has it, with each key that came later marked optional
// and with the revision that brought it, as an older Bifrost leaves it out.
function signalValue(name: string, form: SignalForm, later: ReadonlyMap<string, number>): Json {
  if (typeof form === 'string') return form
  const keys = Object.entries(form).map(([key, inner]): [string, Json] => {
    const since = later.get(`${name}.${key}`)
    if (since === undefined) return [key, inner as Json]
    const given = typeof inner === 'string' ? { type: inner } : inner
    return [key, { ...given, optional: true, since }]
  })
  return Object.fromEntries(keys)
}

// reference/generated/protocol.json, for the framework's reference tool, with anything outside
// ASCII as an escape, which JSON reads back as it was.
export const protocolReferenceText = (specs: Specs, lock: Lock, baseline: Baseline): string =>
  `${JSON.stringify(protocolReference(specs, lock, baseline), null, 2)}\n`.replace(
    /[\x80-\uffff]/g,
    unit => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`,
  )

const said = (refusal: Refusal): Obj => ({ message: text([refusal.message]) })

// The codes any call can be refused with: the host's own and the core's. not-allowed is left to
// the calls that need a permission.
const anyCall = (specs: Specs): string[] => [
  ...specs.core.hostRefusals,
  ...Object.keys(specs.core.refusals).filter(code => code !== 'not-allowed'),
]

// The codes a call can have besides the ones any call can. refusals holds the ones its spec ties to
// it: not-allowed when it needs a permission, its target's when an arg is held to one, any its
// examples show, and all of its capability's when it's the only call there. A spec doesn't say
// which calls give the rest, so capabilityRefusals holds those apart, less a target's for a call
// that takes nothing it limits.
function ownRefusals(model: CapabilityModel, call: CallModel): Obj {
  const { permissions, refusals, examples } = model.spec
  const tied = new Set(
    examples.flatMap(each => (each.call === call.wire && 'refused' in each ? [each.refused] : [])),
  )
  const others = new Set<string>()
  for (const [id, { target }] of Object.entries(permissions)) {
    if (target?.refusal === undefined) continue
    const set = call.args.some(arg => arg.target === id) ? tied : others
    set.add(target.refusal)
  }
  const own = model.refusals.filter(code => Object.hasOwn(refusals, code))
  if (model.calls.length === 1) for (const code of own) tied.add(code)
  return {
    refusals: [
      ...(call.permission === null ? [] : ['not-allowed']),
      ...own.filter(code => tied.has(code)),
    ],
    capabilityRefusals: own.filter(code => !tied.has(code) && !others.has(code)),
  }
}

function argEntry(
  model: CapabilityModel,
  call: CallModel,
  arg: ArgModel,
  since: number,
  calls: Record<string, number>,
): Obj {
  const entry: Obj = {
    name: arg.name,
    type: tsType(arg.form),
    since,
    // Whether the arg came after its call, so a host with the call may not take it.
    later: since > calls[call.wire],
    optional: isOptional(arg),
    options: (call.client.options ?? []).includes(arg.name),
    ...rules(model, arg.form),
  }
  if (arg.default !== undefined) entry.default = defaultOf(model, arg)
  if (arg.target !== undefined) entry.target = arg.target
  return entry
}

// A default as a value: the number when an int's names a limit.
function defaultOf(model: CapabilityModel, arg: ArgModel): Json {
  const given = arg.default as Json
  if (arg.form.kind !== 'int' || typeof given !== 'string') return given
  return clientValue(model.limits.get(given) as Limit)
}

// The limits a module can read that a call's args name, in the spec's order.
function named(call: CallModel, model: CapabilityModel): string[] {
  const used = new Set(
    call.args.flatMap(arg => [
      ...limitsIn(arg.form),
      ...(arg.form.kind === 'format' ? namedIn(model.spec.formats[arg.form.name]) : []),
      ...(typeof arg.default === 'string' ? [arg.default] : []),
    ]),
  )
  return clientLimits(model.spec)
    .map(([name]) => name)
    .filter(name => used.has(name))
}

// A count in a format's pattern that names a limit, such as {storageKey}.
const namedCount = /\{([a-z][A-Za-z0-9]*)\}/g

const namedIn = (pattern: string) => [...pattern.matchAll(namedCount)].map(([, limit]) => limit)

// The format's pattern with each of those spelt as the limit's range, which the checker holds it to
// being, so it means the same outside its spec.
const patternOf = (model: CapabilityModel, format: string) =>
  model.spec.formats[format].replace(namedCount, (_, name: string) => {
    const { range } = model.limits.get(name) as { range: [number, number] }
    return `{${range[0]},${range[1]}}`
  })

// What a value can be past its TypeScript type, as plain keys: a range, the most units of a text
// and whether it can hold lines, a format's pattern, an enum's values or a list's most items.
function rules(model: CapabilityModel, form: Form): Obj {
  const value = (limit: string) => clientValue(model.limits.get(limit) as Limit)
  switch (form.kind) {
    case 'format':
      return { format: form.name, pattern: patternOf(model, form.name) }
    case 'enum':
      return {
        values: [...model.spec.enums[form.name]],
        open: model.spec.openEnums.includes(form.name),
      }
    case 'int': {
      if (typeof form.range !== 'string') return { min: form.range[0], max: form.range[1] }
      const limit = model.limits.get(form.range) as Limit
      return 'range' in limit
        ? { min: limit.range[0], max: limit.range[1] }
        : { max: clientValue(limit) }
    }
    case 'text':
      return { min: form.min, max: value(form.limit), lines: form.lines !== '' }
    case 'clean':
      return { max: value(form.limit), lines: form.lines, notBlank: form.notBlank }
    case 'kept':
      return { max: form.most, lines: form.lines }
    case 'list': {
      const most = typeof form.most === 'string' ? value(form.most) : form.most
      return most === undefined ? {} : { most }
    }
    case 'nullable':
      return rules(model, form.inner)
    case 'time':
      return { unit: timeUnit }
    default:
      return {}
  }
}

function typeEntries(
  model: CapabilityModel,
  introduced: Lock['capabilities'][string]['introduced'],
  later: LaterFields,
): Obj {
  const capability = model.spec.capability
  const entries: Obj = {}
  for (const type of model.types) {
    entries[type.name] = {
      capability,
      doc: text(typeDoc(model, type)),
      fields: type.fields.map(field => ({
        name: field.name,
        type: tsType(field.form),
        since: introduced.fields[type.name][field.name],
        later: later.get(type.name)?.has(field.name) ?? false,
        ...rules(model, field.form),
      })),
    }
  }
  for (const name of Object.keys(model.spec.enums)) {
    if (model.spec.manifestEnums.includes(name)) continue
    entries[name] = {
      capability,
      doc: text(enumDoc(model, name)),
      ...rules(model, { kind: 'enum', name }),
    }
  }
  for (const call of model.calls) {
    if (call.answer.kind !== 'oneOf') continue
    entries[oneOfName(call)] = {
      capability,
      doc: text([`What ${sdkPath(model.spec, call)} answers, told apart by its keys.`]),
      oneOf: [...call.answer.types],
    }
  }
  return entries
}

// A row of the caps a call has, with its limits filled in the way the docs' table has them.
function capText([cap, value]: CapRow, limits: Map<string, Limit>): Obj {
  const whole = typeof value === 'string' ? value : value.join(' ')
  const filled = whole.replace(/\{([^{}]*)\}/g, (_, name: string) =>
    limitText(limits.get(name) as Limit),
  )
  return { cap, says: text([filled]) }
}
