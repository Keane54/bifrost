// Tests what a build says about the tools and packages it's made with: React and Vite held to the
// framework's peers as TypeScript is, the framework's version in module.js, and a warning for a
// dependency that uses something the module host hasn't got. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/toolchain.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { parseSync } from 'vite'
import type { TestContext } from 'vitest'
import { describe, test } from 'vitest'

import { checkVite, requiredReact, requiredVite } from '../src/build/compiler/toolchain.ts'
import { buildModuleWithInputs, bundleChecked, bundleFixture } from '../src/build/module-build.ts'
import { hostNames } from '../src/build/syntax.ts'
import { runModule } from '../src/testing/index.ts'
import { fixtureOnly } from './bundle.ts'
import { code, manifest, tempModule } from './temp-module.ts'

const framework = JSON.parse(readFileSync(join(import.meta.dirname, '..', 'package.json'), 'utf8'))

// A module that declares the packages given, each with its index.js, and imports them all.
function moduleWith(t: TestContext, packages: Record<string, string>): string {
  const names = Object.keys(packages)
  const files = names.flatMap(name => [
    [
      `node_modules/${name}/package.json`,
      JSON.stringify({ name, version: '1.2.3', type: 'module', main: 'index.js' }),
    ],
    [`node_modules/${name}/index.js`, packages[name] ?? ''],
    [`node_modules/${name}/index.d.ts`, 'export declare const value: unknown\n'],
  ])
  return tempModule(t, {
    'package.json': JSON.stringify({
      name: 'demo',
      dependencies: Object.fromEntries(names.map(name => [name, '1.2.3'])),
    }),
    'src/module.tsx': [
      ...names.map((name, index) => `import { value as v${index} } from '${name}'`),
      code,
      `console.log(${names.map((_, index) => `v${index}`).join(', ')})`,
    ].join('\n'),
    ...Object.fromEntries(files),
  })
}

test('theBuildNeedsTheFrameworksOwnReactAndVite', () => {
  assert.equal(requiredReact, framework.peerDependencies.react)
  assert.equal(requiredVite, framework.peerDependencies.vite)
})

// The peers are exact, but pnpm only warns about them, so an update of the framework that left
// React behind built a module that drew nothing, and the build called it fully validated.
test('aModuleOnAnotherReactIsRefusedWithTheCommandThatFixesIt', async t => {
  const root = tempModule(t, {
    'package.json': JSON.stringify({ name: 'demo', dependencies: { react: '18.3.1' } }),
    'src/module.tsx': `import { version } from 'react'\n${code}\nconsole.log(version)\n`,
  })
  const installed = join(root, 'node_modules', 'react')
  mkdirSync(dirname(installed), { recursive: true })
  const real = dirname(createRequire(import.meta.url).resolve('react/package.json'))
  cpSync(realpathSync(real), installed, { recursive: true })
  const pinned = JSON.parse(readFileSync(join(installed, 'package.json'), 'utf8'))
  const setVersion = (version: string) =>
    writeFileSync(join(installed, 'package.json'), JSON.stringify({ ...pinned, version }))

  await bundleChecked({ root })
  for (const version of ['18.3.1', '19.2.9', '19.4.0']) {
    setVersion(version)
    await assert.rejects(
      bundleChecked({ root }),
      {
        message:
          `A module needs React ${requiredReact}, not ${version}. ` +
          `Run pnpm add react@${requiredReact}.`,
        toolchain: true,
      },
      version,
    )
  }
})

test('anotherViteIsRefusedWithTheCommandThatFixesIt', t => {
  const root = tempModule(t)
  const fix = `Run pnpm add -D vite@${requiredVite}, then start dev again if it's running.`
  const needs = `The build needs Vite ${requiredVite}`
  assert.throws(() => checkVite(root), {
    message: `${needs}, which isn't installed. ${fix}`,
    toolchain: true,
  })
  const installed = join(root, 'node_modules', 'vite')
  mkdirSync(installed, { recursive: true })
  for (const version of ['7.3.0', '8.3.9', '9.0.0']) {
    writeFileSync(join(installed, 'package.json'), JSON.stringify({ name: 'vite', version }))
    assert.throws(() => checkVite(root), {
      message: `${needs}, not ${version}. ${fix}`,
      toolchain: true,
    })
  }
  // The one the framework's own build loads.
  checkVite(join(import.meta.dirname, '..', 'src', 'build'))
})

