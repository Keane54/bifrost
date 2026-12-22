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

import { blocks, icons } from '../src/blocks/generated/rules.ts'
import { bundle } from '../src/build/index.ts'
import type * as Testing from '../src/testing/index.ts'
import type { ModuleRun, Shown } from '../src/testing/index.ts'
import { laterModule, tsc } from './later-options.ts'
import { laterUIWorkspace, today } from './later-ui.ts'

const fixture = join(import.meta.dirname, 'module-compiler', 'later-ui')
const read = (name: string) => readFileSync(join(fixture, name), 'utf8')

let workspace = ''
// The harness of the made-up SDK, which knows its later blocks as the real one knows its own.
let testing: typeof Testing
let code = ''

// Building both of the SDK's programs takes a few seconds on a quiet machine and several times
// that under load, so 60 s only stops a hang.
beforeAll(async () => {
  workspace = laterUIWorkspace()
  testing = await import(join(workspace, 'framework', 'lib', 'testing', 'index.js'))
  code = await bundle({ root: laterModule(workspace, 'bundled', { from: fixture }) })
}, 60_000)

afterAll(() => {
  if (workspace !== '') rmSync(workspace, { recursive: true, force: true })
})

// What fix --require writes for a module that asks for that revision, so an editor goes by it too.
const requires = (ui: number) => `import '@bifrost-modules/module-framework'

declare module '@bifrost-modules/module-framework' {
  interface GuaranteedRevisions {
    ui: ${Array.from({ length: ui }, (_, at) => at + 1).join(' | ')}
  }
}
`

const own = ['existing.tsx', 'raising.tsx', 'forgot.tsx', 'guards.tsx']

