// What a module can and can't write with an option that came after its call, checked by the module
// compiler against the framework's own SDK with the protocol fixture's next step in it, whose
// slack.history takes cursor from Slack 2 and since from Slack 3 while the baseline has Slack 1. A
// line that ends in an expect comment has to give exactly those codes, in that order, and every
// other line none, so an error that moves, or turns into one about something else, shows up.
import { bifrost } from '@bifrost-modules/module-framework'
import { useEffect, useState } from 'react'

declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean

// What a module's own code can say it takes: bifrost's own history, and the history that
// withOptions('cursor') or withOptions('since') hands back.
type Paging = NonNullable<ReturnType<typeof bifrost.slack.history.withOptions<['cursor']>>>
type Recent = NonNullable<ReturnType<typeof bifrost.slack.history.withOptions<['since']>>>
declare function takesBase(read: typeof bifrost.slack.history): void
declare function takesCursor(read: Paging): void
declare function takesSince(read: Recent): void

export async function typeSafety() {
  // An option every host takes, a later one with nothing guarding it, and one asked for.
  await bifrost.slack.history(channel, { limit: 5 })
  await bifrost.slack.history(channel, { cursor }) // expect: TS2322
  const direct = bifrost.slack.history.withOptions('cursor')
  if (direct) await direct(channel, { cursor })
  // Destructured, under an alias and under an alias of that.
  const { history } = bifrost.slack
  const alias = bifrost.slack.history
  const again = alias
  const fromHistory = history.withOptions('cursor')
  if (fromHistory) await fromHistory(channel, { cursor })
  const fromAlias = alias.withOptions('since')
  if (fromAlias) await fromAlias(channel, { since })
  const fromAgain = again.withOptions('cursor')
  if (fromAgain) await fromAgain(channel, { cursor })
  // Calling the answer without checking it's there.
  await direct(channel, { cursor }) // expect: TS2722
  // A misspelt option, inline and in a variable.
  await history(channel, { cursr: cursor }) // expect: TS2561
  const misspelt = { cursr: cursor }
  await history(channel, misspelt) // expect: TS2559
  // Asking for a misspelt name, on another call, and for an option every host has.
  history.withOptions('cursr') // expect: TS2345
  bifrost.slack.thread.withOptions('cursor') // expect: TS2339
  history.withOptions('limit') // expect: TS2345
  // A value of the wrong type for an option asked for.
  if (direct) await direct(channel, { cursor: 5 }) // expect: TS2322
  // A later option in an object made beforehand, which no excess property check sees.
  const options = { cursor }
  await history(channel, options) // expect: TS2345
  if (direct) await direct(channel, options)
  // A narrower annotation hides cursor, so this compiles. The types can't see any further, and a
  // Bifrost without cursor refuses the call with bad-input, as testing.test.ts shows
  // (aLaterArgIsOnlyTakenByABifrostWhoseInventoryListsIt).
  const hidden: { readonly limit?: number } = { limit: 5, ...options }
  await history(channel, hidden)
  // A wrapper, and an unrelated function of the same name, have no withOptions.
  const wrapped = (inChannel: string) => history(inChannel)
  wrapped.withOptions('cursor') // expect: TS2339
  const other = { history: (inChannel: string, given?: { cursor?: string }) => [inChannel, given] }
  other.history.withOptions('cursor') // expect: TS2339
}

export async function composition() {
  const { history } = bifrost.slack
  // Each option alone, and only the one asked for.
  const page = history.withOptions('cursor')
  if (page) {
    await page(channel, { cursor })
    await page(channel, { since }) // expect: TS2322
  }
  const recent = history.withOptions('since')
  if (recent) await recent(channel, { since })
  // Both together, in both orders.
  const both = history.withOptions('cursor', 'since')
  if (both) await both(channel, { cursor, since })
  const reversed = history.withOptions('since', 'cursor')
  if (reversed) await reversed(channel, { cursor, since })
  // Asking a call that already has one adds to it, chained or inside the first guard.
  const nested = page?.withOptions('since')
  if (nested) await nested(channel, { cursor, since })
  if (page) {
    const inner = page.withOptions('since')
    if (inner) await inner(channel, { cursor, since })
    await page(channel, { cursor, since }) // expect: TS2322
  }
  // Where the answer is undefined, history is as it was.
  if (!page) {
    await history(channel, { cursor }) // expect: TS2322
  }
}

