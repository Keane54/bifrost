// Fills pnpm's metadata cache with every package a scaffolded module installs, which the
// clean-machine test in create-module needs before it can run. That test installs a new module
// with --offline, and a project with no lockfile is resolved from pnpm's metadata cache even then,
// but a --frozen-lockfile install of this workspace never fills that cache, so on a fresh machine
// the test fails with ERR_PNPM_NO_OFFLINE_META. This scaffolds a module in a temporary folder,
// against this workspace's framework, and resolves it with pnpm install --lockfile-only, which
// reads the registry into the cache without installing anything. The packages themselves, the
// platform binaries of Rolldown, Lightning CSS, TypeScript and Biome included, come from the
// workspace's own install into pnpm's store, as scaffold.test.ts holds the scaffold to the
// workspace's versions.
// It's the one step of the module checks that needs the network, so check.sh runs it in its
// install step, after the workspace's own install.
//
// Usage: node scripts/seed-offline.ts, or pnpm seed-offline from the workspace.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

import { scaffold } from '../create-module/src/scaffold.ts'

const framework = `file:${resolve(import.meta.dirname, '..', 'framework')}`
const temp = mkdtempSync(join(tmpdir(), 'bifrost-seed-'))
try {
  const { folder } = await scaffold({ folder: join(temp, 'seed-module'), framework })
  // pnpm's own output goes to stderr, so stdout holds only the line below.
  execFileSync('pnpm', ['install', '--lockfile-only', '--ignore-scripts'], {
    cwd: folder,
    stdio: ['ignore', 2, 2],
  })
} finally {
  rmSync(temp, { recursive: true, force: true })
}
console.log("pnpm's metadata cache now holds every package a scaffolded module installs.")
