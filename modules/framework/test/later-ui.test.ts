// What an author meets once a block, a prop, a choice or an icon has come later than the framework
// baseline: which source compiles at each revision of ui the module can be sure of, what an editor
// and a plain tsc say of the rest, and that one bundle draws what each Bifrost has, by the harness
// playing it. Nothing real has come later yet, so the SDK is made from a made-up ui 2 and 3
// (later-ui.ts), by the real generator. The module compiler's own words for a use nobody guarded
// aren't here. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-ui.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, describe, test } from 'vitest'

import { laterModule, tsc } from './later-options.ts'
import { laterUIWorkspace } from './later-ui.ts'

const fixture = join(import.meta.dirname, 'module-compiler', 'later-ui')
const read = (name: string) => readFileSync(join(fixture, name), 'utf8')

let workspace = ''

// Building both of the SDK's programs takes a few seconds on a quiet machine and several times
// that under load, so 60 s only stops a hang.
beforeAll(() => {
  workspace = laterUIWorkspace()
}, 60_000)

afterAll(() => {
  if (workspace !== '') rmSync(workspace, { recursive: true, force: true })
})

// What fix --require writes for a module that asks for that revision, so an editor goes by it too.
const requires = (ui: number) => `import '@bifrost-modules/module-framework'

declare module '@bifrost-modules/module-framework' {
  interface Requires {
    ui: ${Array.from({ length: ui }, (_, at) => at + 1).join(' | ')}
  }
}
`

const own = ['existing.tsx', 'raising.tsx', 'forgot.tsx', 'guards.tsx']

// What tsc says of the module and every file beside it, each error by its file and line.
let made = 0
function checked(ui: number, exact: boolean): Map<string, string> {
  made += 1
  const files = Object.fromEntries(own.map(name => [`src/${name}`, read(name)]))
  const root = laterModule(workspace, `module-${made}`, {
    from: fixture,
    exact,
    files: ui === 1 ? files : { ...files, 'src/requires.d.ts': requires(ui) },
  })
  const { stdout } = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: root,
    encoding: 'utf8',
  })
  const found = new Map<string, string>()
  let last = ''
  for (const line of stdout.trimEnd().split('\n')) {
    const at = /^src\/([^(]+)\((\d+),\d+\): error (.+)$/.exec(line)
    if (at !== null) last = `${at[1]}:${at[2]}`
    const text = at === null ? line : (at[3] ?? '')
    found.set(last, found.has(last) ? `${found.get(last)}\n${text}` : text)
  }
  return found
}

// The code each line, or the one before it, says it gives when the module is sure of that revision, and the one it gives
// with exactOptionalPropertyTypes on, where that's another.
const expected = (ui: number, exact: boolean) =>
  own.flatMap(name =>
    read(name)
      .split('\n')
      .flatMap((line, index) => {
        const [, next, when, at, code, other] =
          /\/\/ (next )?(until|from|always)(?: (\d))?: (TS\d+)(?:, exact (TS\d+))?$/.exec(line) ??
          []
        const gives =
          when === 'always' ||
          (when === 'until' && ui < Number(at)) ||
          (when === 'from' && ui >= Number(at))
        const place = `${name}:${index + (next === undefined ? 1 : 2)}`
        return gives ? [`${place} ${exact ? (other ?? code) : code}`] : []
      }),
  )

const lineOf = (name: string, text: string) => {
  const at = read(name)
    .split('\n')
    .findIndex(line => line.includes(text))
  assert.ok(at >= 0, `${name} has no ${text}`)
  return `${name}:${at + 1}`
}

describe.each([1, 2, 3])('sureOfUI%s', ui => {
  test.each([false, true])('eachLineGivesExactlyWhatItSays, exact %s', exact => {
    const found = [...checked(ui, exact)].map(([at, text]) => `${at} ${text.split(':')[0]}`)
    assert.deepEqual(found.sort(), expected(ui, exact).sort())
  })
})

// The words an author reads in an editor, where the module compiler has nothing to say.
test('anEditorNamesTheRevisionAndTheWayToAsk', () => {
  const found = checked(1, false)
  const says = (name: string, text: string, words: RegExp) =>
    assert.match(found.get(lineOf(name, text)) ?? '', words)
  says('forgot.tsx', 'const prop =', /NeedsBlocks<2, "or ifSupported\(Card, \{ motto \}\)">/)
  says('forgot.tsx', 'const handler', /NeedsBlocks<2, "or ifSupported\(Card, \{ onFold \}\)">/)
  says('forgot.tsx', 'const block', /'Ribbon'/)
  says('guards.tsx', 'const nothingCame', /'NothingCameLater<"Stack">'/)
  says('guards.tsx', 'const ownComponent', /'NothingCameLater<"a component of your own">'/)
})
