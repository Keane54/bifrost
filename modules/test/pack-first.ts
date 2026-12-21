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
      // It builds and packs both packages in about 3 s on a quiet machine, so a minute only stops
      // a hang, as it did in the packages test's own hook before.
      timeout: 60_000,
    },
  )
  const [framework = '', create = ''] = printed.trim().split('\n')
  return { framework, create, printed }
}

// Each project that names this file runs it, all in Vitest's own process, so the first packs and
// the rest take what it made, and a run packs once however many of them it has.
interface Shared {
  out: string
  packed: Tarballs
  projects: Set<string>
}
const key = Symbol.for('bifrost-modules.packed')
const store = globalThis as { [key]?: Shared }

export default function setup(project: TestProject): () => void {
  let shared = store[key]
  if (shared === undefined) {
    const out = mkdtempSync(join(tmpdir(), 'bifrost-packed-'))
    shared = { out, packed: pack(out), projects: new Set() }
    store[key] = shared
    const { projects } = shared
    // In watch mode the set-up doesn't run again, so a rerun that reaches a packing test packs
    // again first, into the same folder, and the tests read what's there now.
    project.onTestsRerun(specifications => {
      if (specifications.some(each => projects.has(each.project.name))) pack(out)
    })
  }
  shared.projects.add(project.name)
  project.provide('packed', shared.packed)
  return () => {
    rmSync(shared.out, { recursive: true, force: true })
    delete store[key]
  }
}
