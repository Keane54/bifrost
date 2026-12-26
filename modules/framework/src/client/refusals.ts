// What the hooks make of a refusal, from its code.
import type { BifrostCallError } from './calls.ts'

// The refusals that mean the module can't read something any more: its permission taken away, the
// module turned off, the channel unticked, gone or no longer public, or Slack disconnected. These
// clear what a hook holds. Any other, such as too-fast, a read that failed or a code a later
// Bifrost has added, passes, so the last value stays.
const accessRefusals: readonly string[] = [
  'not-allowed',
  'module-off',
  'channel-not-chosen',
  'slack-not-connected',
  'channel-not-readable',
]
export const losesAccess = (error: BifrostCallError) => accessRefusals.includes(error.code)

// The refusals of an ask that never got as far as a read, as the host or the call cap turned it
// down, so asking again in a while may well work.
const unaskedRefusals: readonly string[] = ['too-fast', 'too-many-calls']
export const wasUnasked = (error: BifrostCallError) => unaskedRefusals.includes(error.code)

// How long a hook leaves it before it asks again after one of those, as neither says how long.
export const retryWait = 10_000

// How many times a hook asks again by itself, for a page that's pending, a name that hasn't come or
// after one of those refusals, before it leaves the rest to Bifrost's update or the user's Refresh.
export const retries = 6

// How long useSlack leaves it after a read Slack failed, by how many it had failed in a row before
// that one: a minute, twice as long each time and 16 minutes at most. Bifrost gives the same answer
// for the first minute however often a module asks, so asking any sooner would get nothing.
export const failedWait = (before: number) => 60_000 * 2 ** Math.min(before, 4)

// How long useStorage leaves a save that was turned away before it sends it again, and how often it
// does. Bifrost lets a module save again every tenth of a second, so the first one nearly always
// goes in, and ten seconds of refusals mean something else in the module has taken every turn.
export const saveWait = 250
export const saveRetries = 40
