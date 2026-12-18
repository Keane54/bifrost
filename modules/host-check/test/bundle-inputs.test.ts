// Keeps the workspace's dev tools, such as Vitest and Vite, out of the code Bifrost runs. The
// workspace's node_modules holds them, so esbuild would bundle one into a module whose code
// imported it. Each module is built with the real build, through the framework's internal
// buildModuleWithInputs, which also gives how much of module.js each file gave, and every file
// that put code into module.js has to belong to host-check itself or a package it depends on to
// run, and never to one of the tools, going by the package.json each file sits under rather than
// by any text in the bundle.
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

import { buildModuleWithInputs } from '../../framework/src/build/module-build.ts'
import type { BuildModuleOptions } from '../../framework/src/build/module-build.ts'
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

// Builds a module into a folder of its own, so the dist folders stay as build.ts made them, and
// fails naming each package that put code into its module.js and is either outside
// runtimePackages or one of the tools, which a dependency listed by mistake can't make allowed.
// Gives the packages that did, and the code.
async function assertOnlyRuntimeCode(
  moduleRoot: string,
  options: Omit<BuildModuleOptions, 'root' | 'out'> = {},
): Promise<{ owners: string[]; code: string }> {
  const out = mkdtempSync(join(moduleRoot, 'bundle-inputs-'))
  onTestFinished(() => rmSync(out, { recursive: true, force: true }))
  const built = await buildModuleWithInputs({ ...options, root: moduleRoot, out: basename(out) })
  const contributed = Object.entries(built.inputs).filter(([, bytes]) => bytes > 0)
  const owners = [...new Set(contributed.map(([path]) => ownerOf(resolve(moduleRoot, path))))]
  const allowed = runtimePackages()
  const others = owners.filter(name => !allowed.has(name) || toolsIn([name]).length > 0).sort()
  assert.deepEqual(others, [], `module.js has code from ${others.join(', ')}`)
  return { owners: owners.sort(), code: readFileSync(join(out, 'module.js'), 'utf8') }
}

// A module of one panel whose source is given, made in a folder inside host-check, so it resolves
// packages just as host-check's own modules do, the workspace's dev tools included.
function controlModule(source: string): string {
  const folder = mkdtempSync(join(root, 'bundle-control-'))
  onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  mkdirSync(join(folder, 'src'))
  writeFileSync(join(folder, 'src', 'module.tsx'), source)
  copyFileSync(join(root, 'bifrost-module.json'), join(folder, 'bifrost-module.json'))
  return folder
}

test('noTestToolReachesAModuleBundle', async () => {
  // host-check depends on none of the tools, however deep.
  assert.deepEqual(toolsIn([...runtimePackages()]), [])
  for (const { out: _, ...options } of modules) {
    const { owners } = await assertOnlyRuntimeCode(root, options)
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

// A real import of Vitest that puts its code in the bundle fails, naming the package.
test('aModuleThatImportsVitestFailsNamingIt', async () => {
  const folder = controlModule(
    "import { Panel, Text, render } from '@bifrost-modules/module-framework'\n" +
      "import { expect } from 'vitest'\n\n" +
      'render(\n  <Panel id="main">\n    <Text>{typeof expect}</Text>\n  </Panel>,\n)\n',
  )
  await assert.rejects(assertOnlyRuntimeCode(folder), {
    name: 'AssertionError',
    message: /^module\.js has code from (?:[^\n]+, )?vitest(?:, [^\n]+)?(?:\n|$)/,
  })
})
