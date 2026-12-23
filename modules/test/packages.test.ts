// What npm gets. test/pack-first.ts packs both packages once for the run, as npm publish would
// take them, and each tarball's file list and package.json are checked. The framework ships only
// its build, guides, recipes, README, AGENTS.md and module config, and the scaffold its build,
// README, template and starters. Neither has a licence file (the packages are UNLICENSED), a test
// outside a recipe or a starter, or a workspace: range, and the scaffold depends on nothing at all.
// The framework's declarations are type-checked as they ship too, as a module's own check leaves
// every package's to the package.
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative } from 'node:path'

import { afterAll, beforeAll, inject, test } from 'vitest'

import { closedEnvironment, leftOver } from './pack-first.ts'
import { frameworkPeerTools, toolsIn, viteLayer } from './test-tools.ts'

const workspace = join(import.meta.dirname, '..')
const env = closedEnvironment()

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

// pack-first.ts leaves a file in each package's lib/ before it packs, as an older build would,
// which pack.ts has to clear.
beforeAll(() => {
  out = mkdtempSync(join(tmpdir(), 'bifrost-packages-'))
  const paths = inject('packed').printed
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
  // The package's own source and tests stay behind. A recipe and a starter have a src and a
  // test of their own, which are the new module's.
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

test('thePackedFrameworkHoldsOnlyItsBuildAndRecipes', () => {
  const framework = packed.framework as Packed
  checkShared('framework', framework)
  const recipes = trackedUnder(join(workspace, 'framework', 'recipes')).map(
    path => `package/recipes/${path}`,
  )
  assert.ok(recipes.includes('package/recipes/slack-reader/src/module.tsx'))
  const lib = builtFrom(join(workspace, 'framework', 'src'), true)
  // tsconfig.module.json is the one module config, which a module's own tsconfig extends, and
  // reference.json is what the build's tools/reference.ts made, which never ships itself.
  assert.deepEqual(
    framework.files,
    [
      'package/AGENTS.md',
      'package/README.md',
      ...trackedUnder(join(workspace, 'framework', 'guides')).map(path => `package/guides/${path}`),
      ...lib,
      'package/lib/reference/reference.json',
      'package/package.json',
      ...recipes,
      'package/tsconfig.module.json',
    ].sort(),
  )
  assert.equal(JSON.parse(framework.lib['reference/reference.json'] ?? '').referenceVersion, 1)
  assert.deepEqual(
    [...framework.files, ...(packed.create as Packed).files].filter(file => /tools\//.test(file)),
    [],
  )
  assert.deepEqual(
    framework.files.filter(file => /\.test\.|\/src\//.test(file) && !recipes.includes(file)),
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

// The generated client's docs only reach an author's editor, and the SDK's reference, if they're in
// the declarations npm gets: on each call where its factory hands it out, on each type and on each
// signal.
test('theGeneratedClientShipsWithItsDocs', () => {
  const { lib } = packed.framework as Packed
  const catalogue = JSON.parse(
    readFileSync(join(workspace, 'framework/src/client/generated/catalogue.json'), 'utf8'),
  ) as { capabilities: Record<string, { calls: string[] }> }
  const undocumented: string[] = []
  let seen = 0
  for (const [name, { calls }] of Object.entries(catalogue.capabilities)) {
    const lines = (lib[`client/generated/${name}.d.ts`] ?? '').split('\n')
    const members = calls.map(path => path.split('.').at(-1))
    let within = ''
    lines.forEach((line, at) => {
      within = /^export (?:interface|declare \w+|type) (\w+)/.exec(line)?.[1] ?? within
      const member = /^ {4}(?:readonly )?(\w+)\??:/.exec(line)?.[1] ?? ''
      const call = within.endsWith('Calls') && members.includes(member)
      const signal = within === 'Signals' && member !== ''
      if (!call && !signal && !/^export (?:interface|type) /.test(line)) return
      seen += 1
      if (!/\*\/$/.test(lines[at - 1] ?? '')) undocumented.push(`${name}: ${line.trim()}`)
    })
  }
  assert.deepEqual(undocumented, [])
  assert.ok(seen > 30, `only ${seen} declarations were checked`)
})

// A module's tsconfig has skipLibCheck on, so nothing an author runs would say that a declaration
// the framework ships is broken: a name it can't find would just turn into any. So every one of
// them is checked here with it off, from the unpacked tarball in a module's node_modules: the
// module-facing ones by a module's own tsconfig, with no DOM or Node, and then all of them with
// Node's types, as the build, release and testing entries are for code that runs under Node.
// change edits the installed package first.
function checkDeclarations(name: string, change: (lib: string) => void = () => {}): string[] {
  const root = join(realpathSync(out), name)
  const modules = join(root, 'node_modules')
  const installed = join(modules, '@bifrost-modules', 'module-framework')
  mkdirSync(join(modules, '@types'), { recursive: true })
  mkdirSync(dirname(installed))
  cpSync(join(out, 'framework', 'package'), installed, { recursive: true })
  for (const peer of ['react', 'react-reconciler', 'typescript', 'vite']) {
    symlinkSync(join(workspace, 'framework', 'node_modules', peer), join(modules, peer))
  }
  for (const types of ['@types/react', '@types/node']) {
    symlinkSync(join(workspace, 'node_modules', types), join(modules, types))
  }
  const lib = join(installed, 'lib')
  change(lib)

  // What only runs under Node is what the module-facing build leaves out.
  const build = readFileSync(join(workspace, 'framework', 'tsconfig.build.json'), 'utf8')
  const node = (JSON.parse(build).exclude as string[]).map(path =>
    path.replace(/^src\//, '').replace(/\.ts$/, '.d.ts'),
  )
  const all = filesUnder(lib).filter(path => path.endsWith('.d.ts'))
  const module = all.filter(
    path => !node.some(each => path === each || path.startsWith(`${each}/`)),
  )
  assert.ok(module.includes('index.d.ts') && !module.includes('cli.d.ts'), module.join(', '))
  const template = readFileSync(join(workspace, 'create-module/template/tsconfig.json'), 'utf8')
  const { extends: base, compilerOptions } = JSON.parse(template.replace(/^\s*\/\/.*$/gm, ''))
  const programs = [
    { files: module, options: {} },
    { files: all, options: { lib: ['es2026'], types: ['node'] } },
  ]
  return programs.map(({ files, options }, place) => {
    const config = join(root, `tsconfig.${place}.json`)
    writeFileSync(
      config,
      JSON.stringify({
        extends: base,
        compilerOptions: { ...compilerOptions, ...options, skipLibCheck: false },
        files: files.map(path => join(lib, path)),
      }),
    )
    const tsc = join(workspace, 'node_modules', '.bin', 'tsc')
    const done = spawnSync(tsc, ['-p', config], { cwd: root, encoding: 'utf8', timeout: 60_000 })
    assert.ok(done.status !== null, `tsc didn't finish: ${done.error}`)
    return done.status === 0 ? '' : `${done.stdout}${done.stderr}`
  })
}

test('everyPackedDeclarationTypeChecks', () => {
  assert.deepEqual(checkDeclarations('declarations'), ['', ''])
})

// The check above has to see a break in each entry's declarations, whichever program it's in.
test.each([
  { file: 'client/calls.d.ts', programs: [true, true] },
  { file: 'testing/index.d.ts', programs: [false, true] },
  { file: 'build/index.d.ts', programs: [false, true] },
  { file: 'release/index.d.ts', programs: [false, true] },
])('aBrokenDeclarationIn $file isSeen', ({ file, programs }) => {
  const found = checkDeclarations(`broken-${file.replace(/\W/g, '-')}`, lib => {
    const text = readFileSync(join(lib, file), 'utf8')
    writeFileSync(join(lib, file), `${text}export declare const broken: NoSuchType\n`)
  })
  assert.deepEqual(
    found.map(text => text.includes(`${file}(`) && text.includes("Cannot find name 'NoSuchType'")),
    programs,
  )
})

test('thePackedScaffoldHoldsItsBuildAndEveryTemplateFile', () => {
  const create = packed.create as Packed
  checkShared('create-module', create)
  const lib = builtFrom(join(workspace, 'create-module', 'src'), false)
  const template = trackedUnder(join(workspace, 'create-module', 'template')).map(
    path => `package/template/${path}`,
  )
  // The starters aren't in git here, as the build copies them from their recipes.
  const starters = ['minimal', 'notes'].flatMap(name =>
    trackedUnder(join(workspace, 'framework', 'recipes', name)).map(
      path => `package/template/starters/${name}/${path}`,
    ),
  )
  assert.deepEqual(
    create.files,
    ['package/README.md', ...lib, 'package/package.json', ...template, ...starters].sort(),
  )
  // The files a module needs that npm would drop or lose under their usual names.
  for (const path of ['gitignore', 'github/workflows/release.yml']) {
    assert.ok(create.files.includes(`package/template/${path}`), path)
  }
  assert.deepEqual(
    create.files.filter(file => file.includes('.test.')),
    [
      'package/template/starters/minimal/test/module.test.ts',
      'package/template/starters/notes/test/module.test.ts',
    ],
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
  const files = ['lib', 'guides', 'recipes', 'tsconfig.module.json', 'AGENTS.md', 'README.md']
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
