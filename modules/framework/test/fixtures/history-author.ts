// A module's own code, written against an SDK whose framework baseline has slack at 1, where
// slack.history's cursor and since both came later. baselines.test.ts type-checks it unchanged
// against the slack client the generator makes at slack baselines 1, 2 and 3, with
// exactOptionalPropertyTypes off and on, so a guard a module wrote for an option keeps compiling
// once a later framework's baseline has the option. ./generated/slack.ts is the client it was
// written against, and the test puts each of the others in its place.

import type { SlackMessage } from './generated/slack.ts'
import { slackCalls } from './generated/slack.ts'

declare const call: <T>(name: string, args?: Record<string, unknown>) => Promise<T>
declare const support: {
  readonly has: (wire: string) => boolean
  readonly hasArg: (wire: string, arg: string) => boolean
}
declare const channel: string
declare const oldest: string
declare const weekAgo: number

const { history } = slackCalls(call, support)

// One option, with a fallback that shows nothing older rather than reading the newest page again.
export async function older(): Promise<SlackMessage[]> {
  const page = history.withOptions('cursor')
  return page ? (await page(channel, { cursor: oldest })).messages : []
}

// Two options together, and one asked for on the call another request gave.
export async function ranged(): Promise<number> {
  const both = history.withOptions('cursor', 'since')
  const lastWeek = both ? await both(channel, { cursor: oldest, since: weekAgo }) : null
  const chained = history.withOptions('cursor')?.withOptions('since')
  if (chained) await chained(channel, { cursor: oldest, since: weekAgo })
  return lastWeek?.messages.length ?? 0
}

// The call withOptions gave, handed to a helper that takes bifrost's own, as a hook would be, and
// kept in a variable of bifrost's own type.
const count = (read: typeof history) => read(channel).then(page => page.messages.length)
export function handed(): Promise<number>[] {
  const page = history.withOptions('cursor')
  let read = history
  if (page) read = page
  return [count(page ?? history), count(read)]
}

// A name that was never a later option stays a type error at every baseline.
export function wrongNames(): void {
  // @ts-expect-error A misspelt option.
  history.withOptions('cursr')
  // @ts-expect-error An option that came with the call.
  history.withOptions('limit')
}
