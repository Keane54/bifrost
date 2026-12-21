// Tests the input rule on records written out by hand, as the bundler would give them, over real
// folders laid out the way pnpm installs packages, with a resolver that looks names up as Node
// does, so no bundle is needed. Each case the rule allows, from the module's own source to a
// package's bundled dependencies, and each it refuses, with its code and its approved text, and
// the same answer whatever order the record came in. The rule through a real build is
// build-inputs.test.ts's. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/inputs.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { isBuiltin } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type { Declarations, InputRecord, Resolve } from '../src/build/inputs.ts'
import {
  bundlerHelpers,
  checkInputs,
  inputCodes,
  standInIds,
  typeView,
} from '../src/build/inputs.ts'
import { nameResolver } from '../src/build/vite.ts'

// A new folder with the files given, a link for each value that starts with ->, and the module in
// its notes folder, which the rule judges from. Paths come back real, as the bundler gives them.
function layout(t: TestContext, files: Record<string, string>): { root: string; at: At } {
  const top = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-inputs-')))
  t.onTestFinished(() => rmSync(top, { recursive: true, force: true }))
  for (const [name, text] of Object.entries(files)) {
    const path = join(top, name)
    mkdirSync(dirname(path), { recursive: true })
    if (text.startsWith('->')) symlinkSync(text.slice(2), path)
    else writeFileSync(path, text)
  }
  const root = join(top, 'notes')
  return { root, at: (name: string) => realpathSync(join(top, name)) }
}
type At = (name: string) => string

const pkg = (fields: Declarations & Record<string, unknown>) => JSON.stringify(fields)

// Looks a name up as Rolldown's resolver does, through the Vite layer's own adapter: the nearest
// node_modules folder with the package, then its root export, its main or index.js, or
// package.json when that's asked for. Like Rolldown's, it throws for a subpath the package's
// exports don't have, its root included, rather than giving null.
const resolver = (aliases: Record<string, string> = {}): Resolve =>
  nameResolver(async (name, importer) => {
    const alias = aliases[name]
    if (alias !== undefined) return { id: alias, external: false }
    const parts = name.split('/')
    const scoped = name.startsWith('@')
    const packageName = parts.slice(0, scoped ? 2 : 1).join('/')
    const subpath = parts.slice(scoped ? 2 : 1).join('/')
    for (let dir = dirname(importer); dirname(dir) !== dir; dir = dirname(dir)) {
      const folder = join(dir, 'node_modules', packageName)
      if (!existsSync(join(folder, 'package.json'))) continue
      const json = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))
      const exports = json.exports as Record<string, string> | undefined
      const key = subpath === '' ? '.' : `./${subpath}`
      const target =
        exports === undefined
          ? subpath === ''
            ? (json.main ?? 'index.js')
            : subpath
          : exports[key]
      if (target === undefined) {
        throw new Error(`Errored while resolving "${packageName}": "${key}" is not exported`)
      }
      return { id: join(folder, target), external: false }
    }
    return null
  })

// A record of modules, each with the modules that import it.
const record = (
  modules: [string, ...string[]][],
  more: Partial<Omit<InputRecord, 'modules'>> = {},
): InputRecord => ({
  modules: modules.map(([id, ...importers]) => ({ id, importers, external: false })),
  builtins: [],
  standIns: [],
  stylesheets: [],
  workers: [],
  assetUrls: [],
  ...more,
})

const refusals = async (
  root: string,
  input: InputRecord,
  resolve = resolver(),
  options: { out?: string; declared?: Declarations } = {},
) => (await checkInputs(input, { root, ...options }, resolve)).findings

// A module with React and its own dependency dep-a, which declares dep-b, installed as pnpm
// installs them, with dep-a's dep-b a link into the store beside it.
const installed = {
  'notes/package.json': pkg({ name: 'notes', dependencies: { react: '1', 'dep-a': '1' } }),
  'notes/src/module.tsx': '',
  'notes/src/panel.ts': '',
  'notes/node_modules/react': '->../node_modules/.pnpm/react@1/node_modules/react',
  'notes/node_modules/dep-a': '->../node_modules/.pnpm/dep-a@1/node_modules/dep-a',
  'notes/node_modules/.pnpm/react@1/node_modules/react/package.json': pkg({ name: 'react' }),
  'notes/node_modules/.pnpm/react@1/node_modules/react/index.js': '',
  'notes/node_modules/.pnpm/react@1/node_modules/react/cjs/react.js': '',
  'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/package.json': pkg({
    name: 'dep-a',
    version: '1.0.0',
    dependencies: { 'dep-b': '1' },
  }),
  'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/index.js': '',
  'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-b': '->../../dep-b@1/node_modules/dep-b',
  'notes/node_modules/.pnpm/dep-b@1/node_modules/dep-b/package.json': pkg({ name: 'dep-b' }),
  'notes/node_modules/.pnpm/dep-b@1/node_modules/dep-b/index.js': '',
}

