// The files a new call or capability still needs changed by hand, which a run ends by naming. The
// generator can't tell what's already been done, so it names them for as long as the change adds
// the call. README.md's "What a new call costs" says what goes in each.
import type { Lock } from './lock.ts'
import { hasService, pascal } from './model.ts'
import type { EntryPlan } from './plan.ts'
import type { Specs } from './spec.ts'

const heimdall = 'Packages/Bifrost/Sources/Heimdall'
const services = `${heimdall}/Services`
const shell = 'Packages/Bifrost/Sources/BifrostApp/UI/ShellHeimdall.swift'
const framework = 'modules/framework'
// The two files a command writes, each with the command.
const guide =
  `${framework}/guides/permissions.md (pnpm build in modules, then ` +
  `node ${framework}/tools/tables.ts)`
const sameBundle =
  'Packages/Bifrost/Tests/HeimdallTests/Fixtures/SameBundle/built ' +
  `(node ${framework}/test/same-bundle.ts, last)`

// A line for each file, after what it's for, or no lines when the plan adds no call and no
// capability with a service. lock is the plan's, which has the revision that brought each call and
// each permission.
export function handEdits(specs: Specs, lock: Lock, entries: readonly EntryPlan[]): string[] {
  const lines: string[] = []
  for (const spec of specs.specs) {
    const { capability } = spec
    const isNew = entries.some(each => each.name === capability && each.from === undefined)
    const from = entries.find(each => each.name === capability)?.from ?? 0
    const introduced = lock.capabilities[capability]?.introduced
    const calls = Object.entries(spec.calls).filter(
      ([wire]) => (introduced?.calls[wire] ?? 0) > from,
    )
    if (!hasService(spec)) continue
    if (!isNew && calls.length === 0) continue
    const asksMore = Object.keys(spec.permissions).some(
      id => (introduced?.permissions[id] ?? 0) > from,
    )

    const swift = `${services}/Capabilities/${pascal(capability)}`
    const files = [`${swift}Service.swift`]
    if (isNew) {
      files.push(
        `${services}/HeimdallCore.swift`,
        `${services}/HeimdallLinks.swift`,
        `${services}/Capabilities/CapabilitySamples.swift`,
      )
    }
    if (asksMore) {
      files.push(`${heimdall}/Model/ModuleRecord.swift`, `${heimdall}/UI/ApprovalView.swift`)
    }
    if (isNew || asksMore) files.push(shell)
    if (calls.some(([, call]) => call.sample !== undefined)) {
      files.push(`${heimdall}/Model/SampleData.swift`, `${framework}/src/build/sample-data.ts`)
    }
    if (calls.some(([, call]) => call.sample?.custom === true)) {
      files.push(`${swift}Samples.swift`, `${framework}/src/testing/samples/${capability}.ts`)
    }
    if (calls.length > 0) {
      const edited = ['sample', 'call-args', 'check-answer'].map(file => `testing/${file}.ts`)
      edited.push('client/calls.ts', 'client/index.ts')
      files.push(...edited.map(file => `${framework}/src/${file}`))
    }
    if (asksMore) files.push(guide)
    files.push(sameBundle)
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
