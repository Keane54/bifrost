// The real ui.json two steps on, for what an author draws with that an older Bifrost may not have:
// no real block, prop, choice or icon has come later yet, and one is never put in the real spec to
// try the way they work. ui starts again at revision 1 here, whatever the real one is at, and its
// names are ones a real block won't want. Revision 2 brings a Ribbon, a motto and an onFold to
// Card, a motto to Toolbar, which had no props, and an aside to SourceLink, which needs exactly
// one of two others. Revision 3 brings a festive tone to Badge, a kite to the icons, an inset to
// Ribbon and words inside Loading, which held nothing. Each step is read by the spec checker and planned against the lock the step before
// made, as the generator plans a branch against main.
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { loadSpecs } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { readLock } from '../src/lock.ts'
import type { Baseline } from '../src/model.ts'
import { outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { Releases } from '../src/releases.ts'
import { framework, loadReleases } from '../src/releases.ts'
import type { Specs } from '../src/spec.ts'

const protocol = join(import.meta.dirname, '..')

// biome-ignore lint/suspicious/noExplicitAny: a step changes the spec as the JSON it is
export type UISpec = any
// A change to ui.json, and to discuss.json, which has a cap that one of the blocks goes by.
export type UIChange = (ui: UISpec, discuss: UISpec) => void

export const steps: readonly UIChange[] = [
  ({ blocks }) => {
    blocks.Ribbon = {
      doc: ['A coloured strip between two blocks: `<Ribbon />`.'],
      props: { width: { int: [1, 8] } },
      required: [],
      children: 'none',
    }
    blocks.Card.props.motto = { text: 'shortText', cut: true, doc: ['Small text under the title.'] }
    blocks.Card.props.onFold = { handler: 'state', doc: ['The user folded or unfolded it.'] }
    blocks.Toolbar.props.motto = { text: 'shortText', cut: true }
    blocks.SourceLink.props.aside = { text: 'shortText', cut: true }
  },
  ({ blocks, icons }) => {
    blocks.Badge.props.tone.choice.push('festive')
    icons.push('kite')
    blocks.Ribbon.props.inset = 'bool'
    blocks.Loading.children = 'text'
  },
]

export interface LaterUI {
  readonly specs: Specs
  readonly lock: Lock
}

// ui after the first few steps, or after all of them, or after the steps given.
export function laterUI(changes: readonly UIChange[] = steps): LaterUI {
  const temp = mkdtempSync(join(tmpdir(), 'bifrost-protocol-later-ui-'))
  try {
    cpSync(join(protocol, 'core.json'), join(temp, 'core.json'))
    cpSync(join(protocol, 'capabilities'), join(temp, 'capabilities'), { recursive: true })
    const { capabilities, ...rest } = readLock(
      readFileSync(join(protocol, 'wire.lock.json'), 'utf8'),
    )
    const { ui: _, ...others } = capabilities
    let specs = loadSpecs(temp)
    let { lock } = planLock({ ...rest, capabilities: others }, specs, nothingReleased)
    const paths = ['ui', 'discuss'].map(name => join(temp, 'capabilities', `${name}.json`))
    const [ui, discuss] = paths.map(path => JSON.parse(readFileSync(path, 'utf8')))
    for (const change of changes) {
      change(ui, discuss)
      writeFileSync(paths[0], JSON.stringify(ui, null, 2))
      writeFileSync(paths[1], JSON.stringify(discuss, null, 2))
      specs = loadSpecs(temp)
      lock = planLock(lock, specs, nothingReleased).lock
    }
    return { specs, lock }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}

// The release table with every framework's baseline at the revision of ui given.
export function uiBaselines(...revisions: number[]): Releases {
  const real = loadReleases(protocol).baselines[framework] ?? {}
  const baselines = Object.fromEntries(revisions.map((ui, at) => [at + 1, { ...real, ui }]))
  return { baselines, releases: [] }
}

// Every file the generator makes of it for a framework whose baseline has ui 1, or the one given.
export function laterUIFiles(
  { specs, lock }: LaterUI = laterUI(),
  releases: Releases = uiBaselines(1),
  baseline?: Baseline,
): Map<string, string> {
  return outputs(specs, lock, releases, nothingReleased, undefined, baseline)
}