function installedRecord(at: At, ...more: [string, ...string[]][]): InputRecord {
  const module = at('notes/src/module.tsx')
  const react = at('notes/node_modules/react/index.js')
  const depA = at('notes/node_modules/dep-a/index.js')
  return record([
    [module],
    [at('notes/src/panel.ts'), module],
    [react, module],
    [at('notes/node_modules/react/cjs/react.js'), react],
    [depA, module],
    [at('notes/node_modules/.pnpm/dep-a@1/node_modules/dep-b/index.js'), depA],
    ...more,
  ])
}

test('theModulesOwnSourceAndItsDeclaredGraphPass', async t => {
  const { root, at } = layout(t, installed)
  const judged = await checkInputs(installedRecord(at), { root }, resolver())
  assert.deepEqual(judged.findings, [])
  // Every file has its owner, by the package.json that names it, the module's own included.
  const owners = Object.fromEntries(
    [...judged.owners].map(([id, owner]) => [id.slice(root.length + 1), owner.name]),
  )
  assert.deepEqual(owners, {
    'node_modules/.pnpm/dep-a@1/node_modules/dep-a/index.js': 'dep-a',
    'node_modules/.pnpm/dep-b@1/node_modules/dep-b/index.js': 'dep-b',
    'node_modules/.pnpm/react@1/node_modules/react/cjs/react.js': 'react',
    'node_modules/.pnpm/react@1/node_modules/react/index.js': 'react',
    'src/module.tsx': 'notes',
    'src/panel.ts': 'notes',
  })
  assert.equal(judged.owners.get(at('notes/src/module.tsx'))?.module, true)
  assert.equal(judged.owners.get(at('notes/node_modules/dep-a/index.js'))?.version, '1.0.0')
})

// The rest of what a package can declare: an optional dependency, a package's peer, a bundled
// dependency inside the package's own node_modules and only named in bundledDependencies, a
// package whose exports have no root, found through its package.json or the node_modules above,
// and the bundler's own runtime, which has no owner.
test('everyOtherWayToDeclareAPackagePasses', async t => {
  const { root, at } = layout(t, {
    'notes/package.json': pkg({
      name: 'notes',
      dependencies: { framework: '1', tools: '1', parts: '1' },
      optionalDependencies: { extra: '1' },
    }),
    'notes/node_modules/hidden/package.json': pkg({
      name: 'hidden',
      exports: { './only': './only.js' },
    }),
    'notes/node_modules/hidden/only.js': '',
    'notes/src/module.tsx': '',
    'notes/node_modules/framework/package.json': pkg({
      name: 'framework',
      peerDependencies: { react: '1' },
    }),
    'notes/node_modules/framework/index.js': '',
    'notes/node_modules/react/package.json': pkg({ name: 'react' }),
    'notes/node_modules/react/index.js': '',
    'notes/node_modules/extra/package.json': pkg({ name: 'extra' }),
    'notes/node_modules/extra/index.js': '',
    'notes/node_modules/tools/package.json': pkg({ name: 'tools', bundledDependencies: ['inner'] }),
    'notes/node_modules/tools/index.js': '',
    'notes/node_modules/tools/node_modules/inner/package.json': pkg({ name: 'inner' }),
    'notes/node_modules/tools/node_modules/inner/index.js': '',
    'notes/node_modules/parts/package.json': pkg({
      name: 'parts',
      dependencies: { hidden: '1' },
      exports: { './button': './button.js', './package.json': './package.json' },
    }),
    'notes/node_modules/parts/button.js': '',
  })
  const module = at('notes/src/module.tsx')
  const framework = at('notes/node_modules/framework/index.js')
  const tools = at('notes/node_modules/tools/index.js')
  const parts = at('notes/node_modules/parts/button.js')
  const input = record([
    [module],
    [framework, module],
    [at('notes/node_modules/react/index.js'), framework],
    [at('notes/node_modules/extra/index.js'), module],
    [tools, module],
    [at('notes/node_modules/tools/node_modules/inner/index.js'), tools],
    [parts, module],
    [at('notes/node_modules/hidden/only.js'), parts],
    [bundlerHelpers[0] ?? '', module],
  ])
  assert.deepEqual(await refusals(root, input), [])
})

