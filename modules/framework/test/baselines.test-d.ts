// Type tests of what a later framework baseline changes for a call with later options, checked
// with exactOptionalPropertyTypes off and on, as with-options.test-d.ts is. They use the protocol
// fixture's next step made at slack baselines 2 and 3 (fixtures/generated/slack-at2.ts and
// slack-at3.ts), where slack.history's cursor came at slack 2 and since at slack 3: once the
// baseline has an option the call takes it directly, and withOptions still names it, while an
// option the baseline doesn't have yet stays gated. baselines.test.ts checks an author's unchanged
// code against both, and the client at slack 1. Every line marked to expect an error has to fail
// the check, or the test it's in fails.
import { expectTypeOf, test } from 'vitest'

import type { Json } from './fixtures/calls.ts'
import { slackCalls as slackAt2 } from './fixtures/generated/slack-at2.ts'
import { slackCalls as slackAt3 } from './fixtures/generated/slack-at3.ts'

declare const call: <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>
declare const support: {
  readonly has: (wire: string) => boolean
  readonly hasArg: (wire: string, arg: string) => boolean
}
declare const channel: string
declare const cursor: string
declare const since: number
declare const flag: boolean

const at2 = slackAt2(call, support).history
const at3 = slackAt3(call, support).history

type Since2 = NonNullable<ReturnType<typeof at2.withOptions<['since']>>>
declare function takesBase2(read: typeof at2): void
declare function takesSince2(read: Since2): void

test('anOptionTheBaselineHasIsDirectAndOneItHasntStaysGated', async () => {
  // At slack 2, cursor is direct and since, which the baseline doesn't have yet, still isn't.
  await at2(channel, { cursor, limit: 5 })
  // @ts-expect-error The host may not take since.
  await at2(channel, { since })
  // @ts-expect-error since isn't promised.
  takesSince2(at2)
  // At slack 3 every option is direct.
  await at3(channel, { cursor, since, limit: 5 })
})

test('aGuardWrittenBeforeTheBaselineHadItsOptionStillCompiles', async () => {
  // withOptions still names cursor at slack 2, and a guard for it still gets a call that takes it.
  const page = at2.withOptions('cursor')
  if (page) await page(channel, { cursor })
  // @ts-expect-error Asking for cursor says nothing about since.
  if (page) await page(channel, { since })
  const both = at2.withOptions('cursor', 'since')
  if (both) await both(channel, { cursor, since })
  // The call withOptions gives fits where bifrost's own is asked for.
  if (both) takesBase2(both)
  let read = at2
  if (page) read = page
  void read(channel, { cursor })
  // At slack 3 every guard still compiles and gets the call.
  const page3 = at3.withOptions('cursor')
  if (page3) await page3(channel, { cursor, since })
  const both3 = at3.withOptions('cursor', 'since')
  if (both3) await both3(channel, { cursor, since })
})

test('withOptionsKeepsItsUndefinedOnceEveryOptionIsDirect', async () => {
  // So an existing page ? ... : ... keeps its type, and calling the answer unchecked is still
  // refused.
  const page = at3.withOptions('cursor')
  expectTypeOf<undefined>().toExtend<typeof page>()
  // @ts-expect-error page is typed as possibly undefined.
  await page(channel)
})

test('optionNamesStayCheckedAtEveryBaseline', async () => {
  // A dynamic name unlocks no gated option, while cursor needs no unlocking.
  const either = at2.withOptions(flag ? 'cursor' : 'since')
  if (either) await either(channel, { cursor })
  // @ts-expect-error It may have asked for cursor.
  if (either) await either(channel, { since })
  // @ts-expect-error A misspelt option.
  at2.withOptions('cursr')
  // @ts-expect-error An option that came with the call.
  at2.withOptions('limit')
  // @ts-expect-error A misspelt option.
  at3.withOptions('cursr')
  // @ts-expect-error An option that came with the call.
  at3.withOptions('limit')
})
