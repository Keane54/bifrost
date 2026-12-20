// Tests the Vite layer on small modules in temporary folders: one IIFE with its hidden map, the
// record of what the bundle read, every warning Rolldown, a plugin or Vite gives, the changes a
// transform would make without a word, and Rolldown's own refusals as plain data. Vitest runs this
// file as it is: pnpm exec vitest run framework/test/vite.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import type { Plugin } from 'vite'
import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type { InputRecord } from '../src/build/inputs.ts'
import type { BundleRequest, FixtureOverlay } from '../src/build/vite.ts'
import { bundleTarget, bundleWithVite, parser } from '../src/build/vite.ts'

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
