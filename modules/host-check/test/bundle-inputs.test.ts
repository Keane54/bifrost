// Keeps the workspace's dev tools, such as Vitest and Vite, out of the code Bifrost runs. The
// workspace's node_modules holds them, so a bundler would take one into a module whose code
// imported it. Each module is bundled with the real build's own bundle step, through the
// framework's internal bundleChecked, which also gives the package that owns each file the bundle
// read, and every one of them has to belong to host-check itself or a package it depends on to
// run, and never to one of the tools, going by the package.json each file sits under rather than
// by any text in the bundle. The build's input rule refuses a tool on its own, which this holds
// to the workspace's own list. The build's type check would stop a module that imports a tool
// before its bundle, so the bundle step is what's tested here.
import assert from 'node:assert/strict'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'

import { onTestFinished, test } from 'vitest'
import type { BuildError } from '../../framework/src/build/index.ts'
import { bundleChecked } from '../../framework/src/build/module-build.ts'
import { toolsIn } from '../../test/test-tools.ts'
import { modules } from '../build.ts'

const root = join(import.meta.dirname, '..')

interface PackageJSON {
  name?: string
  dependencies?: Record<string, string>
  optionalDependencies?: Record<string, string>
}

const readPackage = (folder: string): PackageJSON =>
  JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))

// Where a package a folder depends on is installed, looked for the way Node does, with pnpm's links
// followed.
function packageFolder(name: string, from: string): string {
  for (let dir = from; ; dir = dirname(dir)) {
    const modulesFolder = basename(dir) === 'node_modules' ? dir : join(dir, 'node_modules')
    const folder = join(modulesFolder, name)
    if (existsSync(join(folder, 'package.json'))) return realpathSync(folder)
    if (dirname(dir) === dir) throw new Error(`${name} isn't installed where ${from} can load it.`)
  }
}

// host-check and every package it depends on to run, however deep: what a module may bundle.
function runtimePackages(): Set<string> {
  const found = new Set([readPackage(root).name ?? ''])
  const visit = (folder: string) => {
    const { dependencies, optionalDependencies } = readPackage(folder)
    for (const name of Object.keys({ ...dependencies, ...optionalDependencies })) {
      if (found.has(name)) continue
      found.add(name)
      visit(packageFolder(name, folder))
    }
  }
  visit(root)
  return found
}

// The package a file belongs to: the name in the nearest package.json above it that has one.
function ownerOf(file: string): string {
  for (let dir = dirname(realpathSync(file)); ; dir = dirname(dir)) {
    if (existsSync(join(dir, 'package.json'))) {
      const { name } = readPackage(dir)
      if (name !== undefined) return name
    }
    if (dirname(dir) === dir) throw new Error(`No package holds ${file}.`)
  }
}

// Bundles a module, and fails naming each package the bundle read a file of that's either outside
// runtimePackages or one of the tools, which a dependency listed by mistake can't make allowed.
// Gives the packages it read, host-check's own files under its name, and the code.
async function assertOnlyRuntimeCode(
  moduleRoot: string,
  entry?: string,
): Promise<{ owners: string[]; code: string }> {
  const built = await bundleChecked({ root: moduleRoot, entry })
  const own = readPackage(moduleRoot).name ?? ''
  const owners = [...new Set(Object.values(built.inputs).map(each => each?.package ?? own))]
  for (const [file, owner] of Object.entries(built.inputs)) {
    assert.equal(owner?.package ?? own, ownerOf(resolve(moduleRoot, file)), file)
  }
  const allowed = new Set([...runtimePackages(), own])
  const others = owners.filter(name => !allowed.has(name) || toolsIn([name]).length > 0).sort()
  assert.deepEqual(others, [], `module.js has code from ${others.join(', ')}`)
  return { owners: owners.sort(), code: built.code }
}

// A module of one panel whose source is given, made in a folder inside host-check with
// host-check's dependencies, so it resolves packages just as host-check's own modules do, the
// workspace's dev tools included.
function controlModule(source: string): string {
  const folder = mkdtempSync(join(root, 'bundle-control-'))
  onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  mkdirSync(join(folder, 'src'))
  writeFileSync(join(folder, 'src', 'module.tsx'), source)
  copyFileSync(join(root, 'bifrost-module.json'), join(folder, 'bifrost-module.json'))
  const { dependencies } = readPackage(root)
  writeFileSync(join(folder, 'package.json'), JSON.stringify({ name: 'control', dependencies }))
  return folder
}

test('noTestToolReachesAModuleBundle', async () => {
  // host-check depends on none of the tools, however deep.
  assert.deepEqual(toolsIn([...runtimePackages()]), [])
  for (const { entry } of modules) {
    const { owners } = await assertOnlyRuntimeCode(root, entry)
    // The inputs and their packages are really read: the framework and React are in every one.
    assert.ok(owners.includes('@bifrost-modules/module-framework'), owners.join(', '))
    assert.ok(owners.includes('react'), owners.join(', '))
  }
})

// A label that reads like a tool's name is only text. "Invite:" ends in vite: and failed the text
// search this test replaced.
test('aLabelThatEndsInAToolsNameStillPasses', async () => {
  const folder = controlModule(
    "import { Panel, Text, render } from '@bifrost-modules/module-framework'\n\n" +
      'render(\n  <Panel id="main">\n    <Text>Invite: the whole team</Text>\n  </Panel>,\n)\n',
  )
  const { code } = await assertOnlyRuntimeCode(folder)
  assert.match(code, /Invite: the whole team/)
  assert.match(code, /vite:/i)
})

// A real import of Vitest is refused by the build's own rule, naming the package as a tool.
test('aModuleThatImportsVitestIsRefusedNamingIt', async () => {
  const folder = controlModule(
    "import { Panel, Text, render } from '@bifrost-modules/module-framework'\n" +
      "import { expect } from 'vitest'\n\n" +
      'render(\n  <Panel id="main">\n    <Text>{typeof expect}</Text>\n  </Panel>,\n)\n',
  )
  const error = await bundleChecked({ root: folder }).then(
    () => assert.fail('the bundle went ahead'),
    (thrown: unknown) => thrown as BuildError,
  )
  const tools = error.findings.filter(each => each.code === 'BF-INP-005')
  const vitest = tools.find(each =>
    /^Can't bundle vitest\/\S+\. It's a build or test tool\.$/.test(each.message),
  )
  assert.ok(vitest !== undefined, tools.map(each => each.message).join('\n'))
  assert.equal(vitest.package, 'vitest')
})