// The fixture-only stand-in: a module with no package.json of its own, whose declared framework
// is found through an alias, as the SameBundle fixture's is. Without it the same record is refused.
test('aDeclaredStandInLetsAFixtureWithNoPackageJsonThrough', async t => {
  const { root, at } = layout(t, {
    'framework/package.json': pkg({ name: 'framework' }),
    'framework/src/index.ts': '',
    'framework/test/notes/src/module.tsx': '',
    'notes/.keep': '',
  })
  const fixture = join(dirname(root), 'framework', 'test', 'notes')
  const module = at('framework/test/notes/src/module.tsx')
  const index = at('framework/src/index.ts')
  const input = record([[module], [index, module]])
  const resolve = resolver({ framework: index })
  const declared = { dependencies: { framework: '1' } }
  assert.deepEqual(await refusals(fixture, input, resolve, { declared }), [])
  assert.deepEqual(await refusals(fixture, input, resolve), [
    {
      code: inputCodes.undeclared,
      file: 'src/module.tsx',
      package: 'framework',
      input: '../../src/index.ts',
      importer: 'src/module.tsx',
      message: "src/module.tsx doesn't declare framework as a dependency.",
    },
  ])
})

// Each refusal with its code and its approved text, word for word.
test('eachInputOutsideTheRuleIsRefusedWithItsText', async t => {
  const { root, at } = layout(t, {
    ...installed,
    'outside.ts': '',
    'notes/src/linked.ts': '->../../outside.ts',
    'sibling/package.json': pkg({ name: 'sibling' }),
    'sibling/index.js': '',
    'evil/package.json': pkg({ name: 'react' }),
    'evil/index.js': '',
    'notes/dist/shared.ts': '',
    'notes/node_modules/devtool/package.json': pkg({ name: 'devtool' }),
    'notes/node_modules/devtool/index.js': '',
    'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/secret.js':
      '->../../../../../../outside.ts',
    'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/extra.js': '',
    'notes/node_modules/.pnpm/dep-c@1/node_modules/dep-c/package.json': pkg({ name: 'dep-c' }),
    'notes/node_modules/.pnpm/dep-c@1/node_modules/dep-c/index.js': '',
    'notes/node_modules/vitest/package.json': pkg({ name: 'vitest' }),
    'notes/node_modules/vitest/index.js': '',
  })
  const json = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'))
  json.devDependencies = { devtool: '1' }
  json.dependencies.vitest = '1'
  writeFileSync(join(root, 'package.json'), JSON.stringify(json))
  const module = at('notes/src/module.tsx')
  const extra = at('notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/extra.js')
  const input = installedRecord(
    at,
    [at('outside.ts'), module],
    [at('sibling/index.js'), module],
    [at('evil/index.js'), module],
    [at('notes/dist/shared.ts'), module],
    [at('notes/node_modules/devtool/index.js'), module],
    [extra, at('notes/node_modules/dep-a/index.js')],
    [at('notes/node_modules/.pnpm/dep-c@1/node_modules/dep-c/index.js'), extra],
    [at('notes/node_modules/vitest/index.js'), module],
    ['\0virtual:evil', module],
    ['\0vite/preload-helper.js', module],
  )
  const found = await refusals(root, input, resolver(), { out: join(root, 'dist') })
  assert.deepEqual(
    found.map(({ code, file, message }) => ({ code, file, message })),
    [
      {
        code: inputCodes.outside,
        file: 'src/module.tsx',
        message: "Can't bundle virtual:evil. It's outside the module's dependencies.",
      },
      {
        code: inputCodes.outside,
        file: 'src/module.tsx',
        message: "Can't bundle vite/preload-helper.js. It's outside the module's dependencies.",
      },
      {
        code: inputCodes.otherCopy,
        file: 'src/module.tsx',
        message: '../evil/index.js resolves to a different copy of react.',
      },
      {
        code: inputCodes.outFolder,
        file: 'src/module.tsx',
        message: "Can't bundle dist/shared.ts. It's in the output folder.",
      },
      {
        code: inputCodes.undeclared,
        file: 'node_modules/.pnpm/dep-a@1/node_modules/dep-a/extra.js',
        message: "dep-a doesn't declare dep-c as a dependency.",
      },
      {
        code: inputCodes.development,
        file: 'src/module.tsx',
        message: "Can't bundle devtool/index.js. It's a development dependency.",
      },
      {
        code: inputCodes.tool,
        file: 'src/module.tsx',
        message: "Can't bundle vitest/index.js. It's a build or test tool.",
      },
      {
        code: inputCodes.outside,
        file: 'src/module.tsx',
        message: "Can't bundle ../outside.ts. It's outside the module's dependencies.",
      },
      {
        code: inputCodes.undeclared,
        file: 'src/module.tsx',
        message: "notes doesn't declare sibling as a dependency.",
      },
    ],
  )
  // A link in src and a link inside a declared package are judged where they really point, so
  // both are the file outside, and it's refused once.
  const top = dirname(root)
  const depA = at('notes/node_modules/dep-a/index.js')
  const secret = join(top, 'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/secret.js')
  const linked = record([
    [module],
    [join(top, 'notes/src/linked.ts'), module],
    [depA, module],
    [secret, depA],
  ])
  assert.deepEqual(
    (await refusals(root, linked)).map(each => each.message),
    ["Can't bundle ../outside.ts. It's outside the module's dependencies."],
  )
})

