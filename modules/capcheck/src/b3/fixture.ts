// B3's test-only SDK, made by the real generator. b3/spec/base is a frozen copy of the real specs
// and lock, and b3/spec/<variant>/<revision>/slack.json is what slack.json becomes at each later
// revision. Each step is planned against the lock the step before it made, exactly as the
// generator plans a branch against main, so in the args variant slack.history already takes limit
// at Slack 1, gains cursor (with slack.search) at Slack 2 and since at Slack 3, and in the
// separate variant those options come as new calls instead. None of it touches the real specs,
// the real lock or the framework's generated client.
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { loadSpecs } from '../../../protocol/src/check.ts'
import { readLock } from '../../../protocol/src/lock.ts'
import type { Lock } from '../../../protocol/src/lock.ts'
import { outputs } from '../../../protocol/src/outputs.ts'
import { planLock } from '../../../protocol/src/plan.ts'
import type { EntryPlan } from '../../../protocol/src/plan.ts'

export const fixtureRoot = join(import.meta.dirname, '..', '..', 'b3')
export const variants = ['args', 'separate'] as const
export type Variant = (typeof variants)[number]

// The revisions the fixture adds to slack, in order.
export const steps = [2, 3] as const

// Where the framework keeps its generated client, as the generator's outputs name it.
const clientFolder = 'modules/framework/src/client/generated/'

export interface Generated {
  // The generated client files, by their name in client/generated, such as slack.ts and
  // catalogue.json.
  readonly files: ReadonlyMap<string, string>
  // What each step's plan did to slack, as the generator prints it.
  readonly plans: readonly EntryPlan[]
  readonly lock: Lock
}

// Runs the generator's own steps for one variant: load and check the specs, plan the lock against
// the step before, refuse anything that narrows, and make the outputs from the last lock.
export function generate(variant: Variant): Generated {
  const temp = mkdtempSync(join(tmpdir(), 'bifrost-b3-spec-'))
  try {
    const base = join(fixtureRoot, 'spec', 'base')
    let lock = readLock(readFileSync(join(base, 'wire.lock.json'), 'utf8'))
    const plans: EntryPlan[] = []
    let made: ReturnType<typeof loadSpecs> | undefined
    for (const step of steps) {
      const protocol = join(temp, String(step))
      cpSync(base, protocol, { recursive: true })
      cpSync(
        join(fixtureRoot, 'spec', variant, String(step), 'slack.json'),
        join(protocol, 'capabilities', 'slack.json'),
      )
      made = loadSpecs(protocol)
      const plan = planLock(lock, made)
      if (plan.breaches.length > 0) throw new Error(plan.breaches.join('\n'))
      const slack = plan.entries.find(entry => entry.name === 'slack')
      if (slack !== undefined) plans.push(slack)
      lock = plan.lock
    }
    if (made === undefined) throw new Error('The fixture has no steps.')
    const files = new Map<string, string>()
    // An empty release table leaves the generator's baseline at the lock, so its client hands out
    // every call as it did when B3 was measured, and B3's own emitter does the baseline work.
    for (const [path, text] of outputs(made, lock, { baselines: {}, releases: [] })) {
      if (path.startsWith(clientFolder)) files.set(path.slice(clientFolder.length), text)
    }
    return { files, plans, lock }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}

// Each capability's revision in the frozen base lock, which stands for the framework baseline: what
// every host a module can run on has, so a module gets it without asking.
export function baselineRevisions(): Record<string, number> {
  const lock = readLock(readFileSync(join(fixtureRoot, 'spec', 'base', 'wire.lock.json'), 'utf8'))
  return Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, entry]) => [name, entry.revision]),
  )
}

// The generated files as they're kept in b3/generated/<variant>, which a test holds to a fresh
// run, as the generator's --check does for the real ones.
export const generatedFolder = (variant: Variant) => join(fixtureRoot, 'generated', variant)

// Writes b3/generated/<variant> for each variant: node src/b3/fixture.ts
if (import.meta.main) {
  for (const variant of variants) {
    const folder = generatedFolder(variant)
    rmSync(folder, { recursive: true, force: true })
    mkdirSync(folder, { recursive: true })
    for (const [name, text] of generate(variant).files) writeFileSync(join(folder, name), text)
    console.log(`wrote ${folder}`)
  }
}
