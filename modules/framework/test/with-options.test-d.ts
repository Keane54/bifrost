// Type tests of withOptions, which tsc checks in the module's own program, with
// exactOptionalPropertyTypes off (framework:types) and on (framework:types-exact), as a module's
// own tsconfig can have it either way. They're the SDK's compiler-upgrade tests too: each rests on
// how TypeScript compares the generated call's intersection, so a compiler that compares it
// another way fails a named test here rather than a module. No real call has a later option yet,
// so they use the protocol fixture's next step (fixtures/generated/slack.ts), whose slack.history
// takes cursor from slack 2 and since from slack 3 while the baseline has slack at 1.
// baselines.test-d.ts holds the same call made at slack baselines 2 and 3. Every line marked to
// expect an error has to fail the check, or the test it's in fails.
import { useEffect, useState } from 'react'
import { assertType, expectTypeOf, test } from 'vitest'

import type { Json } from './fixtures/calls.ts'
import type { SlackHistoryCall, SlackPage } from './fixtures/generated/slack.ts'
import { slackCalls } from './fixtures/generated/slack.ts'
import type { Gated } from './fixtures/options.ts'

declare const call: <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>
declare const support: {
  readonly has: (wire: string) => boolean
  readonly hasArg: (wire: string, arg: string) => boolean
}
const slack = slackCalls(call, support)

declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean
// What bifrost.host.revision('slack') answers.
declare const slackRevision: number | undefined
// Runs a function later, as a timer or an event would.
declare function soon(run: () => void): void

// What a module's own code can say it takes: the call as bifrost has it, and the call that
// withOptions('cursor') or withOptions('since') hands back.
type History = typeof slack.history
type Paging = NonNullable<ReturnType<typeof slack.history.withOptions<['cursor']>>>
type Recent = NonNullable<ReturnType<typeof slack.history.withOptions<['since']>>>
declare function takesBase(read: History): void
declare function takesCursor(read: Paging): void
declare function takesSince(read: Recent): void

test('aLaterOptionIsRefusedUntilWithOptionsNamesIt', async () => {
  const { history } = slack
  // An option every host takes is direct, and a later one isn't, inline or in a variable, which no
  // excess property check sees.
  await history(channel, { limit: 5 })
  // @ts-expect-error The host may not take cursor.
  await history(channel, { cursor })
  const options = { cursor }
  // @ts-expect-error The same through a variable.
  await history(channel, options)
  // Asked for and there, it's fine, inline or through the variable.
  const page = history.withOptions('cursor')
  if (page) await page(channel, { cursor, limit: 5 })
  if (page) await page(channel, options)
  expectTypeOf(page).toEqualTypeOf<Paging | undefined>()
})

test('theGatedOptionIsNeverAndTheIntersectionCantWidenIt', async () => {
  type Options<Call extends (...args: never[]) => unknown> = Required<
    NonNullable<Parameters<Call>[1]>
  >
  // Without the check, each later option takes nothing at all, so leaving it out is the only way
  // to pass it, and the option every host takes is as the spec has it.
  expectTypeOf<Options<History>['cursor']>().toBeNever()
  expectTypeOf<Options<History>['since']>().toBeNever()
  expectTypeOf<Options<History>['limit']>().toEqualTypeOf<number>()
  // The withOptions half of the intersection adds no call of its own, so the call takes exactly
  // what the bare call does, and the richer call only what it names.
  expectTypeOf<Parameters<History>>().toEqualTypeOf<Parameters<SlackHistoryCall<never>>>()
  expectTypeOf<Options<Paging>['cursor']>().toEqualTypeOf<string>()
  expectTypeOf<Options<Paging>['since']>().toBeNever()
  // A call that's either one takes only what both do.
  const page = slack.history.withOptions('cursor')
  const either = page ?? slack.history
  // @ts-expect-error It may be the call that doesn't take cursor.
  await either(channel, { cursor })
})

