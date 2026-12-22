// client/generated/signals.ts: what each signal hands a module, from every spec that has any. A
// module hears one by its name alone, whichever capability it's about, so they're in one interface.
import { header } from './emit-ts.ts'
import { docComment, lineMost } from './layout.ts'
import type { SignalForm, Specs } from './spec.ts'

export function tsSignals(specs: Specs): string {
  const signals = specs.specs.flatMap(spec =>
    Object.entries(spec.signals).flatMap(([name, form]) => [
      ...docComment(spec.signalDocs[name] ?? [], '  '),
      ...memberLines(name, form),
    ]),
  )
  const lines = [
    ...header('every spec it lists'),
    '',
    ...docComment(['What each signal hands a module, by its name.'], ''),
    'export interface Signals {',
    ...signals,
    '}',
  ]
  return `${lines.join('\n')}\n`
}

// On one line, or with a line for each key when that would be over the most a line can have.
function memberLines(name: string, form: SignalForm): string[] {
  if (typeof form === 'string') return [`  readonly ${name}: ${form}`]
  if (isStringList(form)) return [`  readonly ${name}: string[]`]
  const keys = Object.entries(form).map(([key, inner]) => {
    if (typeof inner === 'string') return `readonly ${key}: string`
    const mark = inner.optional === true ? '?' : ''
    return `readonly ${key}${mark}: ${'only' in inner ? 'true' : 'string[]'}`
  })
  const line = `  readonly ${name}: { ${keys.join('; ')} }`
  if (line.length <= lineMost) return [line]
  return [`  readonly ${name}: {`, ...keys.map(key => `    ${key}`), '  }']
}

const isStringList = (form: Exclude<SignalForm, string>): form is { list: 'string' } =>
  (form as { list?: unknown }).list === 'string'