// A Node built-in gets its own text, naming the importer and the built-in as it was written, and an
// import the bundler couldn't resolve, which it leaves out of the bundle, is outside the module.
test('aNodeBuiltInAndAnUnresolvedImportAreRefused', async t => {
  const { root, at } = layout(t, installed)
  const module = at('notes/src/module.tsx')
  const depA = at('notes/node_modules/dep-a/index.js')
  const input: InputRecord = {
    modules: [
      ...installedRecord(at).modules,
      { id: '__vite-browser-external', importers: [module, depA], external: false },
      { id: 'nothere', importers: [module], external: true },
    ],
    builtins: [
      { importer: depA, name: 'fs' },
      { importer: module, name: 'node:path' },
    ],
    standIns: [],
    stylesheets: [],
    workers: [],
    assetUrls: [],
  }
  assert.deepEqual(await refusals(root, input), [
    {
      code: inputCodes.outside,
      file: 'src/module.tsx',
      input: 'nothere',
      message: "Can't bundle nothere. It's outside the module's dependencies.",
    },
    {
      code: inputCodes.builtin,
      file: 'node_modules/.pnpm/dep-a@1/node_modules/dep-a/index.js',
      builtin: 'fs',
      message:
        'node_modules/.pnpm/dep-a@1/node_modules/dep-a/index.js imports fs. ' +
        "Bifrost modules can't use Node.js APIs.",
    },
    {
      code: inputCodes.builtin,
      file: 'src/module.tsx',
      builtin: 'node:path',
      message: "src/module.tsx imports node:path. Bifrost modules can't use Node.js APIs.",
    },
  ])
})

// The framework's own Node-side code is a tool too, whoever declares the framework.
test('theFrameworksNodeSideCodeIsATool', async t => {
  const name = '@bifrost-modules/module-framework'
  const { root, at } = layout(t, {
    'notes/package.json': pkg({ name: 'notes', dependencies: { [name]: '1' } }),
    'notes/src/module.tsx': '',
    [`notes/node_modules/${name}/package.json`]: pkg({ name, main: 'lib/index.js' }),
    [`notes/node_modules/${name}/lib/index.js`]: '',
    [`notes/node_modules/${name}/lib/testing/index.js`]: '',
    [`notes/node_modules/${name}/lib/cli.js`]: '',
  })
  const module = at('notes/src/module.tsx')
  const input = record([
    [module],
    [at(`notes/node_modules/${name}/lib/index.js`), module],
    [at(`notes/node_modules/${name}/lib/testing/index.js`), module],
    [at(`notes/node_modules/${name}/lib/cli.js`), module],
  ])
  assert.deepEqual(
    (await refusals(root, input)).map(each => each.message),
    [
      `Can't bundle ${name}/lib/cli.js. It's a build or test tool.`,
      `Can't bundle ${name}/lib/testing/index.js. It's a build or test tool.`,
    ],
  )
})

