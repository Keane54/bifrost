// The input rule and the guard through real builds: a module with something outside the rule is
// refused by the public bundle and build with each finding's code and approved text, the command
// renders them, a virtual module can't pass as the bundler's own, the findings come out in one
// order however many builds run at once, and the same module builds to the same bytes in separate
// processes. The rule on hand-made records is inputs.test.ts's, the corpus syntax-corpus.test.ts's,
// and the positive cases with real packages are host-check's bundle test, the same-bundle fixture
// and create-module's clean-machine module. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/build-inputs.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'
import type { Plugin } from 'vite'
import type { TestContext } from 'vitest'
import { test } from 'vitest'

import type { BuildError } from '../src/build/index.ts'
import { buildModule, bundle } from '../src/build/index.ts'
import { bundleChecked } from '../src/build/module-build.ts'
import type { Finding } from '../src/format.ts'
import { tempModule } from './temp-module.ts'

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

// A temp module with a package.json, a dependency of its own and the files given.
function moduleWith(t: TestContext, files: Record<string, string>): string {
  const root = tempModule(t, {
    'package.json': JSON.stringify({ name: 'notes', dependencies: { dep: '1.0.0' } }),
    'node_modules/dep/package.json': JSON.stringify({
      name: 'dep',
      version: '1.0.0',
      type: 'module',
      main: 'index.js',
    }),
    ...files,
  })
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
    "Bifrost modules can't use Node.js APIs."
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
  const error = await refusedWith(bundleChecked({ root, fixture: { plugins: [plugin] } }))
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