test('aNarrowedCallGoesWhereTheBaseOneDoesButNeverTheReverse', () => {
  const { history } = slack
  expectTypeOf<Paging>().toExtend<History>()
  expectTypeOf<History>().not.toExtend<Paging>()
  const page = history.withOptions('cursor')
  // @ts-expect-error The call as bifrost has it never fits where cursor is promised.
  takesCursor(history)
  if (page) {
    // The richer call fits wherever bifrost's own is asked for, and where cursor is.
    takesBase(page)
    takesCursor(page)
  }
  const both = history.withOptions('cursor', 'since')
  if (both) {
    takesBase(both)
    takesCursor(both)
    takesSince(both)
  }
  // A variable of bifrost's own type takes the richer call and keeps its own type.
  let read = slack.history
  if (page) read = page
  void read(channel)
  // @ts-expect-error read is still bifrost's own, which may not take cursor.
  void read(channel, { cursor })
})

test('oneOptionNeverStandsInForAnother', async () => {
  const { history } = slack
  expectTypeOf<Paging>().not.toExtend<Recent>()
  expectTypeOf<Recent>().not.toExtend<Paging>()
  const page = history.withOptions('cursor')
  if (page) {
    await page(channel, { cursor })
    // @ts-expect-error Proving cursor says nothing about since.
    await page(channel, { since })
    // @ts-expect-error Nor where since is promised.
    takesSince(page)
  }
  // Both together, in either order, or asked for on the call another request gave, chained or
  // inside the first guard, while the outer call still takes only cursor.
  const both = history.withOptions('cursor', 'since')
  if (both) await both(channel, { cursor, since })
  const reversed = history.withOptions('since', 'cursor')
  if (reversed) await reversed(channel, { cursor, since })
  const chained = page?.withOptions('since')
  if (chained) await chained(channel, { cursor, since })
  if (page) {
    const inner = page.withOptions('since')
    if (inner) await inner(channel, { cursor, since })
    // @ts-expect-error page itself only takes cursor.
    await page(channel, { cursor, since })
  }
})

test('onlyCheckingTheAnswerNarrowsAwayUndefined', async () => {
  const { history } = slack
  const page = history.withOptions('cursor')
  // @ts-expect-error page is undefined where the host doesn't take cursor.
  await page(channel, { cursor })
  // A truthy check, a check against undefined, an optional call and an early return each narrow
  // it to the call.
  if (page) await page(channel, { cursor })
  if (page !== undefined) await page(channel, { cursor })
  await page?.(channel, { cursor })
  const older = async () => {
    if (!page) return
    await page(channel, { cursor })
  }
  // Nothing else narrows anything: asking again leaves history as it was, and so does knowing the
  // host's revision, or what isn't there.
  if (history.withOptions('cursor')) {
    // @ts-expect-error Asking again doesn't change history itself.
    await history(channel, { cursor })
  }
  if (slackRevision !== undefined && slackRevision >= 2) {
    // @ts-expect-error Nor does a revision that has cursor, as only withOptions says so.
    await history(channel, { cursor })
  }
  if (!page) {
    // @ts-expect-error Where the host doesn't take cursor, history is as it was.
    await history(channel, { cursor })
  }
  void older
})

// A hook that takes the call it's given, typed as bifrost has it, as the framework's own hooks
// over a call with later options do.
function useCount(read: History, inChannel: string): number {
  const [count, setCount] = useState(0)
  useEffect(() => {
    void read(inChannel).then((found: SlackPage) => setCount(found.messages.length))
  }, [read, inChannel])
  return count
}

