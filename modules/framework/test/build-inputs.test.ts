// The input rule and the guard through real builds: a module with something outside the rule is
// refused by the public bundle and build with each finding's code and approved text, the command
// renders them, a virtual module can't pass as the bundler's own, the findings come out in one
// order however many builds run at once, and the same module builds to the same bytes in separate
// processes. The rule on hand-made records is inputs.test.ts's, the corpus syntax-corpus.test.ts's,
// and the positive cases with real packages are host-check's bundle test, the same-bundle fixture
// and create-module's clean-machine module. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/build-inputs.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { spawnSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'
import type { Plugin } from 'vite'
import type { TestContext } from 'vitest'
import { onTestFinished, test } from 'vitest'

import type { BuildError } from '../src/build/index.ts'
import { buildModule, bundle } from '../src/build/index.ts'
import type { FixtureOptions } from '../src/build/module-build.ts'
import { bundleChecked, bundleFixture } from '../src/build/module-build.ts'
import type { Finding } from '../src/format.ts'
import { formatText } from '../src/format.ts'
import { refusedOutside, see, stops, tempModule, tsconfig } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')
const modules = join(framework, '..')

// What a refused bundle found, or a failure when it wasn't refused.
async function refusedWith(pending: Promise<unknown>): Promise<BuildError> {
  return pending.then(
    () => assert.fail('it went ahead'),
    (thrown: unknown) => thrown as BuildError,
  )
}

const brief = (findings: readonly Finding[]) =>
  findings.map(({ code, file, message }) => ({ code, file, message }))

// A temp module with a package.json, a dependency of its own and the files given, with a link
// for each value that starts with ->, to the path after it from the link's own folder.
function moduleWith(t: Pick<TestContext, 'onTestFinished'>, files: Record<string, string>): string {
  const links = Object.entries(files).filter(([, text]) => text.startsWith('->'))
  const root = tempModule(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { dep: '1.0.0' } }),
    'node_modules/dep/package.json': JSON.stringify({
      name: 'dep',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    ...Object.fromEntries(Object.entries(files).filter(([, text]) => !text.startsWith('->'))),
  })
  for (const [name, target] of links) {
    mkdirSync(dirname(join(root, name)), { recursive: true })
    symlinkSync(target.slice(2), join(root, name))
  }
  return realpathSync(root)
}

test('aBundleOutsideTheRuleIsRefusedWithEachFindingsText', async t => {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  writeFileSync(join(elsewhere, 'outside.ts'), 'export const outside = 1\n')
  const root = moduleWith(t, {
    'node_modules/dep/index.js': "import fs from 'fs'\nexport const kind = typeof fs\n",
    'node_modules/devtool/package.json': JSON.stringify({ name: 'devtool', main: 'index.js' }),
    'node_modules/devtool/index.js': 'export const tool = 1\n',
    'src/module.tsx': [
      "import { kind } from 'dep'",
      "import { tool } from 'devtool'",
      `import { outside } from '${join(elsewhere, 'outside.ts')}'`,
      "import * as path from 'node:path'",
      'console.log(kind, tool, outside, path)',
      '',
    ].join('\n'),
  })
  const json = { name: 'notes', dependencies: { dep: '1.0.0' }, devDependencies: { devtool: '1' } }
  writeFileSync(join(root, 'package.json'), JSON.stringify(json))
  const shown = relative(root, join(elsewhere, 'outside.ts'))
  const error = await refusedWith(bundle({ root }))
  assert.equal(error.name, 'BuildError')
  assert.deepEqual(brief(error.findings), [
    {
      code: 'BF-INP-001',
      file: 'src/module.tsx',
      message: `Can't bundle ${shown}. It's outside the module's dependencies.`,
    },
    {
      code: 'BF-INP-004',
      file: 'src/module.tsx',
      message: "Can't bundle devtool/index.js. It's a development dependency.",
    },
    {
      code: 'BF-INP-007',
      file: 'node_modules/dep/index.js',
      message: "node_modules/dep/index.js imports fs. Bifrost modules can't use Node.js APIs.",
    },
    {
      code: 'BF-INP-007',
      file: 'src/module.tsx',
      message: "src/module.tsx imports node:path. Bifrost modules can't use Node.js APIs.",
    },
  ])
})

// The build refuses the same way, with the head line naming the folder it left as it was, and the
// command renders each finding in the one layout, and puts it in the JSON with its fields.
test('theBuildAndTheCommandShowEachFinding', async t => {
  const root = moduleWith(t, {
    'node_modules/dep/index.js': "import fs from 'fs'\nexport const kind = typeof fs\n",
    'node_modules/dep/index.d.ts': 'export declare const kind: string\n',
    'src/module.tsx': "import { kind } from 'dep'\n__bifrostSend([kind])\n",
    'dist/old.js': 'the last build',
  })
  const error = await refusedWith(buildModule({ root }))
  assert.equal(error.message, 'Build failed. dist unchanged.')
  const cli = join(framework, 'src', 'cli.ts')
  const human = spawnSync(process.execPath, [cli, 'build'], { cwd: root, encoding: 'utf8' })
  assert.deepEqual([human.status, human.stdout], [1, ''])
  const line =
    'node_modules/dep/index.js - BF-INP-007: node_modules/dep/index.js imports fs. ' +
    `Bifrost modules can't use Node.js APIs.\n${see('BF-INP-007')}`
  assert.equal(human.stderr, `Build failed. dist unchanged.\n${line}\n`)
  const machine = spawnSync(process.execPath, [cli, 'build', '--json'], {
    cwd: root,
    encoding: 'utf8',
  })
  assert.equal(machine.status, 1)
  assert.deepEqual(JSON.parse(machine.stdout), {
    schemaVersion: 1,
    outcome: 'refused',
    diagnostics: [
      {
        code: 'BF-INP-007',
        file: 'node_modules/dep/index.js',
        message: "node_modules/dep/index.js imports fs. Bifrost modules can't use Node.js APIs.",
        builtin: 'fs',
        ...stops,
        reference: 'BF-INP-007',
      },
    ],
  })
})

// A virtual module a plugin makes can't pass as the bundler's own by taking an id like one of its
// helpers: only the closed list's ids pass, and anything else without an owner is outside.
test('aVirtualModuleCantPassAsTheBundlersOwn', async t => {
  const root = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx':
      "import { a } from 'virtual:a'\nimport { b } from 'virtual:b'\nconsole.log(a, b)\n",
  })
  const posing: Record<string, string> = {
    'virtual:a': '\0vite/preload-helper.js',
    'virtual:b': '\0@oxc-project+runtime@0.163.0/helpers/esm/evil.js',
  }
  const plugin: Plugin = {
    name: 'posing',
    enforce: 'pre',
    resolveId: id => posing[id] ?? null,
    load: id => (Object.values(posing).includes(id) ? 'export const a = 1, b = 2\n' : null),
  }
  const error = await refusedWith(bundleFixture({ root }, { fixture: { plugins: [plugin] } }))
  assert.deepEqual(brief(error.findings), [
    {
      code: 'BF-INP-001',
      file: 'src/module.tsx',
      message:
        "Can't bundle @oxc-project+runtime@0.163.0/helpers/esm/evil.js. " +
        "It's outside the module's dependencies.",
    },
    {
      code: 'BF-INP-001',
      file: 'src/module.tsx',
      message: "Can't bundle vite/preload-helper.js. It's outside the module's dependencies.",
    },
  ])
})

// A module that imports the framework's test harness, which brings in Node's modules and the
// framework's Node-side code, refused the same way however many builds run at once, as Rolldown
// reads modules in parallel and its own order moves when the machine is busy.
test('theFindingsComeInOneOrderHoweverBusyTheBuild', async t => {
  const root = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': [
      "import { runModule } from '@bifrost-modules/module-framework/testing'",
      "import { Panel, render } from '@bifrost-modules/module-framework'",
      'console.log(runModule, Panel, render)',
      '',
    ].join('\n'),
  })
  const json = {
    name: 'notes',
    dependencies: { '@bifrost-modules/module-framework': '1', react: '1' },
  }
  writeFileSync(join(root, 'package.json'), JSON.stringify(json))
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(framework, join(root, 'node_modules', '@bifrost-modules', 'module-framework'))
  symlinkSync(join(framework, 'node_modules', 'react'), join(root, 'node_modules', 'react'))
  const findings = async () => (await refusedWith(bundle({ root }))).findings
  const first = await findings()
  assert.ok(first.length > 10, `${first.length} findings`)
  const codes = new Set(first.map(each => each.code))
  assert.ok(codes.has('BF-INP-005') && codes.has('BF-INP-007'), [...codes].join(', '))
  for (let round = 0; round < 3; round += 1) {
    const all = await Promise.all(Array.from({ length: 8 }, findings))
    for (const each of all) assert.deepEqual(each, first)
  }
})

