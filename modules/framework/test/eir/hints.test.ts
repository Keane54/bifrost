// Eir's hints that change nothing, each from the compiler's own check of the fixture's project: the
// permission that set a minimum, and a requires entry the baseline or a permission already covers.
// A plan carries them for the module as it is, and never acts on them. Vitest runs this file as it
// is: pnpm exec vitest run framework/test/eir/hints.test.ts, from modules/.
import assert from 'node:assert/strict'

import { onTestFinished, test } from 'vitest'

import { ModuleCompiler } from '../../src/build/compiler/index.ts'
import { readManifest } from '../../src/build/manifest.ts'
import { permissionHints, redundantHints } from '../../src/eir/hints.ts'
import { plan } from '../../src/eir/index.ts'
import type { ProjectChanges } from '../module-compiler-fixture.ts'
import { catalogue, catalogueWith, project, sdk } from '../module-compiler-fixture.ts'

const t = { onTestFinished }

const withPermission = catalogueWith({ slackRead: 3 })

async function checked(changes: ProjectChanges, against = catalogue) {
  const root = project(t, changes)
  const compiler = new ModuleCompiler({ catalogue: against, sdk })
  onTestFinished(() => compiler.close())
  return { root, checked: await compiler.check({ root }) }
}

test.each([
  {
    how: 'a permission above the baseline',
    changes: { slack: null, permissions: ['slack-read'] },
    against: withPermission,
    found: [
      { hint: 'permission-minimum', capability: 'slack', permission: 'slack-read', revision: 3 },
    ],
  },
  {
    how: 'a permission tied with requires',
    changes: { slack: 3, permissions: ['slack-read'] },
    against: withPermission,
    found: [
      { hint: 'permission-minimum', capability: 'slack', permission: 'slack-read', revision: 3 },
    ],
  },
  { how: 'requires alone', changes: { slack: 2 }, against: catalogue, found: [] },
  {
    how: 'an optional permission, which sets none',
    changes: { slack: null, permissions: ['slack-read?'] },
    against: withPermission,
    found: [],
  },
])('the permission behind a minimum, with $how', async ({ changes, against, found }) => {
  assert.deepEqual(permissionHints((await checked(changes, against)).checked), found)
})

test.each([
  {
    how: 'tied with the baseline',
    changes: { slack: 1 },
    against: catalogue,
    found: [
      {
        hint: 'redundant-requires',
        capability: 'slack',
        revision: 1,
        minimum: 1,
        source: 'baseline',
      },
    ],
  },
  {
    how: 'below a permission',
    changes: { slack: 2, permissions: ['slack-read'] },
    against: withPermission,
    found: [
      {
        hint: 'redundant-requires',
        capability: 'slack',
        revision: 2,
        minimum: 3,
        source: 'permission',
      },
    ],
  },
  { how: 'above the baseline', changes: { slack: 2 }, against: catalogue, found: [] },
  {
    how: 'below an optional permission',
    changes: { slack: 2, permissions: ['slack-read?'] },
    against: withPermission,
    found: [],
  },
  {
    how: 'tied with an optional permission',
    changes: { slack: 3, permissions: ['slack-read?'] },
    against: withPermission,
    found: [],
  },
])('a requires entry $how', async ({ changes, against, found }) => {
  const { root, checked: result } = await checked(changes, against)
  assert.deepEqual(redundantHints(result, readManifest(root)), found)
})

// A plan carries the hints for the module as it is, and changes nothing for them: here the entry
// the baseline covers stays, and so does the one the permission covers.
test('aPlanCarriesTheHintsAndChangesNothingForThem', async () => {
  const root = project(t, { slack: 2, permissions: ['slack-read'] })
  const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
  const result = await plan({ root }, raise, { catalogue: withPermission, sdk })
  assert.equal(result.outcome, 'unchanged')
  assert.deepEqual(result.hints, [
    { hint: 'permission-minimum', capability: 'slack', permission: 'slack-read', revision: 3 },
    {
      hint: 'redundant-requires',
      capability: 'slack',
      revision: 2,
      minimum: 3,
      source: 'permission',
    },
  ])
})
