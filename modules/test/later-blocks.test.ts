// A later block, prop, handler, choice, icon and children, all the way through, as an author meets
// them: made up in the protocol's spec (protocol/test/later-ui.ts), generated, built by the
// framework's own build script, packed as npm gets it and installed as a copy in a module's
// node_modules. Then the module's own commands say what's too new for its manifest and what brought
// it, fix raises the minimum and puts the editor right, and the harness plays each Bifrost with what
// was built. A module that asks first runs on all of them, and one written today, built with today's
// SDK or the later one, draws the same wherever it runs. Nothing real has come later yet, so this is
// what holds the parts together until something does. Vitest runs this file as it is:
// pnpm exec vitest run test/later-blocks.test.ts, from modules/.
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { afterAll, beforeAll, describe, test } from 'vitest'

import { catalogue } from '../framework/src/client/generated/catalogue.ts'
import { laterUIFiles } from '../protocol/test/later-ui.ts'
import { closedEnvironment } from './pack-first.ts'

type Testing = typeof import('../framework/src/testing/index.ts')

const modules = join(import.meta.dirname, '..')
const framework = join(modules, 'framework')
const specifier = '@bifrost-modules/module-framework'
const env = closedEnvironment()
let temp = ''
let testing: Testing

const run = (command: string, args: readonly string[], cwd: string) =>
  execFileSync(command, args, { cwd, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

// The package with the generated files of the made-up ui in place of its own, built by its own
// script and packed. Everything else is the framework's as it stands.
function packLater(): string {
  const later = join(temp, 'framework')
  const has = ['src', 'tools', 'guides', 'recipes', 'package.json', 'AGENTS.md', 'README.md']
  const settings = ['build', 'build-node', 'module'].map(name => `tsconfig.${name}.json`)
  for (const name of [...has, 'tsconfig.json', ...settings]) {
    cpSync(join(framework, name), join(later, name), { recursive: true })
  }
  for (const name of ['tsconfig.base.json', 'tsconfig.node.json']) {
    cpSync(join(modules, name), join(temp, name))
  }
  symlinkSync(join(modules, 'node_modules'), join(temp, 'node_modules'))
  symlinkSync(join(framework, 'node_modules'), join(later, 'node_modules'))
  const generated = 'modules/framework/'
  for (const [path, text] of laterUIFiles()) {
    if (path.startsWith(generated)) writeFileSync(join(later, path.slice(generated.length)), text)
  }
  const { scripts } = JSON.parse(readFileSync(join(later, 'package.json'), 'utf8'))
  const build = String(scripts.build).replace('pnpm reference', scripts.reference)
  const path = `${join(modules, 'node_modules', '.bin')}:${process.env.PATH}`
  const built = spawnSync('sh', ['-c', build], {
    cwd: later,
    env: { ...env, PATH: path },
    encoding: 'utf8',
  })
  assert.equal(built.status, 0, `${built.stdout}${built.stderr}`)
  run('pnpm', ['pack', '--pack-destination', temp], later)
  return join(temp, 'bifrost-modules-module-framework-0.0.0.tgz')
}

// Building and packing takes a few seconds on a quiet machine and several times that under load, so
// two minutes only stops a hang.
beforeAll(async () => {
  temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-later-blocks-')))
  run('tar', ['-xzf', packLater()], temp)
  testing = await import(pathToFileURL(join(temp, 'package', 'lib', 'testing', 'index.js')).href)
}, 120_000)

afterAll(() => {
  if (temp !== '') rmSync(temp, { recursive: true, force: true })
})

interface Module {
  readonly root: string
  write(path: string, text: string): void
  manifest(fields: Readonly<Record<string, unknown>>): void
}

const panels = (icon: string) => [{ id: 'main', title: 'Main', icon }]
const plain = { framework: 1, id: 'later', name: 'Later', version: '1.0.0', panels: panels('list') }

// A module with the packed SDK as a copy of its own, as pnpm or npm would install it, beside the
// tools it brings, or with the framework as it is today.
function module(name: string, source: string, sdk = join(temp, 'package')): Module {
  const root = join(temp, name)
  const installed = join(root, 'node_modules', specifier)
  mkdirSync(dirname(installed), { recursive: true })
  if (sdk === framework) symlinkSync(framework, installed)
  else cpSync(sdk, installed, { recursive: true })
  for (const tool of ['react', 'react-reconciler', 'typescript', 'vite']) {
    symlinkSync(
      realpathSync(join(framework, 'node_modules', tool)),
      join(root, 'node_modules', tool),
    )
  }
  mkdirSync(join(root, 'node_modules', '@types'))
  const types = join('node_modules', '@types', 'react')
  symlinkSync(realpathSync(join(modules, types)), join(root, types))
  cpSync(join(modules, 'create-module', 'template', 'tsconfig.json'), join(root, 'tsconfig.json'))
  const write = (path: string, text: string) => {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  const manifest = (fields: Readonly<Record<string, unknown>>) =>
    write('bifrost-module.json', `${JSON.stringify({ ...plain, ...fields }, null, 2)}\n`)
  const dependencies = { [specifier]: '0.0.0', react: '19.3.1' }
  write('package.json', JSON.stringify({ name, private: true, type: 'module', dependencies }))
  write('src/module.tsx', source)
  manifest({})
  return { root, write, manifest }
}

// biome-ignore lint/suspicious/noExplicitAny: a test reads whatever the document holds
type Json = any

function command(root: string, ...args: string[]): { status: number | null; json: Json } {
  const cli = join(root, 'node_modules', specifier, 'lib', 'cli.js')
  const all = [cli, ...args, '--json']
  const ran = spawnSync(process.execPath, all, { cwd: root, env, encoding: 'utf8' })
  assert.notEqual(ran.stdout, '', ran.stderr)
  return { status: ran.status, json: JSON.parse(ran.stdout) }
}

// What an editor would show, by tsc.
const editor = (root: string) =>
  spawnSync(join(modules, 'node_modules', '.bin', 'tsc'), ['-p', '.', '--pretty', 'false'], {
    cwd: root,
    env,
    encoding: 'utf8',
  }).stdout

const built = (root: string) => {
  const { status, json } = command(root, 'build')
  assert.equal(status, 0, JSON.stringify(json, null, 2))
  return readFileSync(join(root, 'dist', 'module.js'), 'utf8')
}

// Everything but ui is as it is today, so only the blocks tell the Bifrosts apart.
const today = Object.fromEntries(
  Object.entries(catalogue.capabilities).map(([name, { revision }]) => [name, revision]),
)
type Played = 1 | 2 | 3 | 'none'
const every: readonly Played[] = ['none', 1, 2, 3]

// What a module's code draws on the Bifrost played, one line a block with a handler as its name,
// and what that Bifrost refused.
async function drawn(code: string, ui: Played, fields: Readonly<Record<string, unknown>> = {}) {
  const inventory = ui === 'none' ? ui : testing.inventoryAt({ ...today, ui })
  const ran = testing.runModule(code, { manifest: { ...plain, ...fields }, inventory })
  await ran.settle()
  const lines = (shown: ReturnType<typeof ran.tree>, indent = ''): string[] =>
    shown.flatMap(each => {
      if (typeof each === 'string') return [`${indent}${each}`]
      const props = Object.entries(each.props)
        .sort(([one], [other]) => (one < other ? -1 : 1))
        .map(([name, value]) => (typeof value === 'object' ? name : `${name}=${value}`))
      return [`${indent}${[each.type, ...props].join(' ')}`, ...lines(each.children, `${indent}  `)]
    })
  assert.deepEqual(ran.errors, [])
  return { lines: lines(ran.tree()), refusals: ran.refusals, ran }
}

const imports = `import { ${[
  'Badge',
  'Button',
  'Card',
  'ifSupported',
  'Loading',
  'Panels',
  'Ribbon',
  'render',
  'Stack',
].join(', ')} } from '${specifier}'
const fold = (state: string) => console.log(state)
`
const main = (inside: string) => `
render(<Panels panels={{ main: () => <Stack>${inside}</Stack> }} />)
`

describe('aModuleThatUsesWhatsLater', () => {
  const uses = `${imports.replace("'ifSupported', ", '').replace('ifSupported, ', '')}${main(`
  <Ribbon width={2} />
  <Card title="Build" motto="today" onFold={fold} />
  <Badge tone="festive">New</Badge>
  <Button icon="kite" label="Fly" />
  <Loading>Nearly</Loading>
`)}`
  const all = [
    'Panel id=main',
    '  Stack',
    '    Ribbon width=2',
    '    Card motto=today onFold title=Build',
    '    Badge tone=festive',
    '      New',
    '    Button icon=kite label=Fly',
    '    Loading',
    '      Nearly',
  ]

  test('isToldWhatEachNeedsAndMovesOnWithFix', async () => {
    const { root, manifest } = module('uses', uses)
    manifest({ panels: panels('kite') })
    const refused = command(root, 'build')
    assert.equal(refused.status, 1)
    assert.ok(!existsSync(join(root, 'dist')), 'a refused build writes nothing')
    const found = refused.json.diagnostics.map((each: Json) =>
      [each.code, each.item, each.introduced, each.panel, each.reference].filter(Boolean).join(' '),
    )
    assert.deepEqual(found.sort(), [
      'BF-CAP-001 Badge.tone.festive 3 Badge',
      'BF-CAP-001 Card.motto 2 Card',
      'BF-CAP-001 Card.onFold 2 Card',
      'BF-CAP-001 Loading.children 3 Loading',
      'BF-CAP-001 Ribbon 2 Ribbon',
      'BF-CAP-001 icons.kite 3 Button',
      'BF-CAP-001 icons.kite 3 main IconName',
    ])

    // The reference it's sent to says when each came, and that this module may be without it.
    const { json: block } = command(root, 'inspect', 'Ribbon')
    assert.equal(block.entry.since, 2)
    assert.deepEqual(block.availability, {
      guaranteedByMinimum: false,
      minimumRevision: 1,
      minimumSource: 'baseline',
    })
    const { json: card } = command(root, 'inspect', 'Card')
    assert.deepEqual([card.entry.since, card.entry.props.title.since], [undefined, undefined])
    assert.deepEqual([card.entry.props.motto.type, card.entry.props.motto.since], ['string', 2])
    assert.ok(card.entry.related.includes('ifSupported'))
    const { json: badge } = command(root, 'inspect', 'Badge')
    assert.deepEqual(badge.entry.props.tone.choicesSince, { festive: 3 })
    const { json: icons } = command(root, 'inspect', 'IconName')
    assert.deepEqual(icons.entry.choicesSince, { kite: 3 })

    assert.match(editor(root), /error TS/)
    const fixed = command(root, 'fix', '--require', 'ui@3', '--apply')
    assert.equal(fixed.status, 0, JSON.stringify(fixed.json, null, 2))
    assert.deepEqual(
      fixed.json.changes.map((each: Json) => each.file),
      ['src/requires.d.ts', 'bifrost-module.json'],
    )
    assert.equal(editor(root), '')

    // It says so to Bifrost too, so one without all of it never starts the module.
    const code = built(root)
    const fields = { requires: { ui: 3 } }
    const { lines, refusals, ran } = await drawn(code, 3, fields)
    assert.deepEqual([lines, refusals], [all, []])
    ran.press(ran.find('Card', 'Build'), 'onFold', 'closed')
    assert.deepEqual(ran.logs, ['closed'])
    for (const ui of ['none', 1, 2] as const) {
      const { lines, ran } = await drawn(code, ui, fields)
      const needs = `later 1.0.0 incompatible. Requires ui@3 (available: ${ui}).`
      const says = ui === 'none' ? /requires/ : new RegExp(`^${RegExp.escape(needs)}$`)
      assert.deepEqual([lines, ran.logs.length], [[], 1])
      assert.match(ran.logs[0] ?? '', says)
    }
  })

  // Behind any there's nothing for a build to see, so it's the Bifrost that has to say no.
  test('isRefusedByTheBifrostWhenTheBuildCouldntSee', async () => {
    const hidden = `import { Card, Panels, render } from '${specifier}'
const props = JSON.parse('{ "motto": "today" }')
${main('<Card title="Build" {...props} />').replace('<Stack>', '').replace('</Stack>', '')}`
    const code = built(module('hidden', hidden).root)
    for (const ui of every) {
      const { refusals } = await drawn(code, ui)
      assert.equal(refusals.length, ui === 2 || ui === 3 ? 0 : 1, `${ui}: ${refusals}`)
    }
  })

  test('runsEverywhereWhenItAsksFirst', async () => {
    const asks = `${imports}${main(`
  {Ribbon ? <Ribbon width={2} /> : <Card title="No ribbon" />}
  <Card title="Build" {...ifSupported(Card, { motto: 'today', onFold: fold })} />
  <Badge tone="accent" {...ifSupported(Badge, { tone: 'festive' })}>New</Badge>
  <Button icon="plus" label="Fly" {...ifSupported(Button, { icon: 'kite' })} />
  <Loading {...ifSupported(Loading, { children: 'Nearly' })} />
`)}`
    const { root } = module('asks', asks)
    const code = built(root)
    assert.equal(editor(root), '')
    const [panel, stack, , , badge, words, button, loading, nearly] = all
    const without = [
      ...[panel, stack, '    Card title=No ribbon', '    Card title=Build'],
      ...['    Badge tone=accent', words, '    Button icon=plus label=Fly', loading],
    ]
    const some = [
      ...all.slice(0, 4),
      ...['    Badge tone=accent', words, '    Button icon=plus label=Fly', loading],
    ]
    const expected = { none: without, 1: without, 2: some, 3: all }
    assert.deepEqual(all.slice(4), [badge, words, button, loading, nearly])
    for (const ui of every) {
      const { lines, refusals } = await drawn(code, ui)
      assert.deepEqual([lines, refusals], [expected[ui], []], `ui ${ui}`)
    }
  })
})

// What's already out there: a module built before any of it, and the same source built after.
test('aModuleFromTodayDrawsTheSameOnEveryBifrost', async () => {
  const source = readFileSync(join(framework, 'recipes', 'minimal', 'src', 'module.tsx'), 'utf8')
  const before = built(module('before', source, framework).root)
  const after = built(module('after', source).root)
  const { lines } = await drawn(before, 1)
  assert.ok(lines.length > 2, lines.join('\n'))
  for (const code of [before, after]) {
    for (const ui of every) {
      const played = await drawn(code, ui)
      assert.deepEqual([played.lines, played.refusals], [lines, []], `ui ${ui}`)
    }
  }
})