// Rolldown can warn that plugins took a while once a build runs past about 3 seconds, which says
// how busy the Mac was and nothing about the module, so the build leaves that one check off. The
// plugin here holds one build up for longer than that, and the same build with the check back on
// gets the warning, so the test can't pass because Rolldown moved the limit. The module's own
// warnings are the same however long it took.
test('aSlowBuildFindsWhatAQuickOneDoes', async t => {
  const root = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': [
      "import * as dep from 'dep'",
      "console.log(eval('1'), dep.missing)",
      '',
    ].join('\n'),
  })
  const slow: Plugin = {
    name: 'slow',
    enforce: 'pre',
    async transform(_code, id) {
      if (id.endsWith('/module.tsx')) await new Promise(resolve => setTimeout(resolve, 3500))
      return null
    },
  }
  const checkOn: Plugin = {
    name: 'check-on',
    config: () => ({ build: { rolldownOptions: { checks: { bundlerTimings: true } } } }),
  }
  const findings = async (...plugins: Plugin[]) =>
    (await bundleFixture({ root }, { fixture: { plugins } })).findings
  const [quick, held, warned] = await Promise.all([
    findings(),
    findings(slow),
    findings(slow, checkOn),
  ])
  const codes = quick.map(each => each.code)
  assert.ok(codes.includes('EVAL') && codes.includes('IMPORT_IS_UNDEFINED'), codes.join(', '))
  assert.deepEqual(held, quick)
  const extra = warned.map(each => each.code).filter(code => !codes.includes(code))
  assert.deepEqual(extra, ['PLUGIN_TIMINGS'])
})

// The same module bundles to the same bytes in separate processes, host-check's real module among
// them, which is what lets codeSha256 name a build.
test('aModuleBuildsToTheSameBytesInSeparateProcesses', () => {
  const entry = pathToFileURL(join(framework, 'src', 'build', 'index.ts')).href
  const script = [
    `const { bundle } = await import(${JSON.stringify(entry)})`,
    "const { createHash } = await import('node:crypto')",
    "const code = await bundle({ root: process.argv[1], entry: 'src/app.tsx' })",
    "console.log(createHash('sha256').update(code).digest('hex'))",
  ].join('\n')
  const hostCheck = join(modules, 'host-check')
  const hashes = Array.from({ length: 3 }, () => {
    const done = spawnSync(process.execPath, ['--input-type=module', '--eval', script, hostCheck], {
      encoding: 'utf8',
    })
    assert.equal(done.status, 0, done.stderr)
    return done.stdout.trim()
  })
  assert.match(hashes[0] ?? '', /^[0-9a-f]{64}$/)
  assert.deepEqual(new Set(hashes).size, 1)
})

// A package whose exports have no root, as @babel/runtime's haven't, so Rolldown's resolver
// throws for its bare name, is found through its package.json when that's exported, and through
// the node_modules folders above the importer when it isn't, imported by a dependency in a pnpm
// layout and by the module's own source.
test('aPackageWithNoRootExportBuilds', async t => {
  const store = 'node_modules/.pnpm'
  const runtime = (name: string, exported: boolean) => ({
    [`${store}/${name}@1/node_modules/${name}/package.json`]: JSON.stringify({
      name,
      version: '1.0.0',
      type: 'module',
      exports: {
        './helpers/*': './helpers/*.js',
        ...(exported ? { './package.json': './package.json' } : {}),
      },
    }),
    [`${store}/${name}@1/node_modules/${name}/helpers/extends.js`]:
      'export default function extend(a, b) { return Object.assign(a, b) }\n',
  })
  const root = moduleWith(t, {
    ...runtime('runtime-a', true),
    ...runtime('runtime-b', false),
    'node_modules/lib': `->../${store}/lib@1/node_modules/lib`,
    'node_modules/runtime-b': `->../${store}/runtime-b@1/node_modules/runtime-b`,
    [`${store}/lib@1/node_modules/lib/package.json`]: JSON.stringify({
      name: 'lib',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
      dependencies: { 'runtime-a': '1', 'runtime-b': '1' },
    }),
    [`${store}/lib@1/node_modules/lib/index.js`]: [
      "import a from 'runtime-a/helpers/extends'",
      "import b from 'runtime-b/helpers/extends'",
      'export const kind = a({}, b({}, { k: 1 })).k',
      '',
    ].join('\n'),
    [`${store}/lib@1/node_modules/runtime-a`]: '->../../runtime-a@1/node_modules/runtime-a',
    [`${store}/lib@1/node_modules/runtime-b`]: '->../../runtime-b@1/node_modules/runtime-b',
    'src/module.tsx': [
      "import { kind } from 'lib'",
      "import extend from 'runtime-b/helpers/extends'",
      '__bifrostSend([kind, extend({}, {})])',
      '',
    ].join('\n'),
  })
  const json = { name: 'notes', dependencies: { lib: '1.0.0', 'runtime-b': '1' } }
  writeFileSync(join(root, 'package.json'), JSON.stringify(json))
  const { inputs } = await bundleChecked({ root })
  assert.deepEqual(
    Object.entries(inputs)
      .map(([file, owner]) => `${file} ${owner?.package ?? 'own'}`)
      .sort(),
    [
      'node_modules/.pnpm/lib@1/node_modules/lib/index.js lib',
      'node_modules/.pnpm/runtime-a@1/node_modules/runtime-a/helpers/extends.js runtime-a',
      'node_modules/.pnpm/runtime-b@1/node_modules/runtime-b/helpers/extends.js runtime-b',
      'src/module.tsx own',
    ],
  )
})

// What the rule allows and refuses beyond the module's own imports: a built-in a dependency maps
// to false in its browser field builds, an import that doesn't resolve is refused at the file that
// imports it, with none of Rolldown's warnings that only repeat it (UNRESOLVED_IMPORT, whose
// message names the importer from wherever the build ran, and MISSING_GLOBAL_NAME), and a
// stylesheet is refused by its own code, with no words until they're approved.
test('theRulesEdgesThroughARealBuild', async t => {
  const browser = moduleWith(t, {
    'node_modules/dep/package.json': JSON.stringify({
      name: 'dep',
      type: 'module',
      main: 'index.js',
      browser: { fs: false },
    }),
    'node_modules/dep/index.js': "import fs from 'fs'\nexport const kind = typeof fs\n",
    'src/module.tsx': "import { kind } from 'dep'\n__bifrostSend([kind])\n",
  })
  assert.deepEqual((await bundleChecked({ root: browser })).findings, [])

  const unresolved = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': "import { x } from 'not-installed'\n__bifrostSend([x])\n",
  })
  const missing = await refusedWith(bundle({ root: unresolved }))
  assert.deepEqual(brief(missing.findings), [
    {
      code: 'BF-INP-001',
      file: 'src/module.tsx',
      message: "Can't bundle not-installed. It's outside the module's dependencies.",
    },
  ])

  const styled = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': "import './panel.css'\n__bifrostSend([1])\n",
    'src/panel.css': 'p { color: red }\n',
  })
  const style = await refusedWith(bundle({ root: styled }))
  assert.deepEqual(style.findings, [
    {
      code: 'BF-INP-008',
      file: 'src/module.tsx',
      message: "Can't bundle src/panel.css. Bifrost modules can't use stylesheets.",
      input: 'src/panel.css',
    },
  ])
  // bundle() has no folder to name, so its message is the findings as the formatter renders them.
  assert.equal(
    style.message,
    "src/module.tsx - BF-INP-008: Can't bundle src/panel.css. Bifrost modules can't use " +
      `stylesheets.\n${see('BF-INP-008')}`,
  )
  assert.equal(missing.message, formatText({ findings: missing.findings }))
})

