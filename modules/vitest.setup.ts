// Runs in every test file. Vitest's config puts spies, stubbed globals and env back before each
// test, but it has no setting for fake timers, so a test that turns them on gets real ones back
// here once it ends, whether it passed or not. Vitest runs a test's finish callbacks last first,
// so registering this one before the test starts makes it the last to run: the test's own
// clean-up still has its fake timers, as it did under node:test.
import { beforeEach, onTestFinished, vi } from 'vitest'

beforeEach(() => {
  onTestFinished(() => {
    vi.useRealTimers()
  })
})
