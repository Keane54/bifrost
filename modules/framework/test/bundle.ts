// Bundles a test module from its source text into one script, through the build's own bundle step,
// so it's held to the input rule and the syntax guard as an author's module is: an IIFE for ES2026
// with React's production build inside and nothing it would need to load later. The source is TSX
// written in the test, and its imports resolve from this folder, so it can import the framework's
// own src and the test fixtures.
//
// The input rule takes nothing from text, so the source goes in a file of its own in this folder
// for as long as the bundle takes, under a name .gitignore leaves out in case a run is killed. The
// folder has no package.json and reaches the framework by a relative path, as the SameBundle
// fixture does, so it says what it declares and where its declared framework is the same way.
import { randomUUID } from 'node:crypto'
import { rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Plugin } from 'vite'

import type { FixtureOptions } from '../src/build/module-build.ts'
import { bundleFixture } from '../src/build/module-build.ts'

const framework = join(import.meta.dirname, '..')

// What a module with no package.json of its own that reaches the framework by a relative path
// would declare, React and the framework, and where its declared framework is, as pnpm's link
// would say. Only the workspace's fixtures pass these, through bundleFixture, never the command or
// the build entry, and the rule is the same.
export const fixtureOnly: FixtureOptions = {
  declared: {
    dependencies: { react: '19.3.1', '@bifrost-modules/module-framework': 'workspace:*' },
  },
  fixture: { alias: { '@bifrost-modules/module-framework': join(framework, 'src', 'index.ts') } },
}

// The plugins are the fixture's own, such as one that serves the client's generated files.
export async function bundle(source: string, plugins: readonly Plugin[] = []): Promise<string> {
  const entry = `bundle-module-${randomUUID()}.tsx`
  const file = join(import.meta.dirname, entry)
  writeFileSync(file, source)
  try {
    const fixture = { ...fixtureOnly.fixture, plugins }
    const { code } = await bundleFixture(
      { root: import.meta.dirname, entry },
      { ...fixtureOnly, fixture },
    )
    return code
  } finally {
    rmSync(file, { force: true })
  }
}
