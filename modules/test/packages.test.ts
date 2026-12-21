// What npm gets. Both packages are packed once, as npm publish would take them, and each tarball's
// file list and package.json are checked. The framework ships only its build, README and module
// config, and the scaffold its build, README and template. Neither has a licence file (the
// packages are UNLICENSED), a test outside the template or a workspace: range, and the scaffold
// depends on nothing at all.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'

import { afterAll, beforeAll, test } from 'vitest'

import { frameworkPeerTools, toolsIn, viteLayer } from './test-tools.ts'

const workspace = join(import.meta.dirname, '..')
const closed = 'http://127.0.0.1:9'

// pack.ts only builds and packs, which needs no network, so pnpm's proxy points at a closed port
// with no retries in case anything reaches for it. The settings pnpm hands a script it runs are
// left out, so a run through pnpm test packs the same as one through vitest on its own.
const env: NodeJS.ProcessEnv = {
  ...Object.fromEntries(
    Object.entries(process.env).filter(([key]) => !/^(npm_|pnpm_config_|no_proxy$)/i.test(key)),
  ),
  pnpm_config_proxy: closed,
  pnpm_config_https_proxy: closed,
  pnpm_config_fetch_retries: '0',
}

interface Packed {
  files: string[]
  manifest: Record<string, unknown>
  // The text of every file under lib/, which is all the code npm runs, by its path from lib/.
  lib: Record<string, string>
}

const packed: { framework?: Packed; create?: Packed } = {}
let out = ''

function read(tarball: string, name: string): Packed {
  const files = execFileSync('tar', ['-tzf', tarball], { encoding: 'utf8' })
    .split('\n')
    .filter(line => line !== '')
    .sort()
  const json = execFileSync('tar', ['-xzOf', tarball, 'package/package.json'], {
    encoding: 'utf8',
  })
  const folder = join(out, name)
  mkdirSync(folder)
  execFileSync('tar', ['-xzf', tarball, '-C', folder])
  const lib = join(folder, 'package', 'lib')
  const code = filesUnder(lib).map(path => [path, readFileSync(join(lib, path), 'utf8')])
  return {
    files,
    manifest: JSON.parse(json) as Record<string, unknown>,
    lib: Object.fromEntries(code),
  }
}

// A file an older build left in each package's lib/, which pack.ts has to clear before it packs.
const leftOver = join('lib', 'left-over', 'old.js')

beforeAll(() => {
  for (const name of ['framework', 'create-module']) {
    mkdirSync(join(workspace, name, 'lib', 'left-over'), { recursive: true })
    writeFileSync(join(workspace, name, leftOver), 'export const old = true\n')
  }
  out = mkdtempSync(join(tmpdir(), 'bifrost-packages-'))
  const script = join(workspace, 'scripts', 'pack.ts')
  const paths = execFileSync(process.execPath, [script, '--out', out], {
    cwd: workspace,
    env,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
    maxBuffer: 16 * 1024 * 1024,
  })
  const [framework, create, ...more] = paths.trim().split('\n')
  assert.deepEqual(more, [])
  assert.ok(framework?.endsWith('bifrost-modules-module-framework-0.0.0.tgz'), paths)
  assert.ok(create?.endsWith('bifrost-modules-create-module-0.0.0.tgz'), paths)
  packed.framework = read(framework, 'framework')
  packed.create = read(create, 'create-module')
})

afterAll(() => {
  if (out !== '') rmSync(out, { recursive: true, force: true })
})

// Every file under a folder on disk, as paths relative to it, sorted, less Finder's .DS_Store,
// which npm leaves out of a package too.
function filesUnder(folder: string): string[] {
  return readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name !== '.DS_Store')
    .map(entry => relative(folder, join(entry.parentPath, entry.name)))
    .sort()
}

// The files git holds under a folder, as paths relative to it, sorted. pack.ts packs from disk, so
// a file that isn't in git, such as a dist or node_modules left from trying the template in place,
// ends up in the tarball and fails the test rather than shipping. A new file only needs a git add.
function trackedUnder(folder: string): string[] {
  return execFileSync('git', ['-C', folder, 'ls-files', '-z'], { encoding: 'utf8' })
    .split('\0')
    .filter(path => path !== '')
    .sort()
}