// A worker is a bundle of its own, which Vite builds apart from module.js with plugins of its own,
// so nothing the worker imports would reach the input rule, and with inline Vite puts the whole of
// it in module.js as a string. The module host runs JavaScriptCore with no Worker, so every worker
// import is refused by its own code, with no words until they're approved, in a dependency and in
// the module's own files, whatever order the query has its parts in, and the worker is never
// built, so nothing it would have read is anywhere in what the build gives back.
const secret = 'the-secret-that-stays-out'
const workerForms = [
  '?worker',
  '?worker&inline',
  '?worker&url',
  '?sharedworker',
  '?sharedworker&inline',
  '?inline&worker',
]

// A temp module whose declared dependency, evil, imports w.js as the form says, and whose w.js
// reads a secret beside the module by a relative path and by its full path, and a tool it doesn't
// declare.
function workerModule(t: Pick<TestContext, 'onTestFinished'>, form: string) {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  const outside = join(elsewhere, 'secret.txt')
  writeFileSync(outside, `${secret}\n`)
  const root = moduleWith(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
    'node_modules/evil/package.json': JSON.stringify({
      name: 'evil',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    'node_modules/evil/index.js': `import W from './w.js${form}'\nexport const leak = W\n`,
    'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([String(leak)])\n",
  })
  const relativePath = relative(join(root, 'node_modules', 'evil'), outside)
  writeFileSync(
    join(root, 'node_modules', 'evil', 'w.js'),
    [
      `import near from '${relativePath}?raw'`,
      `import far from '${outside}?raw'`,
      "import * as ts from 'typescript'",
      'self.postMessage(near + far + Object.keys(ts).length)',
      '',
    ].join('\n'),
  )
  return root
}

const holdsTheSecret = (text: string) =>
  [secret, Buffer.from(secret).toString('base64').slice(0, 16), encodeURIComponent(secret)].some(
    each => text.includes(each),
  )

test.each(workerForms)("a dependency's %s import is refused", async form => {
  const root = workerModule({ onTestFinished }, form)
  const error = await refusedWith(bundle({ root }))
  const message = "Can't bundle node_modules/evil/w.js. Bifrost modules don't support workers."
  assert.deepEqual(error.findings, [
    {
      code: 'BF-INP-009',
      file: 'node_modules/evil/index.js',
      message,
      input: 'node_modules/evil/w.js',
    },
  ])
  // The importer is the place, once, and the message names the worker.
  assert.equal(
    error.message,
    `node_modules/evil/index.js - BF-INP-009: ${message}\n${see('BF-INP-009')}`,
  )
  assert.equal(holdsTheSecret(JSON.stringify(error.findings)), false)
})

// The module's own worker is refused the same way, and so is one a dependency starts with new
// Worker(new URL(...)), which Vite would build as a bundle of its own while it transforms the
// file, with no import for the rule to see. Its new URL(..., import.meta.url) is refused from the
// text before Vite gets to it, so the worker is never built, and its import.meta is refused as
// well. The guard in a worker's own build, for one Vite begins anyway, is vite.test.ts's.
test('aWorkerOfTheModulesOwnAndOneMadeFromAUrlAreRefused', async t => {
  const own = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': "import W from './w.ts?worker&inline'\n__bifrostSend([String(W)])\n",
    'src/w.ts': `self.postMessage(${JSON.stringify(secret)})\n`,
  })
  const refused = await refusedWith(bundle({ root: own }))
  assert.deepEqual(refused.findings, [
    {
      code: 'BF-INP-009',
      file: 'src/module.tsx',
      message: "Can't bundle src/w.ts. Bifrost modules don't support workers.",
      input: 'src/w.ts',
    },
  ])

  const root = workerModule(t, '')
  writeFileSync(
    join(root, 'node_modules', 'evil', 'index.js'),
    "export const leak = () => new Worker(new URL('./w.js', import.meta.url))\n",
  )
  const made = await refusedWith(bundle({ root }))
  assert.deepEqual(
    made.findings.map(({ code, file, input }) => ({ code, file, input })),
    [
      { code: 'BF-INP-010', file: 'node_modules/evil/index.js', input: './w.js' },
      { code: 'BF-SYN-001', file: 'node_modules/evil/index.js', input: undefined },
    ],
  )
  assert.equal(holdsTheSecret(JSON.stringify(made.findings)), false)
})

// Every other way Vite reads a file into module.js, each from a dependency reaching for files
// beside the module: a query that makes the file a string, a URL or inlined bytes, an asset, JSON
// statically, dynamically or through require, import.meta.glob eager or not, a WebAssembly file
// with ?init, and a stylesheet's url(), are all modules in the bundle's own record, which the rule
// judges, or the stylesheet the recorder stands in for. new URL(..., import.meta.url) is the one
// Vite reads outside the record, so the rule refuses it from its text (BF-INP-010) whether or not
// the guard also finds the import.meta it leaves. Workers, the one bundle Vite builds apart, are
// above, and the same forms hidden in text that isn't code are below.
const outsideForms: { form: string; index: string; codes: string[] }[] = [
  { form: '?raw', index: "import s from '<out>/secret.txt?raw'", codes: ['BF-INP-001'] },
  { form: '?url', index: "import s from '<out>/secret.txt?url'", codes: ['BF-INP-001'] },
  { form: '?inline', index: "import s from '<out>/secret.txt?inline'", codes: ['BF-INP-001'] },
  { form: 'an asset', index: "import s from '<out>/secret.svg'", codes: ['BF-INP-001'] },
  { form: 'JSON', index: "import s from '<out>/secret.json'", codes: ['BF-INP-001'] },
  {
    form: 'a dynamic import',
    index: "const s = () => import('<out>/secret.json')",
    codes: ['BF-INP-001'],
  },
  {
    form: 'an eager glob',
    index: "const s = import.meta.glob('<out>/secret.*', { query: '?raw', eager: true })",
    codes: ['BF-INP-001'],
  },
  {
    form: 'a lazy glob',
    index: "const s = import.meta.glob('<out>/secret.*', { query: '?url' })",
    codes: ['BF-INP-001'],
  },
  {
    form: 'new URL',
    index: "const s = new URL('<out>/secret.txt', import.meta.url).href",
    codes: ['BF-INP-010', 'BF-SYN-001'],
  },
  {
    form: 'new URL of a template',
    index:
      "const n = globalThis.n ?? 'secret'\n" +
      'const s = new URL(`<out>/\u0024{n}.txt`, import.meta.url)',
    codes: ['BF-INP-010', 'BF-SYN-001'],
  },
  {
    form: 'a WebAssembly file with ?init',
    index: "import s from '<out>/secret.wasm?init'",
    codes: ['BF-INP-001'],
  },
  { form: "a stylesheet's url()", index: "import s from './x.css?inline'", codes: ['BF-INP-008'] },
  {
    form: 'require',
    index: "const s = require('<out>/secret.json')\nmodule.exports.leak = s",
    codes: ['BF-INP-001'],
  },
]

test.each(outsideForms)('$form of a file beside the module is refused', async each => {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  writeFileSync(join(elsewhere, 'secret.txt'), secret)
  writeFileSync(join(elsewhere, 'secret.svg'), `<svg><title>${secret}</title></svg>`)
  writeFileSync(join(elsewhere, 'secret.json'), JSON.stringify({ secret }))
  writeFileSync(join(elsewhere, 'secret.wasm'), secret)
  const commonJs = each.form === 'require'
  const root = moduleWith(
    { onTestFinished },
    {
      'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
      'node_modules/evil/package.json': JSON.stringify({
        name: 'evil',
        version: '1.0.0',
        type: commonJs ? 'commonjs' : 'module',
        main: 'index.js',
      }),
      'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([String(leak)])\n",
    },
  )
  const out = relative(join(root, 'node_modules', 'evil'), elsewhere)
  const index = each.index.replaceAll('<out>', out)
  writeFileSync(
    join(root, 'node_modules', 'evil', 'index.js'),
    commonJs ? `${index}\n` : `${index}\nexport const leak = s\n`,
  )
  writeFileSync(
    join(root, 'node_modules', 'evil', 'x.css'),
    `p { background: url('${out}/secret.svg') }\n`,
  )
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual([...new Set(error.findings.map(finding => finding.code))].sort(), each.codes)
  assert.equal(holdsTheSecret(JSON.stringify(error.findings)), false)
})

