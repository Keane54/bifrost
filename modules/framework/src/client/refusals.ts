// What the hooks make of a refusal, from its code.
import type { BifrostCallError } from './calls.ts'

// The refusals that mean the module can't read something any more: its permission taken away, the
// module turned off, the channel unticked or Slack disconnected. These clear what a hook holds. Any
// other, such as too-fast or a read that failed, passes, so the last value stays.
const accessRefusals: readonly string[] = [
  'not-allowed',
  'module-off',
  'channel-not-chosen',
  'slack-not-connected',
]
export const losesAccess = (error: BifrostCallError) => accessRefusals.includes(error.code)

// The refusals of an ask that never got as far as a read, as the host or the call cap turned it
// down, so asking again in a while may well work.
const unaskedRefusals: readonly string[] = ['too-fast', 'too-many-calls']
export const wasUnasked = (error: BifrostCallError) => unaskedRefusals.includes(error.code)

// How long a hook leaves it before it asks again after one of those, as neither says how long.
export const retryWait = 10_000