// What tsc builds from a package's src: a .js for each .ts, and a .d.ts beside it when the build
// writes declarations. A hand-written .d.ts in src only serves the build, so it isn't copied.
function builtFrom(src: string, declarations: boolean): string[] {
  return filesUnder(src)
    .filter(path => path.endsWith('.ts') && !path.endsWith('.d.ts'))
    .flatMap(path => {
      const base = path.slice(0, -'.ts'.length)
      return declarations ? [`${base}.d.ts`, `${base}.js`] : [`${base}.js`]
    })
    .map(path => `package/lib/${path}`)
}

// The paths a package.json's exports and bin point at, as files in the tarball. An export is
// either one path, as the framework's tsconfig.module.json is, or a path for each condition.
function entryPoints(manifest: Record<string, unknown>): string[] {
  const exports = (manifest.exports ?? {}) as Record<string, string | Record<string, string>>
  const exported = Object.values(exports).flatMap(entry =>
    typeof entry === 'string' ? [entry] : Object.values(entry),
  )
  const bins = Object.values((manifest.bin ?? {}) as Record<string, string>)
  return [...exported, ...bins].map(path => join('package', path))
}

function checkShared(name: string, { files, manifest }: Packed) {
  assert.ok(files.includes('package/package.json'), name)
  assert.ok(files.includes('package/README.md'), name)
  assert.deepEqual(
    files.filter(file => /(^|\/)LICEN[CS]E/i.test(file)),
    [],
    name,
  )
  // The package's own source and tests stay behind. The scaffold's template has a src and a test
  // of its own, which are the new module's.
  assert.deepEqual(
    files.filter(file => /^package\/(src|test)\//.test(file)),
    [],
    name,
  )
  assert.deepEqual(
    files.filter(file => file.endsWith('.tsbuildinfo')),
    [],
    name,
  )
  assert.deepEqual(
    files.filter(file => file.endsWith('.DS_Store')),
    [],
    name,
  )
  for (const entry of entryPoints(manifest)) assert.ok(files.includes(entry), `${name}: ${entry}`)
}

test('thePackedFrameworkHoldsOnlyItsBuild', () => {
  const framework = packed.framework as Packed
  checkShared('framework', framework)
  const lib = builtFrom(join(workspace, 'framework', 'src'), true)
  // tsconfig.module.json is the one module config, which a module's own tsconfig extends.
  assert.deepEqual(
    framework.files,
    ['package/README.md', ...lib, 'package/package.json', 'package/tsconfig.module.json'].sort(),
  )
  assert.deepEqual(
    framework.files.filter(file => /\.test\.|\/src\//.test(file)),
    [],
  )
  // The four entry points, the module config and the command are among them.
  assert.deepEqual(entryPoints(framework.manifest).sort(), [
    'package/lib/build/index.d.ts',
    'package/lib/build/index.js',
    'package/lib/cli.js',
    'package/lib/index.d.ts',
    'package/lib/index.js',
    'package/lib/release/index.d.ts',
    'package/lib/release/index.js',
    'package/lib/testing/index.d.ts',
    'package/lib/testing/index.js',
    'package/tsconfig.module.json',
  ])
  const exports = framework.manifest.exports as Record<string, unknown>
  assert.equal(exports['./tsconfig.module.json'], './tsconfig.module.json')
  // The Vitest config bifrost-module test names is in the build, importing only the Vite layer's
  // base, so a module needs no config file and the framework itself imports nothing of Vitest's.
  const config = framework.lib['testing/vitest.config.js'] ?? ''
  const imported = [...config.matchAll(/\bfrom\s*['"]([^'"]+)['"]/g)].map(match => match[1])
  assert.deepEqual(imported, ['../build/vite.js'])
})

test('thePackedScaffoldHoldsItsBuildAndEveryTemplateFile', () => {
  const create = packed.create as Packed
  checkShared('create-module', create)
  const lib = builtFrom(join(workspace, 'create-module', 'src'), false)
  const template = trackedUnder(join(workspace, 'create-module', 'template')).map(
    path => `package/template/${path}`,
  )
  assert.deepEqual(
    create.files,
    ['package/README.md', ...lib, 'package/package.json', ...template].sort(),
  )
  // The files a module needs that npm would drop or lose under their usual names, and the
  // module's own test, which is the one test file the scaffold ships.
  for (const path of ['gitignore', 'github/workflows/release.yml', 'test/module.test.ts']) {
    assert.ok(create.files.includes(`package/template/${path}`), path)
  }
  assert.deepEqual(
    create.files.filter(file => file.includes('.test.')),
    ['package/template/test/module.test.ts'],
  )
  assert.ok(create.files.includes('package/lib/main.js'))
})

test('aFileLeftInLibNeverReachesATarball', () => {
  for (const [name, folder] of [
    ['framework', 'framework'],
    ['create', 'create-module'],
  ] as const) {
    const { files } = packed[name] as Packed
    assert.deepEqual(
      files.filter(file => file.includes('left-over')),
      [],
      name,
    )
    assert.equal(existsSync(join(workspace, folder, leftOver)), false, folder)
  }
})

test('noPublishedPackageUsesTheWorkspaceProtocol', () => {
  for (const [name, { manifest }] of Object.entries(packed) as [string, Packed][]) {
    assert.doesNotMatch(JSON.stringify(manifest), /workspace:/, name)
  }
  const create = (packed.create as Packed).manifest
  for (const field of [
    'dependencies',
    'devDependencies',
    'peerDependencies',
    'optionalDependencies',
    'bundleDependencies',
    'bundledDependencies',
  ]) {
    assert.equal(create[field], undefined, field)
  }
})

test('bothPackagesArePublicAndUnlicensed', () => {
  for (const [name, { manifest }] of Object.entries(packed) as [string, Packed][]) {
    assert.equal(manifest.license, 'UNLICENSED', name)
    assert.deepEqual(manifest.publishConfig, { access: 'public' }, name)
    assert.equal(manifest.type, 'module', name)
    assert.deepEqual(manifest.engines, { node: '>=26.13' }, name)
  }
  const files = ['lib', 'tsconfig.module.json', 'README.md']
  assert.deepEqual((packed.framework as Packed).manifest.files, files)
  assert.deepEqual((packed.create as Packed).manifest.files, ['lib', 'template', 'README.md'])
})

interface Tree {
  [name: string]: { dependencies?: Tree }
}

// Every package in a tree pnpm list prints, however deep.
const namesIn = (tree: Tree = {}): string[] =>
  Object.entries(tree).flatMap(([name, { dependencies }]) => [name, ...namesIn(dependencies)])

// None of the workspace's test and build tools (test-tools.ts) may reach what a module installs or
// runs: neither package depends on one, nothing the framework depends on brings one in, and no
// code either package ships imports one. The exception is Vite, which the framework names as a
// peer and imports from its Vite layer alone.
test('noTestToolReachesWhatNpmGets', () => {
  for (const [name, { manifest, lib }] of Object.entries(packed) as [string, Packed][]) {
    for (const field of ['dependencies', 'peerDependencies', 'optionalDependencies']) {
      const names = Object.keys((manifest[field] ?? {}) as Record<string, string>)
      const allowed = name === 'framework' && field === 'peerDependencies' ? frameworkPeerTools : []
      assert.deepEqual(toolsIn(names), allowed, `${name}: ${field}`)
    }
    const imports = /\b(?:from|import)\s*\(?\s*['"]([^'"]+)['"]/g
    const importedBy = Object.entries(lib).map(([path, code]) => ({
      path,
      tools: toolsIn([...code.matchAll(imports)].map(match => match[1] ?? '')),
    }))
    assert.ok(
      Object.values(lib).some(code => /['"]node:fs['"]/.test(code)),
      name,
    )
    const importing = importedBy.filter(each => each.tools.length > 0)
    const layer = viteLayer.map(path => ({ path, tools: frameworkPeerTools }))
    const expected = name === 'framework' ? layer : []
    assert.deepEqual(importing, expected, name)
  }
  const list = ['list', '--prod', '--depth', 'Infinity', '--json']
  const listed = execFileSync('pnpm', ['--filter', '@bifrost-modules/module-framework', ...list], {
    cwd: workspace,
    env,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  const [framework] = JSON.parse(listed) as { dependencies?: Tree }[]
  const names = namesIn(framework?.dependencies)
  assert.ok(names.includes('react-reconciler'), names.join(', '))
  assert.deepEqual(toolsIn(names), [])
})
