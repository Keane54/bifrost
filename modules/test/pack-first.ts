// Vitest runs this before any test, for the projects whose tests read what npm gets: the packages
// test and create-module's clean-machine test. It packs both packages once with scripts/pack.ts,
// as the Release workflow does, into a folder of its own, and hands the two tarballs to those
// tests, so none of them runs pack.ts and each reads the same packages. pack.ts clears each
// package's lib/ and builds it again, and host-check's tests and the framework's SDK tests read
// lib/, so it has to finish before any of them starts, which only a global set-up does. A file
// left in each lib/ by an older build goes in first, so the packages test can check pack.ts
// cleared it.
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestProject } from 'vitest/node'

export interface Tarballs {
  // The paths of the two tarballs pack.ts printed, the framework's first.
  framework: string
  create: string
  // Everything it printed, for the packages test to hold to two paths.
  printed: string
}

declare module 'vitest' {
  export interface ProvidedContext {
    packed: Tarballs
  }
}

const workspace = join(import.meta.dirname, '..')
const closed = 'http://127.0.0.1:9'

// The file an older build left in each package's lib/, from the package's folder.
export const leftOver = join('lib', 'left-over', 'old.js')

// Building, packing and listing the workspace need no network, so pnpm's proxy points at a closed
// port with no retries in case anything reaches for it. The settings pnpm hands a script it runs
// are left out, so a run through pnpm test packs the same as one through vitest on its own.
export function closedEnvironment(): NodeJS.ProcessEnv {
  return {
    ...Object.fromEntries(
      Object.entries(process.env).filter(([key]) => !/^(npm_|pnpm_config_|no_proxy$)/i.test(key)),
    ),
    pnpm_config_proxy: closed,
    pnpm_config_https_proxy: closed,
    pnpm_config_fetch_retries: '0',
  }
}

function pack(out: string): Tarballs {
  for (const name of ['framework', 'create-module']) {
    mkdirSync(join(workspace, name, 'lib', 'left-over'), { recursive: true })
    writeFileSync(join(workspace, name, leftOver), 'export const old = true\n')
  }
  const printed = execFileSync(
    process.execPath,
    [join(workspace, 'scripts', 'pack.ts'), '--out', out],
    {
      cwd: workspace,
      env: closedEnvironment(),
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
      maxBuffer: 16 * 1024 * 1024,
      // It builds both packages, checks the recipes and packs in about 7 s on a quiet machine, so a
      // minute only stops a hang, as it did in the packages test's own hook before.
      timeout: 60_000,
    },
  )
  const [framework = '', create = ''] = printed.trim().split('\n')
  return { framework, create, printed }
}

// Each project that names this file runs it, all in Vitest's own process, so the first packs and
// the rest take what it made, and a run packs once however many of them it has. The folder goes
// once the last of them has finished with it.
interface Shared {
  out: string
  packed: Tarballs
  // Whether a rerun has started since the last pack, so the tarballs may be older than the source.
  stale: boolean
  projects: Set<TestProject>
}
const key = Symbol.for('bifrost-modules.packed')
const store = globalThis as { [key]?: Shared }

// The set-up with the packing passed in, so pack-first.test.ts can share tarballs of its own.
export function shareTarballs(project: TestProject, pack: (out: string) => Tarballs): () => void {
  const shared = store[key] ?? firstPack(project, pack)
  if (shared.stale) packAgain(shared, pack)
  shared.projects.add(project)
  project.provide('packed', shared.packed)
  return () => {
    shared.projects.delete(project)
    if (shared.projects.size > 0) return
    rmSync(shared.out, { recursive: true, force: true })
    if (store[key] === shared) delete store[key]
  }
}

function firstPack(project: TestProject, pack: (out: string) => Tarballs): Shared {
  const out = mkdtempSync(join(tmpdir(), 'bifrost-packed-'))
  try {
    const shared: Shared = { out, packed: pack(out), stale: false, projects: new Set() }
    // In watch mode the set-up doesn't run again for a project that has had it, so a rerun that
    // reaches one packs again first. Any other rerun leaves the tarballs stale, for a project that
    // only joins later. Vitest waits for this before it runs a test, and a pack that fails stops
    // the rerun, so no test ever reads an old tarball.
    project.onTestsRerun(specifications => {
      shared.stale = true
      if (specifications.some(each => shared.projects.has(each.project))) packAgain(shared, pack)
    })
    store[key] = shared
    return shared
  } catch (error) {
    // No clean-up is registered for a set-up that throws, so the folder goes here.
    rmSync(out, { recursive: true, force: true })
    throw error
  }
}

// A tarball is named after its package and version, so each project is given the new paths too, as
// the old ones could still be there. Vitest reads what a project provides afresh for each run.
function packAgain(shared: Shared, pack: (out: string) => Tarballs) {
  shared.packed = pack(shared.out)
  shared.stale = false
  for (const project of shared.projects) project.provide('packed', shared.packed)
}

export default (project: TestProject) => shareTarballs(project, pack)
