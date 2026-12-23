// Plans a change against a base that a release shipped as it is, which is what the lock's and the
// blocks' tests ask about: what a change can't take away from a module that's installed. What the
// base has and no release shipped is released.test.ts's.
import assert from 'node:assert/strict'

import type { Lock } from '../src/lock.ts'
import type { Plan } from '../src/plan.ts'
import { planLock } from '../src/plan.ts'
import { releasedByTags } from '../src/released.ts'
import type { Specs } from '../src/spec.ts'

// The plan, with each breach held to naming the release that shipped what it takes away, and given
// without that, so a case only says what's gone.
export function planShipped(base: Lock, specs: Specs): Plan {
  const plan = planLock(base, specs, releasedByTags([['2.0.0', base]]))
  const breaches = plan.breaches.map(line => {
    const [, said, name, revision] = /^(.*) \(2\.0\.0 shipped ([a-z-]+) (\d+)\)$/.exec(line) ?? []
    const entry = name === 'core' ? base.core : base.capabilities[name]
    assert.equal(Number(revision), entry?.revision, line)
    return said
  })
  return { ...plan, breaches }
}
