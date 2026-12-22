// That a build finds a block, a prop, a choice or an icon that came later than the Bifrost the
// module promises to run on, however it's written, says so once with the revision that brought it,
// and says nothing of a module that has none, all for one more check, however many revisions there
// have been. The SDK is made from 200 of them by the real generator (later-uses.ts), as nothing
// real has come later yet. It counts checks and times nothing. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-uses.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { afterAll, afterEach, beforeAll, describe, expect, test, vi } from 'vitest'

import { CompilerSession } from '../src/build/compiler/adapter.ts'
import type { Catalogue, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import {
  catalogueFrom,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../src/build/compiler/index.ts'
import type { LaterUI } from '../src/build/compiler/later.ts'
import { plan } from '../src/eir/index.ts'
import { formatText } from '../src/format.ts'
import { laterModule } from './later-options.ts'
import { today } from './later-ui.ts'
import { expected, fixture, historyWorkspace } from './later-uses.ts'
import { manifest } from './temp-module.ts'

const latest = 200
let workspace = ''
let catalogue: Catalogue

// Building the SDK takes a few seconds on a quiet machine and several times that under load, so
// 60 s only stops a hang.
beforeAll(async () => {
  workspace = historyWorkspace(latest)
  const generated = join(workspace, 'framework/lib/client/generated/catalogue.js')
  catalogue = catalogueFrom((await import(generated)).catalogue)
}, 60_000)

afterEach(() => {
  vi.restoreAllMocks()
})

afterAll(() => {
  if (workspace !== '') rmSync(workspace, { recursive: true, force: true })
})

let made = 0
const module = (files: Readonly<Record<string, string>>, requires?: { readonly ui: number }) => {
  made += 1
  const root = laterModule(workspace, `module-${made}`, { from: fixture })
  rmSync(join(root, 'src'), { recursive: true })
  writeFileSync(join(root, 'bifrost-module.json'), JSON.stringify(manifest({ requires })))
  return write(root, { 'src/module.tsx': 'export {}\n', ...files })
}

function write(root: string, files: Readonly<Record<string, string>>): string {
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  return root
}

const against = (its = catalogue) => new ModuleCompiler({ catalogue: its, sdk: frameworkSdk })

async function check(root: string, its?: Catalogue): Promise<readonly ModuleDiagnostic[]> {
  using compiler = against(its)
  return (await compiler.check({ root })).diagnostics
}

// The revisions a check goes on to look at, in the order it asks for their declarations, with
// something to do as it does.
function laterChecks(meanwhile = () => {}): number[] {
  const asked: number[] = []
  const watched = (later: LaterUI | undefined) =>
    later && {
      ...later,
      at: (revision: number) => {
        asked.push(revision)
        meanwhile()
        return later.at(revision)
      },
    }
  const { diagnostics, derive } = CompilerSession.prototype
  vi.spyOn(CompilerSession.prototype, 'diagnostics').mockImplementation(function (
    this: CompilerSession,
    uses,
    later,
  ) {
    return diagnostics.call(this, uses, watched(later))
  })
  vi.spyOn(CompilerSession.prototype, 'derive').mockImplementation(function (
    this: CompilerSession,
    declarations,
    wanted,
  ) {
    return derive.call(this, declarations, { ...wanted, later: watched(wanted?.later) })
  })
  return asked
}

// A diagnostic as a fixture's line says it (expected).
function said(each: ModuleDiagnostic): string {
  const place = `${each.file}:${each.line}`
  if (each.code !== 'BF-CAP-001' || each.capability !== 'ui') return `${place} ${each.code}`
  return `${place} ${each.code} ${each.introduced} ${'item' in each ? each.item : 'something'}`
}

const imports = "import { Badge, Card, Ribbon } from '@bifrost-modules/module-framework'\n"

describe('everyUse', () => {
  // The other lane's fixtures say when tsc stops minding a line and not what it's about.
  const named = 'uses.tsx'
  const others = ['existing.tsx', 'forgot.tsx', 'guards.tsx', 'raising.tsx']
  let root = ''

  beforeAll(() => {
    const read = (name: string) => readFileSync(join(fixture, name), 'utf8')
    root = module({
      ...Object.fromEntries([named, ...others].map(name => [`src/${name}`, read(name)])),
      ...today,
      'node_modules/draws-later/package.json':
        '{ "name": "draws-later", "version": "1.0.0", "type": "module", "types": "index.d.ts" }',
      'node_modules/draws-later/index.d.ts': `import type { ReactNode } from 'react'
import type { CardProps } from '@bifrost-modules/module-framework'
export declare const Box: (props: CardProps) => ReactNode
export declare const DrawsRibbon: () => ReactNode
`,
    })
  })

  test('isFoundAtEachFloor', async () => {
    using compiler = against()
    const asked = laterChecks()
    for (const ui of [1, 2, 3]) {
      asked.length = 0
      const { diagnostics } =
        ui === 1
          ? await compiler.check({ root })
          : await compiler.simulate({ root }, { requires: { ui } })
      const found = (name: string) =>
        diagnostics.filter(each => each.file === `src/${name}`).map(said)
      expect(found(named).sort(), `${named} at ${ui}`).toEqual(expected(named, ui).sort())
      for (const name of others) {
        const lines = found(name).map(line => line.replace(/(BF-CAP-001 \d+) .+$/, '$1'))
        const wanted = expected(name, ui).map(line => line.replace(/(BF-CAP-001 \d+) .+$/, '$1'))
        expect(lines.sort(), `${name} at ${ui}`).toEqual(wanted.sort())
      }
      // The latest once, and then halving, which 200 revisions are 8 halves of.
      expect(asked[0]).toBe(latest)
      expect(asked.length).toBeLessThanOrEqual(1 + 8)
      expect(new Set(asked).size).toBe(asked.length)
    }
  })
})

// Below the revision that brought a prop, its type is one that refuses everything and says so,
// which is no help with a value that would be wrong on any Bifrost.
test('aMistakeOnSomethingLaterIsToldAsTheLatestTypesTellIt', async () => {
  const source = `${imports.replace('Ribbon', 'Loading')}export const a = <Card motto={3} />
export const b = <Loading><Card title="x" /></Loading>
export const c = <Card motto={3} title={4} />
export const d = <Card title={5} motto="x" />
export const e = <Card {...{ motto: 3 }} />
`
  const found = await check(module({ 'src/module.tsx': source }))
  const number = "TS2322 Type 'number' is not assignable to type 'string'."
  expect(
    found.map(each => `${each.line} ${'message' in each ? `${each.code} ${each.message}` : ''}`),
  ).toEqual([
    `2 ${number}`,
    "3 TS2322 Type 'Element' is not assignable to type 'TextChildren'.",
    `4 ${number}`,
    `4 ${number}`,
    `5 ${number}`,
    '5 ',
    "6 TS2322 Type '{ motto: number; }' is not assignable to type 'CardProps'.\n" +
      "  Types of property 'motto' are incompatible.\n" +
      "    Type 'number' is not assignable to type 'string'.",
  ])
})

// It starts with the same check, so it has to get past an error that's on the word return.
test('fixRaisesTheMinimumForWhatAFunctionReturns', async () => {
  const root = module({
    'src/module.tsx': `import type { BadgeProps } from '@bifrost-modules/module-framework'
export function toneOf(won: boolean): BadgeProps['tone'] {
  if (won) return 'festive'
  return 'neutral'
}
`,
  })
  const remedy = { remedy: 'raise-minimum', capability: 'ui', revision: 3 } as const
  const planned = await plan({ root }, remedy, { catalogue, sdk: frameworkSdk })
  assert.equal(planned.outcome, 'planned', JSON.stringify(planned))
  const changed = planned.outcome === 'planned' ? planned.changes.map(({ file }) => file) : []
  expect(changed).toEqual(['src/requires.d.ts', 'bifrost-module.json'])
})

describe('checks', () => {
  // The real SDK, by a catalogue where nothing has come later.
  test('areTheSameAsEverWhileNothingIsLater', async () => {
    const { later: _, ...its } = frameworkCatalogue
    const asked = laterChecks()
    const root = module({
      'src/module.tsx': `${imports.replace(', Ribbon', '')}export const a = <Card title={3} />
// @ts-ignore
export const b = <Badge tone="festive">x</Badge>
`,
    })
    rmSync(join(root, 'node_modules/@bifrost-modules/module-framework'))
    cpSync(
      join(import.meta.dirname, '..'),
      join(root, 'node_modules/@bifrost-modules/module-framework'),
      {
        recursive: true,
        filter: source =>
          !source.includes('/framework/node_modules') && !source.includes('/framework/test'),
      },
    )
    const found = await check(root, its)
    expect(found.map(each => each.code)).toEqual(['TS2322'])
    expect(asked).toEqual([])
  })

  test.each([
    { how: 'a clean module', source: 'export const a = <Card title="x" />', asks: [] },
    { how: 'a later use', source: 'export const a = <Card motto="x" />', asks: [latest] },
    {
      how: "a mistake that's nobody else's",
      source: 'export const a = <Card title={3} />',
      asks: [latest],
    },
  ])('goOnlyAsFarAsTheyHaveTo, $how', async ({ source, asks }) => {
    const asked = laterChecks()
    await check(module({ 'src/module.tsx': imports + source }))
    expect(asked).toEqual(asks)
  })

  // Everything an author starts from, as one module, which has every permission they ask for
  // between them. The host check's demo reads one of the framework's sources by its path.
  test('findNothingInTheRecipesTheStartersAndTheHostChecks', async () => {
    const asked = laterChecks()
    const modules = join(import.meta.dirname, '..', '..')
    const folders = {
      minimal: 'framework/recipes/minimal/src',
      monitor: 'framework/recipes/monitor/src',
      notes: 'framework/recipes/notes/src',
      'slack-reader': 'framework/recipes/slack-reader/src',
      'starter-minimal': 'create-module/template/starters/minimal/src',
      'starter-notes': 'create-module/template/starters/notes/src',
      'host-check': 'host-check/src',
    }
    const root = module({})
    for (const [name, from] of Object.entries(folders)) {
      cpSync(join(modules, from), join(root, 'src', name), { recursive: true })
    }
    // The host check's modules import by .ts, as the framework's own do.
    const settings = {
      extends: './tsconfig.scaffold.json',
      compilerOptions: { allowImportingTsExtensions: true },
      include: ['src'],
    }
    const text = 'framework/src/text.ts'
    write(root, { [text]: readFileSync(join(modules, text), 'utf8') })
    const permissions = catalogue.permissions.map(({ id }) => ({ id, reason: 'For the tests.' }))
    write(root, {
      'bifrost-module.json': JSON.stringify(manifest({ permissions })),
      'tsconfig.scaffold.json': readFileSync(join(root, 'tsconfig.json'), 'utf8'),
      'tsconfig.json': JSON.stringify(settings),
    })
    expect(await check(root)).toEqual([])
    expect(asked).toEqual([])
  })
})

// A global that rests on a bare import is worked out once, from what the module's sure of, so a
// second look, or a higher minimum, neither loses its warning nor gives it twice.
test('aSecondLookLeavesTheOtherWarningsAsTheyAre', async () => {
  const root = module({
    'src/module.tsx': `import 'raf-poly'
import type { Web } from 'uses-web'
${imports}export const web: Web | undefined = undefined
requestAnimationFrame(() => {})
export const a = <Card motto="x" />
// @ts-ignore
requestAnimationFrame(() => {})
`,
    'node_modules/raf-poly/package.json': '{ "name": "raf-poly", "main": "index.js" }',
    'node_modules/raf-poly/index.js': 'globalThis.requestAnimationFrame = () => 0\n',
    'node_modules/uses-web/package.json': '{ "name": "uses-web", "types": "index.d.ts" }',
    'node_modules/uses-web/index.d.ts':
      '/// <reference lib="dom" />\nexport type Web = typeof requestAnimationFrame\n',
  })
  using compiler = against()
  const asked = laterChecks()
  const globals = (found: readonly ModuleDiagnostic[]) =>
    found.filter(each => each.code === 'BF-CAP-009')
  const { diagnostics } = await compiler.check({ root })
  const later = diagnostics.filter(each => each.code === 'BF-CAP-001').map(said)
  expect(later).toEqual(['src/module.tsx:6 BF-CAP-001 2 Card.motto'])
  expect(asked).toEqual([latest])
  expect(globals(diagnostics).map(each => each.line)).toEqual([5, 8])
  const raised = await compiler.simulate({ root }, { requires: { ui: latest } })
  expect(globals(raised.diagnostics)).toEqual(globals(diagnostics))
  expect(raised.diagnostics.filter(each => each.code === 'BF-CAP-001')).toEqual([])
})

// An author saves while a check runs, so the module on disk isn't the one the first look saw. If
// the second read it again, a mistake put right in between would be gone from it, and so would look
// like a later use.
describe('aSaveBetweenTheTwoLooks', () => {
  const before = {
    'src/module.tsx': `${imports}export const a = <Card motto="x" />
export const b = <Card title={3} />
`,
    'src/words.ts':
      "// @ts-ignore\nexport const words: number = 'x'\nexport const more: number = 'x'\n",
  }
  const after = {
    'src/module.tsx': 'export const a = 1\nexport const b = 2\n',
    'src/words.ts': 'export const words = 1\nexport const more = 1\n',
    'src/new.ts': "export const n: number = 'x'\n",
  }
  const found = [
    'src/module.tsx:2 BF-CAP-001 2 Card.motto',
    'src/module.tsx:3 TS2322',
    'src/words.ts:3 TS2322',
  ]

  test('changesNothingACheckSays', async () => {
    const root = module(before)
    const asked = laterChecks(() => void write(root, after))
    expect((await check(root)).map(said).sort()).toEqual(found)
    expect(asked).toEqual([latest])
  })

  test('changesNothingAPreviewSays', async () => {
    const root = module(before)
    using compiler = against()
    await compiler.check({ root })
    const asked = laterChecks(() => void write(root, after))
    const { diagnostics } = await compiler.simulate({ root }, { requires: { slack: 1 } })
    expect(diagnostics.map(said).sort()).toEqual(found)
    expect(asked).toEqual([latest])
  })
})

// What a project can do to the SDK's types, on purpose or not, to make a later use look right. The
// build goes by the manifest, so telling the editor more changes nothing for it.
describe('aLooserSDK', () => {
  const sdk = "'@bifrost-modules/module-framework'"
  const uses = `${imports}export const a = <Ribbon />
export const b = <Card motto="x" />
export const c = <Badge tone="festive">x</Badge>
`
  const all = [
    'src/module.tsx:2 BF-CAP-001 2 Ribbon',
    'src/module.tsx:3 BF-CAP-001 2 Card.motto',
    'src/module.tsx:4 BF-CAP-001 3 Badge.tone.festive',
  ]
  const claims = `import ${sdk}
declare module ${sdk} {
  interface GuaranteedRevisions {
    ui: 1 | 2 | 3
  }
}
`
  const inside = (path: string, says: string) => `import ${sdk}
declare module '../node_modules/@bifrost-modules/module-framework/lib/${path}' {
  ${says}
}
`
  const moduleWith = (files: Readonly<Record<string, string>>, copied: boolean) => {
    const root = module({ 'src/module.tsx': uses, ...files })
    if (copied) {
      const installed = join(root, 'node_modules/@bifrost-modules/module-framework')
      rmSync(installed)
      for (const name of ['lib', 'package.json', 'tsconfig.module.json']) {
        cpSync(join(workspace, 'framework', name), join(installed, name), { recursive: true })
      }
    }
    return root
  }
  const linkedAndCopied = [
    { install: 'linked', copied: false },
    { install: 'copied', copied: true },
  ]

  test.each(linkedAndCopied)('isStillHeldToTheManifest, $install', async ({ copied }) => {
    const root = moduleWith(
      {
        'src/requires.d.ts': claims,
        'src/claims.ts': `${claims}import 'claims'\nexport {}\n`,
        'src/props.d.ts': `import ${sdk}
declare module ${sdk} {
  interface CardProps {
    motto?: string
  }
}
`,
        'node_modules/claims/package.json':
          '{ "name": "claims", "version": "1.0.0", "type": "module", "types": "index.d.ts" }',
        'node_modules/claims/index.d.ts': claims,
      },
      copied,
    )
    expect((await check(root)).map(said).sort()).toEqual(all)
  })

  // The same by the SDK's own files, which nobody is told of. Giving Block a signature that takes
  // anything works where the install is the module's own copy, as it does for tsc, and it's as
  // deliberate as a cast to any. The block itself is still found.
  test.each(linkedAndCopied)('isStillHeldToItByItsOwnFiles, $install', async ({ copied }) => {
    const reach = inside('client/module-client.js', 'type GuaranteedUI = 3')
    const root = moduleWith({ 'src/inside.d.ts': reach }, copied)
    const found = (await check(root)).map(said)
    expect(found.filter(line => line.startsWith('src/module.tsx')).sort()).toEqual(all)
  })

  test.each(linkedAndCopied)('onlyGivesWayToBlockItself, $install', async ({ copied }) => {
    const any = '(props: any): any'
    const reach = inside('blocks/later.js', `interface Block<N extends string, Props> { ${any} }`)
    const root = moduleWith({ 'src/inside.d.ts': reach }, copied)
    const found = (await check(root)).map(said).sort()
    expect(found).toEqual(copied ? ['src/module.tsx:2 BF-CAP-001 2 something'] : all)
  })
})

// A panel's icon is in the manifest, where no type sees it.
test('aPanelsIconThatCameLaterIsFoundInTheManifest', async () => {
  const its = { ...catalogue, later: { ...catalogue.later, 'icons.list': 5 } }
  const root = module({})
  using compiler = against(its)
  const { diagnostics } = await compiler.check({ root })
  expect(diagnostics).toEqual([
    {
      code: 'BF-CAP-001',
      capability: 'ui',
      item: 'icons.list',
      icon: 'list',
      panel: 'main',
      minimum: 1,
      introduced: 5,
      source: 'baseline',
      manifest: 'bifrost-module.json',
      file: 'bifrost-module.json',
      line: null,
      column: null,
      fixes: ['raise-minimum'],
    },
  ])
  const raised = await compiler.simulate({ root }, { requires: { ui: 5 } })
  expect(raised.diagnostics).toEqual([])
})

test('eachKindIsPutInAnAuthorsWords', async () => {
  const root = module({
    'src/module.tsx': `import type {
  BadgeProps, CardProps, IconName,
} from '@bifrost-modules/module-framework'
import { Badge, Button, Card, Ribbon } from '@bifrost-modules/module-framework'
export const block = <Ribbon />
export const prop = <Card motto="x" />
export const choice = <Badge tone="festive">x</Badge>
export const icon = <Button icon="kite" label="x" />
export const something: CardProps['motto'] = 'x'
export const looks: Record<string, BadgeProps['tone']> = { on: 'festive', off: 'neutral' }
export const icons = (): IconName => 'kite'
`,
  })
  const diagnostics = await check(root)
  assert.equal(diagnostics.length, 7)
  const { capabilities } = catalogue
  const said = diagnostics.map(each =>
    formatText({ diagnostics: [each] }, { capabilities })
      .split('\n')
      .map(line => line.trim()),
  )
  const needs = (what: string, ui: number) =>
    `BF-CAP-001: ${what} Blocks ${ui}. This module guarantees Blocks 1.`
  const see = (name: string) => `See bifrost-module inspect ${name}`
  assert.deepEqual(said, [
    [
      `src/module.tsx:5:23 - ${needs('Ribbon requires', 2)}`,
      'Check Ribbon before you draw it, as in Ribbon ? <Ribbon /> : null. Inside a callback, ' +
        'check it there or put it in a constant first.',
      see('Ribbon'),
    ],
    [
      `src/module.tsx:6:27 - ${needs("Card's motto requires", 2)}`,
      'Write {...ifSupported(Card, { motto })} on the Card instead, which gives nothing on an ' +
        'older Bifrost.',
      see('Card'),
    ],
    [
      `src/module.tsx:7:30 - ${needs("Badge's festive tone requires", 3)}`,
      'Keep one every Bifrost has on the Badge, and after it write ' +
        '{...ifSupported(Badge, { tone })}.',
      see('Badge'),
    ],
    [
      `src/module.tsx:8:29 - ${needs('The kite icon requires', 3)}`,
      'Keep one every Bifrost has on the Button, and after it write ' +
        '{...ifSupported(Button, { icon })}.',
      see('Button'),
    ],
    [
      `src/module.tsx:9:35 - ${needs('This only builds with', 2)}`,
      'Check the block before you draw it, or ask for the prop with ifSupported. If it picks one ' +
        'of two blocks, pick between two elements instead, as in wide ? <Card /> : <Toolbar />.',
      see('BF-CAP-001'),
    ],
    [
      `src/module.tsx:10:60 - ${needs("Badge's festive tone requires", 3)}`,
      'Ask for it on the Badge that draws it, with {...ifSupported(Badge, { tone })}, and hold ' +
        "it until then with `as const` rather than the block's own type.",
      see('Badge'),
    ],
    [
      `src/module.tsx:11:38 - ${needs('The kite icon requires', 3)}`,
      'Use an icon every Bifrost has, or ask for this one on the block that draws it, as in ' +
        '{...ifSupported(Button, { icon })}, and hold it until then with `as const` rather than ' +
        'as an IconName.',
      see('IconName'),
    ],
  ])
})