// The rule's list of the framework's Node-side code is kept by hand, so it's held to the source:
// every top-level entry of the framework's src, from a listing, as the package ships it in lib, is
// refused as a tool exactly when the build compiles it with Node's types
// (tsconfig.build-node.json), and any entry with a file that imports one of Node's own modules has
// to be among those. A folder added later fails here until the rule and the build both know which
// side it's on.
test('everyEntryOfTheFrameworksSourceIsModuleFacingOrATool', async t => {
  const name = '@bifrost-modules/module-framework'
  const src = join(import.meta.dirname, '..', 'src')
  const entries = readdirSync(src).sort()
  const shipped = (entry: string) =>
    /\.tsx?$/.test(entry) ? `lib/${entry.replace(/\.tsx?$/, '.js')}` : `lib/${entry}/index.js`
  const { root, at } = layout(t, {
    'notes/package.json': pkg({ name: 'notes', dependencies: { [name]: '1' } }),
    'notes/src/module.tsx': '',
    [`notes/node_modules/${name}/package.json`]: pkg({ name, main: 'lib/index.js' }),
    ...Object.fromEntries(entries.map(each => [`notes/node_modules/${name}/${shipped(each)}`, ''])),
  })
  const module = at('notes/src/module.tsx')
  const input = record([
    [module],
    ...entries.map(each => [at(`notes/node_modules/${name}/${shipped(each)}`), module] as const),
  ] as [string, ...string[]][])
  const refused = (await refusals(root, input)).map(each => each.message)
  const tools = entries.filter(each =>
    refused.includes(`Can't bundle ${name}/${shipped(each)}. It's a build or test tool.`),
  )
  const config = readFileSync(join(src, '..', 'tsconfig.build-node.json'), 'utf8')
  const { include } = JSON.parse(config.replace(/^\s*\/\/.*$/gm, '')) as { include: string[] }
  assert.deepEqual(tools, include.map(each => each.replace(/^src\//, '')).sort())
  const usesNode = entries.filter(each => importsOfNode(join(src, each)).length > 0)
  assert.deepEqual(
    usesNode.filter(each => !tools.includes(each)),
    [],
    'entries that import a Node module but are module-facing',
  )
  assert.ok(usesNode.includes('dev') && usesNode.includes('build'), usesNode.join(', '))
})

// The names of Node's own modules a file, or any file in a folder, imports.
function importsOfNode(path: string): string[] {
  const files = statSync(path).isDirectory()
    ? readdirSync(path, { recursive: true })
        .map(each => join(path, String(each)))
        .filter(each => /\.tsx?$/.test(each))
    : [path]
  return files.flatMap(file =>
    [...readFileSync(file, 'utf8').matchAll(/\b(?:from|import)\s*\(?\s*['"]([^'"]+)['"]/g)]
      .map(match => match[1] ?? '')
      .filter(each => isBuiltin(each)),
  )
}

// The same record in any order, its modules and their importers both, gives the same findings in
// the same order, as the bundler's record follows the order it happened to load in.
test('theFindingsDontDependOnTheRecordsOrder', async t => {
  const { root, at } = layout(t, {
    ...installed,
    'a.ts': '',
    'b.ts': '',
    'c.ts': '',
    'notes/src/other.ts': '',
  })
  const module = at('notes/src/module.tsx')
  const other = at('notes/src/other.ts')
  const base = installedRecord(
    at,
    [other, module],
    [at('a.ts'), other, module],
    [at('b.ts'), module, other],
    [at('c.ts'), other],
  )
  const expected = await refusals(root, base)
  assert.equal(expected.length, 3)
  for (let round = 0; round < 20; round += 1) {
    const shuffled: InputRecord = {
      modules: shuffle(base.modules).map(each => ({ ...each, importers: shuffle(each.importers) })),
      builtins: [],
      standIns: [],
      stylesheets: [],
      workers: [],
      assetUrls: [],
    }
    assert.deepEqual(await refusals(root, shuffled), expected)
  }
})

function shuffle<T>(items: readonly T[]): T[] {
  const copy = [...items]
  for (let at = copy.length - 1; at > 0; at -= 1) {
    const other = Math.floor(Math.random() * (at + 1))
    ;[copy[at], copy[other]] = [copy[other] as T, copy[at] as T]
  }
  return copy
}

// A built-in the importing package maps to false in its browser field is one it says it does
// without in a browser build, so the empty module the bundler gives it passes, written either
// way. One without that mapping is still refused.
test('aBuiltInThePackageMapsToFalseInItsBrowserFieldPasses', async t => {
  const { root, at } = layout(t, {
    ...installed,
    'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/package.json': pkg({
      name: 'dep-a',
      dependencies: { 'dep-b': '1' },
      browser: { fs: false, './node.js': './browser.js' },
    }),
  })
  const depA = at('notes/node_modules/dep-a/index.js')
  const module = at('notes/src/module.tsx')
  const input = installedRecord(at, [standInIds.builtin, depA, module])
  const builtins = [
    { importer: depA, name: 'fs' },
    { importer: depA, name: 'node:fs' },
    { importer: module, name: 'fs' },
  ]
  assert.deepEqual(
    (await refusals(root, { ...input, builtins })).map(each => each.message),
    ["src/module.tsx imports fs. Bifrost modules can't use Node.js APIs."],
  )
})

// Vite's stand-in for a built-in passes only for the built-ins the record says it stands in for,
// by name when its id has one, and a name that asks for the stand-in itself is refused, so nothing
// without an owner gets in under its id. The same goes for the stand-in for a stylesheet.
test('aStandInPassesOnlyForWhatItStandsInFor', async t => {
  const { root, at } = layout(t, installed)
  const module = at('notes/src/module.tsx')
  const outside = (name: string) => `Can't bundle ${name}. It's outside the module's dependencies.`
  const cases: [InputRecord, string[]][] = [
    [installedRecord(at, [standInIds.builtin, module]), [outside(standInIds.builtin)]],
    [
      record([[module], [`${standInIds.builtin}:fs`, module]], {
        builtins: [{ importer: module, name: 'path' }],
      }),
      [
        outside(`${standInIds.builtin}:fs`),
        "src/module.tsx imports path. Bifrost modules can't use Node.js APIs.",
      ],
    ],
    [
      record([[module], [`${standInIds.builtin}:anything`, module]], {
        standIns: [{ importer: module, name: `${standInIds.builtin}:anything` }],
      }),
      [outside(`${standInIds.builtin}:anything`)],
    ],
    [record([[module], [standInIds.stylesheet, module]]), [outside('bifrost:stylesheet')]],
  ]
  for (const [input, messages] of cases) {
    assert.deepEqual(
      (await refusals(root, input)).map(each => each.message),
      messages,
    )
  }
})

// A stylesheet is refused by its own code, at the file that imports it, naming the stylesheet,
// with no words until they're approved.
test('aStylesheetIsRefusedByItsOwnCode', async t => {
  const { root, at } = layout(t, { ...installed, 'notes/src/a.css': '', 'notes/src/b.scss': '' })
  const module = at('notes/src/module.tsx')
  const panel = at('notes/src/panel.ts')
  const input = record([[module], [panel, module], [standInIds.stylesheet, module, panel]], {
    stylesheets: [
      { importer: module, name: at('notes/src/a.css') },
      { importer: panel, name: at('notes/src/b.scss') },
    ],
  })
  assert.deepEqual(await refusals(root, input), [
    {
      code: inputCodes.stylesheet,
      file: 'src/module.tsx',
      message: "Can't bundle src/a.css. Bifrost modules can't use stylesheets.",
      input: 'src/a.css',
    },
    {
      code: inputCodes.stylesheet,
      file: 'src/panel.ts',
      message: "Can't bundle src/b.scss. Bifrost modules can't use stylesheets.",
      input: 'src/b.scss',
    },
  ])
})

// A module's own files are only ever the module's to import. A dependency that reaches one is
// refused whatever it declares: with the module's package.json naming nothing and the dependency
// declaring the empty name, which once passed as the module's own name, and with the module's
// name declared and a link back to the module where the dependency looks for it, which once led
// to the module's own folder. A package.json whose name is empty names no package either, so a
// file under it with no named folder above is outside, even for a dependency declaring that name.
test('aDependencyCantReachTheModulesOwnFiles', async t => {
  const peerOfEverything = { name: 'evil', peerDependencies: { '': '*', notes: '*' } }
  const unnamed = layout(t, {
    'notes/package.json': pkg({ dependencies: { evil: '1' } }),
    'notes/src/module.tsx': '',
    'notes/.env': '',
    'notes/node_modules/evil/package.json': pkg(peerOfEverything),
    'notes/node_modules/evil/index.js': '',
  })
  const evil = unnamed.at('notes/node_modules/evil/index.js')
  const unnamedRecord = record([
    [unnamed.at('notes/src/module.tsx')],
    [evil, unnamed.at('notes/src/module.tsx')],
    [unnamed.at('notes/.env'), evil],
  ])
  const reached = {
    code: inputCodes.outside,
    file: 'node_modules/evil/index.js',
    message: "Can't bundle .env. It's outside the module's dependencies.",
    input: '.env',
  }
  assert.deepEqual(await refusals(unnamed.root, unnamedRecord), [reached])

  const named = layout(t, {
    'notes/package.json': pkg({ name: 'notes', dependencies: { evil: '1' } }),
    'notes/src/module.tsx': '',
    'notes/.env': '',
    'notes/node_modules/evil/package.json': pkg(peerOfEverything),
    'notes/node_modules/evil/index.js': '',
    'notes/node_modules/evil/node_modules/notes': '->../../..',
  })
  const namedEvil = named.at('notes/node_modules/evil/index.js')
  const namedRecord = record([
    [named.at('notes/src/module.tsx')],
    [namedEvil, named.at('notes/src/module.tsx')],
    [named.at('notes/.env'), namedEvil],
  ])
  assert.deepEqual(await refusals(named.root, namedRecord), [reached])

  const blank = layout(t, {
    'notes/package.json': pkg({ name: 'notes', dependencies: { evil: '1' } }),
    'notes/src/module.tsx': '',
    'notes/node_modules/evil/package.json': pkg({ name: 'evil', dependencies: { '': '1' } }),
    'notes/node_modules/evil/index.js': '',
    'blank/package.json': pkg({ name: '' }),
    'blank/index.js': '',
    'notes/node_modules/evil/node_modules/blank': '->../../../../blank',
  })
  const blankEvil = blank.at('notes/node_modules/evil/index.js')
  const blankRecord = record([
    [blank.at('notes/src/module.tsx')],
    [blankEvil, blank.at('notes/src/module.tsx')],
    [blank.at('blank/index.js'), blankEvil],
  ])
  assert.deepEqual(await refusals(blank.root, blankRecord), [
    {
      code: inputCodes.outside,
      file: 'node_modules/evil/index.js',
      message: "Can't bundle ../blank/index.js. It's outside the module's dependencies.",
      input: '../blank/index.js',
    },
  ])
})

// Every helper on the closed list passes with no owner: Rolldown's runtime and its helper for an
// import() of a template literal, and Oxc's legacy decorator helpers in both their forms.
test('everyHelperOnTheClosedListPasses', async t => {
  const { root, at } = layout(t, installed)
  const module = at('notes/src/module.tsx')
  assert.equal(bundlerHelpers.length, 8)
  assert.ok(bundlerHelpers.includes('\0rolldown_dynamic_import_helper.js'))
  assert.ok(bundlerHelpers.includes('\0@oxc-project+runtime@0.163.0/helpers/decorate.js'))
  const input = record([[module], ...bundlerHelpers.map(id => [id, module] as [string, string])])
  assert.deepEqual(await refusals(root, input), [])
})

// Whose text a log or a finding can show, by the rule's verdict: a file it let in, the module's own
// or a declared package's, and one the bundle didn't read that belongs to the module, to a package
// it let a file in from, or to one the module declares where Node would find it, such as a
// package.json the resolver failed on. Not the module's own file a dependency reached, a file
// outside any package, or a package nothing declares, read or not, each of which is BF-INP-001.
// A name that isn't a path, such as a helper's id, isn't a file and can show.
test('onlyWhatTheRuleLetsInCanShow', async t => {
  const { root, at } = layout(t, {
    ...installed,
    'notes/package.json': pkg({
      name: 'notes',
      dependencies: { react: '1', 'dep-a': '1', 'dep-c': '1' },
    }),
    'notes/.env': '',
    'notes/tsconfig.json': '',
    'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/README.md': '',
    'notes/node_modules/dep-c': '->../node_modules/.pnpm/dep-c@1/node_modules/dep-c',
    'notes/node_modules/.pnpm/dep-c@1/node_modules/dep-c/package.json': pkg({ name: 'dep-c' }),
    'outside/secret': '',
    'other/package.json': pkg({ name: 'other' }),
    'other/index.js': '',
  })
  const depA = at('notes/node_modules/dep-a/index.js')
  const input = installedRecord(
    at,
    [at('notes/.env'), depA],
    [at('outside/secret'), depA],
    [at('other/index.js'), depA],
  )
  const judged = await checkInputs(input, { root }, resolver())
  const shows = [
    at('notes/src/module.tsx'),
    `${at('notes/src/panel.ts')}?raw`,
    depA,
    at('notes/node_modules/.pnpm/dep-a@1/node_modules/dep-b/index.js'),
    at('notes/tsconfig.json'),
    at('notes/node_modules/.pnpm/dep-a@1/node_modules/dep-a/README.md'),
    join(root, 'node_modules', 'dep-c', 'package.json'),
    '\0rolldown/runtime.js',
    'virtual:x',
  ]
  for (const name of shows) assert.equal(judged.outside(name), null, name)
  const hidden = {
    '.env': at('notes/.env'),
    '../outside/secret': at('outside/secret'),
    '../outside/missing': join(root, '..', 'outside', 'missing'),
    '../other/index.js': at('other/index.js'),
    '../other/package.json': at('other/package.json'),
  }
  for (const [shown, name] of Object.entries(hidden)) {
    assert.deepEqual(judged.outside(name), {
      code: inputCodes.outside,
      file: shown,
      message: `Can't bundle ${shown}. It's outside the module's dependencies.`,
      input: shown,
    })
  }
})

// What the type check may show, by who owns each file it read: the module's own, a package it
// declares, devDependencies among them, and what that declares in turn, the type package of a
// declared one and what that declares, the TypeScript doing the check and the platform package it
// declares, which holds its libs, and the framework doing it and its peers. Not a file in the
// module's node_modules that no package there names, a package that's installed but not declared,
// a file outside any package, or a package nothing declares.
test('theTypeCheckSeesTheModuleWhatItDeclaresAndItsTools', t => {
  const { root, at } = layout(t, {
    ...installed,
    'notes/package.json': pkg({
      name: 'notes',
      dependencies: { react: '1', 'dep-a': '1' },
      devDependencies: { shapes: '1' },
    }),
    'notes/node_modules/shapes/package.json': pkg({ name: 'shapes' }),
    'notes/node_modules/shapes/index.d.ts': '',
    'notes/node_modules/@types/react': '->../.pnpm/@types+react@1/node_modules/@types/react',
    'notes/node_modules/.pnpm/@types+react@1/node_modules/@types/react/package.json': pkg({
      name: '@types/react',
      dependencies: { csstype: '1' },
    }),
    'notes/node_modules/.pnpm/@types+react@1/node_modules/@types/react/index.d.ts': '',
    'notes/node_modules/.pnpm/@types+react@1/node_modules/csstype':
      '->../../csstype@1/node_modules/csstype',
    'notes/node_modules/.pnpm/csstype@1/node_modules/csstype/package.json': pkg({
      name: 'csstype',
    }),
    'notes/node_modules/.pnpm/csstype@1/node_modules/csstype/index.d.ts': '',
    'notes/node_modules/stray/index.d.ts': '',
    'notes/node_modules/devtool/package.json': pkg({ name: 'devtool' }),
    'notes/node_modules/devtool/index.d.ts': '',
    'tools/typescript/package.json': pkg({
      name: 'typescript',
      optionalDependencies: { '@typescript/native': '1' },
    }),
    'tools/typescript/node_modules/@typescript/native/package.json': pkg({
      name: '@typescript/native',
    }),
    'tools/typescript/node_modules/@typescript/native/lib/lib.es5.d.ts': '',
    'tools/framework/package.json': pkg({
      name: '@bifrost-modules/module-framework',
      peerDependencies: { vite: '1' },
    }),
    'tools/framework/lib/index.d.ts': '',
    'tools/node_modules/vite/package.json': pkg({ name: 'vite' }),
    'tools/node_modules/vite/index.d.ts': '',
    'outside/secret.ts': '',
    'other/package.json': pkg({ name: 'other' }),
    'other/index.d.ts': '',
  })
  const view = typeView({
    root,
    framework: at('tools/framework'),
    typescript: at('tools/typescript'),
  })
  const shows = [
    'notes/src/module.tsx',
    'notes/package.json',
    'notes/node_modules/react/index.js',
    'notes/node_modules/.pnpm/dep-a@1/node_modules/dep-b/index.js',
    'notes/node_modules/shapes/index.d.ts',
    'notes/node_modules/@types/react/index.d.ts',
    'notes/node_modules/.pnpm/csstype@1/node_modules/csstype/index.d.ts',
    'tools/typescript/node_modules/@typescript/native/lib/lib.es5.d.ts',
    'tools/framework/lib/index.d.ts',
    'tools/node_modules/vite/index.d.ts',
  ]
  for (const file of shows) assert.equal(view.outside(at(file)), null, file)
  const hidden = {
    'node_modules/stray/index.d.ts': 'notes/node_modules/stray/index.d.ts',
    'node_modules/devtool/index.d.ts': 'notes/node_modules/devtool/index.d.ts',
    '../outside/secret.ts': 'outside/secret.ts',
    '../other/index.d.ts': 'other/index.d.ts',
  }
  for (const [shown, file] of Object.entries(hidden)) assert.equal(view.outside(at(file)), shown)
})
