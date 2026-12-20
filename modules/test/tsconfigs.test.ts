// The workspace's TypeScript settings come from three files: tsconfig.base.json with the language
// and strictness settings every program shares, tsconfig.node.json on top of it for code that runs
// under Node, and the framework's tsconfig.module.json for code that runs in Bifrost's module
// host, which every module's own tsconfig extends too. These hold the places that have to agree,
// so a package that sets its own lib, or a base that moves its target without the module config,
// fails here rather than checking code against a runtime it doesn't run on.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import { test } from 'node:test'

import { LibFolder } from '../framework/src/build/compiler/widening.ts'
import { libFolder } from '../framework/test/module-libs.ts'

const workspace = join(import.meta.dirname, '..')
const tsc = join(workspace, 'node_modules', '.bin', 'tsc')
const nodeConfig = join(workspace, 'tsconfig.node.json')
const moduleConfig = join(workspace, 'framework', 'tsconfig.module.json')

interface Settings {
  target?: string
  lib?: string[]
  types?: string[]
}

// What a tsconfig comes to once tsc has followed its extends, as tsc --showConfig prints it.
function settings(config: string): Settings {
  const done = spawnSync(tsc, ['--showConfig', '-p', config], { encoding: 'utf8' })
  assert.equal(done.status, 0, `${relative(workspace, config)}: ${done.stdout}${done.stderr}`)
  const { target, lib, types } = JSON.parse(done.stdout).compilerOptions
  return { target: target?.toLowerCase(), lib, types }
}

// Every program's tsconfig: the ones at the top of the workspace and in each package and its test
// folder, less the three shared files themselves.
function programs(): string[] {
  const packages = readFileSync(join(workspace, 'pnpm-workspace.yaml'), 'utf8')
    .split('\n')
    .flatMap(line => /^ {2}- (\S+)$/.exec(line)?.[1] ?? [])
  const folders = ['', ...packages.flatMap(name => [name, join(name, 'test')])]
  const shared = [join(workspace, 'tsconfig.base.json'), nodeConfig, moduleConfig]
  return folders
    .map(folder => join(workspace, folder))
    .filter(folder => existsSync(folder))
    .flatMap(folder =>
      readdirSync(folder)
        .filter(name => /^tsconfig(\..+)?\.json$/.test(name))
        .map(name => join(folder, name)),
    )
    .filter(path => !shared.includes(path))
    .sort()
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
  assert.equal(settings(join(workspace, 'tsconfig.base.json')).target, module.target)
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
      'create-module/tsconfig.json',
      'framework/test/tsconfig.json',
      'framework/tsconfig.build-node.json',
      'host-check/test/tsconfig.json',
      'protocol/tsconfig.json',
      'tsconfig.json',
    ],
    module: [
      'framework/tsconfig.build.json',
      'framework/tsconfig.exact.json',
      'framework/tsconfig.json',
      'host-check/test/tsconfig.types.json',
      'host-check/tsconfig.json',
    ],
  })
})