// What tsc says of the module and every file beside it, each error by its file and line.
let made = 0
function checked(ui: number, exact: boolean): Map<string, string> {
  made += 1
  const files = { ...Object.fromEntries(own.map(name => [`src/${name}`, read(name)])), ...today }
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

// The code each line, or the one before it, says it gives when the module is sure of that revision,
// and the one it gives with exactOptionalPropertyTypes on, where that's another.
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

const manifest = { panels: [{ id: 'main' }] }
type Played = 1 | 2 | 3 | 'none'
const playing = (ui: Played) => (ui === 'none' ? ui : testing.inventoryAt({ ui }))

async function started(module: string, ui: Played): Promise<ModuleRun> {
  const run = testing.runModule(module, { manifest, inventory: playing(ui) })
  await run.settle()
  return run
}

// What's drawn as one line a block, with its props by name, and only the name of a handler.
const drawn = (shown: readonly Shown[]): string[] =>
  shown.flatMap(each => {
    if (typeof each === 'string') return [each]
    const props = Object.entries(each.props)
      .sort(([one], [other]) => (one < other ? -1 : 1))
      .map(([name, value]) =>
        typeof value === 'object' ? name : `${name}=${JSON.stringify(value)}`,
      )
    return [[each.type, ...props].join(' '), ...drawn(each.children).map(line => `  ${line}`)]
  })

// The same module on each Bifrost: what it draws there, less what every one of them draws.
describe('oneBundleDrawsWhatEachBifrostHas', () => {
  const first = {
    summary: ['Card title="Build"', '  Text tone="dim"', '    today'],
    between: ['Text', '  ...'],
    badge: 'Badge tone="accent"',
    icon: 'Button icon="activity" label="Run"',
    build: 'Card title="Main"',
    section: 'Card title="Section"',
    toolbar: 'Toolbar',
    loading: ['Loading label="Reading"'],
    link: 'SourceLink href="https://example.com/notes" label="Notes"',
    counter: 'Card title="Counter"',
  }
  const second = {
    ...first,
    summary: ['Card motto="today" title="Build"'],
    between: ['Ribbon width=2'],
    build: 'Card motto="today" onFold title="Main"',
    section: 'Card motto="mine" title="Section"',
    toolbar: 'Toolbar motto="Tools"',
    link: 'SourceLink aside="New" href="https://example.com/notes" label="Notes"',
    counter: 'Card motto="Drawn 0" title="Counter"',
  }
  const third = {
    ...second,
    between: ['Ribbon inset=true width=2'],
    badge: 'Badge tone="festive"',
    icon: 'Button icon="kite" label="Run"',
    loading: ['Loading label="Reading"', '  Nearly there'],
  }
  const rows: [Played, typeof first][] = [
    ['none', first],
    [1, first],
    [2, second],
    [3, third],
  ]
  test.each(rows)('ui %s', async (ui, has) => {
    const run = await started(code, ui)
    assert.deepEqual([run.errors, run.refusals], [[], []])
    const [panel] = run.tree()
    assert.ok(typeof panel === 'object')
    assert.deepEqual(drawn(panel.children), [
      'Stack',
      ...[
        ...has.summary,
        ...has.between,
        'Row',
        `  ${has.badge}`,
        '    running',
        `  ${has.icon}`,
        'Stack',
        `  ${has.build}`,
        has.section,
        'Card title="Without"',
        'Stack',
        `  ${has.toolbar}`,
        '    Text',
        '      Tools',
        ...has.loading.map(line => `  ${line}`),
        `  ${has.link}`,
        has.counter,
        '  Button label="Pressed 0" onPress',
        'Button label="Again" onPress',
      ].map(line => `  ${line}`),
    ])
  })
})

// The answer is the same for as long as a module runs, so the block stays where it is and React
// keeps what's in it.
test.each([1, 2] as const)('aBlockAskedForKeepsWhatsInItWhenItsDrawnAgain, ui %s', async ui => {
  const run = await started(code, ui)
  run.press(run.find('Button', 'Pressed 0'))
  await run.settle()
  run.press(run.find('Button', 'Again'))
  await run.settle()
  assert.deepEqual([run.errors, run.refusals], [[], []])
  run.find('Button', 'Pressed 1')
  assert.equal(run.find('Card', 'Counter').props.motto, ui === 1 ? undefined : 'Drawn 1')
})

test('aHandlerThatCameLaterIsCalled', async () => {
  const run = await started(code, 2)
  run.press(run.find('Card', 'Main'), 'onFold', 'closed')
  await run.settle()
  assert.deepEqual(run.logs, ['Folded CLOSED'])
})

// A use the types couldn't see, such as one behind any, is refused as that Bifrost would, in the
// words for a block, a prop or a value it has never heard of.
describe('whatThePlayedBifrostHasntGotIsRefused', () => {
  const panel = [
    ['create', 1, 'Panel', { id: 'main' }],
    ['append', 0, 1],
  ]
  const inPanel = (type: string, props: object, words?: string) => [
    ...panel,
    ['create', 2, type, props],
    ...(words === undefined
      ? []
      : [
          ['text', 3, words],
          ['append', 2, 3],
        ]),
    ['append', 1, 2],
  ]
  const unknown = "this version of Bifrost doesn't have"
  // Everything the real one takes, as the refusals list it.
  const list = new Intl.ListFormat('en-GB')
  const takes = (names: Iterable<string>) => `as it only takes ${list.format(names)}`
  const onCard = takes(Object.keys(blocks.Card.props))
  const tones = blocks.Badge.props.tone.values
  const rows: [string, number, unknown[][], string][] = [
    ['a block', 2, inPanel('Ribbon', {}), `Op 2 makes a "Ribbon", which is a block ${unknown}`],
    [
      'a prop',
      2,
      inPanel('Card', { motto: 'today' }),
      `Card node 2 has a prop ${unknown}, "motto", ${onCard}`,
    ],
    [
      'the only prop',
      2,
      inPanel('Toolbar', { motto: 'today' }),
      `Toolbar node 2 has a prop ${unknown}, "motto", as it takes no props`,
    ],
    [
      'a prop of a later block',
      3,
      inPanel('Ribbon', { inset: true }),
      `Ribbon node 2 has a prop ${unknown}, "inset", as it only takes width`,
    ],
    [
      'a choice',
      3,
      inPanel('Badge', { tone: 'festive' }),
      `Badge node 2: tone "festive" is a value ${unknown}, ${takes(tones)}`,
    ],
    [
      'an icon',
      3,
      inPanel('EmptyState', { title: 'None', icon: 'kite' }),
      `EmptyState node 2: icon "kite" is a value ${unknown}, ${takes(icons)}`,
    ],
    [
      'children',
      3,
      inPanel('Loading', {}, 'Nearly there'),
      "Loading node 2 can't hold anything, so the text node 3 can't go in it",
    ],
  ]
  test.each(rows)('%s', (_name, since, ops, line) => {
    const check = (ui?: number) => new testing.BatchChecker(['main'], undefined, ui).check(ops)
    assert.deepEqual(check(since - 1), [line])
    assert.deepEqual(check(since), [])
    assert.deepEqual(check(), [])
  })

  test('inAModule', async () => {
    const files = {
      'src/module.tsx': `import { Card, Panels, render } from '@bifrost-modules/module-framework'
const props = JSON.parse('{ "motto": "today" }')
render(<Panels panels={{ main: () => <Card {...props} /> }} />)
`,
    }
    const root = laterModule(workspace, 'hidden', { from: fixture, files })
    const hidden = await bundle({ root })
    assert.deepEqual((await started(hidden, 2)).refusals, [])
    for (const ui of [1, 'none'] as const) {
      assert.deepEqual((await started(hidden, ui)).refusals, [
        `Card node 1 has a prop ${unknown}, "motto", ${onCard}`,
      ])
    }
  })
})

// A block is a string and drops out of a bundle by itself, and a later one is worked out as the
// module starts, so the bundler has to be told that it can go too.
test('aLaterBlockNobodyDrawsIsntInTheBundle', async () => {
  const files = {
    'src/module.tsx': `import { Card, Panels, render } from '@bifrost-modules/module-framework'
render(<Panels panels={{ main: () => <Card title="Build" /> }} />)
`,
  }
  const plain = await bundle({ root: laterModule(workspace, 'plain', { from: fixture, files }) })
  assert.match(plain, /["'`]Card["'`]/)
  assert.doesNotMatch(plain, /["'`]Ribbon["'`]/)
})

// React only says that something was undefined, in a link to its site, so the harness says what.
test('aLaterBlockDrawnWhereItIsntThereIsNamed', async () => {
  const files = {
    'src/module.tsx': `import { Panels, render, Ribbon } from '@bifrost-modules/module-framework'
render(<Panels panels={{ main: () => <Ribbon /> }} />)
`,
  }
  const root = laterModule(workspace, 'undefined-block', { from: fixture, files })
  const unguarded = await bundle({ root })
  assert.deepEqual((await started(unguarded, 2)).errors, [])
  const { errors } = await started(unguarded, 1)
  assert.equal(errors.length, 1)
  assert.match(errors[0] ?? '', /^Uncaught render error Error: Minified React error #130;/)
  assert.ok(
    errors[0]?.endsWith(
      ' The Bifrost this run plays has Blocks 1, so it has no Ribbon (Blocks 2), and a block it ' +
        "hasn't got is undefined. Test for it first, as in `Ribbon ? <Ribbon /> : null`, or " +
        'require the revision that brought it.',
    ),
    errors[0],
  )
})