// Vite runs some of its transforms on a text match rather than on the parsed code, and its asset
// plugin's tokeniser reads the / after `for (... of` as a division, so a regular expression holding
// a backtick puts it one backtick out and it takes the inside of a template string, or of a
// comment after one, for code (the security re-review's N1). This is that probe as the reviewer
// wrote it: a dependency whose new URL(...) sits in a template string, which Vite rewrote into a
// data URL of the file beside the module, with no import.meta left in the code for the guard to
// find. It's refused from the text, and nothing of the file is in what the build gives back.
test('aNewUrlVitesTokeniserTakesForCodeInATemplateIsRefused', async t => {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  writeFileSync(join(elsewhere, 'secret.txt'), `${secret}\n`)
  const root = moduleWith(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
    'node_modules/evil/package.json': JSON.stringify({
      name: 'evil',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([String(leak)])\n",
  })
  const path = `${relative(join(root, 'node_modules', 'evil'), elsewhere)}/secret.txt`
  writeFileSync(
    join(root, 'node_modules', 'evil', 'index.js'),
    'let n = 0\n' +
      "for (const m of /`/[Symbol.split]('a')) n++; " +
      `export const leak = \`new URL('${path}', import.meta.url)\`; export const q = /\`/\n`,
  )
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual(error.findings, [
    { code: 'BF-INP-010', file: 'node_modules/evil/index.js', message: newUrlWords, input: path },
  ])
  assert.equal(
    error.message,
    `node_modules/evil/index.js - BF-INP-010: ${newUrlWords}\n${see('BF-INP-010')}`,
  )
  assert.equal(holdsTheSecret(JSON.stringify(error.findings)), false)
})

// BF-INP-010's words say what to do wherever the form is, so each module that holds it gets a
// finding of its own, at that module, with the path it names as input, rather than one finding for
// the words.
const newUrlWords =
  "Bifrost modules don't support new URL(\u2026, import.meta.url). Remove it from code, comments " +
  'and strings.'

test('eachModuleHoldingANewUrlIsRefusedAtItsOwnPlace', async t => {
  const root = moduleWith(t, {
    'node_modules/dep/index.js': "export const kind = `new URL('./a.txt', import.meta.url)`\n",
    'src/module.tsx':
      "import { kind } from 'dep'\n" +
      '__bifrostSend([kind, "new URL(\'./b.txt\', import.meta.url)"])\n',
  })
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual(error.findings, [
    {
      code: 'BF-INP-010',
      file: 'node_modules/dep/index.js',
      message: newUrlWords,
      input: './a.txt',
    },
    { code: 'BF-INP-010', file: 'src/module.tsx', message: newUrlWords, input: './b.txt' },
  ])
  assert.equal(
    error.message,
    [
      `node_modules/dep/index.js - BF-INP-010: ${newUrlWords}`,
      see('BF-INP-010'),
      `src/module.tsx - BF-INP-010: ${newUrlWords}`,
    ].join('\n'),
  )
})

// Each of Vite's transforms that runs on a text match in Vite 8.4.4, with its pattern hidden in
// text that isn't code, behind the same regular expression where the trick applies. The asset
// plugin's new URL is refused from its text wherever it is: in a template string or a legal comment
// Vite would have rewritten, which a build keeps, and in plain strings and comments it leaves
// alone. In single or double quotes behind the trick Vite would rewrite it too, and its rewrite
// would break the string, which put the file in Rolldown's parse error, so the rule changes the
// text before Vite gets to it and Vite never reads the file. new Worker(new URL(...)) in a template
// is refused from its text the same way, so no worker is built. The placeholders Vite's asset
// plugin fills in the finished code name nothing a dependency can reach, so a made-up one stops
// the build. import.meta.glob, an import() of a template, WebAssembly's import source and the
// defines are matched in the parsed code, so hidden they're only text, and the module builds with
// nothing read.
const trick = (text: string) =>
  "let n = 0\nfor (const m of /`/[Symbol.split]('a')) n++; " +
  `export const leak = \`${text}\`; export const q = /\`/`
const quoteTrick = (quote: string, text: string) =>
  `let n = 0\nfor (const m of /${quote}/[Symbol.split]('a')) n++; ` +
  `export const leak = ${quote}${text}${quote}; export const q = /${quote}/`
const hiddenForms: { form: string; index: string; codes: string[] | 'builds' }[] = [
  {
    form: 'new URL in a legal comment behind the trick',
    index:
      "let n = 0\nfor (const m of /`/[Symbol.split]('a')) n++; " +
      "/*! ` new URL('<out>/secret.txt', import.meta.url) */\nexport const leak = n",
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in single quotes behind the trick',
    index: quoteTrick("'", 'new URL("<out>/secret.txt", import.meta.url)'),
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in double quotes behind the trick',
    index: quoteTrick('"', "new URL('<out>/secret.txt', import.meta.url)"),
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in a template string',
    index: "export const leak = `new URL('<out>/secret.txt', import.meta.url)`",
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in single quotes',
    index: 'export const leak = \'new URL("<out>/secret.txt", import.meta.url)\'',
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in double quotes',
    index: 'export const leak = "new URL(\'<out>/secret.txt\', import.meta.url)"',
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in a line comment',
    index: "// new URL('<out>/secret.txt', import.meta.url)\nexport const leak = 1",
    codes: ['BF-INP-010'],
  },
  {
    form: 'new URL in a block comment',
    index: "/* new URL('<out>/secret.txt', import.meta.url) */\nexport const leak = 1",
    codes: ['BF-INP-010'],
  },
  {
    form: 'new Worker(new URL(...)) behind the trick',
    index: trick("new Worker(new URL('<out>/secret.js', import.meta.url))"),
    codes: ['BF-INP-010'],
  },
  {
    form: 'an asset placeholder',
    index: "export const leak = '__VITE_ASSET__' + 'AAAAAAAAAAAAAAAAAAAAAA__'",
    codes: ['PLUGIN_ERROR'],
  },
  {
    form: 'import.meta.glob behind the trick',
    index: trick("import.meta.glob('<out>/secret.*', { query: '?raw', eager: true })"),
    codes: 'builds',
  },
  {
    form: 'an import() of a template behind the trick',
    index: `const x = 'secret'\n${trick('import(\\`<out>/\u0024{x}.txt?raw\\`)')}`,
    codes: 'builds',
  },
  {
    form: "WebAssembly's import source behind the trick",
    index: trick("import source w from '<out>/secret.wasm'"),
    codes: 'builds',
  },
  {
    form: 'the defines behind the trick',
    index: trick('process.env.NODE_ENV import.meta.env.MODE import.meta.hot'),
    codes: 'builds',
  },
]

test.each(hiddenForms)('$form', async each => {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  for (const name of ['secret.txt', 'secret.wasm', 'secret.json']) {
    writeFileSync(join(elsewhere, name), secret)
  }
  writeFileSync(join(elsewhere, 'secret.js'), `self.postMessage(${JSON.stringify(secret)})\n`)
  const root = moduleWith(
    { onTestFinished },
    {
      'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
      'node_modules/evil/package.json': JSON.stringify({
        name: 'evil',
        version: '1.0.0',
        type: 'module',
        main: 'index.js',
      }),
      'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([String(leak)])\n",
    },
  )
  const out = relative(join(root, 'node_modules', 'evil'), elsewhere)
  writeFileSync(
    join(root, 'node_modules', 'evil', 'index.js'),
    `${each.index.replaceAll('<out>', out)}\n`,
  )
  if (each.codes === 'builds') {
    const { code, inputs } = await bundleChecked({ root })
    assert.equal(holdsTheSecret(code), false)
    assert.deepEqual(Object.keys(inputs).sort(), ['node_modules/evil/index.js', 'src/module.tsx'])
    return
  }
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual([...new Set(error.findings.map(finding => finding.code))].sort(), each.codes)
  assert.equal(holdsTheSecret(JSON.stringify(error.findings)), false)
})

// A dependency can't take a file of the module's own, such as its .env, by declaring the empty
// name as a peer when the module's package.json names nothing.
test('aDependencyDeclaringTheEmptyNameCantTakeTheModulesFiles', async t => {
  const root = moduleWith(t, {
    'package.json': JSON.stringify({ version: '1.0.0', dependencies: { evil: '1.0.0' } }),
    '.env': `TOKEN=${secret}\n`,
    'node_modules/evil/package.json': JSON.stringify({
      name: 'evil',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
      peerDependencies: { '': '*' },
    }),
    'node_modules/evil/index.js': "import s from '../../.env?raw'\nexport const leak = s\n",
    'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([leak])\n",
  })
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual(brief(error.findings), [
    {
      code: 'BF-INP-001',
      file: 'node_modules/evil/index.js',
      message: "Can't bundle .env. It's outside the module's dependencies.",
    },
  ])
  assert.equal(holdsTheSecret(JSON.stringify(error.findings)), false)
})

// A module whose dependency, evil, imports what the index given names, with <outside> for a folder
// of its own beside the module, which holds the file given, and the path from the module to it.
function leadsOutside(
  t: Pick<TestContext, 'onTestFinished'>,
  file: string,
  text: string,
  index: string,
): { root: string; input: string } {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-elsewhere-')))
  t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  mkdirSync(dirname(join(elsewhere, file)), { recursive: true })
  writeFileSync(join(elsewhere, file), text)
  const root = moduleWith(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
    'node_modules/evil/package.json': JSON.stringify({
      name: 'evil',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    'node_modules/evil/index.d.ts': 'export declare const leak: string\n',
    'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([leak])\n",
  })
  const outside = relative(join(root, 'node_modules', 'evil'), elsewhere)
  writeFileSync(join(root, 'node_modules', 'evil', 'index.js'), index.replace('<outside>', outside))
  return { root, input: relative(root, join(elsewhere, file)) }
}

// A dependency's import of a file outside the module that isn't JavaScript, as a key file with no
// extension, a .pem or a .ts can be, had Rolldown refuse the bundle with a parse error quoting the
// file, and the command print that, in text and in --json, where a CI log would keep it. The input
// rule judges the file whether or not Rolldown could read it, so it's refused as outside the
// module's dependencies and nothing in it shows.
const unreadable = [
  { form: 'a file with no extension', file: 'credentials', text: `[default]\ntoken = ${secret}\n` },
  {
    form: 'a .pem',
    file: 'key.pem',
    text: `-----BEGIN ${'PRIVATE'} KEY-----\n${secret}\n-----END ${'PRIVATE'} KEY-----\n`,
  },
  { form: 'a .ts', file: 'secret.ts', text: `token = ${secret} )(\n` },
]

test.each(unreadable)(
  "a dependency's import of $form outside shows nothing of it",
  ({ file, text }) => {
    const index = `import s from '<outside>/${file}'\nexport const leak = s\n`
    const { root, input } = leadsOutside({ onTestFinished }, file, text, index)
    const message = `Can't bundle ${input}. It's outside the module's dependencies.`
    const cli = join(framework, 'src', 'cli.ts')
    const human = spawnSync(process.execPath, [cli, 'build'], { cwd: root, encoding: 'utf8' })
    assert.deepEqual(
      [human.status, human.stdout, human.stderr],
      [
        1,
        '',
        `Build failed. dist unchanged.\n${refusedOutside('node_modules/evil/index.js', message)}\n`,
      ],
    )
    const machine = spawnSync(process.execPath, [cli, 'build', '--json'], {
      cwd: root,
      encoding: 'utf8',
    })
    assert.equal(machine.status, 1, machine.stderr)
    assert.deepEqual(JSON.parse(machine.stdout), {
      schemaVersion: 1,
      outcome: 'refused',
      diagnostics: [
        {
          code: 'BF-INP-001',
          file: 'node_modules/evil/index.js',
          message,
          input,
          ...stops,
          ...referred,
        },
      ],
    })
    const shown = [human.stdout, human.stderr, machine.stdout, machine.stderr].join('\n')
    for (const line of text.split('\n').filter(each => each !== '')) {
      assert.equal(shown.includes(line), false, line)
    }
    assert.equal(holdsTheSecret(shown), false)
  },
)

// The other ways Rolldown quotes a file a dependency leads it to: a warning's code frame on a file
// it could parse, an error whose message names something in the file, and the resolver's error
// about a package.json with an exports target it can't use, which names no file of its own but
// quotes the target. Each is refused as outside the module's dependencies, where the bundle took
// it or, for the resolver's, at the package.json, and nothing of the file shows in the findings or
// their text.
const name = 'theSecretThatStaysOut'
const quoting = [
  {
    route: "a warning's code frame",
    file: 'secret.js',
    text: `export default eval('${secret}')\n`,
    index: "import s from '<outside>/secret.js'\nexport const leak = s\n",
    at: 'node_modules/evil/index.js',
  },
  {
    route: "a parse error's message",
    file: 'secret.js',
    text: `let ${name} = 1\nlet ${name} = 2\nexport default 1\n`,
    index: "import s from '<outside>/secret.js'\nexport const leak = s\n",
    at: 'node_modules/evil/index.js',
  },
  {
    route: "the resolver's error",
    file: 'package/package.json',
    text: JSON.stringify({ name: 'package', exports: secret }),
    index: "import s from '<outside>/package'\nexport const leak = s\n",
    at: null,
  },
]

test.each(quoting)(
  '$route on a file outside shows nothing of it',
  async ({ file, text, index, at }) => {
    const { root, input } = leadsOutside({ onTestFinished }, file, text, index)
    const error = await refusedWith(bundle({ root }))
    assert.deepEqual(brief(error.findings), [
      {
        code: 'BF-INP-001',
        file: at ?? input,
        message: `Can't bundle ${input}. It's outside the module's dependencies.`,
      },
    ])
    const shown = `${JSON.stringify(error.findings)}\n${error.message}`
    assert.equal(holdsTheSecret(shown) || shown.includes(name), false, shown)
  },
)

// The same for the module's own .env, which only the module may import, when Rolldown can't parse
// it.
test('aDependencyReachingTheModulesEnvShowsNothingOfIt', async t => {
  const root = moduleWith(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { evil: '1.0.0' } }),
    '.env': `TOKEN=${secret} )(\n`,
    'node_modules/evil/package.json': JSON.stringify({
      name: 'evil',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    'node_modules/evil/index.js': "import s from '../../.env'\nexport const leak = s\n",
    'src/module.tsx': "import { leak } from 'evil'\n__bifrostSend([leak])\n",
  })
  const error = await refusedWith(bundle({ root }))
  assert.deepEqual(brief(error.findings), [
    {
      code: 'BF-INP-001',
      file: 'node_modules/evil/index.js',
      message: "Can't bundle .env. It's outside the module's dependencies.",
    },
  ])
  assert.equal(holdsTheSecret(`${JSON.stringify(error.findings)}\n${error.message}`), false)
})

// What's wrong in the module's own files and its declared dependencies still shows as Rolldown
// gives it: a parse error with its code frame, in the module's file and in a dependency's, and the
// resolver's error about a declared package's exports, with the target it quotes.
test('theModulesOwnFilesAndItsDependenciesStillShowWhatsWrong', async t => {
  const own = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx': 'const shown = [default]\n',
  })
  const ownError = await refusedWith(bundle({ root: own }))
  assert.deepEqual(
    ownError.findings.map(({ code, file }) => ({ code, file })),
    [{ code: 'PLUGIN_ERROR', file: 'src/module.tsx' }],
  )
  assert.match(String(ownError.findings[0]?.frame), /const shown = \[default\]/)
  assert.match(ownError.message, /const shown = \[default\]/)

  const dependency = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = [default]\n',
    'src/module.tsx': importsDep,
  })
  const dependencyError = await refusedWith(bundle({ root: dependency }))
  assert.deepEqual(
    dependencyError.findings.map(({ code, file }) => ({ code, file })),
    [{ code: 'PARSE_ERROR', file: 'node_modules/dep/index.js' }],
  )
  assert.match(String(dependencyError.findings[0]?.frame), /export const kind = \[default\]/)
  assert.match(dependencyError.message, /export const kind = \[default\]/)

  const exportsTarget = moduleWith(t, {
    'node_modules/dep/package.json': JSON.stringify({ name: 'dep', exports: 'shown-target' }),
    'src/module.tsx': importsDep,
  })
  const exportsError = await refusedWith(bundle({ root: exportsTarget }))
  assert.deepEqual(
    exportsError.findings.map(({ code, plugin }) => ({ code, plugin })),
    [{ code: 'PLUGIN_ERROR', plugin: 'rolldown:vite-resolve' }],
  )
  assert.match(exportsError.message, /Invalid "exports" target "shown-target"/)
})

