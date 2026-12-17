// B3's type cases for the function-reference candidate, bifrost.host.supports(history, 'cursor'),
// checked by the module compiler at the baseline, Slack 1, where search, cursor and since are all
// later. A line that ends in an expect comment has to give exactly those diagnostics, in that
// order, and every other line none.
import { bifrost } from '@bifrost-modules/module-framework'

declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean

export async function typeSafety() {
  // Direct access, with a guaranteed option, an unguarded later one, and a guarded one.
  await bifrost.slack.history(channel, { limit: 5 })
  await bifrost.slack.history(channel, { cursor }) // expect: BF-CAP-001 cursor
  if (bifrost.host.supports(bifrost.slack.history, 'cursor')) {
    await bifrost.slack.history(channel, { cursor })
  }
  // Destructuring, an alias and an alias of an alias.
  const { history } = bifrost.slack
  const alias = bifrost.slack.history
  const again = alias
  if (bifrost.host.supports(history, 'cursor')) await history(channel, { cursor })
  if (bifrost.host.supports(alias, 'since')) await alias(channel, { since })
  if (bifrost.host.supports(again, 'cursor')) await again(channel, { cursor })
  // A misspelt option, inline and in a variable.
  await history(channel, { cursr: cursor }) // expect: TS2561
  const misspelt = { cursr: cursor }
  await history(channel, misspelt) // expect: TS2559
  // A misspelt option name in the guard, another call's function, and an option every host has.
  bifrost.host.supports(history, 'cursr') // expect: TS2769
  bifrost.host.supports(bifrost.slack.thread, 'cursor') // expect: TS2769
  bifrost.host.supports(history, 'limit') // expect: TS2769
  // A value of the wrong type for a proven option.
  if (bifrost.host.supports(history, 'cursor')) {
    await history(channel, { cursor: 5 }) // expect: TS2769
  }
  // A later option in an options object made beforehand, which no excess property check sees.
  const options = { cursor }
  await history(channel, options) // expect: BF-CAP-001 cursor
  if (bifrost.host.supports(history, 'cursor')) await history(channel, options)
  // A narrower annotation hides cursor, so this compiles. It's the static guarantee's limit, and
  // a host without cursor refuses the call with bad-input, which the runtime test shows.
  const hidden: { readonly limit?: number } = { limit: 5, ...options }
  await history(channel, hidden)
  // A wrapper and an unrelated function of the same name aren't SDK functions.
  const wrapped = (inChannel: string) => history(inChannel)
  bifrost.host.supports(wrapped, 'cursor') // expect: TS2769
  const other = { history: (inChannel: string, given?: { cursor?: string }) => [inChannel, given] }
  bifrost.host.supports(other.history, 'cursor') // expect: TS2769
  // A whole call above the baseline, called without checking it's there.
  await bifrost.slack.search('hello') // expect: BF-CAP-001
}

export async function composition() {
  const { history } = bifrost.slack
  // Each option alone, and only the one proven.
  if (bifrost.host.supports(history, 'cursor')) {
    await history(channel, { cursor })
    await history(channel, { since }) // expect: BF-CAP-001 since
  }
  if (bifrost.host.supports(history, 'since')) await history(channel, { since })
  // Both together, in both orders.
  if (bifrost.host.supports(history, 'cursor') && bifrost.host.supports(history, 'since')) {
    await history(channel, { cursor, since })
  }
  if (bifrost.host.supports(history, 'since') && bifrost.host.supports(history, 'cursor')) {
    await history(channel, { cursor, since })
  }
  // Nested guards, each proving only its own option.
  if (bifrost.host.supports(history, 'since')) {
    if (bifrost.host.supports(history, 'cursor')) await history(channel, { since, cursor })
    await history(channel, { since, cursor }) // expect: BF-CAP-001 cursor
  }
  // A guard that doesn't hold leaves the baseline's signature.
  if (!bifrost.host.supports(history, 'cursor')) {
    await history(channel, { cursor }) // expect: BF-CAP-001 cursor
    return
  }
  await history(channel, { cursor })
}

export async function dynamicNames() {
  const { history } = bifrost.slack
  // A name typed 'cursor' | 'since' takes the boolean overload and proves neither.
  const name = flag ? 'cursor' : 'since'
  if (bifrost.host.supports(history, name)) {
    await history(channel, { cursor }) // expect: BF-CAP-001 cursor
    await history(channel, { since }) // expect: BF-CAP-001 since
  }
}

export async function inference() {
  // Narrowing a property path doesn't reach into a callback, while a local const's does.
  if (bifrost.host.supports(bifrost.slack.history, 'cursor')) {
    setTimeout(() => bifrost.slack.history(channel, { cursor })) // expect: BF-CAP-001 cursor
  }
  const { history } = bifrost.slack
  if (bifrost.host.supports(history, 'cursor')) setTimeout(() => history(channel, { cursor }))
  // A proven function still fits a variable of the baseline's type, as a guard only adds to the
  // type it already had.
  let read = history
  if (bifrost.host.supports(history, 'cursor')) read = history
  await read(channel)
}