// A fault in the framework is in every module built with it, so the module's own code says which
// one that was. The same module still builds to the same bytes, and the map still fits.
test('moduleJsNamesTheFrameworkThatBuiltIt', async t => {
  const root = tempModule(t)
  const first = await buildModuleWithInputs({ root })
  const text = readFileSync(join(root, 'dist', 'module.js'), 'utf8')
  const [stamp = '', ...rest] = text.split('\n')
  assert.equal(stamp, `/*! @bifrost-modules/module-framework ${framework.version} */`)
  assert.equal((await buildModuleWithInputs({ root })).codeSha256, first.codeSha256)

  const bundled = await bundleChecked({ root })
  assert.equal(bundled.code, text)
  assert.equal(bundled.map?.mappings.startsWith(';'), true)
  const run = runModule(text, { manifest: manifest() })
  await run.settle()
  assert.equal(run.find('Panel').props.id, 'main')
  assert.ok(rest.join('\n').length > 0)
})

const byFile = (one: { file?: unknown }, other: { file?: unknown }) =>
  String(one.file).localeCompare(String(other.file))

describe('aDependencyThatNeedsWhatTheHostLacks', () => {
  const warningsOf = async (root: string) =>
    (await bundleChecked({ root })).findings.map(({ code, level, file, message, name }) => ({
      code,
      level,
      file,
      message,
      name,
    }))

  test('isNamedWithWhatItNeeds', async t => {
    const root = moduleWith(t, {
      links: "export const value = () => [new URL('https://a.test'), new URL('https://b.test')]\n",
      debug: 'export const value = process.env.DEBUG\n',
      tables: 'export const value = rows => console.table(rows)\n',
    })
    const warning = (dependency: string, name: string) => ({
      code: 'BF-SYN-005',
      level: 'warn',
      file: `node_modules/${dependency}/index.js`,
      message: `${dependency} 1.2.3 uses ${name}, which modules don't have in Bifrost.`,
      name,
    })
    const found = await warningsOf(root)
    assert.deepEqual(found.sort(byFile), [
      warning('debug', 'process'),
      warning('links', 'URL'),
      warning('tables', 'console.table'),
    ])
    // It's a warning, as the code may never run, so the build goes ahead and shows it.
    const built = await buildModuleWithInputs({ root })
    assert.equal(built.findings.length, 3)
  })

  // React tests for window and process before it uses them, and that's React's business: another
  // package that uses one without looking still gets the warning.
  test('butNotOneThatLooksFirst', async t => {
    const root = moduleWith(t, {
      careful: [
        "const url = typeof URL === 'undefined' ? null : new URL('https://a.test')",
        "const id = typeof process === 'object' && process.env.ID",
        "const table = typeof console.table === 'function' && console.table",
        'export const value = [url, id, table]',
      ].join('\n'),
      careless: 'export const value = process.env.DEBUG\n',
    })
    assert.deepEqual(
      (await warningsOf(root)).map(each => each.message),
      ["careless 1.2.3 uses process, which modules don't have in Bifrost."],
    )
  })

  // The module's own code is the type check's to judge, and the real thing has React and the
  // framework in it, neither of which gets a warning.
  test('norTheModuleReactOrTheFramework', async t => {
    const root = tempModule(t, { 'src/module.tsx': `${code}\nconsole.log(() => new URL('a:b'))\n` })
    assert.deepEqual(await warningsOf(root), [])
    const own = join(import.meta.dirname, 'fixtures', 'same-bundle')
    const bundled = await bundleFixture({ root: own, entry: 'src/module.tsx' }, fixtureOnly)
    assert.deepEqual(bundled.findings, [])
  })

  // Only a name that's read as a global counts: not a property, a key, a label, a local or a
  // parameter with the same name.
  test('andOnlyForTheGlobalItself', () => {
    const found = (text: string) =>
      hostNames(
        parseSync('module.js', text, { lang: 'js', sourceType: 'script' }).program,
      ).used.map(each => each.name)
    assert.deepEqual(found('a.URL;({URL:1});class A{URL(){}fetch=1}URL:for(;;)break URL'), [])
    assert.deepEqual(found('function f(URL){return URL}var{fetch}=a;fetch()'), [])
    assert.deepEqual(found('try{}catch(process){process.exit}'), [])
    assert.deepEqual(found('a[URL];({URL});({[fetch]:1});console.table;console.log;Atomics.add'), [
      'URL',
      'URL',
      'fetch',
      'console.table',
    ])
  })
})
