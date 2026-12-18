// B3's type cases for the separate-operation candidate, historyPage (Slack 2) and historySince
// (Slack 3) beside history, checked by the module compiler at the baseline, Slack 1. A line that
// ends in an expect comment has to give exactly those diagnostics, in that order, and every other
// line none. Every later feature is a whole call here, so presence is the only check.
import { bifrost } from '@bifrost-modules/module-framework'

declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean

export async function typeSafety() {
  // Direct access, with history's own option, an unchecked later call, and a checked one.
  await bifrost.slack.history(channel, { limit: 5 })
  await bifrost.slack.historyPage(channel, { cursor }) // expect: BF-CAP-001
  if (bifrost.slack.historyPage) await bifrost.slack.historyPage(channel, { cursor })
  // Destructuring, an alias and an alias of an alias.
  const { historyPage } = bifrost.slack
  const alias = bifrost.slack.historyPage
  const again = alias
  if (historyPage) await historyPage(channel, { cursor })
  if (again) await again(channel, { cursor })
  // The compiler traces a const one step back to the SDK, so an alias of an alias that isn't
  // checked gets TypeScript's own error rather than BF-CAP-001. It's still an error.
  await again(channel, { cursor }) // expect: TS2722
  // history never takes cursor, inline or in a variable with nothing in common.
  await bifrost.slack.history(channel, { cursor }) // expect: TS2353
  const pageOnly = { cursor }
  await bifrost.slack.history(channel, pageOnly) // expect: TS2559
  // A misspelt option.
  if (historyPage) await historyPage(channel, { cursr: cursor }) // expect: TS2561
  // A value of the wrong type.
  if (historyPage) await historyPage(channel, { cursor: 5 }) // expect: TS2322
  // A narrower annotation hides cursor, so this compiles, and the generated history only sends
  // the args it knows, so cursor is dropped rather than refused.
  const hidden: { readonly limit?: number } = { limit: 5, ...pageOnly }
  await bifrost.slack.history(channel, hidden)
  // A whole call above the baseline, called without checking it's there.
  await bifrost.slack.search('hello') // expect: BF-CAP-001
}

export async function composition() {
  const { historyPage, historySince } = bifrost.slack
  // Each feature alone: cursor through historyPage, since through historySince.
  if (historyPage) await historyPage(channel, { cursor })
  if (historySince) await historySince(channel, { since })
  // historyPage never takes since.
  if (historyPage) await historyPage(channel, { cursor, since }) // expect: TS2353
  // Both together need historySince, which takes cursor too.
  if (historySince) await historySince(channel, { cursor, since })
  // Both checks combined, either order.
  if (historyPage && historySince) await historySince(channel, { cursor, since })
}

export async function dynamicNames() {
  // There are no option names to request: a dynamic choice is between functions. TypeScript calls
  // a union of functions with the intersection of their options, so since passes for both, and
  // where read is historyPage the generated call drops since without a word, which the runtime
  // test shows. Nothing marks since as missing from historyPage, so nothing can refuse it.
  const { historyPage, historySince } = bifrost.slack
  const read = flag ? historyPage : historySince
  if (read) await read(channel, { cursor })
  if (read) await read(channel, { since })
}
