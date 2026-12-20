// The workspace's TypeScript settings come from three files: tsconfig.base.json with the language
// and strictness settings every program shares, tsconfig.node.json on top of it for code that runs
// under Node, and the framework's tsconfig.module.json for code that runs in Bifrost's module
// host, which every module's own tsconfig extends too. These hold the places that have to agree,
// so a package that sets its own lib, turns off strict or erasableSyntaxOnly, or moves to another
// module resolution, or a base that moves its target without the module config, fails here rather
// than checking code differently from the rest of the workspace.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'

import { test } from 'vitest'

import { LibFolder } from '../framework/src/build/compiler/widening.ts'
import { libFolder } from '../framework/test/module-libs.ts'

const workspace = join(import.meta.dirname, '..')
const tsc = join(workspace, 'node_modules', '.bin', 'tsc')
const baseConfig = join(workspace, 'tsconfig.base.json')
const nodeConfig = join(workspace, 'tsconfig.node.json')
const moduleConfig = join(workspace, 'framework', 'tsconfig.module.json')

// Folders whose tsconfigs aren't the workspace's programs: the scaffold's own, which a new module
// gets, and the module compiler's fixture project, which stands in for a module. The scaffold and
// clean-machine tests and the module compiler's tests check those.
const notPrograms = ['create-module/template', 'framework/test/module-compiler']

// What every program may set for itself on top of the shared files: where its output goes, if it
// has any, skipLibCheck for the type tests' programs, as Vitest's declarations name a few web
// globals a module's program hasn't got, and exactOptionalPropertyTypes for the one that exists to
// check with it.
const ownSettings = ['noEmit', 'rootDir', 'outDir', 'declaration']
const deliberate: Record<string, string[]> = {
  'framework/test/tsconfig.types.json': ['skipLibCheck'],
  'framework/test/tsconfig.types-exact.json': ['skipLibCheck', 'exactOptionalPropertyTypes'],
  'host-check/test/tsconfig.types.json': ['skipLibCheck'],
}

// What a tsconfig comes to once tsc has followed its extends, as tsc --showConfig prints it.
function options(config: string): Record<string, unknown> {
  const done = spawnSync(tsc, ['--showConfig', '-p', config], { encoding: 'utf8' })
  assert.equal(done.status, 0, `${relative(workspace, config)}: ${done.stdout}${done.stderr}`)
  return JSON.parse(done.stdout).compilerOptions
}

interface Settings {
  target?: string
  lib?: string[]
  types?: string[]
}

function settings(config: string): Settings {
  const { target, lib, types } = options(config) as Settings
  return { target: target?.toLowerCase(), lib, types }
}

// Every program's tsconfig: the ones at the top of the workspace and anywhere in each package,
// less node_modules, the folders above and the three shared files themselves.
function programs(): string[] {
  const packages = readFileSync(join(workspace, 'pnpm-workspace.yaml'), 'utf8')
    .split('\n')
    .flatMap(line => /^ {2}- (\S+)$/.exec(line)?.[1] ?? [])
  const shared = [baseConfig, nodeConfig, moduleConfig]
  const found: string[] = []
  const look = (folder: string, deep: boolean) => {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      const path = join(folder, entry.name)
      if (entry.isFile() && /^tsconfig(\..+)?\.json$/.test(entry.name)) found.push(path)
      const skipped =
        entry.name === 'node_modules' ||
        entry.name.startsWith('.') ||
        notPrograms.includes(relative(workspace, path))
      if (deep && entry.isDirectory() && !skipped) look(path, true)
    }
  }
  look(workspace, false)
  for (const name of packages) {
    if (existsSync(join(workspace, name))) look(join(workspace, name), true)
  }
  return found.filter(path => !shared.includes(path)).sort()
}

// Node 26 runs every ES2026 API with no flag except Math.sumPrecise, so the Node config reaches
// everything es2026 does less es2026.math (R19).
test('theNodeConfigIsEs2026LessMath', () => {
  const folder = new LibFolder(libFolder())
  const expected = [...folder.closure(['es2026'])]
    .filter(name => name !== 'es2026' && name !== 'es2026.math')
    .sort()
  const node = settings(nodeConfig)
  assert.deepEqual([...folder.closure(node.lib ?? [])].sort(), expected)
  assert.deepEqual(node.types, ['node'])
})

// Node code and module code are written in the same language, so the base and the module config
// give the same target, and every program has its runtime's lib and types and nothing of its own:
// Node's for a program with Node's types, and the module host's for one with none.
test('everyProgramHasItsRuntimesSettings', () => {
  const node = settings(nodeConfig)
  const module = settings(moduleConfig)
  assert.equal(module.target, 'es2026')
  assert.equal(settings(baseConfig).target, module.target)
  const found = { node: [] as string[], module: [] as string[] }
  for (const config of programs()) {
    const name = relative(workspace, config)
    const own = settings(config)
    const runtime = own.types?.includes('node') ? 'node' : 'module'
    found[runtime].push(name)
    assert.deepEqual(own, runtime === 'node' ? node : module, name)
  }
  assert.deepEqual(found, {
    node: [
      'capcheck/tsconfig.json',
      'create-module/test/tsconfig.json',
      'create-module/tsconfig.json',
      'framework/test/tsconfig.json',
      'framework/tsconfig.build-node.json',
      'host-check/test/tsconfig.json',
      'protocol/tsconfig.json',
      'tsconfig.json',
    ],
    module: [
      'framework/test/tsconfig.types-exact.json',
      'framework/test/tsconfig.types.json',
      'framework/tsconfig.build.json',
      'framework/tsconfig.json',
      'host-check/test/tsconfig.types.json',
      'host-check/tsconfig.json',
    ],
  })
})

// Every program checks with the base's settings, strict, erasableSyntaxOnly and nodenext
// resolution among them, as they're what lets Node run the workspace's TypeScript as it is, and
// it sets nothing else beyond its runtime's lib and types, its own output and the two deliberate
// extras above.
test('everyProgramKeepsTheBasesSharedSettings', () => {
  const base = options(baseConfig)
  for (const key of ['strict', 'erasableSyntaxOnly', 'module', 'moduleResolution']) {
    assert.ok(key in base, `the base doesn't set ${key}`)
  }
  for (const config of programs()) {
    const name = relative(workspace, config)
    const own = options(config)
    const allowed = [...ownSettings, ...(deliberate[name] ?? [])]
    for (const [key, value] of Object.entries(base)) {
      if (!allowed.includes(key)) assert.deepEqual(own[key], value, `${name}: ${key}`)
    }
    const extra = Object.keys(own).filter(
      key => !(key in base) && !['lib', 'types', ...allowed].includes(key),
    )
    assert.deepEqual(extra, [], name)
  }
})
