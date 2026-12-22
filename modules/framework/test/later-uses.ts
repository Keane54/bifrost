// What a module draws with that came later, and an SDK with 200 revisions of ui to hold it to, for
// later-uses.test.ts. The first three revisions are the protocol's made-up ones
// (protocol/test/later-ui.ts), and each after them brings one more block, prop, choice or icon,
// planned against the lock the one before made, as a branch is planned against main. Those are
// planned in memory, as reading the specs again for each takes most of the time.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { planLock } from '../../protocol/src/plan.ts'
import { nothingReleased } from '../../protocol/src/released.ts'
import { type LaterUI, laterUI, laterUIFiles } from '../../protocol/test/later-ui.ts'
import { sdkWorkspace } from './later-options.ts'

// biome-ignore lint/suspicious/noExplicitAny: a step changes the spec as the JSON it is
const grow = (ui: any, revision: number) => {
  const { Card, Badge, Ribbon } = ui.blocks
  const bring = [
    () => {
      ui.blocks[`Ribbon${revision}`] = { ...Ribbon, doc: [`Made up, for revision ${revision}.`] }
    },
    () => {
      Card.props[`motto${revision}`] = Card.props.motto
    },
    () => Badge.props.tone.form.choice.push(`tone${revision}`),
    () => ui.icons.push(`kite-${revision}`),
  ][revision % 4]
  bring?.()
}

function history(latest: number): LaterUI {
  let { specs, lock } = laterUI()
  for (let revision = 4; revision <= latest; revision += 1) {
    specs = structuredClone(specs)
    grow(
      specs.specs.find(({ capability }) => capability === 'ui'),
      revision,
    )
    lock = planLock(lock, specs, nothingReleased).lock
  }
  return { specs, lock }
}

const source = 'modules/framework/src/'

// Builds the SDK in a new temporary folder and gives the folder, for the caller to remove.
export function historyWorkspace(latest = 200): string {
  const files = [...laterUIFiles(history(latest))].flatMap(([path, text]) =>
    path.startsWith(source) ? [[path.slice(source.length), text]] : [],
  )
  return sdkWorkspace(Object.fromEntries(files))
}

export const fixture = join(import.meta.dirname, 'module-compiler', 'later-ui')

// What each line of a fixture says a build finds there when the module is sure of a revision, as
// file:line and then BF-CAP-001 with the revision and what it is, or TypeScript's code. A line says
// it at its end, as "until 2: Card.motto and always: TS2322". One that gives TypeScript's code
// until a revision, as the fixtures of later-ui.test.ts do for tsc, is a later use to a build, and
// what of isn't said.
export function expected(name: string, ui: number): string[] {
  return readFileSync(join(fixture, name), 'utf8')
    .split('\n')
    .flatMap((line, index) => {
      const [, next, says] = /\/\/ (next )?((?:until \d|from \d|always): .+)$/.exec(line) ?? []
      const place = `src/${name}:${index + (next === undefined ? 1 : 2)}`
      return (says ?? '').split(' and ').flatMap(clause => {
        const [, when, at, what] = /^(until|from|always)(?: (\d))?: ([\w.]+)/.exec(clause) ?? []
        if (when === 'until' && ui < Number(at)) return [`${place} BF-CAP-001 ${at} ${what}`]
        const now = when === 'always' || (when === 'from' && ui >= Number(at))
        return now ? [`${place} ${what}`] : []
      })
    })
}
