// The files a new call or capability still needs changed by hand, which a run ends by naming. The
// generator can't tell what's already been done, so it names them for as long as the change adds
// the call. README.md's "What a new call costs" says what goes in each.
import type { Lock } from './lock.ts'
import { hasService, pascal } from './model.ts'
import type { EntryPlan } from './plan.ts'
import type { Specs } from './spec.ts'

const services = 'Packages/Bifrost/Sources/Heimdall/Services'
const framework = 'modules/framework/src'

// A line for each file, after what it's for, or no lines when the plan adds no call and no
// capability with a service. lock is the plan's, which has the revision that brought each call.
export function handEdits(specs: Specs, lock: Lock, entries: readonly EntryPlan[]): string[] {
  const lines: string[] = []
  for (const spec of specs.specs) {
    const { capability } = spec
    const isNew = entries.some(each => each.name === capability && each.from === undefined)
    const from = entries.find(each => each.name === capability)?.from ?? 0
    const introduced = lock.capabilities[capability]?.introduced.calls ?? {}
    const calls = Object.entries(spec.calls).filter(([wire]) => (introduced[wire] ?? 0) > from)
    if (!hasService(spec)) continue
    if (!isNew && calls.length === 0) continue

    const swift = `${services}/Capabilities/${pascal(capability)}`
    const files = [`${swift}Service.swift`]
    if (isNew) {
      files.push(
        `${services}/HeimdallCore.swift`,
        `${services}/Capabilities/CapabilitySamples.swift`,
      )
    }
    if (calls.some(([, call]) => call.sample?.custom === true)) {
      files.push(`${swift}Samples.swift`, `${framework}/testing/samples/${capability}.ts`)
    }
    if (calls.length > 0) {
      files.push(`${framework}/testing/sample.ts`)
      const args = calls.flatMap(([, call]) => Object.values(call.args))
      if (args.some(arg => typeof arg !== 'string' && typeof arg.target === 'string')) {
        files.push(`${framework}/testing/call-args.ts`)
      }
      files.push(`${framework}/client/calls.ts`, `${framework}/client/index.ts`)
    }
    const names = calls.map(([wire]) => wire).join(', ')
    const added = isNew ? [`the ${capability} capability`, names] : [names]
    lines.push(
      `Still to change by hand for ${added.filter(each => each !== '').join(', with ')}, ` +
        "where it isn't done yet:",
      ...files.map(file => `  ${file}`),
    )
  }
  if (lines.length > 0) {
    lines.push('"What a new call costs" in modules/protocol/README.md says what each one needs.')
  }
  return lines
}
