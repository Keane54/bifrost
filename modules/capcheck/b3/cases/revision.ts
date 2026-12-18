// B3's type cases for the revision candidate, bifrost.slack.atRevision(2), checked by the module
// compiler at the baseline, Slack 1, where search, cursor and since are all later. A line that
// ends in an expect comment has to give exactly those diagnostics, in that order, and every other
// line none. The candidate asks for revisions rather than names, so a dynamic name becomes a
// dynamic revision here.
import { bifrost } from '@bifrost-modules/module-framework'

declare const channel: string
declare const cursor: string
declare const since: number
declare const ts: string
declare const flag: boolean

export async function typeSafety() {
  // Direct access, with a guaranteed option, an unguarded later one, and one through Slack 2.
  await bifrost.slack.history(channel, { limit: 5 })
  await bifrost.slack.history(channel, { cursor }) // expect: BF-CAP-001 cursor
  const slack2 = bifrost.slack.atRevision(2)
  if (slack2) await slack2.history(channel, { cursor })
  // Destructuring, an alias and an alias of an alias of the revision's object.
  const alias = slack2
  const again = alias
  if (again) {
    const { history } = again
    await history(channel, { cursor })
  }
  // Calling through the result without checking it's there.
  await slack2.history(channel, { cursor }) // expect: TS18048
  // A misspelt option, inline and in a variable.
  await bifrost.slack.history(channel, { cursr: cursor }) // expect: TS2561
  const misspelt = { cursr: cursor }
  await bifrost.slack.history(channel, misspelt) // expect: TS2559
  // A revision that doesn't exist, the baseline's, and another call's options.
  bifrost.slack.atRevision(4) // expect: TS2345
  bifrost.slack.atRevision(1) // expect: TS2345
  if (slack2) await slack2.thread(channel, ts, { cursor }) // expect: TS2554
  // A value of the wrong type for an option the revision has.
  if (slack2) await slack2.history(channel, { cursor: 5 }) // expect: TS2322
  // A later option in an options object made beforehand, which no excess property check sees.
  const options = { cursor }
  await bifrost.slack.history(channel, options) // expect: BF-CAP-001 cursor
  if (slack2) await slack2.history(channel, options)
  // A narrower annotation hides cursor, so this compiles. It's the static guarantee's limit, and
  // a host without cursor refuses the call with bad-input, which the runtime test shows.
  const hidden: { readonly limit?: number } = { limit: 5, ...options }
  await bifrost.slack.history(channel, hidden)
  // A whole call above the baseline, called without checking it's there, and through Slack 2.
  await bifrost.slack.search('hello') // expect: BF-CAP-001
  if (slack2) await slack2.search('hello')
}

export async function composition() {
  // Each option alone, and only what the revision has: Slack 2 has cursor but not since.
  const slack2 = bifrost.slack.atRevision(2)
  if (slack2) {
    await slack2.history(channel, { cursor })
    await slack2.history(channel, { since }) // expect: BF-CAP-001 since
  }
  // Both together, which the author has to know needs Slack 3.
  const slack3 = bifrost.slack.atRevision(3)
  if (slack3) await slack3.history(channel, { cursor, since })
  // From the Slack 2 object to Slack 3.
  const later = slack2?.atRevision(3)
  if (later) await later.history(channel, { cursor, since })
  // Where the revision isn't there, bifrost.slack keeps the baseline's signature.
  if (!slack2) {
    await bifrost.slack.history(channel, { cursor }) // expect: BF-CAP-001 cursor
    return
  }
}

export async function dynamicRevisions() {
  // A revision typed 2 | 3 gives either object, so only what both have.
  const either = bifrost.slack.atRevision(flag ? 2 : 3)
  if (either) {
    await either.history(channel, { cursor })
    await either.history(channel, { since }) // expect: BF-CAP-001 since
  }
}

export async function inference() {
  // The object atRevision hands back carries into a callback as any const does.
  const slack2 = bifrost.slack.atRevision(2)
  if (slack2) setTimeout(() => slack2.history(channel, { cursor }))
  // Its history doesn't fit a variable of the baseline's type, as cursor there takes nothing.
  let read = bifrost.slack.history
  if (slack2) read = slack2.history // expect: BF-CAP-001 cursor
  await read(channel)
}