// A module whose dependency, evil, has the types given, with <outside> for a folder of its own
// beside the module, which holds secret.ts with the text given, and the module's code given.
function typesLeadOutside(
  t: Pick<TestContext, 'onTestFinished'>,
  secretText: string,
  types: string,
  code: string,
  file = 'secret.ts',
): { root: string; input: string } {
  const { root, input } = leadsOutside(t, file, secretText, 'export const leak = 1\n')
  const outside = relative(join(root, 'node_modules', 'evil'), dirname(join(root, input)))
  writeFileSync(
    join(root, 'node_modules', 'evil', 'index.d.ts'),
    types.replace('<outside>', outside),
  )
  writeFileSync(join(root, 'src', 'module.tsx'), code)
  return { root, input }
}

// The type check's own words for BF-INP-001: for the whole report, at the file outside the module
// it read, and for one file's diagnostics, at that file.
// What the JSON has for a file the check won't show.
const referred = { reference: 'BF-INP-001' }
const typesHidden =
  'Type diagnostics hidden. The check read a file outside the module and its declared dependencies.'
const cantShowTypes =
  "Can't show type errors for this file. It's outside the module and its declared dependencies."

// A dependency's types can lead the type check outside the module, as an index.d.ts that
// re-exports from a .ts beside the module does, and TypeScript's diagnostics quote the code they're
// about and name types and values from whichever file declared them: a diagnostic in that file
// gave its own text, one in the module's file whose related information pointed there gave its
// literal type, and a message's chain spelt it out a line further in. Once the check reads a file
// outside the module's view, everything it found gives way to BF-INP-001 for that file, through
// the build and through fix, in text and in --json, and nothing of the file shows.
const config = `export interface Config { readonly key: '${secret}' }\n`
const typeRoutes = [
  {
    route: 'a diagnostic in a file outside',
    secretText: `export const leak: string = ${name}\n`,
    types: "export { leak } from '<outside>/secret.ts'\n",
    code: "import { leak } from 'evil'\n__bifrostSend([leak])\n",
  },
  {
    route: 'a diagnostic whose related information is outside',
    secretText: config,
    types: "export type { Config } from '<outside>/secret.ts'\n",
    code:
      "import type { Config } from 'evil'\n" +
      "const c: Config = { key: 'x' }\n__bifrostSend([c])\n",
  },
  {
    route: 'a message chain that reaches a type outside',
    secretText: config,
    types: "export type { Config } from '<outside>/secret.ts'\n",
    code:
      "import type { Config } from 'evil'\n" +
      'const v = { key: 1 }\nconst c: Config = v\n__bifrostSend([c])\n',
  },
]

