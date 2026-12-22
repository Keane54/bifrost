// client/generated/signals.ts: what each signal hands a module, from every spec that has any. A
// module hears one by its name alone, whichever capability it's about, so they're in one interface.
// A signal is a hint, as Bifrost can drop one and an older Bifrost never sends one that came later,
// so what came after the framework baseline says so there, with what a module does without it.
import { header } from './emit-ts.ts'
import { docComment, lineMost } from './layout.ts'
import type { Lock } from './lock.ts'
import type { Baseline } from './model.ts'
import type { SignalForm, Spec, Specs } from './spec.ts'

// Each signal of the spec that came after the baseline, with the revision that brought it, and each
// key that came after both the baseline and its signal, as signal.key.
export function laterSignals(spec: Spec, lock: Lock, baseline: Baseline): Map<string, number> {
  const { signals = {}, signalKeys = {} } = lock.capabilities[spec.capability].introduced
  const floor = baseline[spec.capability] ?? 0
  const later = new Map<string, number>()
  for (const name of Object.keys(spec.signals)) {
    const since = signals[name]
    if (since > floor) later.set(name, since)
    for (const [key, came] of Object.entries(signalKeys[name] ?? {})) {
      if (came > floor && came > since) later.set(`${name}.${key}`, came)
    }
  }
  return later
}

// What a signal says for an author: its own doc, then for the signal and each key of it that came
// later, the revision that brought it and what a module does without it. later is laterSignals'.
export function signalDoc(spec: Spec, name: string, later: ReadonlyMap<string, number>): string[] {
  const form = spec.signals[name]
  const keys = typeof form === 'string' ? [] : Object.keys(form)
  const without = (path: string, what: string) => {
    const since = later.get(path)
    if (since === undefined) return []
    return [
      '',
      `Since ${spec.capability} ${since}, so an older Bifrost never sends ${what}.`,
      ...(spec.signalsWithout[path] ?? []),
    ]
  }
  return [
    ...(spec.signalDocs[name] ?? []),
    ...without(name, 'it'),
    ...keys.flatMap(key => without(`${name}.${key}`, key)),
  ]
}

export function tsSignals(specs: Specs, lock: Lock, baseline: Baseline): string {
  const signals = specs.specs.flatMap(spec => {
    const later = laterSignals(spec, lock, baseline)
    return Object.entries(spec.signals).flatMap(([name, form]) => {
      const keys = typeof form === 'string' ? [] : Object.keys(form)
      const doc = signalDoc(spec, name, later)
      const late = keys.filter(key => later.has(`${name}.${key}`))
      return [...docComment(doc, '  '), ...memberLines(name, form, late)]
    })
  })
  const lines = [
    ...header('every spec it lists and wire.lock.json'),
    '',
    ...docComment(['What each signal hands a module, by its name.'], ''),
    'export interface Signals {',
    ...signals,
    '}',
  ]
  return `${lines.join('\n')}\n`
}

// On one line, or with a line for each key when that would be over the most a line can have. A key
// that came later is one an older Bifrost leaves out, whatever the spec says of its own.
function memberLines(name: string, form: SignalForm, late: readonly string[]): string[] {
  if (typeof form === 'string') return [`  readonly ${name}: ${form}`]
  if (isStringList(form)) return [`  readonly ${name}: string[]`]
  const keys = Object.entries(form).map(([key, inner]) => {
    const optional = late.includes(key) || (typeof inner !== 'string' && inner.optional === true)
    const type = typeof inner === 'string' ? 'string' : 'only' in inner ? 'true' : 'string[]'
    return `readonly ${key}${optional ? '?' : ''}: ${type}`
  })
  const line = `  readonly ${name}: { ${keys.join('; ')} }`
  if (line.length <= lineMost) return [line]
  return [`  readonly ${name}: {`, ...keys.map(key => `    ${key}`), '  }']
}

const isStringList = (form: Exclude<SignalForm, string>): form is { list: 'string' } =>
  (form as { list?: unknown }).list === 'string'
