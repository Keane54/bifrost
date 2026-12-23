// Tests the Vite layer on small modules in temporary folders: one IIFE with its hidden map, the
// record of what the bundle read, every warning Rolldown, a plugin or Vite gives, the changes a
// transform would make without a word, and Rolldown's own refusals as plain data. Vitest runs this
// file as it is: pnpm exec vitest run framework/test/vite.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { runInNewContext } from 'node:vm'
import type { Plugin } from 'vite'
import type { TestContext } from 'vitest'
import { test, vi } from 'vitest'

import type { InputRecord } from '../src/build/inputs.ts'
import { checkSyntax } from '../src/build/syntax.ts'
import type { BundleRequest, FixtureOverlay } from '../src/build/vite.ts'
import {
  assetUrlForm,
  bundleTarget,
  bundleWithVite,
  parser,
  rewriteMark,
  sharedConfig,
  testConfig,
} from '../src/build/vite.ts'

// A module in a new folder with the files given, and its real path, as the bundler gives paths.
function folder(t: TestContext, files: Record<string, string>): string {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-vite-')))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  for (const [name, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, name)), { recursive: true })
    writeFileSync(join(root, name), text)
  }
  return root
}

const dep = (name: string, index: string, type = 'module') => ({
  [`node_modules/${name}/package.json`]: JSON.stringify({ name, type, main: 'index.js' }),
  [`node_modules/${name}/index.js`]: index,
})

// Bundles src/module.ts, keeping the record the inspect hook saw.
const bundle = (root: string, fixture?: FixtureOverlay) => {
  const request: BundleRequest<InputRecord> = {
    root,
    entry: 'src/module.ts',
    inspect: async record => record,
    ...(fixture === undefined ? {} : { fixture }),
  }
  return bundleWithVite(request)
}

