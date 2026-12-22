// A module made from the packed create package, in a folder outside the repo, installs with no
// network, type-checks, lints, passes its own test through Vitest with no config file of its own,
// builds, is analysed and runs dev until it's stopped, with the framework sharing the module's own
// TypeScript and no compiler in the bundle. It catches a module that leans on something only this
// workspace has, or on a file npm leaves out of a package.
//
// pnpm resolves a project with no lockfile from its metadata cache, even with --offline, and a
// --frozen-lockfile install never fills that cache. So on a fresh machine, such as a CI runner,
// pnpm --dir modules seed-offline has to run first, with the network, which check.sh's install
// step does. The test uses the real store and metadata cache on purpose, as they're what the
// workspace's install and the seed fill, and an offline install can't get packages anywhere else.
// The two tests of what an offline install needs give pnpm a store and a cache of their own.
//
// Every command runs with pnpm's proxy pointed at a closed port and no retries, so anything that
// does reach for the network fails at once, which the second test proves. pnpm 12 takes its
// settings from pnpm_config_* rather than npm_config_*, and it keys the cache by the registry, so
// the registry itself stays as it is. pnpm and npm get an empty user config in the temp folder,
// so nothing in the user's own .npmrc or pnpm config, such as another registry or strict
// settings, changes the result.
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'

import { afterAll, beforeAll, describe, inject, onTestFinished, test } from 'vitest'

import { scaffold } from '../src/scaffold.ts'
import { FRAMEWORK, packageManager, versions } from '../src/versions.ts'
import {
  attempt,
  couldntReachTheRegistry,
  environment,
  lacksOfflineMetadata,
  run,
  scaffoldFrom,
  tarballs,
  tempRoot,
} from './packed-module.ts'
import { seedStore, seedVerdict } from './scratch-store.ts'

const workspace = join(import.meta.dirname, '..', '..')

// The framework and the scaffold as npm would get them, which test/pack-first.ts packs once for
// the run, before any test starts.
const packedPackages = () => tarballs(inject('packed'))

