// What the tests that make modules from the packed packages share: an environment with the network
// closed and none of the user's settings, a folder outside the repo, commands that say what went
// wrong, and a module scaffolded from the tarballs.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { promisify } from 'node:util'

import type { TestContext } from 'vitest'

import type { Tarballs } from '../../test/pack-first.ts'

const closed = 'http://127.0.0.1:9'

export type Packages = Pick<Tarballs, 'framework' | 'create'>

// The test's own environment, less anything that would change how pnpm or the module's test
// runs: the settings pnpm hands its scripts, a proxy bypass, node:test's marker, and Vitest's own
// variables, which would have the module's own Vitest run as part of this one. Then the closed
// proxy, a user config of nothing for pnpm (its .npmrc and its own config folder) and for npm, and
// no colours, as Vitest prints them on GitHub's runners and the tests read what it says.
export function environment(root: string): NodeJS.ProcessEnv {
  const config = join(root, 'config')
  mkdirSync(config, { recursive: true })
  writeFileSync(join(config, 'npmrc'), '')
  const env: NodeJS.ProcessEnv = Object.fromEntries(
    Object.entries(process.env).filter(
      ([key]) =>
        !/^(npm_|pnpm_config_|no_proxy$|node_test_context$|vitest|xdg_config_home$)/i.test(key),
    ),
  )
  return Object.assign(env, {
    pnpm_config_proxy: closed,
    pnpm_config_https_proxy: closed,
    pnpm_config_fetch_retries: '0',
    npm_config_userconfig: join(config, 'npmrc'),
    npm_config_globalconfig: join(config, 'npmrc'),
    XDG_CONFIG_HOME: config,
    NO_COLOR: '1',
  })
}

// Makes a folder outside the repo, and deletes one. An installed module is about 1,900 files and
// folders, and Vitest gives a hook 10 seconds, so a root holds one installed module at most, and
// they go several at a time rather than one by one, which takes less than half as long.
export const makeRoot = () => mkdtempSync(join(tmpdir(), 'bifrost-clean-machine-'))
export const removeRoot = (root: string) => rm(root, { recursive: true, force: true })

export function tempRoot(t: TestContext): string {
  const root = makeRoot()
  t.onTestFinished(() => removeRoot(root))
  return root
}

const missingMetadata =
  '\npnpm has no metadata for a package the module needs. Run pnpm --dir modules seed-offline ' +
  'once with the network, as check.sh does, and try again.'

// pnpm 12 says an offline install has no metadata in one of two ways: with the NO_OFFLINE_META
// code, or as "Failed to resolve <package> in package mirror <cache file>", which is what a GitHub
// runner got. It wraps long lines, so the spaces are evened out before the match.
export function lacksOfflineMetadata(output: string): boolean {
  const flat = output.replace(/\s+/g, ' ')
  return /NO_OFFLINE_META|Failed to resolve \S+ in package mirror/.test(flat)
}

// The same goes for a fetch through the closed proxy: here pnpm names the refused connection, but
// on a GitHub runner it only says it couldn't send the request for the registry's URL.
export function couldntReachTheRegistry(output: string): boolean {
  const flat = output.replace(/\s+/g, ' ')
  const refused = /Connection refused|ECONNREFUSED/
  const unsent = /error sending request for url \(https:\/\/registry\./
  return refused.test(flat) || unsent.test(flat)
}

// Runs a command and gives back how it went, rather than failing the test.
export async function attempt(
  command: string,
  args: string[],
  cwd: string,
  env: NodeJS.ProcessEnv,
): Promise<{ ok: boolean; stdout: string; output: string }> {
  try {
    const { stdout, stderr } = await promisify(execFile)(command, args, {
      cwd,
      env,
      encoding: 'utf8',
      maxBuffer: 16 * 1024 * 1024,
    })
    return { ok: true, stdout, output: `${stdout}${stderr}` }
  } catch (error) {
    const { stdout = '', stderr = '' } = error as { stdout?: string; stderr?: string }
    return { ok: false, stdout, output: `${stdout}${stderr}` }
  }
}

export async function run(
  command: string,
  args: string[],
  cwd: string,
  env: NodeJS.ProcessEnv,
): Promise<string> {
  const done = await attempt(command, args, cwd, env)
  if (!done.ok) {
    const hint = lacksOfflineMetadata(done.output) ? missingMetadata : ''
    assert.fail(`${command} ${args.join(' ')} failed in ${cwd}:\n${done.output}${hint}`)
  }
  return done.stdout
}

// The two tarballs, once it's sure they're all that was packed.
export function tarballs({ framework, create, printed }: Tarballs): Packages {
  const more = printed.trim().split('\n').slice(2)
  assert.ok(framework.endsWith('module-framework-0.0.0.tgz') && more.length === 0, printed)
  assert.ok(create.endsWith('create-module-0.0.0.tgz'), printed)
  return { framework, create }
}

// A module made in the folder given from the packed scaffold, pinning the packed framework. dlx
// needs nothing from the cache for a tarball with no dependencies, so it gets one of its own here,
// which goes with the root rather than leaving an entry behind on each run.
export async function scaffoldFrom(
  packed: Packages,
  root: string,
  folder: string,
  env: NodeJS.ProcessEnv,
  more: string[] = [],
): Promise<void> {
  const framework = ['--framework', `file:${packed.framework}`]
  const dlx = ['dlx', `file:${packed.create}`, folder, ...framework, ...more]
  await run('pnpm', dlx, root, { ...env, pnpm_config_cache_dir: join(root, 'dlx-cache') })
}

// The compiler, inspect's reference and the recipes stay in the build tools: nothing of them
// reaches the bundle the host runs.
export function holdsNoTools(folder: string): void {
  const code = readFileSync(join(folder, 'dist', 'module.js'), 'utf8').toLowerCase()
  const markers = ['typescript', 'useCaseSensitiveFileNames', 'referenceVersion', 'covers:']
  for (const marker of markers) assert.equal(code.includes(marker.toLowerCase()), false, marker)
}