test('aModuleIsOneIifeWithItsMapBesideIt', async t => {
  const root = folder(t, {
    'src/module.ts':
      "import { lazy } from './lazy.ts'\nlet n = 0\nexport const kept = () => n++\n" +
      "import('./later.ts').then(m => console.log(m.v, lazy, kept()))\n",
    'src/lazy.ts': 'export const lazy = 1\n',
    'src/later.ts': 'export const v = 2\n',
  })
  const bundled = await bundle(root)
  const code = bundled.code ?? ''
  assert.equal(bundleTarget, 'es2026')
  // An IIFE whose exports go on the one global library mode names, with the dynamic import
  // inlined and no browser preload helper around it, and no map comment in the code.
  assert.match(code, /^var __bifrostModule=\(function\(/)
  assert.doesNotMatch(code, /vite:preloadError|sourceMappingURL|import\(/)
  assert.deepEqual(bundled.logs, [])
  // The map names each source by its full path; the constant lazy.ts gave was inlined, so it has
  // no mapping of its own.
  const sources = bundled.map?.sources ?? []
  assert.ok(sources.includes(join(root, 'src', 'module.ts')), sources.join(', '))
  for (const source of sources) assert.ok(source.startsWith(join(root, 'src')), source)
  // Every module the bundle read, in the order of their ids, each with its importers, static and
  // dynamic both.
  assert.deepEqual(bundled.record, {
    modules: [
      {
        id: join(root, 'src', 'later.ts'),
        importers: [join(root, 'src', 'module.ts')],
        external: false,
      },
      {
        id: join(root, 'src', 'lazy.ts'),
        importers: [join(root, 'src', 'module.ts')],
        external: false,
      },
      { id: join(root, 'src', 'module.ts'), importers: [], external: false },
    ],
    builtins: [],
    standIns: [],
    stylesheets: [],
    workers: [],
    assetUrls: [],
  })
  assert.deepEqual(bundled.inspected, bundled.record)
})

// Every warning comes back, whoever gives it: Rolldown's own, a plugin's, and the ones that name a
// change a transform made. Vite's stand-in for a Node built-in is recorded with its importer, and
// its warning, which the record now says, doesn't come back as well.
test('noWarningIsLost', async t => {
  const root = folder(t, {
    'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
    'src/module.ts': [
      "import { x } from 'nothere'",
      "import { fsType } from 'dep'",
      "import * as path from 'node:path'",
      'eval("1")',
      'console.log(x, fsType, path, typeof import.meta.url)',
      'import.source("./lazy.ts").then(m => console.log(m))',
      'import.defer("./lazy.ts").then(m => console.log(m))',
      '',
    ].join('\n'),
    'src/lazy.ts': 'export const v = 1\n',
    ...dep('dep', "import fs from 'fs'\nexport const fsType = typeof fs.readFileSync\n"),
  })
  const warner: Plugin = {
    name: 'warner',
    transform(_code, id) {
      if (id.endsWith('lazy.ts')) this.warn({ message: 'lazy is lazy', code: 'LAZY' })
      return null
    },
  }
  const bundled = await bundle(root, { plugins: [warner] })
  assert.ok(bundled.code !== null)
  const codes = bundled.logs.map(
    each => `${each.code}${each.pluginCode ? `:${each.pluginCode}` : ''}`,
  )
  assert.deepEqual(codes.sort(), [
    'EVAL',
    'MISSING_GLOBAL_NAME',
    'PLUGIN_WARNING:LAZY',
    'UNRESOLVED_IMPORT',
  ])
  for (const each of bundled.logs) {
    assert.equal(each.level, 'warn')
    assert.doesNotMatch(each.message, /^\[/, 'the code prefix is left off')
  }
  const changes = bundled.changes.map(each => [each.form, each.log.code])
  assert.deepEqual(changes.sort(), [
    ['defer', 'UNSUPPORTED_FEATURE'],
    ['meta', 'EMPTY_IMPORT_META'],
    ['source', 'NON_EXTERNAL_SOURCE_PHASE_IMPORT'],
  ])
  assert.deepEqual(bundled.record?.builtins, [
    { importer: join(root, 'node_modules', 'dep', 'index.js'), name: 'fs' },
    { importer: join(root, 'src', 'module.ts'), name: 'node:path' },
  ])
  // Vite names its stand-in for each built-in when NODE_ENV isn't production, as in a Vitest
  // worker, and once for them all when it is, so the ids are read up to the stand-in's name.
  const ids = new Set(
    bundled.record?.modules
      .map(each => [
        each.id.replace(root, '').replace(/^(__vite-browser-external).*$/, '$1'),
        each.external,
      ])
      .map(each => JSON.stringify(each)),
  )
  assert.deepEqual(
    [...ids].map(each => JSON.parse(each)),
    [
      ['/node_modules/dep/index.js', false],
      ['/src/lazy.ts', false],
      ['/src/module.ts', false],
      ['__vite-browser-external', false],
      ['nothere', true],
    ],
  )
})

// A static deferred import is told apart from import.defer(), from where Rolldown says it is.
test('aStaticDeferredImportIsToldApart', async t => {
  const root = folder(t, {
    'src/module.ts': "import defer * as ns from './lazy.ts'\nconsole.log(ns.v)\n",
    'src/lazy.ts': 'export const v = 1\n',
  })
  const bundled = await bundle(root)
  assert.deepEqual(
    bundled.changes.map(each => each.form),
    ['staticDefer'],
  )
})

// Rolldown's refusals come back as plain data with its own codes and places, and no code.
test('rolldownsRefusalsComeBackAsData', async t => {
  const cases = [
    { files: { 'src/module.ts': 'const = 1\n' }, code: 'PLUGIN_ERROR', line: 1 },
    { files: { 'src/module.ts': 'console.log(await 1)\n' }, code: 'INVALID_TLA_FORMAT', line: 1 },
  ]
  for (const { files, code, line } of cases) {
    const bundled = await bundle(folder(t, files))
    assert.equal(bundled.code, null)
    const [error] = bundled.logs.filter(each => each.level === 'error')
    assert.equal(error?.code, code)
    assert.equal(error?.loc?.line, line)
    assert.doesNotMatch(error?.message ?? '', /^\[/)
  }
})

// A virtual module a plugin makes is in the record by its id, for the input rule to judge.
test('aVirtualModuleIsRecordedByItsId', async t => {
  const root = folder(t, { 'src/module.ts': "import { v } from 'virtual:x'\nconsole.log(v)\n" })
  const virtual: Plugin = {
    name: 'virtual',
    resolveId: (id: string) => (id === 'virtual:x' ? '\0vite/preload-helper.js' : null),
    load: (id: string) => (id === '\0vite/preload-helper.js' ? 'export const v = 1\n' : null),
  }
  const bundled = await bundle(root, { plugins: [virtual] })
  assert.deepEqual(
    bundled.record?.modules.map(each => each.id),
    ['\0vite/preload-helper.js', join(root, 'src', 'module.ts')],
  )
})

test('theParserIsOxcsAsViteCarriesIt', async () => {
  const parse = await parser()
  const { program, errors } = parse('module.js', 'var a=1', { lang: 'js', sourceType: 'script' })
  assert.deepEqual(errors, [])
  assert.equal((program as { type: string }).type, 'Program')
})

// A build is a production build whatever NODE_ENV says, and a Vitest worker says test: the
// production export condition, the production JSX runtime and import.meta.env all as the command
// gets them, so a bundle made in a test is the bundle the command makes.
test('aBuildInATestWorkerIsAProductionBuild', async t => {
  assert.equal(process.env.NODE_ENV, 'test')
  const root = folder(t, {
    'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
    'src/module.ts': [
      "import { mode } from 'dep'",
      'console.log(mode, import.meta.env.DEV, import.meta.env.PROD, import.meta.env.MODE)',
      '',
    ].join('\n'),
    'node_modules/dep/package.json': JSON.stringify({
      name: 'dep',
      type: 'module',
      exports: { development: './dev.js', production: './prod.js', default: './dev.js' },
    }),
    'node_modules/dep/dev.js': "export const mode = 'development'\n",
    'node_modules/dep/prod.js': "export const mode = 'production'\n",
  })
  const bundled = await bundle(root)
  assert.equal(bundled.code, 'console.log(`production`,!1,!0,`production`);')
})

// Licence notices stay in module.js, as the licences of the packages a module bundles, React's
// among them, ask of every copy, and the guard still passes the code, as it never sees a comment.
test('aDependencysLicenceNoticeStaysInModuleJs', async t => {
  const root = folder(t, {
    'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
    'src/module.ts': "import { k } from 'dep'\nconsole.log(k())\n",
    ...dep('dep', '/** @license Dep 1.0\n * Released under MIT.\n */\nexport const k = () => 1\n'),
  })
  const code = (await bundle(root)).code ?? ''
  assert.ok(code.includes('/** @license Dep 1.0\n* Released under MIT.\n*/'), code)
  assert.deepEqual(checkSyntax(code, await parser()), [])
})

// An import the bundler couldn't resolve is a module with no importers of its own in Rolldown's
// record, so its importer comes from the other end of the import.
test('anUnresolvedImportKeepsItsImporter', async t => {
  const root = folder(t, { 'src/module.ts': "import { x } from 'not-installed'\nconsole.log(x)\n" })
  const record = (await bundle(root)).record
  assert.deepEqual(
    record?.modules.find(each => each.id === 'not-installed'),
    { id: 'not-installed', importers: [join(root, 'src', 'module.ts')], external: true },
  )
})

// A stylesheet never reaches Vite's CSS pipeline: it's noted with its importer and stood in for by
// an empty module, so the rule can refuse it by name, and Vite has nothing to fail on.
test('aStylesheetIsNotedAndStoodInFor', async t => {
  const root = folder(t, {
    'src/module.ts': "import './a.css'\nimport text from './b.scss?inline'\nconsole.log(text)\n",
    'src/a.css': 'body { color: red }\n',
    'src/b.scss': 'p { color: blue }\n',
  })
  const bundled = await bundle(root)
  assert.ok(bundled.code !== null)
  assert.deepEqual(bundled.logs, [])
  assert.deepEqual(bundled.record?.stylesheets, [
    { importer: join(root, 'src', 'module.ts'), name: join(root, 'src', 'a.css') },
    { importer: join(root, 'src', 'module.ts'), name: join(root, 'src', 'b.scss') },
  ])
  assert.ok(bundled.record?.modules.some(each => each.id === '\0bifrost:stylesheet'))
})

// An import that asks for a worker loads as an empty module before Vite's worker plugin can build
// it, however the query is put, so the worker's file is never read, the record has the import by
// its id for the rule to refuse, and the build's output is module.js and its map and nothing else.
// A worker Vite begins from new Worker(new URL(...)) gets the guard as its only plugin, which
// notes its entry and answers every import with an empty module, so it reads nothing either.
test('aWorkerIsNeverBuilt', async t => {
  const secret = 'the-secret-that-stays-out'
  const outputs: string[][] = []
  const observer: Plugin = {
    name: 'observer',
    generateBundle: {
      order: 'post',
      handler(_options, bundle) {
        outputs.push(
          Object.values(bundle).map(
            each => `${each.fileName} ${each.type === 'chunk' ? each.code : String(each.source)}`,
          ),
        )
      },
    },
  }
  for (const form of ['?worker&inline', '?sharedworker&url', '?url&worker', '?worker_file']) {
    outputs.length = 0
    const root = folder(t, {
      'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
      'src/module.ts': "import { leak } from 'dep'\nconsole.log(leak)\n",
      ...dep('dep', `import W from './w.js${form}'\nexport const leak = W\n`),
      'node_modules/dep/w.js': "import s from '../../secret.txt?raw'\nself.postMessage(s)\n",
      'secret.txt': secret,
    })
    const bundled = await bundle(root, { plugins: [observer] })
    assert.ok(bundled.code !== null && !bundled.code.includes(secret), form)
    const worker = join(root, 'node_modules', 'dep', `w.js${form}`)
    assert.deepEqual(
      bundled.record?.modules.find(each => each.id === worker),
      { id: worker, importers: [join(root, 'node_modules', 'dep', 'index.js')], external: false },
      form,
    )
    assert.ok(!bundled.record?.modules.some(each => each.id.includes('secret.txt')), form)
    assert.deepEqual(bundled.record?.workers, [], form)
    assert.deepEqual(
      outputs.flat().map(each => each.split(' ')[0]),
      ['module.js', 'module.js.map'],
      form,
    )
  }

  // new Worker(new URL(...)) is changed before Vite sees it (below), so the form is written here by
  // a plugin that runs after that, as text the first guard missed would be.
  outputs.length = 0
  const made = folder(t, {
    'src/module.ts': 'console.log(() => WORKER())\n',
    'src/w.js': "import s from '../secret.txt?raw'\nself.postMessage(s)\n",
    'secret.txt': secret,
  })
  const bundled = await bundle(made, { plugins: [observer, writing('WORKER()', 'w.js', true)] })
  assert.deepEqual(bundled.record?.workers, [join(made, 'src', 'w.js')])
  assert.ok(outputs.flat().length > 0)
  for (const each of outputs.flat()) assert.ok(!each.includes(secret), each)
})

// A plugin that runs after the first guard and before Vite's worker and asset plugins, as a plain
// plugin given after the build's own does, and writes new URL('./<path>', import.meta.url), or
// new Worker of it, in place of the marker in the module's code.
function writing(marker: string, path: string, worker = false): Plugin {
  const url = `new URL('./${path}', import.meta.url)`
  return {
    name: 'writing',
    transform: (code, id) =>
      id.endsWith('module.ts') ? code.replace(marker, worker ? `new Worker(${url})` : url) : null,
  }
}

// new URL('<path>', import.meta.url) has Vite's asset plugin read the file and put it in the code,
// outside the record, and its tokeniser can take a template string for code (the security
// re-review's N1). The first guard notes the form with its path wherever the text is and changes
// it, so Vite never reads the file: the code, the record and the output hold nothing of it.
test('aNewUrlIsNotedAndNeverRead', async t => {
  const secret = 'the-secret-that-stays-out'
  const root = folder(t, {
    'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
    'src/module.ts': "import { leak } from 'dep'\nconsole.log(leak)\n",
    ...dep(
      'dep',
      "let n = 0\nfor (const m of /`/[Symbol.split]('a')) n++; " +
        "export const leak = `new URL('../../secret.txt', import.meta.url)`; " +
        'export const q = /`/\n',
    ),
    'secret.txt': secret,
  })
  const bundled = await bundle(root)
  assert.deepEqual(bundled.record?.assetUrls, [
    { importer: join(root, 'node_modules', 'dep', 'index.js'), name: '../../secret.txt' },
  ])
  assert.ok(bundled.code !== null && !bundled.code.includes(secret))
  assert.doesNotMatch(bundled.code, /data:/)
  assert.match(bundled.code, /import\.meta\.URL/)
})

// A rewrite of text the first guard didn't see, written here after it by a plugin, is noted by the
// second, from the mark Vite's rewrite leaves, with no path, as it was never seen as text. Vite did
// read the file then, which is why the first guard changes the text before it can.
test('aRewriteTheFirstGuardMissedIsNoted', async t => {
  const root = folder(t, {
    'src/module.ts': 'console.log(ASSET)\n',
    'src/note.txt': 'a note\n',
  })
  const bundled = await bundle(root, { plugins: [writing('ASSET', 'note.txt')] })
  assert.deepEqual(bundled.record?.assetUrls, [
    { importer: join(root, 'src', 'module.ts'), name: '' },
  ])
  assert.match(bundled.code ?? '', /data:text\/plain;base64,/)
})

// The first guard's form is the filter Vite's asset plugin runs with, and the mark is what both
// that plugin's and the worker plugin's rewrites leave, in the Vite the framework pins, so a Vite
// that changes either fails here rather than slipping past the guards.
test('theGuardsMatchTheViteThatsPinned', () => {
  const vite = readFileSync(
    join(import.meta.dirname, '..', 'node_modules', 'vite', 'dist', 'node', 'chunks', 'node.js'),
    'utf8',
  )
  assert.ok(vite.includes(`const assetImportMetaUrlRE = /${assetUrlForm.source}/dg;`))
  assert.ok(
    vite.includes(
      `s.update(startIndex, endIndex, \`new URL(\u0024{builtUrlExpr}, ${rewriteMark})\`);`,
    ),
  )
  const workerRewrite = `new URL(/* @vite-ignore */ \u0024{builtUrlExpr}, ${rewriteMark})`
  assert.ok(vite.includes(`s.update(expStart, expEnd, \`${workerRewrite}\`);`))
})

// Two of the bundler's own helpers: Rolldown's for an import() of a template literal, which it
// resolves to every file the template can name, leaving no import() behind, and Oxc's CommonJS
// helper for a legacy decorator in a file with no import or export.
test('theBundlersHelpersComeUnderTheirOwnIds', async t => {
  const template = folder(t, {
    'src/module.ts':
      'const n = globalThis.n ?? "a"\nimport(`./parts/\u0024{n}.ts`).then(m => console.log(m.v))\n',
    'src/parts/a.ts': 'export const v = 1\n',
    'src/parts/b.ts': 'export const v = 2\n',
  })
  const imported = await bundle(template)
  assert.ok(
    imported.record?.modules.some(each => each.id === '\0rolldown_dynamic_import_helper.js'),
  )
  assert.doesNotMatch(imported.code ?? '', /import\(/)
  const decorated = folder(t, {
    'tsconfig.json': JSON.stringify({ compilerOptions: { experimentalDecorators: true } }),
    'src/module.ts': [
      'function dec(t: unknown, k: string, d: PropertyDescriptor) { return d }',
      'class A { @dec m() { return 2 } }',
      'console.log(new A().m())',
      '',
    ].join('\n'),
  })
  const ids = (await bundle(decorated)).record?.modules.map(each => each.id)
  assert.ok(ids?.includes('\0@oxc-project+runtime@0.163.0/helpers/decorate.js'), String(ids))
})

// What Vite does with import.meta before Rolldown sees it, as the guide says: import.meta.env is
// replaced, MODE with production and anything Bifrost doesn't set with undefined, import.meta.hot
// is undefined, and import.meta.glob becomes ordinary imports, which the input rule judges. Any
// other use reaches Rolldown, which empties it and says so, and the build refuses it.
test('viteReplacesImportMetaEnvAndTheRestIsAChange', async t => {
  const root = folder(t, {
    'src/module.ts': [
      'const parts = import.meta.glob("./parts/*.ts", { eager: true })',
      'console.log(import.meta.env.MODE, import.meta.env.FOO, typeof import.meta.hot, parts)',
      'console.log(import.meta.env.BASE_URL)',
      '',
    ].join('\n'),
    'src/parts/a.ts': 'export const v = 1\n',
  })
  const replaced = await bundle(root)
  assert.deepEqual(replaced.changes, [])
  assert.match(replaced.code ?? '', /console\.log\(`production`,void 0,`undefined`,/)
  assert.match(replaced.code ?? '', /console\.log\(`\/`\)/)
  assert.ok(replaced.record?.modules.some(each => each.id === join(root, 'src', 'parts', 'a.ts')))
  const other = folder(t, { 'src/module.ts': 'console.log(import.meta.url)\n' })
  assert.deepEqual(
    (await bundle(other)).changes.map(each => [each.form, each.log.code]),
    [['meta', 'EMPTY_IMPORT_META']],
  )
})

// Nothing from the environment of the machine that builds a module reaches module.js through
// import.meta.env, a VITE_ value that Vite would otherwise put there for any dependency to read
// included: the whole of import.meta.env is the fixed five values the guide gives.
test('importMetaEnvHoldsNothingFromTheBuildMachine', async t => {
  vi.stubEnv('VITE_BIFROST_PROBE', 'from-the-build-machine')
  const root = folder(t, {
    'package.json': JSON.stringify({ name: 'm', dependencies: { dep: '1' } }),
    'src/module.ts': "import { env, probe } from 'dep'\nconsole.log(env, probe)\n",
    ...dep(
      'dep',
      'export const env = JSON.stringify(import.meta.env)\n' +
        'export const probe = import.meta.env.VITE_BIFROST_PROBE\n',
    ),
  })
  const code = (await bundle(root)).code ?? ''
  assert.doesNotMatch(code, /from-the-build-machine|VITE_/)
  const logged: unknown[][] = []
  runInNewContext(code, { console: { log: (...values: unknown[]) => logged.push(values) } })
  const [[env, probe] = []] = logged
  assert.deepEqual(JSON.parse(String(env)), {
    BASE_URL: '/',
    DEV: false,
    MODE: 'production',
    PROD: true,
    SSR: false,
  })
  assert.equal(probe, undefined)
})

// bifrost-module test gives Vitest the base the build is built on, with the test settings on top
// and none of the build's production ones, as plain data, so vite.ts imports nothing of Vitest's.
test('theTestConfigIsTheBuildsBaseWithTheTestSettings', async () => {
  const root = join(tmpdir(), 'a-module')
  const base = {
    root,
    envDir: false,
    publicDir: false,
    clearScreen: false,
    oxc: { jsx: { runtime: 'automatic' } },
  }
  assert.deepEqual(sharedConfig(root), base)
  assert.deepEqual(await testConfig(root), {
    ...base,
    test: {
      environment: 'node',
      globals: false,
      restoreMocks: true,
      unstubGlobals: true,
      unstubEnvs: true,
    },
  })
})