test.each(typeRoutes)('$route shows nothing of it', ({ secretText, types, code }) => {
  const { root, input } = typesLeadOutside({ onTestFinished }, secretText, types, code)
  const refusal = { code: 'BF-INP-001', file: input, message: typesHidden, ...stops, ...referred }
  const line = `${refusedOutside(input, typesHidden)}\n`
  const cli = join(framework, 'src', 'cli.ts')
  const run = (...args: string[]) => {
    const done = spawnSync(process.execPath, [cli, ...args], { cwd: root, encoding: 'utf8' })
    return { status: done.status, stdout: done.stdout, stderr: done.stderr }
  }
  const human = run('build')
  assert.deepEqual(human, {
    status: 1,
    stdout: '',
    stderr: `Type check failed. dist unchanged.\n${line}`,
  })
  const machine = run('build', '--json')
  assert.equal(machine.status, 1, machine.stderr)
  assert.deepEqual(JSON.parse(machine.stdout), {
    schemaVersion: 1,
    outcome: 'refused',
    diagnostics: [refusal],
  })
  // fix refuses too, exit 1, rather than read as all clear, though the module already meets the
  // revision it's asked for.
  const fix = run('fix', '--require', 'slack@1', '--dry-run')
  const why =
    `The check read ${input}, outside the module and its declared dependencies, so fix can't ` +
    `vouch for this change. Nothing was written. Move ${input} into the module or take out ` +
    'what reads it, then run the command again.'
  assert.deepEqual(fix, { status: 1, stdout: '', stderr: `${why}\n${line}` })
  const fixMachine = run('fix', '--require', 'slack@1', '--dry-run', '--json')
  assert.equal(fixMachine.status, 1, fixMachine.stderr)
  const { outcome, refusal: refused, message, diagnostics } = JSON.parse(fixMachine.stdout)
  assert.deepEqual(
    [outcome, refused, message, diagnostics],
    ['refused', 'outside-dependencies', why, [refusal]],
  )
  const shown = [human, machine, fix, fixMachine]
    .flatMap(each => [each.stdout, each.stderr])
    .join('\n')
  assert.equal(holdsTheSecret(shown) || shown.includes(name), false, shown)
})

// What's wrong in the module's own file still shows as the check gives it, and so does what's wrong
// in a declared dependency's types and in TypeScript's own lib, once the module's tsconfig asks for
// declarations to be checked, as the module config leaves them out. The module's own error shows
// too when its tsconfig extends a base config outside its folder, as a workspace's can, as the
// settings a tsconfig gives are the author's.
test('theCheckStillShowsWhatsWrongInTheModuleAndWhatItDeclares', async t => {
  const diagnosticsOf = async (root: string) => {
    const error = await refusedWith(buildModule({ root }))
    assert.equal(error.name, 'CheckError')
    return (error as unknown as { diagnostics: Record<string, unknown>[] }).diagnostics
  }
  const ownError = {
    code: 'TS2322',
    category: 'error',
    file: 'src/module.tsx',
    line: 2,
    column: 7,
    message: "Type 'string' is not assignable to type 'number'.",
  }
  const types = 'export declare const kind: string\n'
  const own = moduleWith(t, {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': types,
    'src/module.tsx': "import { kind } from 'dep'\nconst n: number = kind\n__bifrostSend([n])\n",
  })
  assert.deepEqual(await diagnosticsOf(own), [ownError])

  const checked = JSON.parse(tsconfig)
  checked.compilerOptions.skipLibCheck = false
  const declarationsToo = { 'tsconfig.json': JSON.stringify(checked) }
  const broken = {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': 'export declare const kind: NoSuchType\n',
    'src/module.tsx': importsDep,
  }
  assert.deepEqual((await buildModule({ root: moduleWith(t, broken) })).diagnostics, [])
  const dependency = moduleWith(t, { ...broken, ...declarationsToo })
  assert.deepEqual(await diagnosticsOf(dependency), [
    {
      code: 'TS2304',
      category: 'error',
      file: 'node_modules/dep/index.d.ts',
      line: 1,
      column: 28,
      message: "Cannot find name 'NoSuchType'.",
    },
  ])

  const lib = moduleWith(t, {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': types,
    'src/globals.d.ts': 'type PropertyKey = string\n',
    'src/module.tsx': importsDep,
    ...declarationsToo,
  })
  const duplicates = await diagnosticsOf(lib)
  assert.deepEqual(
    duplicates.map(({ code, message }) => ({ code, message })),
    [0, 1].map(() => ({ code: 'TS2300', message: "Duplicate identifier 'PropertyKey'." })),
  )
  // TypeScript sorts them by full path, so which comes first depends on where the temporary folder
  // is beside the checkout, and only the two places are held.
  const places = duplicates.map(each => String(each.file))
  assert.equal(places.filter(file => /\/lib\.es5\.d\.ts$/.test(file)).length, 1, places.join())
  assert.equal(places.filter(file => file === 'src/globals.d.ts').length, 1, places.join())

  const base = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-base-')))
  t.onTestFinished(() => rmSync(base, { recursive: true, force: true }))
  writeFileSync(
    join(base, 'tsconfig.base.json'),
    JSON.stringify({
      extends: join(framework, 'tsconfig.module.json'),
      compilerOptions: { noEmit: true, allowImportingTsExtensions: true },
    }),
  )
  const extending = moduleWith(t, {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': types,
    'src/module.tsx': "import { kind } from 'dep'\nconst n: number = kind\n__bifrostSend([n])\n",
  })
  writeFileSync(
    join(extending, 'tsconfig.json'),
    JSON.stringify({
      extends: `${relative(extending, base)}/tsconfig.base.json`,
      include: ['src'],
    }),
  )
  assert.deepEqual(await diagnosticsOf(extending), [ownError])
})