export async function dynamicNames() {
  const { history } = bifrost.slack
  // A name typed 'cursor' | 'since' unlocks neither.
  const name = flag ? 'cursor' : 'since'
  const either = history.withOptions(name)
  if (either) {
    await either(channel, { cursor }) // expect: TS2322
    await either(channel, { since }) // expect: TS2322
  }
  // A union of tuples unlocks only what every one of them asks for.
  const tuples = flag ? (['cursor'] as const) : (['cursor', 'since'] as const)
  const common = history.withOptions(...tuples)
  if (common) {
    await common(channel, { cursor })
    await common(channel, { since }) // expect: TS2322
  }
  // A plain array of names unlocks nothing.
  const names: ('cursor' | 'since')[] = ['cursor']
  const wide = history.withOptions(...names)
  if (wide) await wide(channel, { cursor }) // expect: TS2322
}

export async function inference() {
  // The call withOptions hands back carries into a callback as any const does, and a guard can sit
  // inside the callback just as well.
  const page = bifrost.slack.history.withOptions('cursor')
  if (page) setTimeout(() => page(channel, { cursor }))
  setTimeout(() => {
    const later = bifrost.slack.history.withOptions('cursor')
    if (later) void later(channel, { cursor })
  })
  // It fits a variable of bifrost's own type, which keeps that type, so cursor through it is still
  // refused.
  let read = bifrost.slack.history
  if (page) read = page
  await read(channel)
  await read(channel, { cursor }) // expect: TS2322
}

export function assignment() {
  const { history } = bifrost.slack
  const page = history.withOptions('cursor')
  // bifrost's own history never fits where cursor is promised.
  takesCursor(history) // expect: TS2345
  if (page) {
    // The richer call fits wherever bifrost's own is asked for, and where cursor is.
    takesBase(page)
    takesCursor(page)
    // cursor says nothing about since, so one can't stand in for the other.
    takesSince(page) // expect: TS2345
  }
  const both = history.withOptions('cursor', 'since')
  if (both) {
    takesBase(both)
    takesCursor(both)
    takesSince(both)
  }
}

export async function wrappers() {
  const { history } = bifrost.slack
  const page = history.withOptions('cursor')
  // An author's wrapper that takes bifrost's own history takes the richer call too.
  const logged = (read: typeof bifrost.slack.history) => (inChannel: string) => read(inChannel)
  await logged(history)(channel)
  if (page) await logged(page)(channel)
  // A generic wrapper keeps what it's given: cursor through the richer call, and not through
  // bifrost's own.
  const again =
    <A extends unknown[], R>(call: (...args: A) => R) =>
    (...args: A) =>
      call(...args)
  if (page) await again(page)(channel, { cursor })
  await again(history)(channel, { cursor }) // expect: TS2322
}

// A hook that asks withOptions on every render, calls every hook unconditionally, and hands
// whichever history it got to a hook of the author's that takes bifrost's own.
function useCount(read: typeof bifrost.slack.history, inChannel: string) {
  const [count, setCount] = useState(0)
  useEffect(() => {
    void read(inChannel).then(found => setCount(found.messages.length))
  }, [read, inChannel])
  return count
}

export function usePaged(inChannel: string) {
  const page = bifrost.slack.history.withOptions('cursor')
  const count = useCount(page ?? bifrost.slack.history, inChannel)
  const older = page ? (from: string) => page(inChannel, { cursor: from }) : undefined
  return { count, older }
}