test('theGateSurvivesHooksWrappersAndAliases', async () => {
  const { history } = slack
  const page = history.withOptions('cursor')
  // A module's hook that asks withOptions on every render, calls every hook unconditionally, and
  // hands that hook whichever call it got.
  // biome-ignore lint/correctness/noComponentHookFactories: tsc only checks it, never runs it
  function usePaged(inChannel: string) {
    const paged = slack.history.withOptions('cursor')
    const count = useCount(paged ?? slack.history, inChannel)
    const more = paged ? (from: string) => paged(inChannel, { cursor: from }) : undefined
    return { count, more }
  }
  expectTypeOf(usePaged).returns.toEqualTypeOf<{
    count: number
    more: ((from: string) => Promise<SlackPage>) | undefined
  }>()
  // The call withOptions hands back carries into a callback as any const does, and a guard can sit
  // inside the callback just as well.
  if (page) soon(() => void page(channel, { cursor }))
  soon(() => {
    const later = slack.history.withOptions('cursor')
    if (later) void later(channel, { cursor })
  })
  // An author's wrapper that takes bifrost's own call takes the richer one too.
  const logged = (read: History) => (inChannel: string) => read(inChannel)
  await logged(history)(channel)
  if (page) await logged(page)(channel)
  // A generic wrapper keeps what it's given: cursor through the richer call, and not through
  // bifrost's own.
  const again =
    <A extends unknown[], R>(made: (...args: A) => R) =>
    (...args: A) =>
      made(...args)
  if (page) await again(page)(channel, { cursor })
  // @ts-expect-error bifrost's own may not take cursor.
  await again(history)(channel, { cursor })
  // Renamed, through a type alias or by destructuring, the call is the same call.
  type Reader = History
  const { history: read } = slack
  const aliased: Reader = read
  // @ts-expect-error The alias may not take cursor either.
  await aliased(channel, { cursor })
  const renamed = aliased.withOptions('cursor')
  if (renamed) await renamed(channel, { cursor })
})

test('aUnionOfOptionNamesGuaranteesNeither', async () => {
  const { history } = slack
  // A name typed 'cursor' | 'since' unlocks neither.
  const name = flag ? 'cursor' : 'since'
  const either = history.withOptions(name)
  if (either) {
    // @ts-expect-error It may have asked for since.
    await either(channel, { cursor })
    // @ts-expect-error It may have asked for cursor.
    await either(channel, { since })
  }
  // A union of tuples unlocks only what every one of them asks for.
  const tuples = flag ? (['cursor'] as const) : (['cursor', 'since'] as const)
  const common = history.withOptions(...tuples)
  if (common) {
    await common(channel, { cursor })
    // @ts-expect-error Only one of them asks for since.
    await common(channel, { since })
  }
  // A plain array of names unlocks nothing, as it could be empty.
  const names: ('cursor' | 'since')[] = ['cursor']
  const wide = history.withOptions(...names)
  // @ts-expect-error Nothing says cursor is in it.
  if (wide) await wide(channel, { cursor })
})

test('aWrongArgumentAnUnknownOptionAndAnUnrelatedCallAreRefused', async () => {
  const { history } = slack
  const page = history.withOptions('cursor')
  // @ts-expect-error A value of the wrong type for an option it asked for.
  if (page) await page(channel, { cursor: 5 })
  // @ts-expect-error A channel is text.
  if (page) await page(5, { cursor })
  // @ts-expect-error A name withOptions doesn't know.
  history.withOptions('cursr')
  // @ts-expect-error An option that came with the call, which needs no asking.
  history.withOptions('limit')
  // @ts-expect-error A call with no later options has no withOptions.
  slack.thread.withOptions('cursor')
  const wrapped = (inChannel: string) => history(inChannel)
  // @ts-expect-error Nor does an author's own wrapper.
  wrapped.withOptions('cursor')
})

// Gated keeps whether each member of a { } group is needed, so a later option in a group that has
// a needed member, such as a request, leaves that member needed.
test('gatingKeepsWhetherEachMemberIsNeeded', () => {
  type TidyRequest = { readonly prompt: string; readonly topic?: string }
  type Tidy = Gated<TidyRequest, 'topic', never>
  // @ts-expect-error prompt is still needed.
  assertType<Tidy>({})
  assertType<Tidy>({ prompt: 'Tidy' })
  // @ts-expect-error topic is later and wasn't asked for.
  assertType<Tidy>({ prompt: 'Tidy', topic: 'Plans' })
  // Each member keeps its own modifiers, readonly included, and the gated one takes nothing.
  expectTypeOf<Tidy>().toEqualTypeOf<{ readonly prompt: string; readonly topic?: never }>()
})
