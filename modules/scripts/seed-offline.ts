// Fills pnpm's metadata cache and its store with every package a scaffolded module installs, which
// the clean-machine test in create-module needs before it can run. That test installs a new module
// with --offline, and a project with no lockfile is resolved from pnpm's metadata cache even then,
// but a --frozen-lockfile install of this workspace never fills that cache, so on a fresh machine
// the test fails with ERR_PNPM_NO_OFFLINE_META. This scaffolds a module in a temporary folder,
// against this workspace's framework, and installs it, without any package's scripts, which reads
// the registry into the cache and puts every package the resolution picks into the store. The
// install matters as well as the resolution: Vitest's own dependencies are ranges, such as
// magic-string's, so a fresh resolution can pick a newer patch than this workspace's lockfile
// holds, and an offline install then needs that patch in the store, not only in the cache.
// It's the one step of the module checks that needs the network, so check.sh runs it in its
// install step, after the workspace's own install.
//
// Usage: node scripts/seed-offline.ts, or pnpm seed-offline from the workspace.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

import { scaffold } from '../create-module/src/scaffold.ts'
import { writeStarters } from '../create-module/tools/starters.ts'

// This runs before anything's built, so the starters may not be there yet.
writeStarters()
const framework = `file:${resolve(import.meta.dirname, '..', 'framework')}`
const temp = mkdtempSync(join(tmpdir(), 'bifrost-seed-'))
try {
  const { folder } = await scaffold({ folder: join(temp, 'seed-module'), framework })
  // pnpm's own output goes to stderr, so stdout holds only the line below.
  execFileSync('pnpm', ['install', '--ignore-scripts'], {
    cwd: folder,
    stdio: ['ignore', 2, 2],
  })
} finally {
  rmSync(temp, { recursive: true, force: true })
}
console.log("pnpm's metadata cache and store now hold every package a scaffolded module installs.")
