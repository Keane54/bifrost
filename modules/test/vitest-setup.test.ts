// Holds vitest.setup.ts to what it promises about fake timers: a test's own clean-up still runs
// with the fake timers the test turned on, as it did under node:test, and the next test has real
// ones.
import assert from 'node:assert/strict'

import { test, vi } from 'vitest'

test('aTestsOwnCleanUpStillHasItsFakeTimers', t => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  t.onTestFinished(() => {
    assert.equal(vi.isFakeTimers(), true)
  })
})

test('theNextTestHasRealTimersBack', () => {
  assert.equal(vi.isFakeTimers(), false)
})
