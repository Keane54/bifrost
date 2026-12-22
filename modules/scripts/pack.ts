// Builds the two packages that go to npm and packs each one into a tarball, just as npm publish
// would take it, then prints the two paths, the framework's first. The Release workflow's pack
// job, pnpm pack-all and the tests run it. --out picks the folder, which is .build/npm at the top
// of the repo when it's left out, worked out from this file rather than the current folder. Each
// package's lib/ goes before the build, as tsc never removes a file, and a package ships all of
// lib/, so a file left from an older build or a deleted source can't end up on npm. Every recipe
// has to build and pass its tests first, or nothing's packed.
//
// Usage: node scripts/pack.ts [--out <folder>]
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { parseArgs } from 'node:util'

import { checkRecipes } from './recipes.ts'

const workspace = resolve(import.meta.dirname, '..')
const packages = ['framework', 'create-module']

const { values } = parseArgs({ options: { out: { type: 'string' } } })
const out = resolve(values.out ?? join(workspace, '..', '.build', 'npm'))
mkdirSync(out, { recursive: true })

// pnpm's own output goes to stderr, so stdout holds only the two paths.
const run = (args: string[], cwd: string) =>
  execFileSync('pnpm', args, { cwd, stdio: ['ignore', 2, 2] })

for (const folder of packages) {
  rmSync(join(workspace, folder, 'lib'), { recursive: true, force: true })
}
run(['build'], workspace)
await checkRecipes()
for (const folder of packages) {
  const root = join(workspace, folder)
  run(['pack', '--pack-destination', out], root)
  // pnpm names a tarball after the package, with the scope's @ dropped and its / as a hyphen.
  const { name, version } = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8')) as {
    name: string
    version: string
  }
  const tarball = join(out, `${name.replace(/^@/, '').replace('/', '-')}-${version}.tgz`)
  if (!existsSync(tarball)) throw new Error(`pnpm pack didn't write ${tarball}.`)
  console.log(tarball)
}