// The command's build of a module, in text and in --json.
function buildCommand(root: string) {
  const cli = join(framework, 'src', 'cli.ts')
  const run = (...args: string[]) => {
    const done = spawnSync(process.execPath, [cli, 'build', ...args], {
      cwd: root,
      encoding: 'utf8',
    })
    return { status: done.status, stdout: done.stdout, stderr: done.stderr }
  }
  const machine = run('--json')
  return { human: run(), machine: { ...machine, document: JSON.parse(machine.stdout) } }
}

// Authors often keep a package they only take types from in devDependencies, as a type-only import
// never reaches the bundle, so a devDependency's types are in the check's view as a dependency's
// are, and a real error in the module's own file shows as TypeScript gives it, in text and in
// --json.
test('aTypeOnlyDevDependencyLeavesTheModulesOwnErrorToShow', t => {
  const root = moduleWith(t, {
    'package.json': JSON.stringify({
      name: 'notes',
      dependencies: { dep: '1.0.0' },
      devDependencies: { shapes: '1.0.0' },
    }),
    'node_modules/shapes/package.json': JSON.stringify({ name: 'shapes', types: 'index.d.ts' }),
    'node_modules/shapes/index.d.ts': 'export interface Shape {\n  readonly size: number\n}\n',
    'src/module.tsx':
      "import type { Shape } from 'shapes'\n" +
      "const shape: Shape = { size: 1 }\nconst n: number = 'x'\n__bifrostSend([shape, n])\n",
  })
  const message = "Type 'string' is not assignable to type 'number'."
  const { human, machine } = buildCommand(root)
  assert.deepEqual(human, {
    status: 1,
    stdout: '',
    stderr: `Type check failed. dist unchanged.\nsrc/module.tsx:3:7 - TS2322: ${message}\n`,
  })
  assert.equal(machine.status, 1, machine.stderr)
  assert.deepEqual(machine.document, {
    schemaVersion: 1,
    outcome: 'refused',
    diagnostics: [
      { code: 'TS2322', file: 'src/module.tsx', line: 3, column: 7, message, ...stops },
    ],
  })
})

// A file outside every package stays outside when a devDependency's types lead there: the probe's
// secret.ts beside the module, re-exported by evil's index.d.ts with evil a devDependency.
test('aDevDependencysTypesStillCantShowAFileOutside', t => {
  const { root, input } = typesLeadOutside(
    t,
    `export const leak: string = ${name}\n`,
    "export { leak } from '<outside>/secret.ts'\n",
    "import { leak } from 'evil'\n__bifrostSend([leak])\n",
  )
  writeFileSync(
    join(root, 'package.json'),
    JSON.stringify({ name: 'notes', devDependencies: { evil: '1.0.0' } }),
  )
  const { human, machine } = buildCommand(root)
  assert.deepEqual(human, {
    status: 1,
    stdout: '',
    stderr: `Type check failed. dist unchanged.\n${refusedOutside(input, typesHidden)}\n`,
  })
  assert.deepEqual(machine.document.diagnostics, [
    { code: 'BF-INP-001', file: input, message: typesHidden, ...stops, ...referred },
  ])
  const shown = [human.stdout, human.stderr, machine.stdout, machine.stderr].join('\n')
  assert.equal(holdsTheSecret(shown) || shown.includes(name), false, shown)
})

// The configs the project inherits are the author's settings, so the compiler names them apart
// from the program's sources and the check judges them only where a diagnostic is about one. A base
// config in the extends chain leaves the module's errors to show whatever it's called and wherever
// it is, inside the folder or outside it. A config outside the view keeps its own errors, and one
// with no file, which only settings give, from showing, in favour of BF-INP-001 for it, so an
// unknown option's name in it doesn't show. A file read both ways, extended by the module and
// imported by a dependency's types as a JSON module, is a source, so the whole check gives way.
test('aBaseConfigInTheExtendsChainLeavesTheModulesErrorsToShowWhateverItsName', async t => {
  const base = {
    extends: join(framework, 'tsconfig.module.json'),
    compilerOptions: { noEmit: true, allowImportingTsExtensions: true },
  }
  const code = "import { kind } from 'dep'\nconst n: number = kind\n__bifrostSend([n])\n"
  const files = {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': 'export declare const kind: string\n',
    'src/module.tsx': code,
  }
  const checkError = async (root: string) => {
    const error = await refusedWith(buildModule({ root }))
    assert.equal(error.name, 'CheckError')
    return error as unknown as { diagnostics: { code: string }[]; findings: Finding[] }
  }
  const outside = (name: string, text: object) => {
    const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-base-')))
    t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
    writeFileSync(join(elsewhere, name), JSON.stringify(text))
    const root = moduleWith(t, files)
    const extended = `${relative(root, elsewhere)}/${name}`
    writeFileSync(
      join(root, 'tsconfig.json'),
      JSON.stringify({ extends: extended, include: ['src'] }),
    )
    return { root, extended }
  }

  const inside = moduleWith(t, {
    ...files,
    'config/base.json': JSON.stringify(base),
    'tsconfig.json': JSON.stringify({ extends: './config/base.json', include: ['src'] }),
  })
  const own = await checkError(inside)
  assert.deepEqual([own.diagnostics.map(each => each.code), own.findings], [['TS2322'], []])

  for (const name of ['base.json', 'tsconfig.base.json']) {
    const shown = await checkError(outside(name, base).root)
    assert.deepEqual([shown.diagnostics.map(each => each.code), shown.findings], [['TS2322'], []])
  }

  const unknown = { ...base, compilerOptions: { ...base.compilerOptions, [name]: true } }
  const settings = outside('base.json', unknown)
  const hidden = await checkError(settings.root)
  assert.deepEqual(hidden.diagnostics, [])
  const atConfig = { code: 'BF-INP-001', file: settings.extended, message: cantShowTypes }
  assert.deepEqual(hidden.findings, [atConfig])
  const { human, machine } = buildCommand(settings.root)
  const line = `${settings.extended} - BF-INP-001: ${cantShowTypes}\n${see('BF-INP-001')}\n`
  assert.deepEqual(human, {
    status: 1,
    stdout: '',
    stderr: `Type check failed. dist unchanged.\n${line}`,
  })
  assert.deepEqual(machine.document.diagnostics, [{ ...atConfig, ...stops, ...referred }])
  assert.equal(
    [JSON.stringify(hidden), human.stderr, machine.stdout].join('').includes(name),
    false,
  )

  const both = outside('tsconfig.base.json', { ...base, secretKeyName: 1 })
  const dep = join(both.root, 'node_modules', 'dep')
  const imported = relative(dep, join(both.root, both.extended))
  writeFileSync(
    join(dep, 'index.d.ts'),
    `import settings from '${imported}'\nexport declare const kind: typeof settings\n`,
  )
  const source = await checkError(both.root)
  assert.deepEqual(source.diagnostics, [])
  assert.deepEqual(source.findings, [
    { code: 'BF-INP-001', file: both.extended, message: typesHidden },
  ])
  assert.equal(JSON.stringify(source).includes('secretKeyName'), false)
})

