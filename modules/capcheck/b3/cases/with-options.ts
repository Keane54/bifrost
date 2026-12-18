// B3's type cases for the operation-local candidate, history.withOptions('cursor', 'since'),
// checked by the module compiler at the baseline, Slack 1, where search, cursor and since are all
// later. A line that ends in an expect comment has to give exactly those diagnostics, in that
// order, and every other line none.
import { bifrost } from '@bifrost-modules/module-framework'
import { useEffect, useState } from 'react'

declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean

// What a module's own code can say it takes: the baseline's history, and the history
// withOptions('cursor') or withOptions('since') hands back.
type Paging = NonNullable<ReturnType<typeof bifrost.slack.history.withOptions<['cursor']>>>
type Recent = NonNullable<ReturnType<typeof bifrost.slack.history.withOptions<['since']>>>
declare function useBase(read: typeof bifrost.slack.history): void
declare function useCursor(read: Paging): void
declare function useSince(read: Recent): void

export async function typeSafety() {
  // Direct access, with a guaranteed option, an unguarded later one, and a requested one.
  await bifrost.slack.history(channel, { limit: 5 })
  await bifrost.slack.history(channel, { cursor }) // expect: BF-CAP-001 cursor
  const direct = bifrost.slack.history.withOptions('cursor')
  if (direct) await direct(channel, { cursor })
  // Destructuring, an alias and an alias of an alias.
  const { history } = bifrost.slack
  const alias = bifrost.slack.history
  const again = alias
  const fromHistory = history.withOptions('cursor')
  if (fromHistory) await fromHistory(channel, { cursor })
  const fromAlias = alias.withOptions('since')
  if (fromAlias) await fromAlias(channel, { since })
  const fromAgain = again.withOptions('cursor')
  if (fromAgain) await fromAgain(channel, { cursor })
  // Calling the result without checking it's there.
  await direct(channel, { cursor }) // expect: TS2722
  // A misspelt option, inline and in a variable.
  await history(channel, { cursr: cursor }) // expect: TS2561
  const misspelt = { cursr: cursor }
  await history(channel, misspelt) // expect: TS2559
  // A misspelt option name in the request, another call, and an option every host has.
  history.withOptions('cursr') // expect: TS2345
  bifrost.slack.thread.withOptions('cursor') // expect: TS2339
  history.withOptions('limit') // expect: TS2345
  // A value of the wrong type for a requested option.
  if (direct) await direct(channel, { cursor: 5 }) // expect: TS2322
  // A later option in an options object made beforehand, which no excess property check sees.
  const options = { cursor }
  await history(channel, options) // expect: BF-CAP-001 cursor
  if (direct) await direct(channel, options)
  // A narrower annotation hides cursor, so this compiles. It's the static guarantee's limit, and
  // a host without cursor refuses the call with bad-input, which the runtime test shows.
  const hidden: { readonly limit?: number } = { limit: 5, ...options }
  await history(channel, hidden)
  // A wrapper and an unrelated function of the same name have no withOptions.
  const wrapped = (inChannel: string) => history(inChannel)
  wrapped.withOptions('cursor') // expect: TS2339
  const other = { history: (inChannel: string, given?: { cursor?: string }) => [inChannel, given] }
  other.history.withOptions('cursor') // expect: TS2339
  // A whole call above the baseline, called without checking it's there.
  await bifrost.slack.search('hello') // expect: BF-CAP-001
}

export async function composition() {
  const { history } = bifrost.slack
  // Each option alone, and only the one requested.
  const page = history.withOptions('cursor')
  if (page) {
    await page(channel, { cursor })
    await page(channel, { since }) // expect: BF-CAP-001 since
  }
  const recent = history.withOptions('since')
  if (recent) await recent(channel, { since })
  // Both together, in both orders.
  const both = history.withOptions('cursor', 'since')
  if (both) await both(channel, { cursor, since })
  const reversed = history.withOptions('since', 'cursor')
  if (reversed) await reversed(channel, { cursor, since })
  // A request from a function that already has one adds to it, whether it's chained or inside
  // the first guard.
  const nested = page?.withOptions('since')
  if (nested) await nested(channel, { cursor, since })
  if (page) {
    const inner = page.withOptions('since')
    if (inner) await inner(channel, { cursor, since })
    await page(channel, { cursor, since }) // expect: BF-CAP-001 since
  }
  // Where the request gives undefined, history keeps the baseline's signature.
  if (!page) {
    await history(channel, { cursor }) // expect: BF-CAP-001 cursor
    return
  }
}

export async function dynamicNames() {
  const { history } = bifrost.slack
  // A name typed 'cursor' | 'since' unlocks neither.
  const name = flag ? 'cursor' : 'since'
  const either = history.withOptions(name)
  if (either) {
    await either(channel, { cursor }) // expect: BF-CAP-001 cursor
    await either(channel, { since }) // expect: BF-CAP-001 since
  }
  // A union of tuples unlocks only what every one of them asks for.
  const tuples = flag ? (['cursor'] as const) : (['cursor', 'since'] as const)
  const common = history.withOptions(...tuples)
  if (common) {
    await common(channel, { cursor })
    await common(channel, { since }) // expect: BF-CAP-001 since
  }
  // A plain array of names unlocks nothing.
  const names: ('cursor' | 'since')[] = ['cursor']
  const wide = history.withOptions(...names)
  if (wide) await wide(channel, { cursor }) // expect: BF-CAP-001 cursor
}

export async function inference() {
  // The function withOptions hands back carries into a callback as any const does, and a guard
  // can sit inside the callback just as well.
  const page = bifrost.slack.history.withOptions('cursor')
  if (page) setTimeout(() => page(channel, { cursor }))
  setTimeout(() => {
    const later = bifrost.slack.history.withOptions('cursor')
    if (later) void later(channel, { cursor })
  })
  // It fits a variable of the baseline's type, as cursor there takes nothing, which a function
  // that takes cursor accepts too. The variable keeps the baseline's type, so cursor through it is
  // still refused.
  let read = bifrost.slack.history
  if (page) read = page
  await read(channel)
  await read(channel, { cursor }) // expect: BF-CAP-001 cursor
}

export function assignment() {
  const { history } = bifrost.slack
  const page = history.withOptions('cursor')
  // The baseline's history never fits where cursor is promised.
  useCursor(history) // expect: TS2345
  if (page) {
    // The richer function fits wherever the baseline's is asked for, and where cursor is.
    useBase(page)
    useCursor(page)
    // Proving cursor says nothing about since, so one can't stand in for the other.
    useSince(page) // expect: TS2345
  }
  const both = history.withOptions('cursor', 'since')
  if (both) {
    useBase(both)
    useCursor(both)
    useSince(both)
  }
}

export async function wrappers() {
  const { history } = bifrost.slack
  const page = history.withOptions('cursor')
  // An author's wrapper that takes the baseline's history takes the richer function too.
  const logged = (read: typeof bifrost.slack.history) => (inChannel: string) => read(inChannel)
  await logged(history)(channel)
  if (page) await logged(page)(channel)
  // A generic wrapper keeps what it's given: cursor through the richer function, and not through
  // the baseline's.
  const again =
    <A extends unknown[], R>(call: (...args: A) => R) =>
    (...args: A) =>
      call(...args)
  if (page) await again(page)(channel, { cursor })
  await again(history)(channel, { cursor }) // expect: BF-CAP-001 cursor
}

// A hook that asks withOptions on every render, calls every hook unconditionally, and hands
// whichever history it got to a hook of the author's that takes the baseline's.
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