test('aScaffoldedModuleInstallsTestsAndBuildsOutsideTheRepo', { timeout: 240_000 }, async t => {
  const root = tempRoot(t)
  const env = environment(root)

  const folder = join(root, 'hello-module')
  await scaffoldFrom(packedPackages(), root, folder, env)
  assert.ok(existsSync(join(folder, '.gitignore')))
  assert.ok(existsSync(join(folder, '.github', 'workflows', 'release.yml')))
  assert.equal(existsSync(join(folder, 'pnpm-lock.yaml')), false)

  await run('pnpm', ['install', '--offline'], folder, env)
  // The framework bundles with Vite, so the module installs no esbuild at all: pnpm finds no
  // package of that name anywhere in the module's tree, and nothing it installed is esbuild or one
  // of esbuild's platform packages.
  assert.deepEqual(JSON.parse(await run('pnpm', ['why', 'esbuild', '--json'], folder, env)), [])
  const packages = readdirSync(join(folder, 'node_modules', '.pnpm'))
  const esbuild = packages.filter(name => /^(?:esbuild@|@esbuild\+)/.test(name))
  assert.deepEqual(esbuild, [])
  // The framework's command finds TypeScript from where pnpm installed the framework, as Node does
  // for its import, and gets the module's own copy at the pinned version, so there's one compiler
  // in the module rather than a second one only the framework can see.
  const installed = realpathSync(join(folder, 'node_modules', FRAMEWORK, 'package.json'))
  const compiler = createRequire(installed).resolve('typescript/package.json')
  const own = join(folder, 'node_modules', 'typescript', 'package.json')
  assert.equal(realpathSync(compiler), realpathSync(own))
  assert.equal(JSON.parse(readFileSync(compiler, 'utf8')).version, versions.typescript)

  // The module's tsconfig extends the framework's tsconfig.module.json, which the packed framework
  // carries and exports, and pnpm installs it through the framework's link into its store.
  const sdk = dirname(installed)
  const exported = JSON.parse(readFileSync(installed, 'utf8')).exports['./tsconfig.module.json']
  assert.equal(exported, './tsconfig.module.json')
  const definition = join(import.meta.dirname, '..', '..', 'framework', 'tsconfig.module.json')
  assert.equal(readFileSync(join(sdk, exported), 'utf8'), readFileSync(definition, 'utf8'))
  assert.match(readFileSync(join(folder, 'tsconfig.json'), 'utf8'), /"extends": "@bifrost-modules/)
  await run('pnpm', ['typecheck'], folder, env)

  // A module sees the globals the host gives it, through the framework's types, and not fetch,
  // and the built-ins macOS 26.0's JavaScriptCore has, and not the ones it lacks. Each directive
  // has to be needed, so a wider lib fails the typecheck with an unused one.
  const check = join(folder, 'src', 'globals-check.ts')
  writeFileSync(
    check,
    [
      "import { useStorage } from '@bifrost-modules/module-framework'",
      'const timer: number = setTimeout(() => console.log(typeof useStorage), 10)',
      'clearTimeout(timer)',
      "queueMicrotask(() => console.warn('done'))",
      '// @ts-expect-error A module has no fetch.',
      "fetch('x')",
      'export const supported = [',
      "  Error.isError(new Error('x')),",
      "  Uint8Array.fromBase64('SGk='),",
      '  Array.fromAsync([1]),',
      '  new Set([1]).union(new Set([2])),',
      '  Promise.try(() => 1),',
      "  JSON.rawJSON('1'),",
      ']',
      '// @ts-expect-error Not until macOS 26.2.',
      'Math.sumPrecise([1])',
      '// @ts-expect-error Not until macOS 26.2.',
      'new Map().getOrInsert(1, 1)',
      '// @ts-expect-error Not until macOS 26.4.',
      'Iterator.concat([1])',
      '// @ts-expect-error Never in a JSContext.',
      'new SharedArrayBuffer(1)',
      '',
    ].join('\n'),
  )
  // An unguarded Slack call too, which the published types make direct, as every Slack call is in
  // the framework baseline, for the module compiler's check below.
  const capability = join(folder, 'src', 'capability-check.ts')
  writeFileSync(
    capability,
    [
      "import { bifrost } from '@bifrost-modules/module-framework'",
      'export const channels = () => bifrost.slack.channels()',
      '',
    ].join('\n'),
  )
  await run('pnpm', ['typecheck'], folder, env)

  // The module compiler, as the packed framework ships it, checks the module with the same config
  // and the real SDK binding: the framework's generated catalogue, and its client's
  // module-client.d.ts, which the compiler replaces in memory. So the framework's own globals are
  // its SDK's rather than extra declarations, and each API macOS 26.0 lacks is still BF-CAP-006
  // under the directive that hides TypeScript's error, with no unused directive. At the release
  // table's baseline the Slack call is direct. Against the same catalogue with Slack left out of
  // the baseline, as v1.7.0's host had no Slack, it's BF-CAP-001, and both requiring Slack 1 in a
  // preview and asking for slack-read in the manifest clear it, each named as the minimum's
  // source. Previews and permissions against the current catalogue are the SDK tests' to cover
  // (module-compiler-sdk.test.ts), so the probe runs them against the older one only.
  const saved = JSON.parse(readFileSync(join(folder, 'bifrost-module.json'), 'utf8'))
  const reason = 'Reads the channels you choose.'
  const permissions = [{ id: 'slack-read', reason }]
  const permitted = join(folder, 'permitted.json')
  writeFileSync(permitted, JSON.stringify({ ...saved, permissions }))
  const probe = join(root, 'compiler-check.ts')
  writeFileSync(
    probe,
    [
      "import { join } from 'node:path'",
      "import { pathToFileURL } from 'node:url'",
      'const [folder = ""] = process.argv.slice(2)',
      "const at = join(folder, 'node_modules', '@bifrost-modules', 'module-framework', 'lib')",
      "const url = pathToFileURL(join(at, 'build', 'compiler', 'index.js')).href",
      'const { ModuleCompiler, frameworkCatalogue, frameworkSdk } = await import(url)',
      'const capabilities = frameworkCatalogue.capabilities.map(each =>',
      "  each.name === 'slack' ? { ...each, baseline: 0 } : each,",
      ')',
      'const older = { ...frameworkCatalogue, capabilities }',
      'const catalogues = { current: frameworkCatalogue, older }',
      'const results = {}',
      'for (const [name, catalogue] of Object.entries(catalogues)) {',
      '  const compiler = new ModuleCompiler({ catalogue, sdk: frameworkSdk })',
      '  try {',
      '    const checked = await compiler.check({ root: folder })',
      "    if (name === 'current') {",
      '      results[name] = { checked }',
      '      continue',
      '    }',
      '    const previewed = await compiler.simulate({ root: folder }, { requires: { slack: 1 } })',
      "    const permitted = await compiler.check({ root: folder, manifest: 'permitted.json' })",
      '    results[name] = { checked, previewed, permitted }',
      '  } finally {',
      '    compiler.close()',
      '  }',
      '}',
      'console.log(JSON.stringify(results))',
      '',
    ].join('\n'),
  )
  const compiled = JSON.parse(await run(process.execPath, [probe, folder], root, env))
  const found = (each: {
    code: string
    api?: string
    operation?: string
    suppressedBy?: string
  }) =>
    each.code === 'BF-CAP-001'
      ? `${each.code} ${each.operation}`
      : `${each.code} ${each.api} ${each.suppressedBy}`
  const unavailable = [
    'BF-CAP-006 Math.sumPrecise ts-expect-error',
    'BF-CAP-006 Map.prototype.getOrInsert ts-expect-error',
    'BF-CAP-006 Iterator.concat ts-expect-error',
    'BF-CAP-006 SharedArrayBuffer ts-expect-error',
  ]
  const { current, older } = compiled
  assert.deepEqual(Object.keys(current), ['checked'])
  assert.deepEqual(current.checked.diagnostics.map(found), unavailable)
  assert.equal(current.checked.minimums.slack, 1)
  assert.deepEqual(older.checked.diagnostics.map(found), [
    'BF-CAP-001 slack.channels',
    ...unavailable,
  ])
  const [unguarded] = older.checked.diagnostics
  assert.deepEqual(
    { ...unguarded, line: undefined, column: undefined },
    {
      code: 'BF-CAP-001',
      file: 'src/capability-check.ts',
      line: undefined,
      column: undefined,
      operation: 'slack.channels',
      capability: 'slack',
      minimum: 0,
      introduced: 1,
      source: 'baseline',
      manifest: 'bifrost-module.json',
      call: 'bifrost.slack.channels',
      fixes: ['guard', 'raise-minimum'],
    },
  )
  for (const [result, source, manifest] of [
    [older.previewed, 'requires', 'bifrost-module.json'],
    [older.permitted, 'permission', 'permitted.json'],
  ]) {
    assert.deepEqual(result.diagnostics.map(found), unavailable, manifest)
    assert.deepEqual([result.minimums.slack, result.sources.slack], [1, source], manifest)
  }
  for (const file of [check, capability, permitted]) rmSync(file)

  // The module lints clean with the Biome it pins, and that Biome holds a non-null assertion and
  // an explicit any as errors, which fail the lint, rather than the warnings they'd be by default.
  // Each rule gets a probe file of its own, as a warning still prints its rule's name and the other
  // rule's error would fail the lint anyway.
  await run('pnpm', ['lint'], folder, env)
  // The lint checks formatting too, and the template it starts from is already in its layout, so
  // that run passed it above. A badly formatted file fails it without a rule to blame, and
  // `pnpm format` puts it right.
  const untidy = join(folder, 'src', 'untidy.ts')
  writeFileSync(untidy, 'export const   answer =   42\n')
  const unformatted = await attempt('pnpm', ['lint'], folder, env)
  assert.equal(unformatted.ok, false, 'the lint passed a badly formatted file')
  assert.match(unformatted.output, /format/)
  await run('pnpm', ['format'], folder, env)
  assert.equal(readFileSync(untidy, 'utf8'), 'export const answer = 42\n')
  await run('pnpm', ['lint'], folder, env)
  rmSync(untidy)
  const probes = [
    {
      rule: /lint\/style\/noNonNullAssertion/,
      code: ['export function size(text?: string): number {', '  return text!.length', '}', ''],
    },
    {
      rule: /lint\/suspicious\/noExplicitAny/,
      code: ['export function size(extra: any): number {', '  return Number(extra)', '}', ''],
    },
  ]
  for (const probe of probes) {
    const loose = join(folder, 'src', 'lint-check.ts')
    writeFileSync(loose, probe.code.join('\n'))
    const linted = await attempt('pnpm', ['lint'], folder, env)
    assert.equal(linted.ok, false, `the lint passed a probe for ${probe.rule}`)
    assert.match(linted.output, probe.rule)
    rmSync(loose)
  }

  // The module's test runs with its own Vitest, at the scaffold's pin, through bifrost-module test
  // and the framework's config, as the module has none of its own.
  const tested = await run('pnpm', ['test'], folder, env)
  const vitest = JSON.parse(
    readFileSync(join(folder, 'node_modules', 'vitest', 'package.json'), 'utf8'),
  )
  assert.equal(vitest.version, versions.vitest)
  assert.deepEqual(
    readdirSync(folder).filter(name => /^vite(?:st)?\.config\./.test(name)),
    [],
  )
  assert.match(tested, new RegExp(`RUN {2}v${versions.vitest.replaceAll('.', '\\.')} `))
  assert.match(tested, /Test Files {2}1 passed \(1\)/)
  // The bundler reads the module's tsconfig too, extends and all, and only warns if it can't
  // follow it, so the build has to say nothing about it.
  const building = await attempt('pnpm', ['build'], folder, env)
  assert.ok(building.ok, building.output)
  assert.doesNotMatch(building.output, /\[WARNING\]|TSCONFIG_ERROR|tsconfig/i)
  const dist = join(folder, 'dist')
  const files = readdirSync(dist).sort()
  assert.deepEqual(files, [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
    'sample-data.json',
  ])
  const built = JSON.parse(readFileSync(join(dist, 'bifrost-module.json'), 'utf8'))
  const hash = createHash('sha256')
    .update(readFileSync(join(dist, 'module.js')))
    .digest('hex')
  assert.equal(built.codeSha256, hash)
  holdsNoTools(folder)

  // analyze gives module.js's real size, the one the build wrote, and estimates for React, the
  // framework and the module's own code that add up to it.
  const analysis = JSON.parse(
    await run('pnpm', ['exec', 'bifrost-module', 'analyze', '--json'], folder, env),
  )
  assert.equal(analysis.outcome, 'analyzed')
  assert.equal(analysis.bytes, readFileSync(join(dist, 'module.js')).length)
  const estimates = new Map<string, number>(
    analysis.packages.map((each: { package: string; estimatedBytes: number }) => [
      each.package,
      each.estimatedBytes,
    ]),
  )
  for (const name of ['react', 'react-reconciler', FRAMEWORK, 'bifrost-module-hello-module']) {
    assert.ok((estimates.get(name) ?? 0) > 0, `${name} in ${JSON.stringify(analysis.packages)}`)
  }
  const estimated = [...estimates.values()].reduce((sum, each) => sum + each, 0)
  assert.equal(estimated + analysis.unattributed.estimatedBytes, analysis.bytes)

  // dev builds the module, builds it again after an edit, and Ctrl-C stops it, all offline too. In
  // the Minimum Node job this is dev's one run on Linux, where its file and folder watches are
  // inotify. Either finds the edit, and if both missed it, dev's one-second poll of every watched
  // file's lstat, which is the same on every system, would find it a second later.
  await devBuildsAndRebuilds(folder, env)
})

// The compiler, inspect's reference and the recipes stay in the build tools: nothing of them
// reaches the bundle the host runs.
function holdsNoTools(folder: string): void {
  const code = readFileSync(join(folder, 'dist', 'module.js'), 'utf8').toLowerCase()
  const markers = ['typescript', 'useCaseSensitiveFileNames', 'referenceVersion', 'covers:']
  for (const marker of markers) assert.equal(code.includes(marker.toLowerCase()), false, marker)
}

// The other starter, which the scaffold only gives when it's asked for by name.
test('theNotesStarterTestsAndBuildsOutsideTheRepo', { timeout: 120_000 }, async t => {
  const root = tempRoot(t)
  const env = environment(root)
  const folder = join(root, 'my-notes')
  await scaffoldFrom(packedPackages(), root, folder, env, ['--starter', 'notes'])
  await run('pnpm', ['install', '--offline'], folder, env)
  await run('pnpm', ['lint'], folder, env)
  assert.match(await run('pnpm', ['test'], folder, env), /Tests {2}1 passed \(1\)/)
  holdsNoTools(folder)
})

// Runs the module's bifrost-module dev with --json until it has built twice, the second time after
// an edit to src/module.tsx, then stops it with SIGINT, as Ctrl-C does, which exits 0.
async function devBuildsAndRebuilds(folder: string, env: NodeJS.ProcessEnv): Promise<void> {
  const cli = join(folder, 'node_modules', FRAMEWORK, 'lib', 'cli.js')
  const dev = spawn(process.execPath, [cli, 'dev', '--json'], { cwd: folder, env })
  const said = { stdout: '', stderr: '' }
  dev.stdout.on('data', data => {
    said.stdout += String(data)
  })
  dev.stderr.on('data', data => {
    said.stderr += String(data)
  })
  const ended = new Promise(resolve => dev.on('exit', (code, signal) => resolve({ code, signal })))
  try {
    const builds = async (count: number) => {
      const end = Date.now() + 60_000
      for (;;) {
        const lines = said.stdout.split('\n').filter(line => line !== '')
        const built = lines.map(line => JSON.parse(line)).filter(each => each.outcome === 'built')
        if (built.length >= count) return built
        if (Date.now() > end)
          assert.fail(`dev didn't build ${count} times:\n${said.stdout}${said.stderr}`)
        await new Promise(resolve => setTimeout(resolve, 50))
      }
    }
    const [first] = await builds(1)
    assert.equal(first.out, 'dist')
    const source = join(folder, 'src', 'module.tsx')
    writeFileSync(source, `${readFileSync(source, 'utf8')}\n// An edit dev builds again for.\n`)
    const [, second] = await builds(2)
    assert.deepEqual(second.changed, [])
    dev.kill('SIGINT')
    assert.deepEqual(await ended, { code: 0, signal: null })
    assert.equal(said.stderr, '')
  } finally {
    dev.kill('SIGKILL')
  }
}

// The guard the test above leans on. With an empty cache, which is a machine the seed hasn't run
// on, an offline install of the module's React fails, and without --offline the install reaches
// for the closed proxy and fails too. Both fail within seconds, where pnpm's own retries would
// take over a minute. The cache and the store here are the temp folder's own, so neither run
// touches the real ones.
test('theClosedProxyFailsFastWithoutTheSeedOrOffline', { timeout: 60_000 }, async t => {
  const root = tempRoot(t)
  const project = join(root, 'control')
  mkdirSync(project)
  const manifest = { name: 'control', private: true, dependencies: { react: versions.react } }
  writeFileSync(join(project, 'package.json'), JSON.stringify(manifest))
  const env = {
    ...environment(root),
    pnpm_config_cache_dir: join(root, 'cache'),
    pnpm_config_store_dir: join(root, 'store'),
  }
  for (const [args, cause] of [
    [['install', '--offline'], lacksOfflineMetadata],
    [['install'], couldntReachTheRegistry],
  ] as const) {
    const started = performance.now()
    const done = await attempt('pnpm', [...args], project, env)
    const seconds = (performance.now() - started) / 1000
    assert.equal(done.ok, false, `pnpm ${args.join(' ')} installed with the network closed`)
    const why = `pnpm ${args.join(' ')} failed for another reason:\n${done.output}`
    assert.ok(cause(done.output), why)
    assert.ok(seconds < 10, `pnpm ${args.join(' ')} took ${seconds.toFixed(1)} s to fail`)
  }
  assert.equal(existsSync(join(project, 'node_modules', 'react')), false)
})

// The second offline promise: a module with its lockfile installs, tests and builds with no network
// on a machine that's installed it before. Three things make that work, and here each is all there
// is of its kind: the lockfile, a store with just the packages it names, and pnpm's record that the
// lockfile meets the release-age policy. The metadata cache isn't one of them. Without the record
// pnpm wants the registry to check the versions' ages again, so a full store isn't enough.
test('aModuleWithItsLockfileInstallsFromASeededStoreAlone', { timeout: 120_000 }, async t => {
  const root = tempRoot(t)
  const env = environment(root)
  const folder = join(root, 'hello-module')
  await scaffoldFrom(packedPackages(), root, folder, env)
  // Only the lockfile, from the real cache, so everything that's installed comes from the scratch.
  await run('pnpm', ['install', '--offline', '--lockfile-only'], folder, env)
  assert.equal(existsSync(join(folder, 'node_modules')), false)
  const lockfile = join(realpathSync(folder), 'pnpm-lock.yaml')
  const locked = readFileSync(lockfile, 'utf8')

  const [store, cache] = [join(root, 'store'), join(root, 'cache')]
  const scratch = { ...env, pnpm_config_store_dir: store, pnpm_config_cache_dir: cache }
  const install = ['install', '--offline', '--frozen-lockfile']

  seedStore(lockfile, store, env)
  const unchecked = await attempt('pnpm', install, folder, scratch)
  assert.equal(unchecked.ok, false, "it installed a lockfile whose versions' ages it can't know")
  assert.match(unchecked.output, /Lockfile failed supply-chain policy check/)
  assert.ok(lacksOfflineMetadata(unchecked.output), unchecked.output)

  seedVerdict(lockfile, cache)
  const unstocked = await attempt('pnpm', install, folder, {
    ...scratch,
    pnpm_config_store_dir: join(root, 'empty-store'),
  })
  assert.equal(unstocked.ok, false, 'it installed from an empty store')
  assert.match(unstocked.output, /ERR_PNPM_NO_OFFLINE_TARBALL/)

  await run('pnpm', install, folder, scratch)
  assert.equal(readFileSync(lockfile, 'utf8'), locked)
  // Once it's installed the module has its own files, so its test and build do without the store.
  rmSync(store, { recursive: true })
  assert.match(await run('pnpm', ['test'], folder, scratch), /Test Files {2}1 passed \(1\)/)
  await run('pnpm', ['build'], folder, scratch)
  assert.ok(existsSync(join(folder, 'dist', 'module.js')))
  assert.deepEqual(readdirSync(cache), ['lockfile-verified.jsonl'])
})

// The third is no promise at all: a brand-new module has no lockfile, so its first install needs
// the registry's metadata for everything it might pick, as well as the packages. The tests above
// have both from the seed. With neither, the first thing pnpm misses is the metadata for the pnpm
// the module pins, before it gets to any of the module's own packages, and with only the metadata
// it's the first package. Either way it's the install that fails, and it leaves nothing behind.
test('aNewModulesFirstInstallNeedsTheRegistrysMetadataAndEveryPackage', {
  timeout: 60_000,
}, async t => {
  const root = tempRoot(t)
  const env = environment(root)
  const folder = join(root, 'hello-module')
  await scaffoldFrom(packedPackages(), root, folder, env)
  const noPackages = { ...env, pnpm_config_store_dir: join(root, 'store') }
  const nothing = { ...noPackages, pnpm_config_cache_dir: join(root, 'cache') }

  const cold = await attempt('pnpm', ['install', '--offline'], folder, nothing)
  assert.equal(cold.ok, false, 'it installed with an empty cache')
  assert.ok(lacksOfflineMetadata(cold.output), cold.output)
  const missing = cold.output.replace(/\s+/g, ' ')
  assert.match(missing, new RegExp(`Failed to resolve pnpm@${versions.pnpm} in package mirror`))

  const closed = await attempt('pnpm', ['install'], folder, nothing)
  assert.equal(closed.ok, false, 'it installed with the network closed')
  assert.ok(couldntReachTheRegistry(closed.output), closed.output)
  assert.match(closed.output, /https:\/\/registry\.npmjs\.org\/pnpm\b/)

  const warm = await attempt('pnpm', ['install', '--offline'], folder, noPackages)
  assert.equal(warm.ok, false, 'it installed from an empty store')
  assert.match(warm.output, /ERR_PNPM_NO_OFFLINE_TARBALL/)
  assert.equal(existsSync(join(folder, 'node_modules', FRAMEWORK)), false)
})

// The pnpm a module pins waits a day before it takes a newly published version of anything, as
// the module's own pnpm-workspace.yaml says rather than pnpm's default, and nothing is exempt from
// the wait. It's read from a module made from the scaffold's source, with no install, so it needs
// neither the network nor the seeded cache, which the offline installs above and below rely on.
test('aScaffoldedModulesPinnedPnpmWaitsADayForEveryPackage', async t => {
  const root = tempRoot(t)
  const env = environment(root)
  const { folder } = await scaffold({ folder: join(root, 'hello-module'), framework: '1.0.0' })
  assert.equal((await run('pnpm', ['--version'], folder, env)).trim(), versions.pnpm)
  const setting = async (name: string) =>
    (await run('pnpm', ['config', 'get', name], folder, env)).trim()
  assert.equal(await setting('minimumReleaseAge'), '1440')
  assert.equal(await setting('minimumReleaseAgeExclude'), 'undefined')
})

// A module made inside another pnpm workspace, as in a monorepo, is still a workspace of its own,
// as its pnpm-workspace.yaml makes it one. So it installs offline with its own lockfile and
// node_modules, which its release workflow and its author rely on, whether or not the outer
// workspace's packages take in its folder, and the outer workspace is left as it was. The outer
// root pins pnpm, as a pnpm 12 workspace does.
describe('inside another workspace', () => {
  let root = ''
  let env: NodeJS.ProcessEnv = {}
  let packed = { framework: '', create: '' }
  beforeAll(async () => {
    root = mkdtempSync(join(tmpdir(), 'bifrost-clean-machine-'))
    env = environment(root)
    packed = packedPackages()
  }, 120_000)
  afterAll(() => rmSync(root, { recursive: true, force: true }))

  test.each([
    { glob: 'mods/*', takes: 'takes in', name: 'taking' },
    { glob: 'packages/*', takes: 'leaves out', name: 'leaving' },
  ])(
    'a module whose folder the outer packages ($glob) $takes installs on its own',
    { timeout: 120_000 },
    async ({ glob, name }) => {
      const outer = join(root, name)
      mkdirSync(join(outer, 'mods'), { recursive: true })
      const manifest = { name: 'outer', private: true, packageManager }
      writeFileSync(join(outer, 'package.json'), JSON.stringify(manifest))
      writeFileSync(join(outer, 'pnpm-workspace.yaml'), `packages:\n  - '${glob}'\n`)
      const folder = join(outer, 'mods', 'hello-module')
      await scaffoldFrom(packed, root, folder, env)
      await run('pnpm', ['install', '--offline'], folder, env)
      assert.ok(existsSync(join(folder, 'pnpm-lock.yaml')), 'the module has no lockfile')
      assert.ok(existsSync(join(folder, 'node_modules', FRAMEWORK, 'package.json')))
      assert.deepEqual(readdirSync(outer).sort(), ['mods', 'package.json', 'pnpm-workspace.yaml'])
    },
  )
})

// A module made from the packed packages, with a dependency from fixtures/ whose declarations name
// URL without bringing it along, as zod's do. A module can't fix a dependency's declarations, so
// they're left to it, while the module's own use of something the runtime lacks still stops the
// build, and what a package's types bring into the whole program is still seen.
describe("a dependency's own declarations", () => {
  let root = ''
  let folder = ''
  let env: NodeJS.ProcessEnv = {}
  let installed: string[] = []
  const fixtures = join(import.meta.dirname, 'fixtures')
  const code = (lines: string[]) =>
    writeFileSync(join(folder, 'src', 'dependency-check.ts'), `${lines.join('\n')}\n`)
  // A build with what it reported, from its JSON.
  const build = async () => {
    const done = await attempt('pnpm', ['exec', 'bifrost-module', 'build', '--json'], folder, env)
    const report = JSON.parse(done.stdout)
    // A file in a package goes by the package's name, as pnpm's path to it holds this machine's.
    const place = (file: string) =>
      file
        .split('/node_modules/')
        .at(-1)
        ?.replace(/\/[^/]*$/, '')
    const found = report.diagnostics.map((each: { code: string; api?: string; file: string }) =>
      [each.code, each.api, each.file.startsWith('src/') ? each.file : place(each.file)]
        .filter(Boolean)
        .join(' '),
    )
    return { ok: done.ok, outcome: report.outcome, validation: report.validation, found }
  }
  beforeAll(async () => {
    root = mkdtempSync(join(tmpdir(), 'bifrost-clean-machine-'))
    env = environment(root)
    folder = join(root, 'with-dependency')
    await scaffoldFrom(packedPackages(), root, folder, env)
    installed = [`file:${join(fixtures, 'url-types')}`, `file:${join(fixtures, 'dom-types')}`]
    await run('pnpm', ['add', '--offline', ...installed], folder, env)
    // Everything src holds is checked, so the entry only has to reach the probe for the bundle.
    const entry = join(folder, 'src', 'module.tsx')
    writeFileSync(entry, `import './dependency-check'\n${readFileSync(entry, 'utf8')}`)
  }, 180_000)
  afterAll(() => rmSync(root, { recursive: true, force: true }))

  test('a module that uses one naming URL type-checks and builds', {
    timeout: 60_000,
  }, async () => {
    code(["import { text } from 'url-types'", 'console.log(text(1))'])
    await run('pnpm', ['typecheck'], folder, env)
    assert.deepEqual(await build(), {
      ok: true,
      outcome: 'built',
      validation: 'full',
      found: [],
    })
  })

  test("the module's own use of what the runtime lacks stops it", { timeout: 60_000 }, async () => {
    code([
      "import { text } from 'url-types'",
      "console.log(text(new URL('https://example.com')), Math.sumPrecise([1]))",
    ])
    const file = 'src/dependency-check.ts'
    assert.deepEqual(await build(), {
      ok: false,
      outcome: 'refused',
      validation: undefined,
      found: [`TS2304 ${file}`, `BF-CAP-006 Math.sumPrecise ${file}`],
    })
  })

  test("the module's own or an imported implementation is fine", { timeout: 60_000 }, async () => {
    code([
      "import { structuredClone } from 'url-types'",
      'class URL {',
      '  readonly href: string',
      '  constructor(href: string) {',
      '    this.href = href',
      '  }',
      '}',
      "console.log(structuredClone({ at: new URL('https://example.com').href }))",
    ])
    assert.deepEqual((await build()).found, [])
  })

  test('types it brings into the whole program are still seen', { timeout: 60_000 }, async () => {
    code(["import { title } from 'dom-types'", "console.log(title(), fetch('x'))"])
    const { ok, found } = await build()
    assert.equal(ok, false)
    // React's own types name the browser's too, once something has brought them in.
    assert.deepEqual(found, [
      'BF-CAP-005 @types/react',
      'BF-CAP-005 dom-types',
      'BF-CAP-006 fetch src/dependency-check.ts',
    ])
  })
})

// The packed command's build, a programmatic build through the packed build entry, fix's dry run
// and fix's apply, on a module scaffolded and installed offline from the packed packages, each in
// a process of its own with the framework's test hook (framework/test/fixtures/recording-hook.ts).
// The hook takes Slack and notify out of the packed catalogue's baseline, as a host from before
// them had, and makes the packed ModuleCompiler a recording adapter. Each entry point has to open
// the shared compiler with the framework's own catalogue and SDK, ask it what D1 says, and give the
// same BF-CAP-001, by code, operation and place, for an unguarded Slack call. Each case puts the
// manifest back as it found it, so the apply changes nothing for the others.
describe('every packed entry point', () => {
  const hook = join(workspace, 'framework', 'test', 'fixtures', 'recording-hook.ts')
  let root = ''
  let folder = ''
  let env: NodeJS.ProcessEnv = {}
  beforeAll(async () => {
    root = mkdtempSync(join(tmpdir(), 'bifrost-clean-machine-'))
    env = environment(root)
    folder = join(root, 'entry-points')
    await scaffoldFrom(packedPackages(), root, folder, env)
    await run('pnpm', ['install', '--offline'], folder, env)
    writeFileSync(
      join(folder, 'src', 'capability-check.ts'),
      [
        "import { bifrost } from '@bifrost-modules/module-framework'",
        'export const channels = () => bifrost.slack.channels()',
        '',
      ].join('\n'),
    )
  }, 180_000)
  afterAll(() => rmSync(root, { recursive: true, force: true }))

  const programmatic = [
    `const { buildModule } = await import('${FRAMEWORK}/build')`,
    'try {',
    '  await buildModule({ root: process.cwd() })',
    '} catch (error) {',
    '  console.log(JSON.stringify({ name: error.name, diagnostics: error.diagnostics }))',
    '}',
  ].join('\n')
  const raise = { requires: { notify: 1 } }
  const fix = ['fix', '--require', 'notify@1']

  test.each([
    {
      entry: "the packed command's build",
      args: (cli: string) => [cli, 'build', '--json'],
      status: 1,
      threw: undefined,
      asked: ['check'],
    },
    {
      entry: 'a programmatic build through the packed build entry',
      args: () => ['--input-type=module', '--eval', programmatic],
      status: 0,
      threw: 'CheckError',
      asked: ['check'],
    },
    {
      entry: "the packed fix's dry run",
      args: (cli: string) => [cli, ...fix, '--dry-run', '--json'],
      status: 0,
      threw: undefined,
      asked: ['check', { call: 'simulate', changes: raise }],
    },
    {
      entry: "the packed fix's apply",
      args: (cli: string) => [cli, ...fix, '--apply', '--json'],
      status: 0,
      threw: undefined,
      asked: ['check', { call: 'simulate', changes: raise }, 'check'],
    },
  ])(
    '$entry goes through the shared compiler and finds the same call',
    { timeout: 60_000 },
    async ({ entry, args, status, threw, asked }) => {
      const manifest = join(folder, 'bifrost-module.json')
      const saved = readFileSync(manifest, 'utf8')
      onTestFinished(() => writeFileSync(manifest, saved))
      const record = join(root, `record-${entry.replace(/\W+/g, '-')}.jsonl`)
      writeFileSync(record, '')
      const cli = join(folder, 'node_modules', FRAMEWORK, 'lib', 'cli.js')
      const hooked = {
        ...env,
        BIFROST_TEST_BELOW_BASELINE: 'slack,notify',
        BIFROST_TEST_RECORD: record,
      }
      const done = await promisify(execFile)(process.execPath, ['--import', hook, ...args(cli)], {
        cwd: folder,
        env: hooked,
        encoding: 'utf8',
      }).then(
        ({ stdout, stderr }) => ({ code: 0, stdout, stderr }),
        (error: { code?: number; stdout?: string; stderr?: string }) => ({
          code: error.code ?? -1,
          stdout: error.stdout ?? '',
          stderr: error.stderr ?? '',
        }),
      )
      assert.equal(done.code, status, `${entry}: ${done.stderr}`)
      const reported = JSON.parse(done.stdout)
      if (threw !== undefined) assert.equal(reported.name, threw)
      const unguarded = {
        code: 'BF-CAP-001',
        operation: 'slack.channels',
        file: 'src/capability-check.ts',
        line: 2,
        column: 45,
      }
      const brief = (each: Record<string, unknown>) => ({
        code: each.code,
        operation: each.operation ?? null,
        file: each.file ?? null,
        line: each.line ?? null,
        column: each.column ?? null,
      })
      assert.deepEqual(reported.diagnostics.map(brief), [unguarded])
      const [opened, ...calls] = readFileSync(record, 'utf8')
        .trim()
        .split('\n')
        .map(line => JSON.parse(line))
      assert.deepEqual(opened, { call: 'open', framework: true })
      assert.deepEqual(
        calls.map(each =>
          each.changes === undefined ? each.call : { call: each.call, changes: each.changes },
        ),
        asked,
      )
      for (const each of calls) {
        assert.equal(realpathSync(each.module.root), realpathSync(folder))
        assert.deepEqual(each.diagnostics, [unguarded])
      }
      // Only the apply writes, and it writes the requires the dry run previewed.
      const written = /"requires": \{ "notify": 1 \}/.test(readFileSync(manifest, 'utf8'))
      assert.equal(written, asked.length === 3)
    },
  )
})