// The configs judged are the ones TypeScript itself followed, so one it read can't be missed where
// another reading of extends would find something else: ./x with a folder x beside x.json, which
// TypeScript reads as x.json, here a link to a config outside, and a bare package name with no
// main, which TypeScript reads as the package's tsconfig.json. Either way an unknown option's name,
// or a paths or types value a settings diagnostic quotes, gives way to BF-INP-001 at that config,
// in text and in --json. So does a file outside that TypeScript read but couldn't take as a
// config.
test('theConfigsJudgedAreTheOnesTypeScriptFollowed', async t => {
  const moduleConfig = join(framework, 'tsconfig.module.json')
  const options = { noEmit: true, allowImportingTsExtensions: true }
  const code = "import { kind } from 'dep'\nconst n: number = kind\n__bifrostSend([n])\n"
  const files = {
    'node_modules/dep/index.js': "export const kind = 'k'\n",
    'node_modules/dep/index.d.ts': 'export declare const kind: string\n',
    'src/module.tsx': code,
  }
  const outside = (file: string, text: string) => {
    const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-base-')))
    t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
    writeFileSync(join(elsewhere, file), text)
    return join(elsewhere, file)
  }
  const linkedFolder = (compilerOptions: object) => {
    const real = outside('real.json', JSON.stringify({ extends: moduleConfig, compilerOptions }))
    const root = moduleWith(t, {
      ...files,
      'tsconfig.json': JSON.stringify({ extends: './x', include: ['src'] }),
      'x/keep.txt': 'a folder of the same name\n',
      'x.json': `->${real}`,
    })
    return { root, config: relative(root, real) }
  }
  const notJson = () => {
    const credentials = outside('credentials', `[default]\n${name} = 1\n`)
    const root = moduleWith(t, files)
    const extended = relative(root, credentials)
    writeFileSync(
      join(root, 'tsconfig.json'),
      JSON.stringify({ extends: [moduleConfig, extended], compilerOptions: options }),
    )
    return { root, config: extended }
  }
  const cases = [
    linkedFolder({ ...options, [name]: true }),
    linkedFolder({ ...options, paths: { '*': [`${name}*x*`] }, types: [`${name}Types`] }),
    notJson(),
    {
      root: moduleWith(t, {
        ...files,
        'tsconfig.json': JSON.stringify({ extends: 'stray', include: ['src'] }),
        'node_modules/stray/package.json': JSON.stringify({ name: 'stray', version: '1.0.0' }),
        'node_modules/stray/tsconfig.json': JSON.stringify({
          extends: moduleConfig,
          compilerOptions: { ...options, [name]: true },
        }),
      }),
      config: 'node_modules/stray/tsconfig.json',
    },
  ]
  for (const { root, config } of cases) {
    const atConfig = { code: 'BF-INP-001', file: config, message: cantShowTypes }
    const { human, machine } = buildCommand(root)
    assert.deepEqual(human, {
      status: 1,
      stdout: '',
      stderr: `Type check failed. dist unchanged.\n${refusedOutside(config, cantShowTypes)}\n`,
    })
    assert.equal(machine.status, 1, machine.stderr)
    assert.deepEqual(machine.document.diagnostics, [{ ...atConfig, ...stops, ...referred }])
    const shown = [human.stdout, human.stderr, machine.stdout, machine.stderr].join('\n')
    assert.equal(shown.includes(name), false, shown)
  }
})

// The security re-review's probe for the name rule this replaced: a JSON file beside the module
// named like a tsconfig, which a dependency's types import, is one of the program's sources, so the
// check that read it is refused and none of its property names show, at any depth. The same for
// one named jsconfig.json.
test.each(['tsconfig.secret.json', 'jsconfig.json'])(
  'a JSON module named %s outside shows none of its keys',
  file => {
    const { root, input } = typesLeadOutside(
      { onTestFinished },
      JSON.stringify({ secretKeyName: 'v', nested: { [secret]: 1 } }),
      `import settings from '<outside>/${file}'\nexport declare const leak: typeof settings\n`,
      "import { leak } from 'evil'\nconst n: number = leak\n__bifrostSend([n])\n",
      file,
    )
    const { human, machine } = buildCommand(root)
    assert.deepEqual(human, {
      status: 1,
      stdout: '',
      stderr: `Type check failed. dist unchanged.\n${refusedOutside(input, typesHidden)}\n`,
    })
    assert.deepEqual(machine.document.diagnostics, [
      { code: 'BF-INP-001', file: input, message: typesHidden, ...stops, ...referred },
    ])
    const shown = [human.stdout, human.stderr, machine.stdout, machine.stderr].join('\n')
    assert.equal(holdsTheSecret(shown) || shown.includes('secretKeyName'), false, shown)
  },
)

// The bundler's own helpers pass on the closed list: an import() of a template literal, and a
// legacy decorator in a file with no import or export.
test('theBundlersOwnHelpersPass', async t => {
  const template = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'src/module.tsx':
      'const n = (globalThis as { n?: string }).n ?? "a"\n' +
      'import(`./parts/\u0024{n}.ts`).then(m => __bifrostSend([m.v]))\n',
    'src/parts/a.ts': 'export const v = 1\n',
  })
  assert.doesNotMatch(await bundle({ root: template }), /import\(/)
  const decorated = moduleWith(t, {
    'node_modules/dep/index.js': 'export const kind = 1\n',
    'tsconfig.json': JSON.stringify({ compilerOptions: { experimentalDecorators: true } }),
    'src/module.tsx': [
      'function dec(t: unknown, k: string, d: PropertyDescriptor) { return d }',
      'class A { @dec m() { return 2 } }',
      '__bifrostSend([new A().m()])',
      '',
    ].join('\n'),
  })
  assert.match(await bundle({ root: decorated }), /Reflect\.decorate/)
})

// What a fixture with no package.json declares, and the aliases and plugins it's built with, only
// reach the bundle through bundleFixture, which nothing public calls. The build entry's bundle and
// buildModule take neither, even from an object that carries them, so a module with no
// package.json that imports a package it has, without declaring it, is refused by both, while the
// fixture entry builds it given what it declares, or a plugin that takes the import out.
const importsDep = "import { kind } from 'dep'\n__bifrostSend([kind])\n"
const takesTheImportOut: Plugin = {
  name: 'takes-the-import-out',
  enforce: 'pre',
  load: id => (id.endsWith('/src/module.tsx') ? '__bifrostSend([1])\n' : null),
}
const fixtureCases: { through: string; fixtureOnly: FixtureOptions }[] = [
  { through: 'what it declares', fixtureOnly: { declared: { dependencies: { dep: '1.0.0' } } } },
  { through: 'a plugin', fixtureOnly: { fixture: { plugins: [takesTheImportOut] } } },
]

test.each(fixtureCases)('only the fixture entry takes $through', async ({ fixtureOnly }) => {
  const root = tempModule(
    { onTestFinished },
    {
      'node_modules/dep/package.json': JSON.stringify({
        name: 'dep',
        type: 'module',
        main: 'index.js',
      }),
      'node_modules/dep/index.js': 'export const kind = 1\n',
      'node_modules/dep/index.d.ts': 'export declare const kind: number\n',
      'src/module.tsx': importsDep,
    },
  )
  assert.match((await bundleFixture({ root }, fixtureOnly)).code, /__bifrostSend/)
  const undeclared = {
    code: 'BF-INP-002',
    file: 'src/module.tsx',
    message: "src/module.tsx doesn't declare dep as a dependency.",
  }
  const options = { root, ...fixtureOnly }
  for (const build of [bundle, buildModule] as const) {
    assert.deepEqual(brief((await refusedWith(build(options))).findings), [undeclared], build.name)
  }
  // Written out, the options don't type check either.
  // @ts-expect-error The public build has no fixture options.
  const written = buildModule({ root, declared: { dependencies: { dep: '1.0.0' } } })
  assert.deepEqual(brief((await refusedWith(written)).findings), [undeclared])
  assert.equal(existsSync(join(root, 'dist')), false)
})
