// The module compiler says what set each minimum beyond its kind: the permission, when one did,
// on the result and on each BF-CAP-001 it decides, and which requires entries set none, as the
// baseline or a permission already guarantees as much. Both are plain data for a fix to read, and
// a preview gives the same as a fresh check of the saved manifest. The catalogue brings slack-read
// in at Slack 2 here, which the real one can't show, and the fixture calls search, from Slack 3,
// unguarded. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/provenance.test.ts, from modules/.
import assert from 'node:assert/strict'

import { onTestFinished, test } from 'vitest'

import type { Diagnostics } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogueWith, project, sdk } from './module-compiler-fixture.ts'

function compiler(): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue: catalogueWith({ slackRead: 2 }), sdk })
  onTestFinished(() => made.close())
  return made
}

// What a result says about where its minimum came from, with the BF-CAP-001 search gets, if any.
function provenance({ sources, permissions, redundant, diagnostics }: Diagnostics) {
  const search = diagnostics.find(each => each.code === 'BF-CAP-001')
  const call =
    search?.code === 'BF-CAP-001'
      ? { minimum: search.minimum, source: search.source, permission: search.permission }
      : null
  return { sources, permissions, redundant, call }
}

const cases: {
  what: string
  permissions: string[]
  requires: number | null
  wants: ReturnType<typeof provenance>
}[] = [
  {
    what: 'a permission above the baseline',
    permissions: ['slack-read'],
    requires: null,
    wants: {
      sources: { slack: 'permission' },
      permissions: { slack: 'slack-read' },
      redundant: undefined,
      call: { minimum: 2, source: 'permission', permission: 'slack-read' },
    },
  },
  {
    what: 'requires tied with the permission',
    permissions: ['slack-read'],
    requires: 2,
    wants: {
      sources: { slack: 'permission' },
      permissions: { slack: 'slack-read' },
      redundant: ['slack'],
      call: { minimum: 2, source: 'permission', permission: 'slack-read' },
    },
  },
  {
    what: 'requires tied with the baseline',
    permissions: [],
    requires: 1,
    wants: {
      sources: { slack: 'baseline' },
      permissions: undefined,
      redundant: ['slack'],
      call: { minimum: 1, source: 'baseline', permission: undefined },
    },
  },
  {
    what: 'requires above the permission',
    permissions: ['slack-read'],
    requires: 3,
    wants: {
      sources: { slack: 'requires' },
      permissions: undefined,
      redundant: undefined,
      call: null,
    },
  },
]

test.each(cases)('$what says what set the minimum', async ({ permissions, requires, wants }) => {
  const saved = project({ onTestFinished }, { permissions, slack: requires })
  assert.deepEqual(provenance(await compiler().check({ root: saved })), wants)
  // A preview of the same requires from a manifest without any gives the same.
  const bare = project({ onTestFinished }, { permissions, slack: null })
  const change: Record<string, number> = requires === null ? {} : { slack: requires }
  const preview = await compiler().simulate({ root: bare }, { requires: change })
  assert.deepEqual(provenance(preview), wants)
})
