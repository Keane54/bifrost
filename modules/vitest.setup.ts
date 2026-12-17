// Runs in every test file. Vitest's config puts spies, stubbed globals and env back before each
// test, but it has no setting for fake timers, so a test that turns them on gets real ones back
// here once it ends, whether it passed or not.
import { afterEach, vi } from 'vitest'

afterEach(() => {
  vi.useRealTimers()
})
